using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using Osmium.App.Helpers;
using Osmium.App.Services;
using Osmium.App.Controls;
using Osmium.Core.Models;
using Osmium.Core.Network;

namespace Osmium.App.Views;

/// <summary>
/// Two-pane transfer window: the remote machine on the left, this PC on the right, with the
/// same address bar and drive picker on both sides. Files move between the panes by drag and
/// drop, by the two copy buttons, or by selecting everything and copying one direction.
/// </summary>
public sealed partial class RemoteFilesPage : Page
{
    private readonly LocalFileBackend _local = new();
    private RemoteFileBackend? _remote;
    private string _deviceId = string.Empty;
    private bool _copying;

    public RemoteFilesPage()
    {
        InitializeComponent();
        Loaded += RemoteFilesPage_Loaded;
        Unloaded += RemoteFilesPage_Unloaded;

        RemotePane.FilesDropped += OnFilesDropped;
        LocalPane.FilesDropped += OnFilesDropped;
        RemotePane.SetTitle(LocalizationService.GetString("RemoteFiles_RemotePane"));
        LocalPane.SetTitle(LocalizationService.GetString("RemoteFiles_LocalPane"));
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        if (e.Parameter is string devId && !string.IsNullOrWhiteSpace(devId))
        {
            _deviceId = DeviceIdentity.NormalizeDeviceId(devId);
        }
    }

    private async void RemoteFilesPage_Loaded(object sender, RoutedEventArgs e)
    {
        SessionDataHub.Changed += OnSessionChanged;
        ApplyLocalization();

        _remote = new RemoteFileBackend(() => SessionDataHub.RemoteFiles);
        RemotePane.Backend = _remote;
        LocalPane.Backend = _local;

        await LocalPane.NavigateAsync(string.Empty);
        await RemotePane.NavigateAsync(string.Empty);

        RefreshSessionState();
        UpdateCopyButtons();
    }

    private void RemoteFilesPage_Unloaded(object sender, RoutedEventArgs e)
    {
        SessionDataHub.Changed -= OnSessionChanged;
    }

    private void OnSessionChanged() => DispatcherQueue.TryEnqueue(async () =>
    {
        RefreshSessionState();
        UpdateCopyButtons();
        await RemotePane.ReloadAsync();
    });

    private void ApplyLocalization()
    {
        PageTitleText.Text = LocalizationService.GetString("RemoteFiles_Title");
        DeviceHintText.Text = string.IsNullOrEmpty(_deviceId) ? string.Empty : DeviceIdentity.FormatDeviceId(_deviceId);
        CopyToRightText.Text = LocalizationService.GetString("RemoteFiles_CopyToLocal");
        CopyToLeftText.Text = LocalizationService.GetString("RemoteFiles_CopyToRemote");
        OfflineNoticeText.Text = LocalizationService.GetString("RemoteFiles_OfflineNotice");
        GoConnectBtn.Content = LocalizationService.GetString("PortForward_GoConnect");
        ToolTipService.SetToolTip(BackBtn, LocalizationService.GetString("Common_Back"));
        ToolTipService.SetToolTip(RefreshBtn, LocalizationService.GetString("RemoteFiles_Refresh"));
        ToolTipService.SetToolTip(CopyToRightBtn, LocalizationService.GetString("RemoteFiles_CopyToLocalHint"));
        ToolTipService.SetToolTip(CopyToLeftBtn, LocalizationService.GetString("RemoteFiles_CopyToRemoteHint"));
    }

    private void RefreshSessionState()
    {
        bool connected = SessionDataHub.RemoteFiles is not null &&
                         (string.IsNullOrEmpty(_deviceId) ||
                          string.Equals(SessionDataHub.TargetDeviceId, _deviceId, StringComparison.OrdinalIgnoreCase));

        SessionPillText.Text = connected
            ? LocalizationService.GetString("PortForward_StateConnected")
            : LocalizationService.GetString("PortForward_StateOffline");
        SessionPill.Background = connected
            ? Lookup("OsmiumBadgeSuccessBg", SessionPill.Background)
            : Lookup("OsmiumBadgeNeutralBg", SessionPill.Background);
        SessionPillText.Foreground = connected
            ? Lookup("OsmiumBadgeSuccessFg", SessionPillText.Foreground)
            : Lookup("TextFillColorSecondaryBrush", SessionPillText.Foreground);

        OfflineNotice.Visibility = connected ? Visibility.Collapsed : Visibility.Visible;
        RemotePane.Opacity = connected ? 1 : 0.55;
    }

    private static Microsoft.UI.Xaml.Media.Brush Lookup(string key, Microsoft.UI.Xaml.Media.Brush fallback)
    {
        if (Application.Current.Resources.TryGetValue(key, out object value) &&
            value is Microsoft.UI.Xaml.Media.Brush brush)
        {
            return brush;
        }

        return fallback;
    }

    private void UpdateCopyButtons()
    {
        bool connected = SessionDataHub.RemoteFiles is not null;
        CopyToRightBtn.IsEnabled = connected && !_copying;
        CopyToLeftBtn.IsEnabled = connected && !_copying;
    }

    // ------------------------------------------------------------------
    // Copy between panes
    // ------------------------------------------------------------------

    private async void CopyToRight_Click(object sender, RoutedEventArgs e)
        => await CopyAsync(RemotePane, LocalPane);

    private async void CopyToLeft_Click(object sender, RoutedEventArgs e)
        => await CopyAsync(LocalPane, RemotePane);

    private async void OnFilesDropped(object? sender, FilePaneDropEventArgs e)
    {
        if (sender is not FilePaneView destination) return;
        await CopyItemsAsync(e.Payload.Source, e.Payload.Items, destination, e.TargetDirectory);
    }

    private Task CopyAsync(FilePaneView source, FilePaneView destination)
    {
        IReadOnlyList<FilePaneItem> items = source.SelectedItems;
        if (items.Count == 0)
        {
            SetStatus(LocalizationService.GetString("RemoteFiles_NoSelection"));
            return Task.CompletedTask;
        }

        return CopyItemsAsync(source.Backend!, items, destination, destination.CurrentPath);
    }

    private async Task CopyItemsAsync(
        IFilePaneBackend source,
        IReadOnlyList<FilePaneItem> items,
        FilePaneView destinationPane,
        string destinationDirectory)
    {
        if (_copying || items.Count == 0) return;

        if (destinationPane.Backend is null)
        {
            SetStatus(LocalizationService.GetString("RemoteFiles_OfflineNotice"));
            return;
        }

        if (string.IsNullOrEmpty(destinationDirectory))
        {
            SetStatus(LocalizationService.GetString("RemoteFiles_PickDriveFirst"));
            return;
        }

        _copying = true;
        UpdateCopyButtons();
        TransferProgress.Visibility = Visibility.Visible;

        try
        {
            var status = new Progress<string>(name =>
                SetStatus(LocalizationService.Format("RemoteFiles_CopyingFmt", name)));

            (int copied, int failed, string? firstError) = await FileCopyService.CopyAsync(
                source, items, destinationPane.Backend, destinationDirectory, status);

            if (failed == 0)
            {
                SetStatus(LocalizationService.Format("RemoteFiles_CopiedFmt", copied));
            }
            else
            {
                SetStatus(LocalizationService.Format("RemoteFiles_CopyFailedFmt", copied, failed, firstError ?? string.Empty));
            }

            destinationPane.ShowStatus(StatusText.Text);
            await destinationPane.ReloadAsync();
        }
        catch (Exception ex)
        {
            SetStatus(ex.Message);
        }
        finally
        {
            _copying = false;
            TransferProgress.Visibility = Visibility.Collapsed;
            UpdateCopyButtons();
        }
    }

    private void SetStatus(string text) => StatusText.Text = text;

    private async void Refresh_Click(object sender, RoutedEventArgs e)
    {
        await RemotePane.ReloadAsync();
        await LocalPane.ReloadAsync();
    }

    // ------------------------------------------------------------------
    // Navigation
    // ------------------------------------------------------------------

    private void Back_Click(object sender, RoutedEventArgs e)
    {
        if (Frame.CanGoBack)
        {
            Frame.GoBack();
        }
        else
        {
            Frame.Navigate(typeof(PeerDevicePage), _deviceId);
        }
    }

    private void GoConnect_Click(object sender, RoutedEventArgs e)
        => Frame.Navigate(typeof(PeerDevicePage), _deviceId);
}
