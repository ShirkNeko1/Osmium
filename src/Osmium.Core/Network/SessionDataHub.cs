namespace Osmium.Core.Network;

/// <summary>
/// Keeps the auxiliary lanes of the session the user is currently controlling, so the port
/// forwarding page and the remote file browser can reach them without threading references
/// through navigation parameters.
///
/// Only the controller side registers here; the host side keeps its channels on the session
/// object instead.
/// </summary>
public static class SessionDataHub
{
    private static readonly object Gate = new();

    public static PortForwardChannel? PortForward { get; private set; }

    public static RemoteFileChannel? RemoteFiles { get; private set; }

    /// <summary>Device id of the peer being controlled, or null when no session is up.</summary>
    public static string? TargetDeviceId { get; private set; }

    public static bool HasSession => PortForward is not null && RemoteFiles is not null;

    /// <summary>Raised when a session starts or ends so pages can refresh their state.</summary>
    public static event Action? Changed;

    public static void SetCurrent(string? deviceId, PortForwardChannel portForward, RemoteFileChannel remoteFiles)
    {
        lock (Gate)
        {
            PortForward = portForward;
            RemoteFiles = remoteFiles;
            TargetDeviceId = deviceId;
        }

        Changed?.Invoke();
    }

    /// <summary>Clears the entry only if it still belongs to the given channel (stale sessions are ignored).</summary>
    public static void Clear(PortForwardChannel? portForward)
    {
        lock (Gate)
        {
            if (portForward is not null && !ReferenceEquals(PortForward, portForward)) return;

            PortForward = null;
            RemoteFiles = null;
            TargetDeviceId = null;
        }

        Changed?.Invoke();
    }
}
