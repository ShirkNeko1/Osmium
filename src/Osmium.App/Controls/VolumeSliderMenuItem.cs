using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;

namespace Osmium.App.Controls;

/// <summary>
/// A menu row that keeps its slider inline instead of hiding it in a nested sub menu.
///
/// MenuFlyout only accepts MenuFlyoutItemBase children, so a Slider cannot be dropped into
/// the menu directly. The slider therefore lives in this item's ControlTemplate; the item
/// itself never raises an action of its own, the row is just a container for the slider.
/// </summary>
public sealed class VolumeSliderMenuItem : MenuFlyoutItem
{
    private Slider? _slider;
    private TextBlock? _valueText;
    private double _volume = 100;
    private string _valueLabel = "100%";
    private bool _syncingValue;

    public VolumeSliderMenuItem()
    {
        DefaultStyleKey = typeof(VolumeSliderMenuItem);
        IsTabStop = false;
        UseSystemFocusVisuals = false;
    }

    /// <summary>Raised when the user moves the slider; suppressed while the value is set from code.</summary>
    public event RangeBaseValueChangedEventHandler? VolumeChanged;

    /// <summary>Slider position in the 0-100 range.</summary>
    public double Volume
    {
        get => _slider?.Value ?? _volume;
        set
        {
            _volume = value;
            if (_slider is null)
            {
                return;
            }

            _syncingValue = true;
            try
            {
                _slider.Value = value;
            }
            finally
            {
                _syncingValue = false;
            }
        }
    }

    /// <summary>Text shown at the right of the header, e.g. "80%".</summary>
    public string ValueLabel
    {
        get => _valueLabel;
        set
        {
            _valueLabel = value ?? string.Empty;
            if (_valueText is not null)
            {
                _valueText.Text = _valueLabel;
            }
        }
    }

    protected override void OnApplyTemplate()
    {
        if (_slider is not null)
        {
            _slider.ValueChanged -= OnSliderValueChanged;
        }

        base.OnApplyTemplate();

        _slider = GetTemplateChild("PART_Slider") as Slider;
        _valueText = GetTemplateChild("PART_Value") as TextBlock;

        if (_slider is not null)
        {
            _slider.ValueChanged += OnSliderValueChanged;

            // The row is realized when the sub menu opens, so the value the window pushed
            // earlier only reaches the slider here.
            _syncingValue = true;
            try
            {
                _slider.Value = _volume;
            }
            finally
            {
                _syncingValue = false;
            }
        }

        if (_valueText is not null)
        {
            _valueText.Text = _valueLabel;
        }
    }

    private void OnSliderValueChanged(object sender, RangeBaseValueChangedEventArgs e)
    {
        if (_syncingValue)
        {
            return;
        }

        _volume = e.NewValue;
        VolumeChanged?.Invoke(this, e);
    }
}
