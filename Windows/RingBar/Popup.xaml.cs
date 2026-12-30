using System;
using System.Globalization;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;
using Drawing = System.Drawing;

namespace RingBar;

internal static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        if (args is not ([] or ["--demo"] or ["--personal-t3"] or ["--snapshot", _])) return 2;
        using var mutex = new Mutex(false, @"Local\RingBar.Windows.v2", out bool first);
        if (!first) return 3;
        Forms.Application.SetHighDpiMode(Forms.HighDpiMode.PerMonitorV2);
        var app = new Application();
        var popup = new Popup(args);
        return app.Run(popup);
    }
}

public partial class Popup : Window
{
    readonly Forms.NotifyIcon tray;
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMinutes(1) };
    CancellationTokenSource? reading;
    Source current;
    string? file;
    Aggregate? data;
    bool failed;

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern bool DestroyIcon(IntPtr handle);

    static Drawing.Icon MakeIcon()
    {
        using var image = new Drawing.Bitmap(32,32);
        using var graphics = Drawing.Graphics.FromImage(image);
        graphics.SmoothingMode = Drawing.Drawing2D.SmoothingMode.AntiAlias;
        using var pen = new Drawing.Pen(Drawing.Color.FromArgb(72,205,176),5);
        graphics.DrawArc(pen,4,4,24,24,0,290);
        graphics.FillEllipse(pen.Brush,12,12,8,8);
        var handle = image.GetHicon();
        try { return (Drawing.Icon)Drawing.Icon.FromHandle(handle).Clone(); }
        finally { DestroyIcon(handle); }
    }

    internal Popup(string[] args)
    {
        InitializeComponent();
        Scroller.MaxHeight = Math.Max(118,Math.Min(465,SystemParameters.WorkArea.Height-318));
        tray = new Forms.NotifyIcon { Icon = MakeIcon(), Text = "RingBar", Visible = true };
        tray.ContextMenuStrip = new Forms.ContextMenuStrip();
        tray.ContextMenuStrip.Items.Add("Open RingBar",null,(_,_) => Open());
        tray.ContextMenuStrip.Items.Add("Quit",null,(_,_) => Close());
        tray.MouseClick += (_,e) => {
            if (e.Button != Forms.MouseButtons.Left) return;
            if (IsVisible) Hide(); else Open();
        };
        Closed += (_,_) => {
            Stop();
            tray.Visible = false;
            tray.ContextMenuStrip.Dispose();
            tray.Icon?.Dispose();
            tray.Dispose();
        };
        SizeChanged += (_,_) => {
            var area = SystemParameters.WorkArea;
            Left = Math.Max(area.Left,area.Right-ActualWidth-14);
            Top = Math.Max(area.Top,area.Bottom-ActualHeight-14);
        };
        PreviewKeyDown += (_,e) => { if (e.Key == Key.Escape) Hide(); };
        timer.Tick += (_,_) => {
            if (!IsVisible || reading != null || current is not (Source.File or Source.PersonalT3)) return;
            // A failed read pauses retries. Retained rows still age in the core.
            if (failed) RenderSafely();
            else Load();
        };
        IsVisibleChanged += (_,_) => { if (!IsVisible) Stop(); };
        Loaded += (_,_) => {
            if (args is ["--demo"]) Select(Source.Demo);
            if (args is ["--personal-t3"]) Select(Source.PersonalT3);
            if (args is ["--snapshot",var path]) Select(Source.File,path);
        };
    }

    void DragHeader(object sender,MouseButtonEventArgs e)
    {
        if (e.LeftButton == MouseButtonState.Pressed && !e.Handled) DragMove();
    }
    void Stop()
    {
        timer.Stop();
        reading?.Cancel();
        reading = null;
    }
    void Open()
    {
        Show();
        Activate();
        if (current != Source.None) Load();
    }
    void Dismiss(object sender,RoutedEventArgs e) => Hide();
    void QuitClicked(object sender,RoutedEventArgs e) => Close();
    void AskT3(object sender,RoutedEventArgs e)
    {
        Picker.Visibility = Visibility.Collapsed;
        Confirm.Visibility = Visibility.Visible;
    }
    void Choose(object sender,RoutedEventArgs e) => Select(Source.None);
    void UseT3(object sender,RoutedEventArgs e) => Select(Source.PersonalT3);
    void Sample(object sender,RoutedEventArgs e) => Select(Source.Demo);
    void RefreshClicked(object sender,RoutedEventArgs e) => Load();
    void PickFile(object sender,RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFileDialog {
            Title = "Choose a personal limits snapshot", Filter = "RingBar limits (*.json)|*.json",
            AddToRecent = false, DereferenceLinks = false, CheckFileExists = true
        };
        if (dialog.ShowDialog(this) == true) Select(Source.File,dialog.FileName);
    }

    void Select(Source source,string? path=null)
    {
        Stop();
        current = source;
        file = path;
        data = null;
        failed = false;
        Rows.Children.Clear();
        Scroller.ScrollToTop();
        Banner.Visibility = Confirm.Visibility = Visibility.Collapsed;
        ReadTime.Text = Notice.Text = "";
        Picker.Visibility = source == Source.None ? Visibility.Visible : Visibility.Collapsed;
        Sources.Visibility = Overview.Visibility = source == Source.None ? Visibility.Collapsed : Visibility.Visible;
        SourceLabel.Text = source switch {
            Source.File => "Local snapshot", Source.PersonalT3 => "Personal T3",
            Source.Demo => "Demo · Sample data", _ => ""
        };
        if (source != Source.None) Load();
    }

    async void Load()
    {
        if (reading != null || current == Source.None) return;
        timer.Stop();
        using var lifetime = new CancellationTokenSource(TimeSpan.FromSeconds(47));
        reading = lifetime;
        Refresh.IsEnabled = false;
        if (data == null) ReadTime.Text = "Reading limits…";
        Source source = current;
        string? path = file;
        var token = lifetime.Token;
        try {
            var next = await Task.Run(async () => source switch {
                Source.File => await Input.FileSnapshot(path!,token),
                Source.PersonalT3 => await Input.PersonalT3(token),
                Source.Demo => Input.Demo(DateTimeOffset.UtcNow.ToUnixTimeSeconds()),
                _ => throw new InvalidOperationException()
            },token);
            if (reading != lifetime) return;
            data = next;
            failed = false;
        }
        catch (Exception) {
            if (reading != lifetime) return;
            failed = true;
        }
        reading = null;
        Refresh.IsEnabled = true;
        if (IsVisible && data != null && source != Source.Demo) timer.Start();
        RenderSafely();
    }

    void RenderSafely()
    {
        try { Render(); }
        catch (Exception) {
            timer.Stop();
            Rows.Children.Clear();
            ReadTime.Text = "Unavailable";
            Warning("RingBar could not evaluate these limits. Check the core and snapshot versions.");
        }
    }

    void Warning(string text)
    {
        Notice.Text = text;
        Banner.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    static string Local(long? at) => at.HasValue ?
        DateTimeOffset.FromUnixTimeSeconds(at.Value).ToLocalTime().ToString("dd MMM, HH:mm:ss",CultureInfo.InvariantCulture) :
        "time unavailable";

    void Render()
    {
        Rows.Children.Clear();
        ReadTime.Text = data == null ? "Unavailable" : $"Snapshot · {Local(data.GeneratedAt)}";
        if (failed && data == null) {
            Warning(current == Source.PersonalT3 ?
                "No personal T3 report. Check the local reader and T3 desktop, or choose a snapshot." :
                "Couldn’t open this snapshot. Choose a local RingBar limits v1 JSON file.");
            return;
        }
        if (data == null) return;
        Warning(failed ? "Refresh failed. Previous readings are stale." :
            data.Coverage == "partial" ? (data.Rejected > 0 ?
                $"Partial coverage. {data.Rejected} items excluded." :
                "Partial coverage. Some limits are unavailable or out of date.") :
            data.Rows.Length == 0 ? "No limits were recorded for this source." :
            current == Source.PersonalT3 ? "Cached limits only. Other subscriptions may be missing." : "");
        long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        foreach (var r in data.Rows) AddRow(r,LimitView.Evaluate(r,now,failed));
    }

    static SolidColorBrush Ink(string hex) => new((Color)ColorConverter.ConvertFromString(hex));
    static TextBlock Label(string text,int size,string color,bool bold=false) => new() {
        Text = text, FontSize = size, Foreground = Ink(color),
        FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal, TextWrapping = TextWrapping.Wrap
    };
    static string DisplayName(string key) => key switch {
        "opencode" => "OpenCode", _ => char.ToUpperInvariant(key[0])+key[1..]
    };

    void AddRow(Reading row,LimitView result)
    {
        string title = DisplayName(row.Provider) + (row.Account is int n ? $" #{n}" : "")
            + (row.Window == "other" ? "" : "  ·  " + DisplayName(row.Window));
        string state = result.State switch {
            LimitState.Fresh => "Fresh", LimitState.Stale => "Stale", LimitState.Reset => "Window ended",
            LimitState.Expired => "Expired", _ => "Unavailable"
        };
        string balance = result.Remaining switch {
            -2 => "Unlimited", < 0 => state, _ => $"{100*result.Remaining:0}% left"
        };
        bool fresh = result.State == LimitState.Fresh;
        string color = fresh ? "#086C60" : "#8B500A";
        var panel = new StackPanel { Margin = new Thickness(0,10,8,11) };
        var header = new DockPanel();
        var right = Label(balance,15,color,true);
        DockPanel.SetDock(right,Dock.Right);
        header.Children.Add(right);
        header.Children.Add(Label(title,15,"#1B3236",true));
        panel.Children.Add(header);
        if (result.Remaining >= 0) {
            var track = new Grid { Height=6, Margin=new Thickness(0,7,0,0) };
            track.Children.Add(new Border { Background=Ink("#E0EAE7"), CornerRadius=new CornerRadius(3) });
            var bar = new Border { Background=Ink(fresh ? "#0A8977" : "#BF8036"), CornerRadius=new CornerRadius(3),
                HorizontalAlignment=HorizontalAlignment.Left };
            track.SizeChanged += (_,_) => bar.Width = track.ActualWidth * result.Remaining;
            track.Children.Add(bar);
            panel.Children.Add(track);
        }
        string sub = row.ObservedAt == null ? "No observation recorded" :
            (result.Remaining is -1 ? "Last reading" : state) + " · " + Local(row.ObservedAt);
        if (result.Projected >= 0) sub += $"   ·   {100*result.Projected:0}% at reset";
        var note = Label(sub,12,fresh ? "#53696C" : "#845019");
        note.Margin = new Thickness(0,5,0,0);
        panel.Children.Add(note);
        if (row.ResetAt != null) panel.ToolTip = "Window boundary · "+Local(row.ResetAt);
        Rows.Children.Add(new Border { Child=panel, BorderBrush=Ink("#DFE8E5"), BorderThickness=new Thickness(0,1,0,0) });
    }
}
