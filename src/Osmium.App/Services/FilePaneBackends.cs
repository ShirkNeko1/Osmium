using Osmium.App.Helpers;
using Osmium.Core.Network;

namespace Osmium.App.Services;

/// <summary>One row of a file pane: a folder or file of either machine.</summary>
public sealed class FilePaneItem
{
    public FilePaneItem(string name, bool isDirectory, long size, DateTime modifiedUtc, string fullPath)
    {
        Name = name;
        IsDirectory = isDirectory;
        Size = size;
        ModifiedUtc = modifiedUtc;
        FullPath = fullPath;
    }

    public string Name { get; }

    public bool IsDirectory { get; }

    public long Size { get; }

    public DateTime ModifiedUtc { get; }

    public string FullPath { get; }

    public string Icon => IsDirectory ? "\uF419" : "\uF379";

    public string SizeText => IsDirectory ? string.Empty : RemoteFileEntry.FormatSize(Size);

    public string DateText => ModifiedUtc == DateTime.MinValue
        ? string.Empty
        : ModifiedUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm");
}

/// <summary>One drive tile, styled like the Windows "This PC" device list.</summary>
public sealed class DriveTile
{
    public DriveTile(string path, string label, long totalBytes, long freeBytes)
    {
        Path = path;
        Label = label;
        TotalBytes = totalBytes;
        FreeBytes = freeBytes;
    }

    public string Path { get; }

    public string Label { get; }

    public long TotalBytes { get; }

    public long FreeBytes { get; }

    public string DisplayName => string.IsNullOrWhiteSpace(Label)
        ? Path
        : $"{Label} ({Path.TrimEnd('\\', '/')})";

    /// <summary>0..1 share of the drive that is already used, matching the Explorer capacity bar.</summary>
    public double UsedFraction => TotalBytes <= 0
        ? 0
        : Math.Clamp((double)(TotalBytes - FreeBytes) / TotalBytes, 0, 1);

    public string CapacityText => TotalBytes <= 0
        ? LocalizationService.GetString("RemoteFiles_CapacityUnknown")
        : LocalizationService.Format(
            "RemoteFiles_FreeOfTotalFmt",
            RemoteFileEntry.FormatSize(FreeBytes),
            RemoteFileEntry.FormatSize(TotalBytes));
}

/// <summary>File operations a pane needs; implemented for the local disk and the remote machine.</summary>
public interface IFilePaneBackend
{
    bool IsRemote { get; }

    /// <summary>Empty path means "This PC" (the drive list).</summary>
    Task<IReadOnlyList<FilePaneItem>> ListAsync(string path, CancellationToken ct = default);

    Task<IReadOnlyList<DriveTile>> GetDrivesAsync(CancellationToken ct = default);

    Task<Stream> OpenReadAsync(string path, CancellationToken ct = default);

    Task<Stream> OpenWriteAsync(string path, long size, CancellationToken ct = default);

    Task CreateDirectoryAsync(string path, CancellationToken ct = default);

    Task DeleteAsync(string path, CancellationToken ct = default);

    Task RenameAsync(string path, string newName, CancellationToken ct = default);

    Task<bool> ExistsAsync(string path, CancellationToken ct = default);

    string CombinePath(string directory, string name);

    string? GetParent(string path);
}

/// <summary>Local disk backend, used by the right-hand pane.</summary>
public sealed class LocalFileBackend : IFilePaneBackend
{
    public bool IsRemote => false;

    public Task<IReadOnlyList<FilePaneItem>> ListAsync(string path, CancellationToken ct = default)
    {
        return Task.Run<IReadOnlyList<FilePaneItem>>(() =>
        {
            var items = new List<FilePaneItem>();
            if (string.IsNullOrEmpty(path) || !Directory.Exists(path))
            {
                return items;
            }

            try
            {
                foreach (string dir in Directory.EnumerateDirectories(path))
                {
                    var info = new DirectoryInfo(dir);
                    if ((info.Attributes & FileAttributes.System) != 0) continue;
                    items.Add(new FilePaneItem(info.Name, true, 0, info.LastWriteTimeUtc, info.FullName));
                }

                foreach (string file in Directory.EnumerateFiles(path))
                {
                    var info = new FileInfo(file);
                    if ((info.Attributes & FileAttributes.System) != 0) continue;
                    items.Add(new FilePaneItem(info.Name, false, info.Length, info.LastWriteTimeUtc, info.FullName));
                }
            }
            catch (UnauthorizedAccessException)
            {
                // Listing a protected folder partially is better than failing the whole pane.
            }

            items.Sort(Compare);
            return items;
        }, ct);
    }

    private static int Compare(FilePaneItem a, FilePaneItem b)
    {
        if (a.IsDirectory != b.IsDirectory) return a.IsDirectory ? -1 : 1;
        return string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase);
    }

    public Task<IReadOnlyList<DriveTile>> GetDrivesAsync(CancellationToken ct = default)
    {
        return Task.Run<IReadOnlyList<DriveTile>>(() =>
        {
            var drives = new List<DriveTile>();
            foreach (DriveInfo drive in DriveInfo.GetDrives())
            {
                try
                {
                    if (!drive.IsReady) continue;
                    if (drive.DriveType is DriveType.CDRom or DriveType.NoRootDirectory) continue;

                    string label = string.Empty;
                    try
                    {
                        label = drive.VolumeLabel ?? string.Empty;
                    }
                    catch
                    {
                        // Network and some removable volumes refuse the label query.
                    }

                    drives.Add(new DriveTile(drive.Name, label, drive.TotalSize, drive.AvailableFreeSpace));
                }
                catch
                {
                    // Skip flaky devices instead of failing the whole list.
                }
            }

            return drives;
        }, ct);
    }

    public Task<Stream> OpenReadAsync(string path, CancellationToken ct = default)
        => Task.FromResult<Stream>(new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite,
            64 * 1024, useAsync: true));

    public Task<Stream> OpenWriteAsync(string path, long size, CancellationToken ct = default)
        => Task.FromResult<Stream>(new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None,
            64 * 1024, useAsync: true));

    public Task CreateDirectoryAsync(string path, CancellationToken ct = default)
    {
        Directory.CreateDirectory(path);
        return Task.CompletedTask;
    }

    public Task DeleteAsync(string path, CancellationToken ct = default)
    {
        if (Directory.Exists(path))
        {
            Directory.Delete(path, recursive: true);
        }
        else if (File.Exists(path))
        {
            File.Delete(path);
        }

        return Task.CompletedTask;
    }

    public Task RenameAsync(string path, string newName, CancellationToken ct = default)
    {
        string? parent = Path.GetDirectoryName(path);
        if (string.IsNullOrEmpty(parent))
        {
            throw new IOException("无法重命名该位置");
        }

        string target = Path.Combine(parent, newName);
        if (Directory.Exists(path))
        {
            Directory.Move(path, target);
        }
        else
        {
            File.Move(path, target);
        }

        return Task.CompletedTask;
    }

    public Task<bool> ExistsAsync(string path, CancellationToken ct = default)
        => Task.FromResult(File.Exists(path) || Directory.Exists(path));

    public string CombinePath(string directory, string name)
    {
        if (string.IsNullOrEmpty(directory)) return name;
        return Path.Combine(directory, name);
    }

    public string? GetParent(string path)
    {
        if (string.IsNullOrEmpty(path)) return null;

        string trimmed = path.TrimEnd('\\', '/');
        if (trimmed.Length <= 2 && trimmed.Length >= 1 && trimmed[^1] == ':')
        {
            return string.Empty;
        }

        string? parent = Path.GetDirectoryName(trimmed);
        if (string.IsNullOrEmpty(parent))
        {
            // "C:\" has no parent, jump back to This PC.
            return string.Empty;
        }

        return parent.EndsWith(Path.DirectorySeparatorChar) ? parent : parent + Path.DirectorySeparatorChar;
    }
}

/// <summary>Remote machine backend, backed by the session file channel.</summary>
public sealed class RemoteFileBackend : IFilePaneBackend
{
    private readonly Func<RemoteFileChannel?> _channel;

    public RemoteFileBackend(Func<RemoteFileChannel?> channel) => _channel = channel;

    public bool IsRemote => true;

    private RemoteFileChannel Channel =>
        _channel() ?? throw new IOException("远程会话未连接");

    public async Task<IReadOnlyList<FilePaneItem>> ListAsync(string path, CancellationToken ct = default)
    {
        if (string.IsNullOrEmpty(path)) return Array.Empty<FilePaneItem>();

        RemoteFileListResult result = await Channel.ListAsync(path, ct).ConfigureAwait(false);
        if (!result.Success)
        {
            throw new IOException(result.Error ?? "无法读取目录");
        }

        return result.Entries
            .Select(e => new FilePaneItem(e.Name, e.IsDirectory, e.Size, e.ModifiedUtc, CombinePath(path, e.Name)))
            .ToList();
    }

    public async Task<IReadOnlyList<DriveTile>> GetDrivesAsync(CancellationToken ct = default)
    {
        IReadOnlyList<RemoteDriveInfo> drives = await Channel.GetDrivesAsync(ct).ConfigureAwait(false);
        return drives.Select(d => new DriveTile(d.Path, d.Label, d.TotalBytes, d.FreeBytes)).ToList();
    }

    public Task<Stream> OpenReadAsync(string path, CancellationToken ct = default)
        => Channel.OpenDownloadAsync(path, ct);

    public Task<Stream> OpenWriteAsync(string path, long size, CancellationToken ct = default)
        => Channel.OpenUploadAsync(path, size, ct);

    public async Task CreateDirectoryAsync(string path, CancellationToken ct = default)
    {
        RemoteFileOpResult result = await Channel.CreateDirectoryAsync(path, ct).ConfigureAwait(false);
        if (!result.Success) throw new IOException(result.Error ?? "创建目录失败");
    }

    public async Task DeleteAsync(string path, CancellationToken ct = default)
    {
        RemoteFileOpResult result = await Channel.DeleteAsync(path, ct).ConfigureAwait(false);
        if (!result.Success) throw new IOException(result.Error ?? "删除失败");
    }

    public async Task RenameAsync(string path, string newName, CancellationToken ct = default)
    {
        RemoteFileOpResult result = await Channel.RenameAsync(path, newName, ct).ConfigureAwait(false);
        if (!result.Success) throw new IOException(result.Error ?? "重命名失败");
    }

    public async Task<bool> ExistsAsync(string path, CancellationToken ct = default)
    {
        if (string.IsNullOrEmpty(path)) return true;

        try
        {
            string? parent = GetParent(path);
            if (parent is null) return false;

            string name = path[(path.LastIndexOfAny(new[] { '\\', '/' }) + 1)..];
            IReadOnlyList<FilePaneItem> siblings = await ListAsync(parent, ct).ConfigureAwait(false);
            return siblings.Any(i => string.Equals(i.Name, name, StringComparison.OrdinalIgnoreCase));
        }
        catch
        {
            return false;
        }
    }

    public string CombinePath(string directory, string name)
    {
        if (string.IsNullOrEmpty(directory)) return name;
        if (directory.EndsWith('\\') || directory.EndsWith('/')) return directory + name;

        char separator = directory.Contains('\\') || directory.Contains(':') ? '\\' : '/';
        return directory + separator + name;
    }

    public string? GetParent(string path)
    {
        if (string.IsNullOrEmpty(path)) return null;

        string trimmed = path.TrimEnd('\\', '/');
        if (trimmed.Length == 0) return string.Empty;

        // "C:" style drive roots go back to This PC.
        if (trimmed.Length == 2 && trimmed[1] == ':') return string.Empty;

        int index = trimmed.LastIndexOfAny(new[] { '\\', '/' });
        if (index < 0) return string.Empty;

        string parent = trimmed[..(index + 1)];
        if (parent.Length == 3 && parent[1] == ':' && (parent[2] == '\\' || parent[2] == '/'))
        {
            // "C:\" is itself a root; its parent is This PC.
            return parent;
        }

        return parent;
    }
}
