namespace Osmium.App.Services;

/// <summary>What a drag started on a pane carries: the backend it came from and the selected paths.</summary>
public sealed class FileDragPayload
{
    public FileDragPayload(IFilePaneBackend source, IReadOnlyList<FilePaneItem> items)
    {
        Source = source;
        Items = items;
    }

    public IFilePaneBackend Source { get; }

    public IReadOnlyList<FilePaneItem> Items { get; }
}

/// <summary>
/// In-process registry of drag payloads. WinUI's DataPackage only carries a key, which keeps
/// file paths (and the source backend) out of the clipboard while a drag is in flight.
/// </summary>
public static class FileDragSession
{
    private static readonly Dictionary<string, FileDragPayload> Pending = new();

    public static string Register(FileDragPayload payload)
    {
        string key = Guid.NewGuid().ToString("N");
        Pending[key] = payload;
        return key;
    }

    public static FileDragPayload? Take(string key)
    {
        if (!Pending.TryGetValue(key, out FileDragPayload? payload)) return null;
        Pending.Remove(key);
        return payload;
    }
}

/// <summary>Copies files and folders between the two panes, recursively, with unique target names.</summary>
public static class FileCopyService
{
    public static async Task<(int Copied, int Failed, string? FirstError)> CopyAsync(
        IFilePaneBackend source,
        IReadOnlyList<FilePaneItem> items,
        IFilePaneBackend destination,
        string destinationDirectory,
        IProgress<string>? status,
        CancellationToken ct = default)
    {
        int copied = 0;
        int failed = 0;
        string? firstError = null;

        foreach (FilePaneItem item in items)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                await CopyOneAsync(source, item, destination, destinationDirectory, status, ct).ConfigureAwait(false);
                copied++;
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex)
            {
                failed++;
                firstError ??= $"{item.Name}: {ex.Message}";
            }
        }

        return (copied, failed, firstError);
    }

    private static async Task CopyOneAsync(
        IFilePaneBackend source,
        FilePaneItem item,
        IFilePaneBackend destination,
        string destinationDirectory,
        IProgress<string>? status,
        CancellationToken ct)
    {
        status?.Report(item.Name);

        if (item.IsDirectory)
        {
            string targetDirectory = await UniqueAsync(destination, destinationDirectory, item.Name, true, ct)
                .ConfigureAwait(false);
            await destination.CreateDirectoryAsync(targetDirectory, ct).ConfigureAwait(false);

            IReadOnlyList<FilePaneItem> children = await source.ListAsync(item.FullPath, ct).ConfigureAwait(false);
            foreach (FilePaneItem child in children)
            {
                ct.ThrowIfCancellationRequested();
                await CopyOneAsync(source, child, destination, targetDirectory, status, ct).ConfigureAwait(false);
            }

            return;
        }

        string target = await UniqueAsync(destination, destinationDirectory, item.Name, false, ct)
            .ConfigureAwait(false);

        await using Stream read = await source.OpenReadAsync(item.FullPath, ct).ConfigureAwait(false);
        await using Stream write = await destination.OpenWriteAsync(target, item.Size, ct).ConfigureAwait(false);

        var buffer = new byte[64 * 1024];
        int count;
        while ((count = await read.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
        {
            await write.WriteAsync(buffer.AsMemory(0, count), ct).ConfigureAwait(false);
        }
    }

    /// <summary>Returns a path in <paramref name="directory"/> that does not exist yet ("name (1).ext").</summary>
    public static async Task<string> UniqueAsync(
        IFilePaneBackend backend,
        string directory,
        string name,
        bool isDirectory,
        CancellationToken ct)
    {
        string candidate = backend.CombinePath(directory, name);
        if (!await backend.ExistsAsync(candidate, ct).ConfigureAwait(false))
        {
            return candidate;
        }

        string stem = isDirectory ? name : Path.GetFileNameWithoutExtension(name);
        string extension = isDirectory ? string.Empty : Path.GetExtension(name);
        for (int i = 1; i < 1000; i++)
        {
            candidate = backend.CombinePath(directory, $"{stem} ({i}){extension}");
            if (!await backend.ExistsAsync(candidate, ct).ConfigureAwait(false))
            {
                return candidate;
            }
        }

        return backend.CombinePath(directory, $"{stem} ({Guid.NewGuid():N}){extension}");
    }
}
