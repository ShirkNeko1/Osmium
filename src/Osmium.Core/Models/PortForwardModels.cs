namespace Osmium.Core.Models;

/// <summary>Where the tunnel endpoint lives: the controller side or the controlled side.</summary>
public enum PortForwardDirection
{
    /// <summary>Listen on this machine, reach the address from the remote machine (ssh -L).</summary>
    LocalToRemote = 0,

    /// <summary>Listen on the remote machine, reach the address from this machine (ssh -R).</summary>
    RemoteToLocal = 1
}

public enum PortForwardProtocol
{
    Tcp = 0,
    Udp = 1,
    TcpAndUdp = 2
}

public enum PortForwardRuleState
{
    Stopped = 0,
    Listening = 1,
    Failed = 2
}

/// <summary>
/// One port forwarding rule. Rules are stored per controller device so they survive restarts.
/// </summary>
public sealed class PortForwardRule
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N");

    /// <summary>Device the rule is bound to (the peer being controlled).</summary>
    public string DeviceId { get; set; } = string.Empty;

    public string Name { get; set; } = string.Empty;

    public PortForwardDirection Direction { get; set; } = PortForwardDirection.LocalToRemote;

    public PortForwardProtocol Protocol { get; set; } = PortForwardProtocol.Tcp;

    /// <summary>Port opened on the listening side (this machine for LocalToRemote, the peer otherwise).</summary>
    public int ListenPort { get; set; }

    public string TargetHost { get; set; } = "127.0.0.1";

    public int TargetPort { get; set; }

    public bool Enabled { get; set; } = true;

    public string DisplaySummary()
    {
        string protocol = Protocol switch
        {
            PortForwardProtocol.Udp => "UDP",
            PortForwardProtocol.TcpAndUdp => "TCP+UDP",
            _ => "TCP"
        };

        string direction = Direction == PortForwardDirection.LocalToRemote
            ? $"本机 :{ListenPort} → 远端 {TargetHost}:{TargetPort}"
            : $"远端 :{ListenPort} → 本机 {TargetHost}:{TargetPort}";

        return $"{protocol} · {direction}";
    }
}

/// <summary>Live state of one listener, surfaced to the UI.</summary>
public sealed record PortForwardEndpointStatus(
    string Key,
    string Label,
    PortForwardRuleState State,
    int ActiveConnections,
    string? Error)
{
    public static PortForwardEndpointStatus Stopped(string key, string label) =>
        new(key, label, PortForwardRuleState.Stopped, 0, null);
}
