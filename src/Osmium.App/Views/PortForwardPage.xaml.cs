using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using Osmium.App.Helpers;
using Osmium.App.Services;
using Osmium.Core.Models;
using Osmium.Core.Network;

namespace Osmium.App.Views;

/// <summary>One row of the forwarding rule list.</summary>
public sealed class PortForwardRuleRow
{
    public PortForwardRuleRow(PortForwardRule rule, PortForwardRuleState state, string? error, bool hasSession)
    {
        Rule = rule;
        StateText = !hasSession
            ? LocalizationService.GetString("PortForward_StateNoSession")
            : state switch
            {
                PortForwardRuleState.Listening => LocalizationService.GetString("PortForward_StateListening"),
                PortForwardRuleState.Failed => string.IsNullOrEmpty(error)
                    ? LocalizationService.GetString("PortForward_StateFailed")
                    : error!,
                _ => LocalizationService.GetString("PortForward_StateStopped")
            };
    }

    public PortForwardRule Rule { get; }

    public bool Enabled => Rule.Enabled;

    public string Title => string.IsNullOrWhiteSpace(Rule.Name) ? Rule.DisplaySummary() : Rule.Name;

    public string Summary => Rule.DisplaySummary();

    public string StateText { get; }
}

public sealed partial class PortForwardPage : Page
{
    private string _deviceId = string.Empty;
    private bool _suppressEvents;

    public PortForwardPage()
    {
        InitializeComponent();
        Loaded += PortForwardPage_Loaded;
        Unloaded += PortForwardPage_Unloaded;
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        if (e.Parameter is string devId && !string.IsNullOrWhiteSpace(devId))
        {
            _deviceId = DeviceIdentity.NormalizeDeviceId(devId);
        }
    }

    private void PortForwardPage_Loaded(object sender, RoutedEventArgs e)
    {
        SessionDataHub.Changed += OnSessionChanged;
        ApplyLocalization();
        LoadProxySettings();
        RefreshSessionState();
        ReloadRules();
    }

    private void PortForwardPage_Unloaded(object sender, RoutedEventArgs e)
    {
        SessionDataHub.Changed -= OnSessionChanged;
        if (SessionDataHub.PortForward is { } channel)
        {
            channel.StatusChanged -= OnChannelStatusChanged;
        }
    }

    private void OnSessionChanged()
        => DispatcherQueue.TryEnqueue(() =>
        {
            RefreshSessionState();
            ReloadRules();
        });

    private static Microsoft.UI.Xaml.Media.Brush Lookup(string key, Microsoft.UI.Xaml.Media.Brush fallback)
    {
        if (Application.Current.Resources.TryGetValue(key, out object value) &&
            value is Microsoft.UI.Xaml.Media.Brush brush)
        {
            return brush;
        }

        return fallback;
    }

    private void OnChannelStatusChanged()
        => DispatcherQueue.TryEnqueue(() => ReloadRules(keepSessionState: true));

    private void ApplyLocalization()
    {
        PageTitleText.Text = LocalizationService.GetString("PortForward_Title");
        DeviceHintText.Text = string.IsNullOrEmpty(_deviceId) ? string.Empty : DeviceIdentity.FormatDeviceId(_deviceId);
        ProxyTitleText.Text = LocalizationService.GetString("PortForward_ProxyTitle");
        ProxySubtitleText.Text = LocalizationService.GetString("PortForward_ProxySubtitle");
        SocksLabelText.Text = "SOCKS5";
        HttpLabelText.Text = "HTTP";
        ProxyHintText.Text = LocalizationService.GetString("PortForward_ProxyHint");
        RulesTitleText.Text = LocalizationService.GetString("PortForward_RulesTitle");
        RulesSubtitleText.Text = LocalizationService.GetString("PortForward_RulesSubtitle");
        AddRuleBtn.Content = LocalizationService.GetString("PortForward_AddRule");
        OfflineNoticeText.Text = LocalizationService.GetString("PortForward_OfflineNotice");
        GoConnectBtn.Content = LocalizationService.GetString("PortForward_GoConnect");
        EmptyRulesText.Text = LocalizationService.GetString("PortForward_EmptyRules");
        ToolTipService.SetToolTip(BackBtn, LocalizationService.GetString("Common_Back"));
    }

    // ------------------------------------------------------------------
    // Session state
    // ------------------------------------------------------------------

    private void RefreshSessionState()
    {
        PortForwardChannel? channel = SessionDataHub.PortForward;
        bool connected = channel is not null &&
                         (string.IsNullOrEmpty(_deviceId) ||
                          string.Equals(SessionDataHub.TargetDeviceId, _deviceId, StringComparison.OrdinalIgnoreCase));

        if (channel is not null && connected)
        {
            channel.StatusChanged -= OnChannelStatusChanged;
            channel.StatusChanged += OnChannelStatusChanged;
        }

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
        AddRuleBtn.IsEnabled = true;
        SocksToggle.IsEnabled = true;
        HttpToggle.IsEnabled = true;
        SocksPortBox.IsEnabled = true;
        HttpPortBox.IsEnabled = true;
    }

    // ------------------------------------------------------------------
    // Proxy settings
    // ------------------------------------------------------------------

    private void LoadProxySettings()
    {
        var s = App.Engine.SettingsService.Settings;
        _suppressEvents = true;
        SocksToggle.IsOn = s.PortForwardSocksEnabled;
        SocksPortBox.Value = s.PortForwardSocksPort;
        HttpToggle.IsOn = s.PortForwardHttpEnabled;
        HttpPortBox.Value = s.PortForwardHttpPort;
        _suppressEvents = false;
    }

    private void ProxySetting_Toggled(object sender, RoutedEventArgs e)
    {
        if (_suppressEvents) return;
        SaveProxySettings();
    }

    private void ProxyPort_ValueChanged(NumberBox sender, NumberBoxValueChangedEventArgs args)
    {
        if (_suppressEvents) return;
        SaveProxySettings();
    }

    private void SaveProxySettings()
    {
        var s = App.Engine.SettingsService.Settings;
        s.PortForwardSocksEnabled = SocksToggle.IsOn;
        s.PortForwardSocksPort = NormalizePort(SocksPortBox.Value, 1080);
        s.PortForwardHttpEnabled = HttpToggle.IsOn;
        s.PortForwardHttpPort = NormalizePort(HttpPortBox.Value, 8080);
        App.Engine.SettingsService.SaveSettings();
        ApplyToChannel();
    }

    private static int NormalizePort(double value, int fallback) =>
        double.IsNaN(value) ? fallback : Math.Clamp((int)value, 1, 65535);

    // ------------------------------------------------------------------
    // Rules
    // ------------------------------------------------------------------

    private List<PortForwardRule> GetRulesForDevice()
    {
        var s = App.Engine.SettingsService.Settings;
        return s.PortForwardRules
            .Where(r => string.IsNullOrEmpty(_deviceId) ||
                        string.IsNullOrEmpty(r.DeviceId) ||
                        string.Equals(r.DeviceId, _deviceId, StringComparison.OrdinalIgnoreCase))
            .ToList();
    }

    private void ReloadRules(bool keepSessionState = false)
    {
        if (!keepSessionState)
        {
            RefreshSessionState();
        }

        PortForwardChannel? channel = SessionDataHub.PortForward;
        var statuses = channel?.GetStatuses() ?? Array.Empty<PortForwardEndpointStatus>();
        bool hasSession = channel is not null;

        var rows = new List<PortForwardRuleRow>();
        foreach (PortForwardRule rule in GetRulesForDevice())
        {
            PortForwardEndpointStatus? status =
                statuses.FirstOrDefault(st => string.Equals(st.Key, rule.Id, StringComparison.Ordinal));
            rows.Add(new PortForwardRuleRow(rule, status?.State ?? PortForwardRuleState.Stopped, status?.Error,
                hasSession));
        }

        RulesList.ItemsSource = rows;
        EmptyRulesText.Visibility = rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private async void AddRule_Click(object sender, RoutedEventArgs e)
    {
        var directionBox = new ComboBox
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Items =
            {
                new ComboBoxItem
                {
                    Content = LocalizationService.GetString("PortForward_DirectionLocalToRemote"),
                    Tag = PortForwardDirection.LocalToRemote
                },
                new ComboBoxItem
                {
                    Content = LocalizationService.GetString("PortForward_DirectionRemoteToLocal"),
                    Tag = PortForwardDirection.RemoteToLocal
                }
            },
            SelectedIndex = 0
        };

        var protocolBox = new ComboBox
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Items =
            {
                new ComboBoxItem { Content = "TCP", Tag = PortForwardProtocol.Tcp },
                new ComboBoxItem { Content = "UDP", Tag = PortForwardProtocol.Udp },
                new ComboBoxItem { Content = "TCP + UDP", Tag = PortForwardProtocol.TcpAndUdp }
            },
            SelectedIndex = 0
        };

        var nameBox = new TextBox { Header = LocalizationService.GetString("PortForward_RuleName"), MaxLength = 40 };
        var listenBox = new NumberBox
        {
            Header = LocalizationService.GetString("PortForward_ListenPort"),
            Minimum = 1,
            Maximum = 65535,
            Value = 8080,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact
        };
        var targetHostBox = new TextBox
        {
            Header = LocalizationService.GetString("PortForward_TargetHost"),
            Text = "127.0.0.1"
        };
        var targetPortBox = new NumberBox
        {
            Header = LocalizationService.GetString("PortForward_TargetPort"),
            Minimum = 1,
            Maximum = 65535,
            Value = 80,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact
        };
        var errorText = new TextBlock
        {
            Foreground = Lookup("SystemFillColorCriticalBrush",
                new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.IndianRed)),
            FontSize = 12,
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed
        };

        var panel = new StackPanel { Spacing = 10, MinWidth = 320 };
        panel.Children.Add(directionBox);
        panel.Children.Add(protocolBox);
        panel.Children.Add(nameBox);
        panel.Children.Add(listenBox);
        panel.Children.Add(targetHostBox);
        panel.Children.Add(targetPortBox);
        panel.Children.Add(errorText);

        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = LocalizationService.GetString("PortForward_AddRule"),
            Content = panel,
            PrimaryButtonText = LocalizationService.GetString("Common_Save"),
            CloseButtonText = LocalizationService.GetString("Dialog_Cancel"),
            DefaultButton = ContentDialogButton.Primary
        };

        dialog.PrimaryButtonClick += (_, args) =>
        {
            string targetHost = targetHostBox.Text.Trim();
            if (string.IsNullOrWhiteSpace(targetHost))
            {
                errorText.Text = LocalizationService.GetString("PortForward_ErrorTargetHost");
                errorText.Visibility = Visibility.Visible;
                args.Cancel = true;
                return;
            }

            var rule = new PortForwardRule
            {
                DeviceId = _deviceId,
                Name = nameBox.Text.Trim(),
                Direction = (PortForwardDirection)((ComboBoxItem)directionBox.SelectedItem).Tag,
                Protocol = (PortForwardProtocol)((ComboBoxItem)protocolBox.SelectedItem).Tag,
                ListenPort = NormalizePort(listenBox.Value, 8080),
                TargetHost = targetHost,
                TargetPort = NormalizePort(targetPortBox.Value, 80),
                Enabled = true
            };

            App.Engine.SettingsService.Settings.PortForwardRules.Add(rule);
            App.Engine.SettingsService.SaveSettings();
            ReloadRules();
            ApplyToChannel();
        };

        await dialog.ShowAsync();
    }

    private void RuleToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (sender is not ToggleSwitch { Tag: PortForwardRule rule } toggle) return;

        rule.Enabled = toggle.IsOn;
        App.Engine.SettingsService.SaveSettings();
        ApplyToChannel();
        ReloadRules();
    }

    private void RuleDelete_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: PortForwardRule rule }) return;

        App.Engine.SettingsService.Settings.PortForwardRules.RemoveAll(r => r.Id == rule.Id);
        App.Engine.SettingsService.SaveSettings();
        ReloadRules();
        ApplyToChannel();
    }

    private void ApplyToChannel()
    {
        PortForwardChannel? channel = SessionDataHub.PortForward;
        if (channel is null) return;

        var s = App.Engine.SettingsService.Settings;
        var rules = GetRulesForDevice();
        _ = Task.Run(() =>
        {
            try
            {
                channel.ApplyRules(rules);
                channel.ApplyProxy(s.PortForwardSocksEnabled, s.PortForwardSocksPort,
                    s.PortForwardHttpEnabled, s.PortForwardHttpPort);
            }
            catch (Exception ex)
            {
                App.Engine.Logging.Warn($"Apply port forwarding failed: {ex.Message}");
            }
        });

        DispatcherQueue.TryEnqueue(() => ReloadRules());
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
    {
        Frame.Navigate(typeof(PeerDevicePage), _deviceId);
    }
}
