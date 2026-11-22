using System.Globalization;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics.Imaging;
using Windows.System;
using Windows.UI.Core;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;


namespace SwiftUIHost;

/// <summary>
/// Hosts one SwiftUI view graph in a window. The Swift renderer sends batches of commands
/// (`Apply`); elements are positioned absolutely from SwiftUI's layout (1 pt = 1 epx), never by
/// XAML layout. The window's command bar shows the graph's toolbar.
/// </summary>
sealed class HostView
{
    public readonly Window Window;
    public readonly Grid RootElement = new();
    public readonly Microsoft.UI.Dispatching.DispatcherQueue Queue;
    public long Handle { get; private set; }

    readonly Grid content = new();
    readonly Canvas measuring = new() { Opacity = 0, IsHitTestVisible = false };
    /// Holds keyboard focus when no control has it (key events only reach a focused element).
    readonly ContentControl focusSink = new() { IsTabStop = true, Width = 1, Height = 1, Opacity = 0, UseSystemFocusVisuals = false, IsHitTestVisible = false };
    readonly CommandBar commandBar = new() { DefaultLabelPosition = CommandBarDefaultLabelPosition.Right, Visibility = Visibility.Collapsed, IsDynamicOverflowEnabled = true, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
    readonly MenuBar menuBar = new() { Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Center };
    /// The title bar row, as on the Mac: the window's content reaches into the title bar, and the row holds the menu
    /// bar, the window's title and the toolbar's buttons beside the caption buttons. The content starts under it, or
    /// runs up into it (`SetTitleBar`: a hidden title bar, a hidden toolbar background) and draws its own bar there.
    readonly Grid titleBand = new() { Height = TitleBarHeight };
    readonly StackPanel titleLeading = new() { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Left };
    readonly TextBlock titleText = new() { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 12, 0), FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis };
    public const double TitleBarHeight = 48;
    bool contentInTitleBar, hidesTitle, contentDrawsMenuBar;
    /// The content runs up into the title bar row (else it starts under the row).
    public bool ContentInTitleBar => contentInTitleBar;
    List<RectInt32> passthrough = new();
    readonly ContainerNode root;
    readonly Dictionary<int, NodeView> nodes = new();
    readonly string sceneTitle;
    bool frameRequested;
    double width, height, scale;

    public HostView(Window window, int scene, long value, string title)
    {
        Window = window;
        Queue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        sceneTitle = title;
        root = new ContainerNode(this, 0);
        nodes[0] = root;

        RootElement.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RootElement.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        titleLeading.Children.Add(menuBar);
        titleLeading.Children.Add(titleText);
        titleBand.Children.Add(titleLeading);
        titleBand.Children.Add(commandBar);
        Grid.SetRow(titleBand, 0);
        Grid.SetRow(content, 1);
        // The row over the content: where the content runs up into it, the menu and buttons stay on top.
        RootElement.Children.Add(content);
        RootElement.Children.Add(titleBand);
        Window.ExtendsContentIntoTitleBar = true;
        var titleBar = Window.AppWindow.TitleBar;
        titleBar.PreferredHeightOption = Microsoft.UI.Windowing.TitleBarHeightOption.Tall;
        titleBar.ButtonBackgroundColor = Microsoft.UI.Colors.Transparent;
        titleBar.ButtonInactiveBackgroundColor = Microsoft.UI.Colors.Transparent;
        titleText.Text = window.Title;
        titleBand.SizeChanged += (_, _) => UpdateTitleBar();
        titleLeading.SizeChanged += (_, _) => UpdateTitleBar();
        commandBar.SizeChanged += (_, _) => UpdateTitleBar();
        content.Children.Add(measuring);
        content.Children.Add(focusSink);
        content.Children.Add(root.Element);
        TextMeasure.Attachment ??= measuring;

        content.SizeChanged += (_, _) => UpdateSize();
        RootElement.ActualThemeChanged += (_, _) => UpdateTheme();
        RootElement.AddHandler(UIElement.KeyDownEvent, new KeyEventHandler((_, e) => OnKey(e, e.KeyStatus.WasKeyDown ? 1 : 0)), true);
        RootElement.Loaded += (_, _) => EnsureFocus();
        Window.Activated += (_, _) => EnsureFocus();
        RootElement.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => EnsureFocus()), true);
        RootElement.AddHandler(UIElement.KeyUpEvent, new KeyEventHandler((_, e) => OnKey(e, 2)), true);
        RootElement.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => OnAnyPress()), true);
        RootElement.CharacterReceived += (_, e) => OnCharacter(e);
        Window.Activated += (_, e) => { if (e.WindowActivationState == WindowActivationState.Deactivated) LoseRawFocus(); };

        var self = GCHandle.Alloc(this);
        Handle = Native.CreateHost(GCHandle.ToIntPtr(self), scene, value);
        if (Handle == 0)
        {
            self.Free();
            return;
        }
        UpdateTheme();
    }

    public void Destroy()
    {
        if (Handle == 0) return;
        var handle = Handle;
        Handle = 0;
        // Swift tears the graph down and releases our GCHandle.
        Native.DestroyHost(handle);
        if (frameRequested) CompositionTarget.Rendering -= OnRendering;
    }

    void UpdateTheme()
    {
        var dark = RootElement.ActualTheme == ElementTheme.Dark;
        // The window's ground (Fluent's base background), in the window's own theme: an app's preferred scheme can
        // differ from the system's, which the app's resources follow.
        RootElement.Background = Colors.Brush(dark ? 0xFF202020u : 0xFFF3F3F3u);
        // The caption buttons draw over the row: their glyphs follow the theme.
        var titleBar = Window.AppWindow.TitleBar;
        titleBar.ButtonForegroundColor = dark ? Microsoft.UI.Colors.White : Microsoft.UI.Colors.Black;
        titleBar.ButtonInactiveForegroundColor = Windows.UI.Color.FromArgb(0xFF, 0x99, 0x99, 0x99);
        titleBar.ButtonHoverBackgroundColor = dark ? Windows.UI.Color.FromArgb(0x18, 0xFF, 0xFF, 0xFF) : Windows.UI.Color.FromArgb(0x10, 0, 0, 0);
        titleBar.ButtonHoverForegroundColor = titleBar.ButtonForegroundColor;
        titleBar.ButtonPressedBackgroundColor = dark ? Windows.UI.Color.FromArgb(0x28, 0xFF, 0xFF, 0xFF) : Windows.UI.Color.FromArgb(0x20, 0, 0, 0);
        if (Handle != 0) Native.SetEnvironment(Handle, EnvironmentKeys.ColorScheme, dark ? 1 : 0);
    }

    // MARK: Title bar row

    /// From the window's root (`PlatformSetTitleBar`): whether its content runs up into the row, and whether the row
    /// shows the window's title.
    void SetTitleBar(string description)
    {
        var f = description.Split(',');
        contentInTitleBar = f.Length > 0 && f[0] == "1";
        hidesTitle = f.Length > 1 && f[1] == "1";
        // The content draws the menus itself (its own menu bar in the row): this one steps aside.
        contentDrawsMenuBar = f.Length > 2 && f[2] == "1";
        UpdateMenuBarVisibility();
        Grid.SetRow(content, contentInTitleBar ? 0 : 1);
        Grid.SetRowSpan(content, contentInTitleBar ? 2 : 1);
        titleText.Visibility = hidesTitle ? Visibility.Collapsed : Visibility.Visible;
        UpdateTitleBar();
    }

    /// The caption buttons' room, the toolbar beside them, and what the row tells SwiftUI: its height and how far
    /// the menu bar (and title) and the buttons reach in, so a bar the content draws there keeps clear of them.
    void UpdateTitleBar()
    {
        var scale = RootElement.XamlRoot?.RasterizationScale ?? 1;
        var titleBar = Window.AppWindow.TitleBar;
        var captions = titleBar.RightInset / scale;
        commandBar.Margin = new Thickness(0, 0, captions, 0);
        titleLeading.Margin = new Thickness(titleBar.LeftInset / scale, 0, 0, 0);
        if (Handle != 0)
        {
            var leading = titleBar.LeftInset / scale + (menuBar.Visibility == Visibility.Visible ? menuBar.ActualWidth : 0)
                + (titleText.Visibility == Visibility.Visible && titleText.Text.Length > 0 ? titleText.ActualWidth + 24 : 0);
            var trailing = captions + (commandBar.Visibility == Visibility.Visible ? commandBar.ActualWidth : 0);
            Native.SetEnvironment(Handle, EnvironmentKeys.TitleBarHeight, (int)TitleBarHeight);
            Native.SetEnvironment(Handle, EnvironmentKeys.TitleBarLeading, (int)Math.Ceiling(leading));
            Native.SetEnvironment(Handle, EnvironmentKeys.TitleBarTrailing, (int)Math.Ceiling(trailing));
        }
        UpdateDragRegions();
    }

    /// The row drags the window, except where something takes the click: the menu bar, the toolbar, and (where the
    /// content runs up into the row) its buttons, fields and tap targets.
    void UpdateDragRegions()
    {
        if (RootElement.XamlRoot == null) return;
        var scale = RootElement.XamlRoot.RasterizationScale;
        var rects = new List<RectInt32>();
        void Add(double x, double y, double w, double h)
        {
            var bottom = Math.Min(y + h, TitleBarHeight);
            if (w <= 0 || bottom <= y) return;
            rects.Add(new RectInt32((int)Math.Floor(x * scale), (int)Math.Floor(y * scale), (int)Math.Ceiling(w * scale), (int)Math.Ceiling((bottom - y) * scale)));
        }
        void AddElement(FrameworkElement element)
        {
            if (element.Visibility != Visibility.Visible || element.ActualWidth <= 0) return;
            var origin = element.TransformToVisual(RootElement).TransformPoint(new Windows.Foundation.Point(0, 0));
            Add(origin.X, origin.Y, element.ActualWidth, element.ActualHeight);
        }
        AddElement(menuBar);
        AddElement(commandBar);
        if (contentInTitleBar)
        {
            void Visit(NodeView node, double ox, double oy)
            {
                var x = ox + node.FrameX;
                var y = oy + node.FrameY;
                if (node != root && y >= TitleBarHeight) return;
                if (node is ButtonNode or ToggleNode or TextFieldNode or SliderNode or DatePickerNode or ColorWellNode or PlatformViewNode
                    || node is EffectNode { HandlesPointer: true })
                {
                    Add(x, y, node.FrameWidth, node.FrameHeight);
                    return;
                }
                foreach (var child in node.ChildContainer.Children)
                    if (child is FrameworkElement { Tag: NodeView n }) Visit(n, node == root ? 0 : x, node == root ? 0 : y);
            }
            Visit(root, 0, 0);
        }
        if (rects.Count == passthrough.Count && rects.Zip(passthrough).All(p => p.First.Equals(p.Second))) return;
        passthrough = rects;
        var source = Microsoft.UI.Input.InputNonClientPointerSource.GetForWindowId(Window.AppWindow.Id);
        source.SetRegionRects(Microsoft.UI.Input.NonClientRegionKind.Passthrough, rects.ToArray());
    }

    void UpdateSize()
    {
        var w = content.ActualWidth;
        var h = content.ActualHeight;
        var s = content.XamlRoot?.RasterizationScale ?? 1;
        if (w <= 0 || h <= 0 || Handle == 0 || (w == width && h == height && s == scale)) return;
        width = w; height = h; scale = s;
        root.SetFrame(0, 0, (float)w, (float)h);
        Native.SetSize(Handle, (float)w, (float)h, (float)s);
    }

    /// <summary>Moves keyboard focus off text fields.</summary>
    public void FocusRoot() => focusSink.Focus(FocusState.Programmatic);

    /// Keeps keyboard focus in the window (SwiftUI's own views aren't XAML controls).
    void EnsureFocus()
    {
        if (RootElement.XamlRoot != null && FocusManager.GetFocusedElement(RootElement.XamlRoot) == null) FocusRoot();
    }

    // MARK: Commands

    const int OpCreate = 1, OpDestroy = 2, OpFrame = 3, OpChildren = 4, OpContent = 5, OpPresentation = 6, OpAccessibility = 7;

    public void Apply(byte[] bytes)
    {
        var r = new Reader(bytes);
        while (r.HasRemaining)
        {
            var op = r.U8();
            switch (op)
            {
                case OpCreate:
                {
                    var id = r.I32();
                    var kind = r.U8();
                    nodes[id] = NodeView.Make(this, id, kind);
                    break;
                }
                case OpDestroy:
                {
                    var id = r.I32();
                    if (!nodes.Remove(id, out var node)) break;
                    node.RemoveFromParent();
                    node.Destroyed();
                    break;
                }
                case OpFrame:
                {
                    var id = r.I32();
                    float x = r.F32(), y = r.F32(), w = r.F32(), h = r.F32();
                    if (id != 0 && nodes.TryGetValue(id, out var node)) node.SetFrame(x, y, w, h);
                    break;
                }
                case OpChildren:
                {
                    var id = r.I32();
                    var count = r.I32();
                    var children = new List<NodeView>(count);
                    for (var i = 0; i < count; i++)
                        if (nodes.TryGetValue(r.I32(), out var child)) children.Add(child);
                    if (nodes.TryGetValue(id, out var node)) node.SetChildren(children);
                    break;
                }
                case OpContent:
                {
                    var id = r.I32();
                    var kind = r.U8();
                    if (nodes.TryGetValue(id, out var node) && node.Kind == kind) node.ApplyContent(r);
                    else NodeView.SkipContent(this, kind, r);
                    break;
                }
                case OpPresentation:
                {
                    var id = r.I32();
                    var p = new Presentation(r.F32(), r.F32(), r.F32(), r.F32(), r.F32(), r.F32(), r.F32(), r.F32());
                    if (nodes.TryGetValue(id, out var node)) node.SetPresentation(p);
                    break;
                }
                case OpAccessibility:
                {
                    var id = r.I32();
                    var hidden = r.Bool();
                    var label = r.String(); var value = r.String(); r.String(); var identifier = r.String();
                    if (nodes.TryGetValue(id, out var node)) node.ApplyAccessibility(hidden, label, value, identifier);
                    break;
                }
                default:
                    throw new InvalidOperationException($"Unknown render command {op}");
            }
        }
        if (contentInTitleBar) UpdateDragRegions();
    }

    // MARK: Frames

    public void RequestFrame()
    {
        if (frameRequested) return;
        frameRequested = true;
        CompositionTarget.Rendering += OnRendering;
    }

    void OnRendering(object? sender, object e)
    {
        CompositionTarget.Rendering -= OnRendering;
        frameRequested = false;
        var seconds = e is RenderingEventArgs args ? args.RenderingTime.TotalSeconds : 0;
        if (Handle != 0) Native.Frame(Handle, seconds);
    }

    public void Event(int node, int type, double a = 0, double b = 0, double c = 0, string? text = null) =>
        Native.Event(Handle, node, type, a, b, c, text);

    // MARK: Platform services

    const int PlatformOpenUrl = 1, PlatformHaptic = 2, PlatformShare = 3, PlatformCopy = 4, PlatformPaste = 5,
        PlatformControlMetrics = 6, PlatformImageSize = 7, PlatformShowKeyboard = 8, PlatformHideKeyboard = 9,
        PlatformSetTitle = 10, PlatformSetToolbar = 11, PlatformActivate = 12, PlatformSetMenuBar = 13, PlatformFileDialog = 14,
        PlatformConfigureWindow = 15, PlatformSetTitleBar = 16, PlatformSetColorScheme = 17;

    /// From the scene (`PlatformConfigureWindow`, before the window opens): no menu bar row (a hidden or plain
    /// title bar), the content size to open at (epx; 0: the default size), and whether the size is fixed.
    public bool HidesMenuBar { get; private set; }
    public Windows.Foundation.Size ContentSize { get; private set; }
    public bool FixedSize { get; private set; }

    /// Copies text to the clipboard. Flush keeps it after the app exits. While another process (e.g. a
    /// clipboard manager or a VM's clipboard sync) has the clipboard open, retries every 50 ms.
    void CopyText(string text, int attempts)
    {
        try
        {
            var package = new DataPackage();
            package.SetText(text);
            Clipboard.SetContent(package);
            Clipboard.Flush();
        }
        catch (Exception e)
        {
            if (attempts <= 1) { Native.Report(e); return; }
            copyRetry?.Stop();
            copyRetry = Queue.CreateTimer();
            copyRetry.Interval = TimeSpan.FromMilliseconds(50);
            copyRetry.IsRepeating = false;
            copyRetry.Tick += (_, _) => CopyText(text, attempts - 1);
            copyRetry.Start();
        }
    }

    Microsoft.UI.Dispatching.DispatcherQueueTimer? copyRetry;

    public string? Platform(int op, string? argument)
    {
        switch (op)
        {
            case PlatformOpenUrl:
                if (Uri.TryCreate(argument, UriKind.Absolute, out var uri)) _ = Launcher.LaunchUriAsync(uri);
                return null;
            case PlatformShare:
            case PlatformCopy:
            {
                copyRetry?.Stop(); // a newer copy replaces a pending retry
                CopyText(argument ?? "", attempts: 30);
                return null;
            }
            case PlatformPaste:
            {
                var view = Clipboard.GetContent();
                if (!view.Contains(StandardDataFormats.Text)) return null;
                return Task.Run(() => view.GetTextAsync().AsTask()).Result;
            }
            case PlatformControlMetrics:
                return Widgets.ControlMetrics();
            case PlatformImageSize:
                return Images.Size(argument ?? "");
            case PlatformSetTitle:
                Window.Title = argument ?? (sceneTitle.Length > 0 ? sceneTitle : HostWindow.AppName);
                titleText.Text = Window.Title;
                return null;
            case PlatformSetTitleBar:
                SetTitleBar(argument ?? "");
                return null;
            case PlatformSetColorScheme:
                // `preferredColorScheme`: the whole window (its controls and caption buttons) takes the appearance,
                // which comes back to SwiftUI as the window's scheme (UpdateTheme).
                RootElement.RequestedTheme = argument switch { "dark" => ElementTheme.Dark, "light" => ElementTheme.Light, _ => ElementTheme.Default };
                return null;
            case PlatformSetToolbar:
                SetToolbar(argument ?? "");
                return null;
            case PlatformActivate:
                Window.Activate();
                return null;
            case PlatformSetMenuBar:
                SetMenuBar(argument ?? "");
                return null;
            case PlatformConfigureWindow:
            {
                var f = (argument ?? "").Split(',');
                if (f.Length < 4) return null;
                double Number(string text) => double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var v) ? v : -1;
                HidesMenuBar = f[0] == "1";
                var (w, h) = (Number(f[1]), Number(f[2]));
                ContentSize = w > 0 && h > 0 ? new Windows.Foundation.Size(w, h) : default;
                FixedSize = f[3] == "1";
                if (HidesMenuBar) menuBar.Visibility = Visibility.Collapsed;
                return null;
            }
            case PlatformFileDialog:
                _ = ShowFileDialog(argument ?? "");
                return "1";
            default:
                return null; // haptics, soft keyboard: not on desktop
        }
    }

    // MARK: Keyboard

    static readonly bool DebugKeys = Environment.GetEnvironmentVariable("SWIFTUI_DEBUG_KEYS") != null;

    static bool Down(VirtualKey key) =>
        (InputKeyboardSource.GetKeyStateForCurrentThread(key) & CoreVirtualKeyStates.Down) == CoreVirtualKeyStates.Down;

    /// Key events go to SwiftUI (onKeyPress, keyboard shortcuts, menu shortcuts) unless a text
    /// field is typing them; Escape that SwiftUI doesn't handle dismisses / goes back.
    // MARK: Raw input (EffectNode's FlagRaw)

    /// The raw-input view pressed last: it gets the keys and typed characters before SwiftUI's shortcuts, until
    /// another view is pressed or the window deactivates.
    EffectNode? rawFocus;
    bool rawPressed;
    char? highSurrogate;

    static int Modifiers() =>
        (Down(VirtualKey.Shift) ? 1 : 0) | (Down(VirtualKey.Control) ? 2 : 0) | (Down(VirtualKey.Menu) ? 4 : 0)
        | (Down(VirtualKey.LeftWindows) || Down(VirtualKey.RightWindows) ? 8 : 0);

    static readonly bool DebugRaw = Environment.GetEnvironmentVariable("SWIFTUI_DEBUG_RAW") != null;

    public bool RawInput(int node, string text, double x = 0, double y = 0)
    {
        var taken = Native.RawInput(Handle, node, text, x, y, Modifiers());
        if (DebugRaw) Console.Error.WriteLine($"[raw] #{node} {text} ({x:0}, {y:0}) taken {taken}");
        return taken;
    }

    /// From the node's press (which reaches the node before the window's handler).
    public void TakeRawFocus(EffectNode node)
    {
        rawPressed = true;
        if (rawFocus == node) return;
        LoseRawFocus();
        rawFocus = node;
        FocusRoot();
    }

    void LoseRawFocus()
    {
        if (rawFocus is not { } node) return;
        rawFocus = null;
        RawInput(node.Id, "focuslost");
    }

    void OnAnyPress()
    {
        if (rawPressed) rawPressed = false;
        else LoseRawFocus();
    }

    bool RawKey(KeyRoutedEventArgs e, int phase)
    {
        if (rawFocus is not { } node || FocusManager.GetFocusedElement(RootElement.XamlRoot) is TextBox or PasswordBox or RichEditBox) return false;
        var extended = e.KeyStatus.IsExtendedKey ? 1 : 0;
        if (!RawInput(node.Id, $"key {(int)e.Key} {extended} {phase}")) return false;
        e.Handled = true;
        return true;
    }

    void OnCharacter(CharacterReceivedRoutedEventArgs e)
    {
        if (rawFocus is not { } node) return;
        var unit = e.Character;
        if (char.IsHighSurrogate(unit)) { highSurrogate = unit; return; }
        var text = highSurrogate is { } high ? new string([high, unit]) : unit.ToString();
        highSurrogate = null;
        if (RawInput(node.Id, $"char {text}")) e.Handled = true;
    }

    void OnKey(KeyRoutedEventArgs e, int phase)
    {
        if (DebugKeys) Console.Error.WriteLine($"[keys] {e.Key} phase {phase} handled {e.Handled} focus {FocusManager.GetFocusedElement(RootElement.XamlRoot)?.GetType().Name}");
        if (Handle == 0 || e.Handled && phase != 2) return;
        if (RawKey(e, phase)) return;
        var shift = Down(VirtualKey.Shift);
        var modifiers = Modifiers();
        var code = KeyCode(e.Key, shift, out var characters);
        if (code == 0) return;
        var typing = FocusManager.GetFocusedElement(RootElement.XamlRoot) is TextBox or PasswordBox or RichEditBox;
        if (typing && (modifiers & (2 | 4 | 8)) == 0 && code != -2) return;
        if (Native.Key(Handle, code, characters, modifiers, phase)) e.Handled = true;
        else if (code == -2 && phase == 0 && Native.Back(Handle)) e.Handled = true;
    }

    /// Script mode's `keys`: each character as a key press SwiftUI receives (Return for a newline), as typing them
    /// would send them to the focused view.
    public void SendKeys(string text)
    {
        if (Handle == 0) return;
        foreach (var rune in text.EnumerateRunes())
        {
            var characters = rune.Value == '\n' ? "\r" : rune.ToString();
            var upper = char.IsUpper(characters, 0);
            // Letters arrive as the lowercase key with Shift, as the keyboard sends them.
            var code = rune.Value == '\n' ? -1 : rune.Value == '\t' ? -5 : rune.Value == ' ' ? -6
                : upper ? Rune.ToLowerInvariant(rune).Value : rune.Value;
            var modifiers = upper ? 1 : 0;
            Native.Key(Handle, code, characters, modifiers, 0);
            Native.Key(Handle, code, characters, modifiers, 2);
        }
    }

    /// The key's Unicode scalar (lowercase letter / unshifted symbol) or a special key code, and
    /// the characters it types.
    static int KeyCode(VirtualKey key, bool shift, out string characters)
    {
        characters = "";
        int k = (int)key;
        switch (key)
        {
            case VirtualKey.Enter: characters = "\r"; return -1;
            case VirtualKey.Escape: characters = "\u001B"; return -2;
            case VirtualKey.Back: characters = "\b"; return -3;
            case VirtualKey.Delete: characters = "\u007F"; return -4;
            case VirtualKey.Tab: characters = "\t"; return -5;
            case VirtualKey.Space: characters = " "; return -6;
            case VirtualKey.Up: return -7;
            case VirtualKey.Down: return -8;
            case VirtualKey.Left: return -9;
            case VirtualKey.Right: return -10;
            case VirtualKey.Home: return -11;
            case VirtualKey.End: return -12;
            case VirtualKey.PageUp: return -13;
            case VirtualKey.PageDown: return -14;
        }
        if (k >= 'A' && k <= 'Z')
        {
            var c = (char)(k + 32);
            characters = (shift ? char.ToUpperInvariant(c) : c).ToString();
            return c;
        }
        if (k >= '0' && k <= '9')
        {
            characters = shift ? ")!@#$%^&*("[k - '0'].ToString() : ((char)k).ToString();
            return k;
        }
        if (k >= 96 && k <= 105) { characters = ((char)('0' + k - 96)).ToString(); return '0' + k - 96; }
        // F1-F24 as AppKit's function-key characters (NSF1FunctionKey, U+F704…), which key equivalents use.
        if (key >= VirtualKey.F1 && key <= VirtualKey.F24)
        {
            var f = (char)(0xF704 + (key - VirtualKey.F1));
            characters = f.ToString();
            return f;
        }
        (char plain, char shifted) = k switch
        {
            186 => (';', ':'), 187 => ('=', '+'), 188 => (',', '<'), 189 => ('-', '_'), 190 => ('.', '>'),
            191 => ('/', '?'), 192 => ('`', '~'), 219 => ('[', '{'), 220 => ('\\', '|'), 221 => (']', '}'), 222 => ('\'', '"'),
            _ => ('\0', '\0'),
        };
        if (plain == '\0') return 0;
        characters = (shift ? shifted : plain).ToString();
        return plain;
    }

    // MARK: Menu bar

    /// One item per line: depth, kind (m menu, b button, t toggle, s submenu, - separator, l label),
    /// id, title, shortcut text, enabled, checked (U+001F separated). Empty hides the menu bar.
    void SetMenuBar(string description)
    {
        menuBar.Items.Clear();
        var parents = new Dictionary<int, IList<MenuFlyoutItemBase>>();
        foreach (var line in description.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            var f = line.Split('\u001F');
            if (f.Length < 7) continue;
            var depth = int.Parse(f[0], CultureInfo.InvariantCulture);
            var (kind, id, title, shortcut, enabled, isChecked) = (f[1], f[2], f[3], f[4], f[5] == "1", f[6] == "1");
            if (kind == "m")
            {
                var top = new MenuBarItem { Title = title };
                menuBar.Items.Add(top);
                parents[1] = top.Items;
                continue;
            }
            if (!parents.TryGetValue(depth, out var parent)) continue;
            MenuFlyoutItemBase item;
            switch (kind)
            {
                case "s":
                    var sub = new MenuFlyoutSubItem { Text = title };
                    parents[depth + 1] = sub.Items;
                    item = sub;
                    break;
                case "-":
                    item = new MenuFlyoutSeparator();
                    break;
                case "t":
                    var toggle = new ToggleMenuFlyoutItem { Text = title, IsChecked = isChecked, IsEnabled = enabled, KeyboardAcceleratorTextOverride = shortcut };
                    toggle.Click += (_, _) => Event(-1, Events.MenuItem, text: id);
                    item = toggle;
                    break;
                default:
                    var button = new MenuFlyoutItem { Text = title, IsEnabled = enabled && kind == "b", KeyboardAcceleratorTextOverride = shortcut };
                    if (kind == "b") button.Click += (_, _) => Event(-1, Events.MenuItem, text: id);
                    item = button;
                    break;
            }
            parent.Add(item);
        }
        UpdateMenuBarVisibility();
    }

    void UpdateMenuBarVisibility() =>
        menuBar.Visibility = menuBar.Items.Count > 0 && !HidesMenuBar && !contentDrawsMenuBar ? Visibility.Visible : Visibility.Collapsed;

    // MARK: File dialogs

    /// Fields: id, kind (open/save/folder), multiple, default filename, message, confirmation label,
    /// extensions (";"-separated, empty: any). Reports the chosen paths (Events.FileDialog).
    async Task ShowFileDialog(string request)
    {
        var f = request.Split('\u001F');
        if (f.Length < 7) return;
        var id = int.Parse(f[0], CultureInfo.InvariantCulture);
        var (kind, multiple, filename, confirm) = (f[1], f[2] == "1", f[3], f[5]);
        var extensions = f[6].Split(';', StringSplitOptions.RemoveEmptyEntries).Select(e => "." + e).ToList();
        List<string>? paths = null;
        try
        {
            var windowId = Window.AppWindow.Id;
            switch (kind)
            {
                case "save":
                {
                    var picker = new Microsoft.Windows.Storage.Pickers.FileSavePicker(windowId);
                    if (filename.Length > 0) picker.SuggestedFileName = filename;
                    if (extensions.Count > 0) picker.FileTypeChoices.Add(extensions.Count == 1 ? extensions[0].TrimStart('.').ToUpperInvariant() + " file" : "Supported files", extensions);
                    if (confirm.Length > 0) picker.CommitButtonText = confirm;
                    var result = await picker.PickSaveFileAsync();
                    if (result != null) paths = [result.Path];
                    break;
                }
                case "folder":
                {
                    var picker = new Microsoft.Windows.Storage.Pickers.FolderPicker(windowId);
                    if (confirm.Length > 0) picker.CommitButtonText = confirm;
                    var result = await picker.PickSingleFolderAsync();
                    if (result != null) paths = [result.Path];
                    break;
                }
                default:
                {
                    var picker = new Microsoft.Windows.Storage.Pickers.FileOpenPicker(windowId);
                    if (extensions.Count > 0) foreach (var e in extensions) picker.FileTypeFilter.Add(e);
                    else picker.FileTypeFilter.Add("*");
                    if (confirm.Length > 0) picker.CommitButtonText = confirm;
                    if (multiple)
                    {
                        var results = await picker.PickMultipleFilesAsync();
                        if (results != null && results.Count > 0) paths = results.Select(r => r.Path).ToList();
                    }
                    else
                    {
                        var result = await picker.PickSingleFileAsync();
                        if (result != null) paths = [result.Path];
                    }
                    break;
                }
            }
        }
        catch (Exception e)
        {
            Native.Report(e);
        }
        Event(-1, Events.FileDialog, id, 0, paths != null ? 1 : 0, paths != null ? string.Join("\n", paths) : null);
    }

    // MARK: Toolbar

    const string Back = "navigation.back";

    /// <summary>One entry per line: id, placement, title, glyph, enabled, filled (separated by U+001F).</summary>
    void SetToolbar(string description)
    {
        commandBar.PrimaryCommands.Clear();
        commandBar.Content = null;
        var items = description.Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(line => line.Split('\u001F')).ToList();
        foreach (var f in items)
        {
            var id = f[0];
            var title = f.Length > 2 ? f[2] : "";
            var glyph = f.Length > 3 ? f[3] : "";
            var enabled = f.Length <= 4 || f[4] == "1";
            if (id == Back)
            {
                var back = new Button { Content = new SymbolIcon(Symbol.Back), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0), Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
                back.Click += (_, _) => ToolbarAction(Back);
                commandBar.Content = back;
                continue;
            }
            var button = new AppBarButton { Label = title, IsEnabled = enabled };
            if (glyph.Length > 0)
            {
                button.Icon = new FontIcon { Glyph = glyph, FontFamily = Fonts.Symbols };
                if (title.Length == 0) button.LabelPosition = CommandBarLabelPosition.Collapsed;
                ToolTipService.SetToolTip(button, title.Length > 0 ? title : glyph);
            }
            button.Click += (_, _) => ToolbarAction(id);
            commandBar.PrimaryCommands.Add(button);
        }
        commandBar.Visibility = items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    void ToolbarAction(string id) => Event(-1, Events.Primary, text: id);

    // MARK: Debugging

    /// <summary>The node tree with frames (epx, relative to the root), one node per line.</summary>
    public string Dump()
    {
        var lines = new StringBuilder();
        string F(double v) => Math.Abs(v - Math.Round(v)) < 0.05 ? Math.Round(v).ToString(CultureInfo.InvariantCulture) : v.ToString("0.0", CultureInfo.InvariantCulture);
        void Visit(NodeView node, int depth, double ox, double oy)
        {
            var x = ox + node.FrameX;
            var y = oy + node.FrameY;
            if (node != root)
                lines.AppendLine($"{new string(' ', depth * 2)}{node.GetType().Name.Replace("Node", "")} #{node.Id} ({F(x)}, {F(y)}, {F(node.FrameWidth)}, {F(node.FrameHeight)}){node.Describe()}");
            foreach (var child in node.ChildContainer.Children)
                if (child is FrameworkElement { Tag: NodeView n }) Visit(n, node == root ? depth : depth + 1, node == root ? 0 : x, node == root ? 0 : y);
        }
        Visit(root, 0, 0, 0);
        lines.AppendLine($"END {nodes.Count} nodes; size {F(width)}x{F(height)} @ {scale}x");
        return lines.ToString();
    }

    /// <summary>The element channel (Inspector): this window's elements, from Swift's list of them by node id, each
    /// placed by XAML (scrolling and transforms included) in pixels from the top-left of what shows of the window.</summary>
    public void WriteElements(System.Text.Json.Utf8JsonWriter json)
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(Window);
        var s = RootElement.XamlRoot?.RasterizationScale ?? 1;
        // The content starts at the client area's origin; the visible frame leaves out the invisible borders.
        if (DwmGetWindowAttribute(hwnd, 9, out var frame, 16) != 0) GetWindowRect(hwnd, out frame);
        var client = new Point32();
        ClientToScreen(hwnd, ref client);
        double ox = client.X - frame.Left, oy = client.Y - frame.Top;
        var bounds = new Windows.Foundation.Rect(0, 0, RootElement.ActualWidth, RootElement.ActualHeight);

        json.WriteStartObject();
        json.WriteString("title", Window.Title);
        json.WriteNumber("id", (ulong)hwnd);
        json.WriteNumber("width", frame.Right - frame.Left);
        json.WriteNumber("height", frame.Bottom - frame.Top);
        json.WriteNumber("scale", s);
        json.WriteStartArray("elements");
        var elements = new List<(string Role, string Label, string Value, Windows.Foundation.Rect Rect, int Depth, bool Enabled)>();
        void Add(string role, string label, string value, Windows.Foundation.Rect r, int depth, bool enabled) => elements.Add((role, label, value, r, depth, enabled));
        void Write(string role, string label, string value, Windows.Foundation.Rect r, int depth, bool enabled)
        {
            json.WriteStartObject();
            json.WriteString("role", role);
            json.WriteString("label", label);
            json.WriteString("value", value);
            json.WriteNumber("x", Math.Round(ox + r.X * s, 1));
            json.WriteNumber("y", Math.Round(oy + r.Y * s, 1));
            json.WriteNumber("width", Math.Round(r.Width * s, 1));
            json.WriteNumber("height", Math.Round(r.Height * s, 1));
            json.WriteNumber("depth", depth);
            json.WriteBoolean("enabled", enabled);
            json.WriteEndObject();
        }
        Windows.Foundation.Rect? Place(FrameworkElement element, double width, double height)
        {
            if (element.Visibility != Visibility.Visible || element.XamlRoot == null) return null;
            var r = element.TransformToVisual(RootElement).TransformBounds(new Windows.Foundation.Rect(0, 0, width, height));
            r.Intersect(bounds);
            return r.IsEmpty || r.Width < 1 || r.Height < 1 ? null : r;
        }
        // The title bar's own controls: the menu bar's menus and the toolbar's buttons.
        if (menuBar.Visibility == Visibility.Visible)
            foreach (var item in menuBar.Items)
                if (Place(item, item.ActualWidth, item.ActualHeight) is { } r) Add("menu", item.Title, "", r, 0, item.IsEnabled);
        if (commandBar.Visibility == Visibility.Visible)
        {
            if (commandBar.Content is Button back && Place(back, back.ActualWidth, back.ActualHeight) is { } b) Add("button", "Back", "", b, 0, back.IsEnabled);
            foreach (var command in commandBar.PrimaryCommands.OfType<AppBarButton>())
                if (Place(command, command.ActualWidth, command.ActualHeight) is { } r) Add("button", command.Label, "", r, 0, command.IsEnabled);
        }

        var list = Native.Inspect(Handle);
        if (list != null)
        {
            using var document = System.Text.Json.JsonDocument.Parse(list);
            foreach (var item in document.RootElement.EnumerateArray())
            {
                if (!nodes.TryGetValue(item.GetProperty("id").GetInt32(), out var node) || !Shown(node)) continue;
                if (Place(node.Element, node.FrameWidth, node.FrameHeight) is not { } r) continue;
                // Scrolled out of an enclosing scroll view's viewport.
                for (var parent = node.ParentNode; parent != null; parent = parent.ParentNode)
                    if (parent is ScrollNode && Place(parent.Element, parent.FrameWidth, parent.FrameHeight) is { } viewport) r.Intersect(viewport);
                if (r.IsEmpty || r.Width < 1 || r.Height < 1) continue;
                Add(item.GetProperty("role").GetString() ?? "", item.GetProperty("label").GetString() ?? "", item.GetProperty("value").GetString() ?? "",
                    r, item.GetProperty("depth").GetInt32(), item.GetProperty("enabled").GetBoolean());
            }
        }
        foreach (var e in elements)
        {
            var label = e.Label;
            // A field without a placeholder goes by its form label: the nearest text on its left in the same row.
            if (label.Length == 0 && e.Role is "textfield" or "securefield" or "searchfield")
            {
                var best = double.MaxValue;
                foreach (var t in elements)
                {
                    if (t.Role != "text" || t.Rect.Right > e.Rect.Left + 1) continue;
                    if (Math.Abs((t.Rect.Top + t.Rect.Bottom) / 2 - (e.Rect.Top + e.Rect.Bottom) / 2) >= Math.Max(e.Rect.Height, 12) / 2 + 4) continue;
                    if (e.Rect.Left - t.Rect.Right < best) (best, label) = (e.Rect.Left - t.Rect.Right, t.Label);
                }
            }
            Write(e.Role, label, e.Value, e.Rect, e.Depth, e.Enabled);
        }
        json.WriteEndArray();
        json.WriteEndObject();
    }

    static bool Shown(NodeView node)
    {
        for (NodeView? n = node; n != null; n = n.ParentNode)
            if (n.Element.Visibility != Visibility.Visible || n.Element.Opacity <= 0) return false;
        return true;
    }

    [StructLayout(LayoutKind.Sequential)] struct Point32 { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct Rect32 { public int Left, Top, Right, Bottom; }
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out Rect32 value, int size);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out Rect32 rect);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr hwnd, ref Point32 point);

    /// <summary>The innermost button or tap target at a point (dump coordinates), for script mode's `tapat`.</summary>
    public NodeView? TapTarget(double px, double py)
    {
        NodeView? found = null;
        void Visit(NodeView node, double ox, double oy)
        {
            var x = ox + node.FrameX;
            var y = oy + node.FrameY;
            var inside = node == root || (px >= x && py >= y && px < x + node.FrameWidth && py < y + node.FrameHeight);
            if (!inside) return;
            if (node is ButtonNode || node is EffectNode { Tappable: true }) found = node;
            foreach (var child in node.ChildContainer.Children)
                if (child is FrameworkElement { Tag: NodeView n }) Visit(n, node == root ? 0 : x, node == root ? 0 : y);
        }
        Visit(root, 0, 0);
        return found;
    }

    /// <summary>Text nodes whose text contains `text`.</summary>
    /// The scroll views shown now (script mode's `scrollrun`).
    public IEnumerable<ScrollNode> ScrollNodes() => nodes.Values.OfType<ScrollNode>();

    public IEnumerable<NodeView> Find(string text) => nodes.Values.Where(n => n is TextNode && n.Describe().Contains(text, StringComparison.Ordinal));

    public NodeView? FirstTextField() => nodes.Values.Where(n => n is TextFieldNode).OrderBy(n => n.Id).FirstOrDefault();

    /// The text field whose placeholder is `placeholder`, or the nth (`#2`: the second, in creation order).
    public NodeView? TextField(string placeholder)
    {
        var fields = nodes.Values.OfType<TextFieldNode>().OrderBy(n => n.Id).ToList();
        if (placeholder.StartsWith('#') && int.TryParse(placeholder[1..], out var index))
            return index >= 1 && index <= fields.Count ? fields[index - 1] : null;
        return fields.FirstOrDefault(n => n.Placeholder == placeholder);
    }

    /// <summary>Renders the window's content to a PNG file.</summary>
    public async Task Screenshot(string path)
    {
        var bitmap = new RenderTargetBitmap();
        await bitmap.RenderAsync(RootElement);
        var pixels = await bitmap.GetPixelsAsync();
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        using var file = File.Create(path);
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, file.AsRandomAccessStream());
        var dpi = 96 * (scale > 0 ? scale : 1);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, dpi, dpi, pixels.ToArray());
        await encoder.FlushAsync();
    }
}
