using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Text;
using System.Threading.Channels;
using Osmium.Core.Services;

namespace Osmium.Core.Network;

/// <summary>One directory entry returned by the remote file browser.</summary>
public sealed record RemoteFileEntry(string Name, bool IsDirectory, long Size, DateTime ModifiedUtc)
{
    public string DisplaySize => IsDirectory ? string.Empty : FormatSize(Size);

    public static string FormatSize(long bytes)
    {
        string[] units = { "B", "KB", "MB", "GB", "TB" };
        double value = bytes;
        int unit = 0;
        while (value >= 1024 && unit < units.Length - 1)
        {
            value /= 1024;
            unit++;
        }

        return unit == 0 ? $"{bytes} B" : $"{value:0.#} {units[unit]}";
    }
}

public sealed record RemoteFileListResult(bool Success, string Path, IReadOnlyList<RemoteFileEntry> Entries, string? Error)
{
    public static RemoteFileListResult Failure(string path, string error) =>
        new(false, path, Array.Empty<RemoteFileEntry>(), error);
}

public sealed record RemoteFileOpResult(bool Success, string? Error)
{
    public static readonly RemoteFileOpResult Ok = new(true, null);

    public static RemoteFileOpResult Failure(string error) => new(false, error);
}

/// <summary>One entry of the host's drive listing, carrying capacity for the explorer-style tiles.</summary>
public sealed record RemoteDriveInfo(string Path, string Label, long TotalBytes, long FreeBytes)
{
    public string DisplayName =>
        string.IsNullOrWhiteSpace(Label) ? Path : $"{Label} ({Path.TrimEnd('\\', '/')})";

    public double UsedFraction => TotalBytes <= 0
        ? 0
        : Math.Clamp((double)(TotalBytes - FreeBytes) / TotalBytes, 0, 1);

    public double FreeFraction => 1 - UsedFraction;

    public string FreeText => RemoteFileEntry.FormatSize(FreeBytes);

    public string TotalText => RemoteFileEntry.FormatSize(TotalBytes);
}

public sealed record RemoteFileProgress(string Path, long Transferred, long Total, bool Upload, bool Completed)
{
    public double Fraction => Total <= 0 ? 0 : Math.Clamp((double)Transferred / Total, 0, 1);
}

/// <summary>
/// Remote file browser transport. The controller browses the whole machine of the controlled
/// side: an empty path means "this PC" (the drive list), absolute paths address any disk, and
/// relative paths start from the configured start directory.
///
/// Frames (see <see cref="SessionDataProtocol"/>):
///   0x70 request  u32 id, u8 op, string path, string arg, u64 size
///   0x71 response u32 id, u8 status, payload (string error, or size+mtime, or the list/drive blob)
///   0x72 chunk    u32 id, u32 offset, bytes        (host → controller for downloads, reverse for uploads)
///   0x73 ack      u32 id, u32 nextOffset           (bytes the other side has consumed)
/// </summary>
public sealed class RemoteFileChannel : IDisposable
{
    private const int ChunkSize = SessionDataProtocol.MaxPayloadBytes - 9;
    private const int TransferWindowBytes = 512 * 1024;
    private const int AckThresholdBytes = 64 * 1024;
    private const int MaxChunksPerAck = 16;
    private const long MaxListEntries = 5000;

    private readonly bool _isController;
    private readonly Func<byte[], int, bool> _sendRaw;
    private readonly LoggingService? _log;
    private readonly Func<string?>? _hostRootProvider;
    private readonly Func<bool>? _hostAllowsFiles;

    private readonly ConcurrentDictionary<uint, PendingRequest> _pending = new();
    private readonly ConcurrentDictionary<uint, IncomingDownload> _downloads = new();
    private readonly ConcurrentDictionary<uint, OutgoingDownload> _servedDownloads = new();
    private readonly ConcurrentDictionary<uint, OutgoingUpload> _uploads = new();
    private readonly ConcurrentDictionary<uint, IncomingUpload> _servedUploads = new();

    private string? _root;
    private int _nextRequestId;
    private volatile bool _disposed;

    public RemoteFileChannel(
        bool isController,
        Func<byte[], int, bool> sendRaw,
        LoggingService? log = null,
        Func<string?>? hostRootProvider = null,
        Func<bool>? hostAllowsFiles = null)
    {
        _isController = isController;
        _sendRaw = sendRaw;
        _log = log;
        _hostRootProvider = hostRootProvider;
        _hostAllowsFiles = hostAllowsFiles;
    }

    /// <summary>Reports upload and download progress to the UI.</summary>
    public event Action<RemoteFileProgress>? Progress;

    public bool IsController => _isController;

    /// <summary>Directory that relative paths start from (host side only).</summary>
    public string Root
    {
        get
        {
            if (_root is null)
            {
                string configured = _hostRootProvider?.Invoke() ?? string.Empty;
                string root = string.IsNullOrWhiteSpace(configured)
                    ? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
                    : configured;

                try
                {
                    _root = Path.GetFullPath(root);
                }
                catch (Exception ex)
                {
                    _log?.Warn($"Remote file start directory {root} invalid: {ex.Message}");
                    _root = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                }
            }

            return _root;
        }
    }

    // ------------------------------------------------------------------
    // Controller API
    // ------------------------------------------------------------------

    public async Task<RemoteFileListResult> ListAsync(string path, CancellationToken ct = default)
    {
        FileReply reply = await SendRequestAsync(FileOp.List, path, string.Empty, 0, ct).ConfigureAwait(false);
        if (reply.Status != 0)
        {
            return RemoteFileListResult.Failure(path, reply.Error ?? "无法读取目录");
        }

        try
        {
            return new RemoteFileListResult(true, path, DecodeEntries(reply.Payload), null);
        }
        catch (Exception ex)
        {
            return RemoteFileListResult.Failure(path, ex.Message);
        }
    }

    /// <summary>Lists the host's drives with capacity, for the "this PC" view and the drive picker.</summary>
    public async Task<IReadOnlyList<RemoteDriveInfo>> GetDrivesAsync(CancellationToken ct = default)
    {
        FileReply reply = await SendRequestAsync(FileOp.Drives, string.Empty, string.Empty, 0, ct)
            .ConfigureAwait(false);
        if (reply.Status != 0)
        {
            throw new IOException(reply.Error ?? "无法读取磁盘列表");
        }

        try
        {
            return DecodeDrives(reply.Payload);
        }
        catch (Exception ex)
        {
            throw new IOException(ex.Message, ex);
        }
    }

    public async Task<RemoteFileOpResult> DeleteAsync(string path, CancellationToken ct = default)    {
        FileReply reply = await SendRequestAsync(FileOp.Delete, path, string.Empty, 0, ct).ConfigureAwait(false);
        return reply.Status == 0 ? RemoteFileOpResult.Ok : RemoteFileOpResult.Failure(reply.Error ?? "删除失败");
    }

    public async Task<RemoteFileOpResult> CreateDirectoryAsync(string path, CancellationToken ct = default)
    {
        FileReply reply = await SendRequestAsync(FileOp.Mkdir, path, string.Empty, 0, ct).ConfigureAwait(false);
        return reply.Status == 0 ? RemoteFileOpResult.Ok : RemoteFileOpResult.Failure(reply.Error ?? "创建失败");
    }

    public async Task<RemoteFileOpResult> RenameAsync(string path, string newName, CancellationToken ct = default)
    {
        FileReply reply = await SendRequestAsync(FileOp.Rename, path, newName, 0, ct).ConfigureAwait(false);
        return reply.Status == 0 ? RemoteFileOpResult.Ok : RemoteFileOpResult.Failure(reply.Error ?? "重命名失败");
    }

    /// <summary>Starts a download and returns a readable stream over the remote file.</summary>
    public async Task<Stream> OpenDownloadAsync(string path, CancellationToken ct = default)
    {
        FileReply reply = await SendRequestAsync(FileOp.Download, path, string.Empty, 0, ct).ConfigureAwait(false);
        if (reply.Status != 0)
        {
            throw new IOException(reply.Error ?? "无法下载该文件");
        }

        var incoming = new IncomingDownload(reply.RequestId, path, reply.Size);
        _downloads[reply.RequestId] = incoming;
        return new RemoteReadStream(this, incoming);
    }

    /// <summary>Starts an upload and returns a writable stream; disposing it completes the transfer.</summary>
    public async Task<Stream> OpenUploadAsync(string path, long size, CancellationToken ct = default)
    {
        FileReply reply = await SendRequestAsync(FileOp.Upload, path, string.Empty, (ulong)Math.Max(size, 0), ct)
            .ConfigureAwait(false);
        if (reply.Status != 0)
        {
            throw new IOException(reply.Error ?? "无法写入该文件");
        }

        var outgoing = new OutgoingUpload(this, reply.RequestId, path, size);
        _uploads[reply.RequestId] = outgoing;
        return new RemoteWriteStream(this, outgoing);
    }

    // ------------------------------------------------------------------
    // Frame entry point
    // ------------------------------------------------------------------

    public bool HandleIncomingPacket(ReadOnlySpan<byte> data)
    {
        if (data.Length < 1 || _disposed) return false;

        byte kind = data[0];
        if (!SessionDataProtocol.IsFileKind(kind)) return false;

        try
        {
            switch (kind)
            {
                case SessionDataProtocol.KindFileRequest:
                    HandleRequest(data);
                    break;
                case SessionDataProtocol.KindFileResponse:
                    HandleResponse(data);
                    break;
                case SessionDataProtocol.KindFileChunk:
                    HandleChunk(data);
                    break;
                case SessionDataProtocol.KindFileChunkAck:
                    HandleChunkAck(data);
                    break;
            }
        }
        catch (Exception ex)
        {
            _log?.Warn($"Remote file frame 0x{kind:X2} failed: {ex.Message}");
        }

        return true;
    }

    private void HandleResponse(ReadOnlySpan<byte> data)
    {
        if (data.Length < 6) return;

        uint requestId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        byte status = data[5];
        if (!_pending.TryRemove(requestId, out PendingRequest? pending)) return;

        var reply = new FileReply(requestId, status, string.Empty, 0, Array.Empty<byte>());
        if (status == 0)
        {
            if (pending.Op is FileOp.Download or FileOp.Upload)
            {
                if (data.Length >= 6 + 8)
                {
                    reply = reply with { Size = (long)BinaryPrimitives.ReadUInt64LittleEndian(data[6..]) };
                }
            }
            else
            {
                reply = reply with { Payload = data[6..].ToArray() };
            }
        }
        else if (data.Length > 6)
        {
            reply = reply with { Error = SessionDataProtocol.ReadString(data[6..], out _) };
        }

        pending.Complete(reply);
    }

    private void HandleChunk(ReadOnlySpan<byte> data)
    {
        if (data.Length < 9) return;

        uint requestId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        uint offset = BinaryPrimitives.ReadUInt32LittleEndian(data[5..]);

        if (_isController)
        {
            if (_downloads.TryGetValue(requestId, out IncomingDownload? download))
            {
                if (offset == uint.MaxValue)
                {
                    download.Complete();
                }
                else
                {
                    download.Push((long)offset, data[9..]);
                }
            }

            return;
        }

        if (_servedUploads.TryGetValue(requestId, out IncomingUpload? upload))
        {
            upload.Write((long)offset, data[9..]);
        }
    }

    private void HandleChunkAck(ReadOnlySpan<byte> data)
    {
        if (data.Length < 9) return;

        uint requestId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        uint acked = BinaryPrimitives.ReadUInt32LittleEndian(data[5..]);

        if (_isController)
        {
            if (_uploads.TryGetValue(requestId, out OutgoingUpload? upload))
            {
                upload.OnAck(acked);
            }

            return;
        }

        if (_servedDownloads.TryGetValue(requestId, out OutgoingDownload? served))
        {
            served.OnAck(acked);
        }
    }

    // ------------------------------------------------------------------
    // Request handling (host side)
    // ------------------------------------------------------------------

    private void HandleRequest(ReadOnlySpan<byte> data)
    {
        if (_isController || data.Length < 10) return;

        uint requestId = BinaryPrimitives.ReadUInt32LittleEndian(data[1..]);
        var op = (FileOp)data[5];
        string path = SessionDataProtocol.ReadString(data[6..], out int used);
        int offset = 6 + used;
        string arg = string.Empty;
        if (data.Length >= offset + 2)
        {
            arg = SessionDataProtocol.ReadString(data[offset..], out int usedArg);
            offset += usedArg;
        }

        ulong size = data.Length >= offset + 8
            ? BinaryPrimitives.ReadUInt64LittleEndian(data[offset..])
            : 0;

        if (_hostAllowsFiles?.Invoke() == false)
        {
            SendError(requestId, 4, "被控端已禁止文件浏览");
            return;
        }

        switch (op)
        {
            case FileOp.List:
                ServeList(requestId, path);
                break;
            case FileOp.Drives:
                ServeDrives(requestId);
                break;
            case FileOp.Download:
                ServeDownload(requestId, path);
                break;
            case FileOp.Upload:
                ServeUpload(requestId, path, (long)size);
                break;
            case FileOp.Delete:
                ServeDelete(requestId, path);
                break;
            case FileOp.Mkdir:
                ServeMkdir(requestId, path);
                break;
            case FileOp.Rename:
                ServeRename(requestId, path, arg);
                break;
            default:
                SendError(requestId, 3, "不支持的请求");
                break;
        }
    }

    private bool TryResolve(string relative, out string fullPath, out string error)
    {
        fullPath = string.Empty;
        error = string.Empty;

        string raw = (relative ?? string.Empty).Replace('/', Path.DirectorySeparatorChar).Trim();
        if (raw.Length == 0 || raw.Equals(Path.DirectorySeparatorChar.ToString(), StringComparison.Ordinal))
        {
            // Empty path is the drive/root listing pseudo path.
            return true;
        }

        try
        {
            fullPath = Path.IsPathRooted(raw)
                ? Path.GetFullPath(raw)
                : Path.GetFullPath(Path.Combine(Root, raw));
            return true;
        }
        catch (Exception ex)
        {
            error = ex.Message;
            return false;
        }
    }

    private void ServeRoots(uint requestId)
    {
        try
        {
            var entries = new List<RemoteFileEntry>();
            if (OperatingSystem.IsWindows())
            {
                foreach (var drive in DriveInfo.GetDrives())
                {
                    try
                    {
                        if (!drive.IsReady) continue;
                        entries.Add(new RemoteFileEntry(drive.Name, true, 0, drive.RootDirectory.LastWriteTimeUtc));
                    }
                    catch
                    {
                        // A flaky removable drive must not break the listing.
                    }
                }
            }
            else
            {
                var root = new DirectoryInfo("/");
                entries.Add(new RemoteFileEntry("/", true, 0, root.LastWriteTimeUtc));
            }

            byte[] blob = EncodeEntries(entries);
            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, blob));
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    private void ServeDrives(uint requestId)
    {
        try
        {
            var drives = new List<RemoteDriveInfo>();

            if (OperatingSystem.IsWindows())
            {
                foreach (DriveInfo drive in DriveInfo.GetDrives())
                {
                    try
                    {
                        if (!drive.IsReady) continue;

                        string label = string.Empty;
                        try
                        {
                            label = drive.VolumeLabel ?? string.Empty;
                        }
                        catch
                        {
                            // Some network and removable volumes refuse the label query.
                        }

                        drives.Add(new RemoteDriveInfo(drive.Name, label, drive.TotalSize, drive.AvailableFreeSpace));
                    }
                    catch
                    {
                        // A flaky drive must not break the list.
                    }
                }
            }
            else
            {
                drives.Add(new RemoteDriveInfo("/", string.Empty, 0, 0));
            }

            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, EncodeDrives(drives)));
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    private void ServeList(uint requestId, string path)
    {
        if (!TryResolve(path, out string fullPath, out string error))
        {
            SendError(requestId, 2, error);
            return;
        }

        if (string.IsNullOrEmpty(fullPath))
        {
            ServeRoots(requestId);
            return;
        }

        if (!Directory.Exists(fullPath))
        {
            SendError(requestId, 1, "目录不存在");
            return;
        }

        try
        {
            var entries = new List<RemoteFileEntry>();
            foreach (string dir in Directory.EnumerateDirectories(fullPath))
            {
                var info = new DirectoryInfo(dir);
                entries.Add(new RemoteFileEntry(info.Name, true, 0, info.LastWriteTimeUtc));
            }

            foreach (string file in Directory.EnumerateFiles(fullPath))
            {
                var info = new FileInfo(file);
                entries.Add(new RemoteFileEntry(info.Name, false, info.Length, info.LastWriteTimeUtc));
            }

            entries.Sort((a, b) =>
            {
                if (a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
                return string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase);
            });

            byte[] blob = EncodeEntries(entries.Take((int)MaxListEntries).ToList());
            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, blob));
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    private void ServeDownload(uint requestId, string path)
    {
        string error;
        if (!TryResolve(path, out string fullPath, out error) || !File.Exists(fullPath))
        {
            SendError(requestId, 1, string.IsNullOrEmpty(error) ? "文件不存在" : error);
            return;
        }

        try
        {
            var served = new OutgoingDownload(this, requestId, path, fullPath);
            _servedDownloads[requestId] = served;

            byte[] blob = new byte[8];
            BinaryPrimitives.WriteUInt64LittleEndian(blob, (ulong)served.Total);
            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, blob));

            served.Start();
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    private void ServeUpload(uint requestId, string path, long size)
    {
        if (!TryResolve(path, out string fullPath, out string error))
        {
            SendError(requestId, 2, error);
            return;
        }

        try
        {
            string? directory = Path.GetDirectoryName(fullPath);
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            var upload = new IncomingUpload(this, requestId, path, fullPath, size);
            _servedUploads[requestId] = upload;

            byte[] blob = new byte[8];
            BinaryPrimitives.WriteUInt64LittleEndian(blob, 0);
            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, blob));
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    private void ServeDelete(uint requestId, string path)
    {
        if (!TryResolve(path, out string fullPath, out string error))
        {
            SendError(requestId, 2, error);
            return;
        }

        try
        {
            if (Directory.Exists(fullPath))
            {
                Directory.Delete(fullPath, recursive: true);
            }
            else if (File.Exists(fullPath))
            {
                File.Delete(fullPath);
            }
            else
            {
                SendError(requestId, 1, "目标不存在");
                return;
            }

            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, Array.Empty<byte>()));
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    private void ServeMkdir(uint requestId, string path)
    {
        if (!TryResolve(path, out string fullPath, out string error))
        {
            SendError(requestId, 2, error);
            return;
        }

        try
        {
            Directory.CreateDirectory(fullPath);
            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, Array.Empty<byte>()));
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    private void ServeRename(uint requestId, string path, string newName)
    {
        if (!TryResolve(path, out string fullPath, out string error))
        {
            SendError(requestId, 2, error);
            return;
        }

        if (string.IsNullOrWhiteSpace(newName) || newName.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 ||
            newName.Contains('/') || newName.Contains('\\'))
        {
            SendError(requestId, 3, "文件名无效");
            return;
        }

        try
        {
            string? parent = Path.GetDirectoryName(fullPath);
            if (string.IsNullOrEmpty(parent))
            {
                SendError(requestId, 3, "无法重命名根目录");
                return;
            }

            string target = Path.Combine(parent, newName);
            if (!TryResolve(target, out _, out error))
            {
                SendError(requestId, 2, error);
                return;
            }

            if (Directory.Exists(fullPath))
            {
                Directory.Move(fullPath, target);
            }
            else if (File.Exists(fullPath))
            {
                File.Move(fullPath, target, overwrite: false);
            }
            else
            {
                SendError(requestId, 1, "目标不存在");
                return;
            }

            Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, 0, Array.Empty<byte>()));
        }
        catch (Exception ex)
        {
            SendError(requestId, 3, ex.Message);
        }
    }

    // ------------------------------------------------------------------
    // Frame helpers
    // ------------------------------------------------------------------

    internal void SendChunk(uint requestId, long offset, ReadOnlySpan<byte> payload)
    {
        var buffer = new byte[9 + payload.Length];
        buffer[0] = SessionDataProtocol.KindFileChunk;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), requestId);
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(5, 4), (uint)offset);
        payload.CopyTo(buffer.AsSpan(9));
        _sendRaw(buffer, buffer.Length);
    }

    internal void SendAck(uint requestId, long offset)
    {
        var buffer = new byte[9];
        buffer[0] = SessionDataProtocol.KindFileChunkAck;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), requestId);
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(5, 4), (uint)Math.Clamp(offset, 0, uint.MaxValue));
        _sendRaw(buffer, buffer.Length);
    }

    private void SendError(uint requestId, byte status, string message)
    {
        byte[] text = Encoding.UTF8.GetBytes(message ?? string.Empty);
        var payload = new byte[2 + text.Length];
        BinaryPrimitives.WriteUInt16LittleEndian(payload, (ushort)text.Length);
        text.CopyTo(payload.AsSpan(2));
        Send(FileFrame(SessionDataProtocol.KindFileResponse, requestId, status, payload));
    }

    private static byte[] FileFrame(byte kind, uint requestId, byte status, byte[] payload)
    {
        var frame = new byte[6 + payload.Length];
        frame[0] = kind;
        BinaryPrimitives.WriteUInt32LittleEndian(frame.AsSpan(1, 4), requestId);
        frame[5] = status;
        payload.CopyTo(frame.AsSpan(6));
        return frame;
    }

    private void Send(byte[] frame) => _sendRaw(frame, frame.Length);

    internal void RaiseProgress(RemoteFileProgress progress)
    {
        try
        {
            Progress?.Invoke(progress);
        }
        catch (Exception ex)
        {
            _log?.Warn($"Remote file progress handler failed: {ex.Message}");
        }
    }

    private Task<FileReply> SendRequestAsync(FileOp op, string path, string arg, ulong size, CancellationToken ct)
    {
        if (_disposed || !_isController)
        {
            return Task.FromResult(FileReply.Failed(0, "通道未连接"));
        }

        uint requestId = (uint)Interlocked.Increment(ref _nextRequestId);
        var pending = new PendingRequest(op);
        _pending[requestId] = pending;

        var buffer = new byte[SessionDataProtocol.MaxFrameBytes];
        buffer[0] = SessionDataProtocol.KindFileRequest;
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(1, 4), requestId);
        buffer[5] = (byte)op;
        int written = SessionDataProtocol.WriteString(buffer.AsSpan(6), path ?? string.Empty);
        int offset = 6 + written;
        written = SessionDataProtocol.WriteString(buffer.AsSpan(offset), arg ?? string.Empty);
        offset += written;

        if (offset + 8 > buffer.Length)
        {
            offset = buffer.Length - 8;
        }

        BinaryPrimitives.WriteUInt64LittleEndian(buffer.AsSpan(offset, 8), size);
        offset += 8;

        if (!_sendRaw(buffer[..offset], offset))
        {
            _pending.TryRemove(requestId, out _);
            return Task.FromResult(FileReply.Failed(requestId, "发送失败"));
        }

        return WaitAsync(pending, requestId, ct);
    }

    private async Task<FileReply> WaitAsync(PendingRequest pending, uint requestId, CancellationToken ct)
    {
        try
        {
            return await pending.Task.WaitAsync(TimeSpan.FromSeconds(20), ct).ConfigureAwait(false);
        }
        catch (Exception)
        {
            _pending.TryRemove(requestId, out _);
            return FileReply.Failed(requestId, "请求超时");
        }
    }

    private static byte[] EncodeEntries(IReadOnlyList<RemoteFileEntry> entries)
    {
        using var stream = new MemoryStream();
        Span<byte> head = stackalloc byte[2];
        BinaryPrimitives.WriteUInt16LittleEndian(head, (ushort)Math.Min(entries.Count, ushort.MaxValue));
        stream.Write(head);

        var meta = new byte[19];
        foreach (RemoteFileEntry entry in entries.Take(ushort.MaxValue))
        {
            byte[] name = Encoding.UTF8.GetBytes(entry.Name);
            Array.Clear(meta);
            meta[0] = entry.IsDirectory ? (byte)1 : (byte)0;
            BinaryPrimitives.WriteUInt64LittleEndian(meta.AsSpan(1), (ulong)Math.Max(entry.Size, 0));
            BinaryPrimitives.WriteInt64LittleEndian(meta.AsSpan(9), entry.ModifiedUtc.Ticks);
            BinaryPrimitives.WriteUInt16LittleEndian(meta.AsSpan(17), (ushort)Math.Min(name.Length, ushort.MaxValue));
            stream.Write(meta);
            stream.Write(name.AsSpan(0, Math.Min(name.Length, ushort.MaxValue)));
        }

        return stream.ToArray();
    }

    private static List<RemoteFileEntry> DecodeEntries(byte[] blob)
    {
        var entries = new List<RemoteFileEntry>();
        if (blob.Length < 2) return entries;

        int count = BinaryPrimitives.ReadUInt16LittleEndian(blob);
        int offset = 2;
        for (int i = 0; i < count && offset + 19 <= blob.Length; i++)
        {
            bool isDir = blob[offset] != 0;
            long size = (long)BinaryPrimitives.ReadUInt64LittleEndian(blob.AsSpan(offset + 1));
            long ticks = BinaryPrimitives.ReadInt64LittleEndian(blob.AsSpan(offset + 9));
            int nameLength = BinaryPrimitives.ReadUInt16LittleEndian(blob.AsSpan(offset + 17));
            offset += 19;

            if (offset + nameLength > blob.Length) break;

            string name = Encoding.UTF8.GetString(blob, offset, nameLength);
            offset += nameLength;
            entries.Add(new RemoteFileEntry(name, isDir, size, new DateTime(ticks, DateTimeKind.Utc)));
        }

        return entries;
    }

    private static byte[] EncodeDrives(IReadOnlyList<RemoteDriveInfo> drives)
    {
        using var stream = new MemoryStream();
        Span<byte> count = stackalloc byte[2];
        BinaryPrimitives.WriteUInt16LittleEndian(count, (ushort)Math.Min(drives.Count, ushort.MaxValue));
        stream.Write(count);

        Span<byte> header = stackalloc byte[16];
        var text = new byte[512];
        foreach (RemoteDriveInfo drive in drives.Take(ushort.MaxValue))
        {
            int written = SessionDataProtocol.WriteString(text, drive.Path);
            stream.Write(text.AsSpan(0, written));
            written = SessionDataProtocol.WriteString(text, drive.Label);
            stream.Write(text.AsSpan(0, written));

            BinaryPrimitives.WriteUInt64LittleEndian(header, (ulong)Math.Max(drive.TotalBytes, 0));
            BinaryPrimitives.WriteUInt64LittleEndian(header[8..], (ulong)Math.Max(drive.FreeBytes, 0));
            stream.Write(header);
        }

        return stream.ToArray();
    }

    private static List<RemoteDriveInfo> DecodeDrives(byte[] blob)
    {
        var drives = new List<RemoteDriveInfo>();
        if (blob.Length < 2) return drives;

        int totalCount = BinaryPrimitives.ReadUInt16LittleEndian(blob);
        int offset = 2;
        for (int i = 0; i < totalCount && offset < blob.Length; i++)
        {
            string path = SessionDataProtocol.ReadString(blob.AsSpan(offset), out int usedPath);
            offset += usedPath;
            if (offset >= blob.Length) break;

            string label = SessionDataProtocol.ReadString(blob.AsSpan(offset), out int usedLabel);
            offset += usedLabel;
            if (offset + 16 > blob.Length) break;

            long total = (long)BinaryPrimitives.ReadUInt64LittleEndian(blob.AsSpan(offset));
            long free = (long)BinaryPrimitives.ReadUInt64LittleEndian(blob.AsSpan(offset + 8));
            offset += 16;

            drives.Add(new RemoteDriveInfo(path, label, total, free));
        }

        return drives;
    }

    // ------------------------------------------------------------------
    // Host side transfers
    // ------------------------------------------------------------------
    /// <summary>Host side: streams a file out in chunks, paced by controller acks.</summary>
    private sealed class OutgoingDownload
    {
        private readonly RemoteFileChannel _channel;
        private readonly string _fullPath;
        private readonly object _gate = new();
        private long _sent;
        private long _acked;
        private volatile bool _cancelled;

        public OutgoingDownload(RemoteFileChannel channel, uint requestId, string path, string fullPath)
        {
            _channel = channel;
            RequestId = requestId;
            Path = path;
            _fullPath = fullPath;
            Total = new FileInfo(fullPath).Length;
        }

        public uint RequestId { get; }

        public string Path { get; }

        public long Total { get; }

        public void OnAck(uint offset)
        {
            if (offset == uint.MaxValue)
            {
                _cancelled = true;
                return;
            }

            Volatile.Write(ref _acked, offset);
        }

        public void Start() => _ = Task.Run(PumpAsync);

        private async Task PumpAsync()
        {
            var buffer = new byte[ChunkSize];
            try
            {
                await using var file = new FileStream(_fullPath, FileMode.Open, FileAccess.Read, FileShare.Read,
                    64 * 1024, useAsync: true);

                while (!_cancelled)
                {
                    while (_sent - Volatile.Read(ref _acked) >= TransferWindowBytes && !_cancelled)
                    {
                        await Task.Delay(5).ConfigureAwait(false);
                    }

                    if (_cancelled) break;

                    int read = await file.ReadAsync(buffer.AsMemory(0, buffer.Length)).ConfigureAwait(false);
                    if (read <= 0) break;

                    _channel.SendChunk(RequestId, _sent, buffer.AsSpan(0, read));
                    _sent += read;
                    _channel.RaiseProgress(new RemoteFileProgress(Path, _sent, Total, false, _sent >= Total));
                }

                _channel.SendChunk(RequestId, uint.MaxValue, ReadOnlySpan<byte>.Empty);
            }
            catch (Exception ex)
            {
                _channel._log?.Warn($"Remote download {Path} failed: {ex.Message}");
            }
            finally
            {
                _channel._servedDownloads.TryRemove(RequestId, out _);
            }
        }
    }

    /// <summary>Host side: receives chunks for an upload and acks them as they are flushed.</summary>
    private sealed class IncomingUpload
    {
        private readonly RemoteFileChannel _channel;
        private readonly object _gate = new();
        private FileStream? _file;
        private long _received;
        private long _lastAcked;

        public IncomingUpload(RemoteFileChannel channel, uint requestId, string path, string fullPath, long size)
        {
            _channel = channel;
            RequestId = requestId;
            Path = path;
            Total = size;
            _file = new FileStream(fullPath, FileMode.Create, FileAccess.Write, FileShare.None, 64 * 1024);
        }

        public uint RequestId { get; }

        public string Path { get; }

        public long Total { get; }

        public void Write(long offset, ReadOnlySpan<byte> payload)
        {
            lock (_gate)
            {
                if (_file is null) return;

                if (offset == uint.MaxValue)
                {
                    _file.Dispose();
                    _file = null;
                    _channel._servedUploads.TryRemove(RequestId, out _);
                    return;
                }

                if (_file.Position != offset)
                {
                    _file.Seek(offset, SeekOrigin.Begin);
                }

                _file.Write(payload);
                _file.Flush();
                _received = Math.Max(_received, _file.Position);

                if (_received - _lastAcked >= AckThresholdBytes)
                {
                    _lastAcked = _received;
                    _channel.SendAck(RequestId, _received);
                }
            }
        }
    }

    // ------------------------------------------------------------------
    // Controller side transfers
    // ------------------------------------------------------------------

    /// <summary>Controller side: buffers incoming download chunks for the read stream.</summary>
    private sealed class IncomingDownload
    {
        private readonly Channel<byte[]> _chunks = Channel.CreateBounded<byte[]>(
            new BoundedChannelOptions(1024) { SingleReader = true, FullMode = BoundedChannelFullMode.Wait });

        public IncomingDownload(uint requestId, string path, long total)
        {
            RequestId = requestId;
            Path = path;
            Total = total;
        }

        public uint RequestId { get; }

        public string Path { get; }

        public long Total { get; }

        public ChannelReader<byte[]> Reader => _chunks.Reader;

        public void Push(long offset, ReadOnlySpan<byte> payload)
        {
            _chunks.Writer.TryWrite(payload.ToArray());
        }

        public void Complete() => _chunks.Writer.TryComplete();
    }

    /// <summary>Controller side: pushes upload chunks under a sliding ack window.</summary>
    private sealed class OutgoingUpload
    {
        private readonly RemoteFileChannel _channel;
        private long _acked;

        public OutgoingUpload(RemoteFileChannel channel, uint requestId, string path, long size)
        {
            _channel = channel;
            RequestId = requestId;
            Path = path;
            Total = size;
        }

        public uint RequestId { get; }

        public string Path { get; }

        public long Total { get; }

        public void OnAck(uint offset)
        {
            if (offset == uint.MaxValue) return;
            Volatile.Write(ref _acked, offset);
        }

        public long Acked => Volatile.Read(ref _acked);
    }

    // ------------------------------------------------------------------
    // Streams exposed to the UI
    // ------------------------------------------------------------------

    private sealed class RemoteReadStream : Stream
    {
        private readonly RemoteFileChannel _channel;
        private readonly IncomingDownload _transfer;
        private byte[]? _current;
        private int _currentOffset;
        private long _position;
        private long _unacked;
        private bool _completed;

        public RemoteReadStream(RemoteFileChannel channel, IncomingDownload transfer)
        {
            _channel = channel;
            _transfer = transfer;
        }

        public override bool CanRead => true;

        public override bool CanSeek => false;

        public override bool CanWrite => false;

        public override long Length => _transfer.Total;

        public override long Position
        {
            get => _position;
            set => throw new NotSupportedException();
        }

        public override int Read(byte[] buffer, int offset, int count) =>
            ReadAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            while (true)
            {
                if (_current is not null && _currentOffset < _current.Length)
                {
                    int copy = Math.Min(buffer.Length, _current.Length - _currentOffset);
                    _current.AsSpan(_currentOffset, copy).CopyTo(buffer.Span);
                    _currentOffset += copy;
                    _position += copy;
                    _unacked += copy;

                    if (_unacked >= AckThresholdBytes)
                    {
                        _unacked = 0;
                        _channel.SendAck(_transfer.RequestId, _position);
                    }

                    return copy;
                }

                if (_completed) return 0;

                if (!await _transfer.Reader.WaitToReadAsync(cancellationToken).ConfigureAwait(false))
                {
                    _completed = true;
                    return 0;
                }

                if (!_transfer.Reader.TryRead(out byte[]? chunk))
                {
                    continue;
                }

                _current = chunk;
                _currentOffset = 0;
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _completed = true;
                _transfer.Complete();
                _channel._downloads.TryRemove(_transfer.RequestId, out _);
                _channel.SendAck(_transfer.RequestId, uint.MaxValue);
            }

            base.Dispose(disposing);
        }

        public override void Flush()
        {
        }

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

        public override void SetLength(long value) => throw new NotSupportedException();

        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private sealed class RemoteWriteStream : Stream
    {
        private readonly RemoteFileChannel _channel;
        private readonly OutgoingUpload _transfer;
        private long _position;
        private bool _completed;

        public RemoteWriteStream(RemoteFileChannel channel, OutgoingUpload transfer)
        {
            _channel = channel;
            _transfer = transfer;
        }

        public override bool CanRead => false;

        public override bool CanSeek => false;

        public override bool CanWrite => true;

        public override long Length => _position;

        public override long Position
        {
            get => _position;
            set => throw new NotSupportedException();
        }

        public override void Write(byte[] buffer, int offset, int count) =>
            WriteAsync(buffer.AsMemory(offset, count)).AsTask().GetAwaiter().GetResult();

        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default)
        {
            int offset = 0;
            while (offset < buffer.Length)
            {
                while (_position - _transfer.Acked >= TransferWindowBytes && !cancellationToken.IsCancellationRequested)
                {
                    await Task.Delay(5, cancellationToken).ConfigureAwait(false);
                }

                int size = Math.Min(ChunkSize, buffer.Length - offset);
                _channel.SendChunk(_transfer.RequestId, _position, buffer.Span.Slice(offset, size));
                _position += size;
                offset += size;
                _channel.RaiseProgress(new RemoteFileProgress(
                    _transfer.Path, _position, _transfer.Total <= 0 ? _position : _transfer.Total, true, false));
            }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && !_completed)
            {
                _completed = true;
                _channel._uploads.TryRemove(_transfer.RequestId, out _);
                _channel.RaiseProgress(new RemoteFileProgress(
                    _transfer.Path, _position, _transfer.Total <= 0 ? _position : _transfer.Total, true, true));

                // Sentinel telling the host to close the file.
                _channel.SendChunk(_transfer.RequestId, uint.MaxValue, ReadOnlySpan<byte>.Empty);
            }

            base.Dispose(disposing);
        }

        public override void Flush()
        {
        }

        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();

        public override void SetLength(long value) => throw new NotSupportedException();
    }

    // ------------------------------------------------------------------
    // Small types
    // ------------------------------------------------------------------

    private enum FileOp : byte
    {
        List = 1,
        Download = 2,
        Upload = 3,
        Delete = 4,
        Mkdir = 5,
        Rename = 6,
        Drives = 7
    }

    private sealed record FileReply(uint RequestId, byte Status, string Error, long Size, byte[] Payload)
    {
        public static FileReply Failed(uint requestId, string error) =>
            new(requestId, 3, error, 0, Array.Empty<byte>());
    }

    private sealed class PendingRequest
    {
        private readonly TaskCompletionSource<FileReply> _tcs =
            new(TaskCreationOptions.RunContinuationsAsynchronously);

        public PendingRequest(FileOp op) => Op = op;

        public FileOp Op { get; }

        public Task<FileReply> Task => _tcs.Task;

        public void Complete(FileReply reply) => _tcs.TrySetResult(reply);
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;

        foreach (IncomingDownload transfer in _downloads.Values)
        {
            transfer.Complete();
        }

        _downloads.Clear();
        _servedDownloads.Clear();
        _uploads.Clear();
        _servedUploads.Clear();

        foreach (PendingRequest pending in _pending.Values)
        {
            pending.Complete(FileReply.Failed(0, "通道已关闭"));
        }

        _pending.Clear();
    }
}
