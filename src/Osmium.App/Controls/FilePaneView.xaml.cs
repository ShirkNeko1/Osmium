using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Osmium.App.Helpers;
using Osmium.App.Services;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;

namespace Osmium.App.Controls;

/// <summary>Arguments of a file drop that landed on a pane.</summary>
public sealed class FilePaneDropEventArgs : EventArgs
{
    public FilePaneDropEventArgs(FileDragPayload payload, string targetDirectory)
    {
        Payload = payload;
        TargetDirectory = targetDirectory;
    }

    public FileDragPayload Payload { get; }

    public string TargetDirectory { get; }
}

/// <summary>
/// One side of the transfer window: address bar, drive tiles and a multi-select file list.
/// The pane owns listing and local file operations; cross-pane copies are raised to the page.
/// </summary>
public sealed partial class FilePaneView : UserControl
{
    private const string DragPropertyKey = "OsmiumFilePaneDrag";
    private const string DragTextMarker = "osmium-file-pane";

    private IFilePaneBackend? _backend;
    private string _path = string.Empty;
    private bool _loading;
    private bool _suppressSelectAll;

    public FilePaneView()
    {
        InitializeComponent();
        DriveFlyout.Opening += (_, _) => RebuildDriveFlyout();
        Loaded += (_, _) => ApplyLocalizedText();
    }

    private static Microsoft.UI.Xaml.Media.Brush MutedBrush()
    {
        return Application.Current.Resources.TryGetValue("TextFillColorSecondaryBrush", out object value) &&
               value is Microsoft.UI.Xaml.Media.Brush brush
            ? brush
            : new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Gray);
    }

    /// <summary>Raised when a drag from the other pane is dropped on this one.</summary>
    public event EventHandler<FilePaneDropEventArgs>? FilesDropped;

    public IFilePaneBackend? Backend
    {
        get => _backend;
        set
        {
            _backend = value;
            UpdateEnabledState();
        }
    }

    public string CurrentPath => _path;

    public bool IsAtDriveRoot => string.IsNullOrEmpty(_path);

    public IReadOnlyList<FilePaneItem> SelectedItems =>
        FileList.SelectedItems.OfType<FilePaneItem>().ToList();

    public void SetTitle(string title) => TitleText.Text = title;

    public void ShowStatus(string text) => StatusText.Text = text;

    /// <summary>Re-lists the current directory (or the drives when sitting at This PC).</summary>
    public Task ReloadAsync()
    {
        if (_backend is null)
        {
            UpdateEnabledState();
            return Task.CompletedTask;
        }

        return NavigateAsync(_path, rebuildBreadcrumb: true);
    }

    public Task NavigateAsync(string path) => NavigateAsync(path, rebuildBreadcrumb: true);

    private void ApplyLocalizedText()
    {
        ToolTipService.SetToolTip(UpBtn, LocalizationService.GetString("RemoteFiles_Up"));
        ToolTipService.SetToolTip(DriveBtn, LocalizationService.GetString("RemoteFiles_Drives"));
        ToolTipService.SetToolTip(EditPathBtn, LocalizationService.GetString("RemoteFiles_EditPath"));
        ToolTipService.SetToolTip(NewFolderBtn, LocalizationService.GetString("RemoteFiles_NewFolder"));
        ToolTipService.SetToolTip(RenameBtn, LocalizationService.GetString("RemoteFiles_Rename"));
        ToolTipService.SetToolTip(DeleteBtn, LocalizationService.GetString("RemoteFiles_Delete"));
        ToolTipService.SetToolTip(RefreshBtn, LocalizationService.GetString("RemoteFiles_Refresh"));
        ToolTipService.SetToolTip(SelectAllCheck, LocalizationService.GetString("RemoteFiles_SelectAll"));
        DrivesHeader.Text = LocalizationService.GetString("RemoteFiles_Drives");
        DropOverlayText.Text = LocalizationService.GetString("RemoteFiles_DropHere");
    }

    // ------------------------------------------------------------------
    // Listing and navigation
    // ------------------------------------------------------------------

    private async Task NavigateAsync(string path, bool rebuildBreadcrumb)
    {
        if (_backend is null) return;

        _loading = true;
        try
        {
            if (string.IsNullOrEmpty(path))
            {
                await LoadDrivesAsync();
            }
            else
            {
                await LoadDirectoryAsync(path);
            }

            _path = string.IsNullOrEmpty(path) ? string.Empty : path;
            if (rebuildBreadcrumb)
            {
                RebuildBreadcrumb();
            }

            UpdateEnabledState();
        }
        finally
        {
            _loading = false;
        }
    }

    private async Task LoadDrivesAsync()
    {
        DriveScroll.Visibility = Visibility.Visible;
        FileList.Visibility = Visibility.Collapsed;
        EmptyText.Visibility = Visibility.Collapsed;
        _path = string.Empty;
        CountText.Text = string.Empty;

        IReadOnlyList<DriveTile> drives;
        try
        {
            drives = await _backend!.GetDrivesAsync();
        }
        catch (Exception ex)
        {
            DriveGrid.ItemsSource = null;
            DrivesHeader.Visibility = Visibility.Collapsed;
            EmptyText.Text = ex.Message;
            EmptyText.Visibility = Visibility.Visible;
            StatusText.Text = string.Empty;
            return;
        }

        DriveGrid.ItemsSource = drives;
        DrivesHeader.Visibility = drives.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (drives.Count == 0)
        {
            EmptyText.Text = LocalizationService.GetString("RemoteFiles_Empty");
            EmptyText.Visibility = Visibility.Visible;
        }

        StatusText.Text = LocalizationService.GetString("RemoteFiles_PickDrive");
    }

    private async Task LoadDirectoryAsync(string path)
    {
        try
        {
            IReadOnlyList<FilePaneItem> items = await _backend!.ListAsync(path);
            FileList.ItemsSource = items;
            DriveScroll.Visibility = Visibility.Collapsed;
            FileList.Visibility = Visibility.Visible;

            bool empty = items.Count == 0;
            EmptyText.Text = LocalizationService.GetString("RemoteFiles_Empty");
            EmptyText.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
            CountText.Text = empty ? string.Empty : LocalizationService.Format("RemoteFiles_ItemCountFmt", items.Count);
            StatusText.Text = string.Empty;
            UpdateSelectionState();
        }
        catch (Exception ex)
        {
            FileList.ItemsSource = null;
            DriveScroll.Visibility = Visibility.Collapsed;
            FileList.Visibility = Visibility.Visible;
            EmptyText.Text = ex.Message;
            EmptyText.Visibility = Visibility.Visible;
            CountText.Text = string.Empty;
        }
    }

    private void UpdateEnabledState()
    {
        bool ready = _backend is not null;
        RootBorder.Opacity = ready ? 1 : 0.6;
        FileList.IsEnabled = ready;
        NewFolderBtn.IsEnabled = ready && !IsAtDriveRoot;
        RefreshBtn.IsEnabled = ready;
        UpBtn.IsEnabled = ready;
        DriveBtn.IsEnabled = ready;
        EditPathBtn.IsEnabled = ready;
        UpdateSelectionState();
    }

    private void RebuildBreadcrumb()
    {
        BreadcrumbPanel.Children.Clear();

        var root = new HyperlinkButton
        {
            Content = LocalizationService.GetString("RemoteFiles_Root"),
            Padding = new Thickness(4, 2, 4, 2)
        };
        root.Click += (_, _) => _ = NavigateAsync(string.Empty);
        BreadcrumbPanel.Children.Add(root);

        if (string.IsNullOrEmpty(_path)) return;

        string normalized = _path.Replace('/', '\\');
        string[] segments = normalized.Split('\\', StringSplitOptions.RemoveEmptyEntries);

        // Keep a leading slash so Unix-style remote paths still read "/home/user".
        string accumulated = normalized.StartsWith('\\') ? "\\" : string.Empty;
        foreach (string segment in segments)
        {
            if (accumulated.Length == 0)
            {
                accumulated = segment.EndsWith(':') ? segment + "\\" : segment;
            }
            else if (accumulated.EndsWith('\\'))
            {
                accumulated += segment;
            }
            else
            {
                accumulated += "\\" + segment;
            }

            string captured = accumulated;
            BreadcrumbPanel.Children.Add(new TextBlock
            {
                Text = "›",
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(2, 0, 2, 0),
                Foreground = MutedBrush()
            });

            var button = new HyperlinkButton { Content = segment, Padding = new Thickness(4, 2, 4, 2) };
            button.Click += (_, _) => _ = NavigateAsync(captured);
            BreadcrumbPanel.Children.Add(button);
        }
    }

    // ------------------------------------------------------------------
    // Address bar
    // ------------------------------------------------------------------

    private async void Up_Click(object sender, RoutedEventArgs e)
    {
        if (_backend is null) return;
        string? parent = _backend.GetParent(_path);
        if (parent is null) return;
        await NavigateAsync(parent);
    }

    private void EditPath_Click(object sender, RoutedEventArgs e)
    {
        PathBox.Text = _path;
        PathBox.Visibility = Visibility.Visible;
        BreadcrumbScroll.Visibility = Visibility.Collapsed;
        PathBox.Focus(FocusState.Programmatic);
        PathBox.SelectAll();
    }

    private async void PathBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == Windows.System.VirtualKey.Enter)
        {
            string text = PathBox.Text.Trim();
            HidePathBox();
            if (text.Length > 0)
            {
                await NavigateAsync(NormalizeTypedPath(text));
            }

            e.Handled = true;
        }
        else if (e.Key == Windows.System.VirtualKey.Escape)
        {
            HidePathBox();
            e.Handled = true;
        }
    }

    private void PathBox_LostFocus(object sender, RoutedEventArgs e) => HidePathBox();

    private void HidePathBox()
    {
        PathBox.Visibility = Visibility.Collapsed;
        BreadcrumbScroll.Visibility = Visibility.Visible;
    }

    private static string NormalizeTypedPath(string text)
    {
        // "C:" alone reads better as the drive root.
        if (text.Length == 2 && text[1] == ':') return text + "\\";
        return text;
    }

    private void DriveFlyout_Opening(object? sender, object e) => RebuildDriveFlyout();

    private async void RebuildDriveFlyout()
    {
        DriveFlyoutPanel.Children.Clear();
        if (_backend is null) return;

        IReadOnlyList<DriveTile> drives;
        try
        {
            drives = await _backend.GetDrivesAsync();
        }
        catch
        {
            return;
        }

        foreach (DriveTile drive in drives)
        {
            var button = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(8, 6, 8, 6),
                CornerRadius = new CornerRadius(6)
            };

            var panel = new StackPanel { Spacing = 2 };
            panel.Children.Add(new TextBlock { Text = drive.DisplayName, FontSize = 13 });
            panel.Children.Add(new ProgressBar
            {
                Minimum = 0,
                Maximum = 1,
                Value = drive.UsedFraction,
                Height = 4,
                CornerRadius = new CornerRadius(2)
            });
            panel.Children.Add(new TextBlock
            {
                Text = drive.CapacityText,
                FontSize = 11,
                Foreground = MutedBrush()
            });
            button.Content = panel;

            string path = drive.Path;
            button.Click += (_, _) =>
            {
                DriveFlyout.Hide();
                _ = NavigateAsync(path);
            };
            DriveFlyoutPanel.Children.Add(button);
        }
    }

    private async void DriveGrid_ItemClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is DriveTile drive)
        {
            await NavigateAsync(drive.Path);
        }
    }

    // ------------------------------------------------------------------
    // List interaction
    // ------------------------------------------------------------------

    private async void FileList_DoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        if (FileList.SelectedItem is not FilePaneItem item || !item.IsDirectory) return;
        await NavigateAsync(item.FullPath);
    }

    private void FileList_SelectionChanged(object sender, SelectionChangedEventArgs e) => UpdateSelectionState();

    private void SelectAll_Changed(object sender, RoutedEventArgs e)
    {
        if (_suppressSelectAll || _loading) return;

        if (SelectAllCheck.IsChecked == true)
        {
            FileList.SelectAll();
        }
        else if (FileList.SelectedItems.Count == FileList.Items.Count)
        {
            FileList.SelectedItems.Clear();
        }
    }

    private void UpdateSelectionState()
    {
        int selected = FileList.SelectedItems.Count;
        RenameBtn.IsEnabled = _backend is not null && selected == 1;
        DeleteBtn.IsEnabled = _backend is not null && selected > 0;

        _suppressSelectAll = true;
        SelectAllCheck.IsChecked = selected > 0 && selected == FileList.Items.Count;
        _suppressSelectAll = false;
    }

    private async void Refresh_Click(object sender, RoutedEventArgs e) => await ReloadAsync();

    private async void NewFolder_Click(object sender, RoutedEventArgs e)
    {
        if (_backend is null) return;

        string? name = await PromptAsync(
            LocalizationService.GetString("RemoteFiles_NewFolder"),
            LocalizationService.GetString("RemoteFiles_FolderName"),
            LocalizationService.GetString("RemoteFiles_NewFolderDefault"));

        if (string.IsNullOrWhiteSpace(name)) return;

        try
        {
            string target = await FileCopyService.UniqueAsync(_backend, _path, name.Trim(), true, default);
            await _backend.CreateDirectoryAsync(target);
            await ReloadAsync();
        }
        catch (Exception ex)
        {
            await ShowErrorAsync(ex.Message);
        }
    }

    private async void Rename_Click(object sender, RoutedEventArgs e)
    {
        if (_backend is null || SelectedItems.Count != 1) return;

        FilePaneItem item = SelectedItems[0];
        string? name = await PromptAsync(
            LocalizationService.GetString("RemoteFiles_Rename"),
            LocalizationService.GetString("RemoteFiles_NewName"),
            item.Name);

        if (string.IsNullOrWhiteSpace(name) || name.Trim() == item.Name) return;

        try
        {
            await _backend.RenameAsync(item.FullPath, name.Trim());
            await ReloadAsync();
        }
        catch (Exception ex)
        {
            await ShowErrorAsync(ex.Message);
        }
    }

    private async void Delete_Click(object sender, RoutedEventArgs e)
    {
        if (_backend is null) return;

        IReadOnlyList<FilePaneItem> items = SelectedItems;
        if (items.Count == 0) return;

        string summary = items.Count == 1 ? items[0].Name : string.Join("、", items.Take(3).Select(i => i.Name));
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = LocalizationService.GetString("RemoteFiles_Delete"),
            Content = LocalizationService.Format("RemoteFiles_DeleteConfirmFmt", summary),
            PrimaryButtonText = LocalizationService.GetString("RemoteFiles_Delete"),
            CloseButtonText = LocalizationService.GetString("Dialog_Cancel"),
            DefaultButton = ContentDialogButton.Close
        };

        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;

        try
        {
            foreach (FilePaneItem item in items)
            {
                await _backend.DeleteAsync(item.FullPath);
            }

            await ReloadAsync();
        }
        catch (Exception ex)
        {
            await ShowErrorAsync(ex.Message);
        }
    }

    // ------------------------------------------------------------------
    // Drag and drop
    // ------------------------------------------------------------------

    private void FileList_DragItemsStarting(object sender, DragItemsStartingEventArgs e)
    {
        if (_backend is null) return;

        var items = e.Items.OfType<FilePaneItem>().ToList();
        if (items.Count == 0)
        {
            e.Cancel = true;
            return;
        }

        string key = FileDragSession.Register(new FileDragPayload(_backend, items));
        e.Data.Properties[DragPropertyKey] = key;
        e.Data.SetText(DragTextMarker);
        e.Data.RequestedOperation = DataPackageOperation.Copy;
    }

    private void Root_DragOver(object sender, DragEventArgs e)
    {
        if (_backend is null || !TryGetDragKey(e.DataView, out _))
        {
            return;
        }

        e.AcceptedOperation = DataPackageOperation.Copy;
        if (e.DragUIOverride is not null)
        {
            e.DragUIOverride.Caption = IsAtDriveRoot
                ? LocalizationService.GetString("RemoteFiles_PickDriveFirst")
                : LocalizationService.GetString("RemoteFiles_DropHere");
            e.DragUIOverride.IsCaptionVisible = true;
        }

        DropOverlay.Visibility = Visibility.Visible;
    }

    private void Root_DragLeave(object sender, DragEventArgs e)
        => DropOverlay.Visibility = Visibility.Collapsed;

    private void Root_Drop(object sender, DragEventArgs e)
    {
        DropOverlay.Visibility = Visibility.Collapsed;
        if (_backend is null || !TryGetDragKey(e.DataView, out string? key)) return;

        FileDragPayload? payload = FileDragSession.Take(key!);
        if (payload is null || ReferenceEquals(payload.Source, _backend)) return;

        if (IsAtDriveRoot)
        {
            ShowStatus(LocalizationService.GetString("RemoteFiles_PickDriveFirst"));
            return;
        }

        e.AcceptedOperation = DataPackageOperation.Copy;
        FilesDropped?.Invoke(this, new FilePaneDropEventArgs(payload, _path));
    }

    private static bool TryGetDragKey(DataPackageView view, out string? key)
    {
        key = null;
        if (!view.Properties.TryGetValue(DragPropertyKey, out object value) || value is not string text)
        {
            return false;
        }

        key = text;
        return true;
    }

    // ------------------------------------------------------------------
    // Dialogs
    // ------------------------------------------------------------------

    private async Task<string?> PromptAsync(string title, string header, string initial)
    {
        var box = new TextBox { Text = initial, Header = header, MaxLength = 200 };
        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = title,
            Content = box,
            PrimaryButtonText = LocalizationService.GetString("Common_Save"),
            CloseButtonText = LocalizationService.GetString("Dialog_Cancel"),
            DefaultButton = ContentDialogButton.Primary
        };

        return await dialog.ShowAsync() == ContentDialogResult.Primary ? box.Text : null;
    }

    private async Task ShowErrorAsync(string message)
    {
        if (XamlRoot is null) return;

        var dialog = new ContentDialog
        {
            XamlRoot = XamlRoot,
            Title = LocalizationService.GetString("RemoteFiles_ErrorTitle"),
            Content = message,
            CloseButtonText = LocalizationService.GetString("Dialog_Ok")
        };
        await dialog.ShowAsync();
    }
}
