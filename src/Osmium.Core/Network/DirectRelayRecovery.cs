using System.Threading.Channels;
using Osmium.Core.Interop;
using Osmium.Core.Services;

namespace Osmium.Core.Network;

internal sealed class DirectRelayRecovery : IDisposable
{
    private readonly SignalingClient _signaling;
    private readonly string _sessionId;
    private readonly CancellationTokenSource _stop = new();
    private readonly Channel<RelayFallbackEventArgs> _offers =
        Channel.CreateBounded<RelayFallbackEventArgs>(new BoundedChannelOptions(4)
        {
            SingleReader = true,
            FullMode = BoundedChannelFullMode.DropOldest
        });
    private readonly Task _task;
    private CloudRelayTransport? _relay;

    public RelayConnectionInfo? ConnectionInfo => Volatile.Read(ref _relay)?.ConnectionInfo;

    public DirectRelayRecovery(SignalingClient signaling, LoggingService log, string sessionId,
        string signalingOrigin, byte[] sessionToken, IntPtr transport, int role, int timeout)
    {
        _signaling = signaling;
        _sessionId = sessionId;
        _signaling.RelayFallbackReceived += OnOffer;
        _task = Task.Run(async () =>
        {
            long nextRequest = 0;
            var token = _stop.Token;
            try
            {
                using var timer = new PeriodicTimer(TimeSpan.FromMilliseconds(200));
                while (await timer.WaitForNextTickAsync(token))
                {
                    int state = NativeMethods.Osmium_GetDirectRecoveryState(transport);
                    if (state == 0) return;
                    if (_offers.Reader.TryRead(out var offer) && (role == 2 || state == 2) &&
                        !offer.Unavailable && offer.RelayToken.Length != 0 && offer.RouteId.Length != 0)
                    {
                        var uri = CloudRelayTransport.BuildRelayUri(signalingOrigin, offer.RelayPath,
                            sessionId, role == 2 ? "host" : "client", offer.RelayToken);
                        var relay = new CloudRelayTransport(transport, "Relay", log);
                        bool connected = false;
                        try
                        {
                            connected = await relay.ConnectAndBindAsync(uri, sessionToken, role, timeout, token,
                                signaling, offer);
                            if (connected)
                            {
                                Volatile.Write(ref _relay, relay);
                                log.Info("Session video recovered over cloud relay");
                                return;
                            }
                        }
                        finally
                        {
                            if (!connected) relay.Dispose();
                        }
                    }
                    long now = Environment.TickCount64;
                    if (role == 1 && state == 2 && now >= nextRequest)
                    {
                        nextRequest = now + 6000;
                        await signaling.SendRelayFallbackAsync(sessionId, ct: token);
                    }
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { }
            catch (Exception ex)
            {
                log.Warn($"Session relay recovery failed ({ex.GetType().Name})");
            }
        });
    }

    private void OnOffer(RelayFallbackEventArgs offer)
    {
        if (offer.Channel == "video" && offer.SessionId.Equals(_sessionId, StringComparison.OrdinalIgnoreCase))
            _offers.Writer.TryWrite(offer);
    }

    public void Dispose()
    {
        _signaling.RelayFallbackReceived -= OnOffer;
        _stop.Cancel();
        _task.GetAwaiter().GetResult();
        _relay?.Dispose();
        _stop.Dispose();
    }
}
