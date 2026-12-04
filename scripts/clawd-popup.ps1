# clawd-popup — a small animated desktop popup for Claude Code on Windows.
#
# Shows "Claude is done · <project> · 14:05" (Stop hook) or "Claude needs you" (Notification hook) in a card
# above the taskbar while Clawd, the Claude Code pixel mascot, walks along its top edge. Click the card to jump
# back to the terminal running that session.
#
# Usage (normally called by the plugin's hooks with the hook JSON on stdin):
#   powershell -File clawd-popup.ps1 -Event Stop|Notification [-Theme light|paper|dark|navy]
#   powershell -File clawd-popup.ps1 -Event Stop -Preview out.png [-PreviewT 3.4]   # one still frame
#   powershell -File clawd-popup.ps1 -Event Stop -Record C:\frames                  # 30 fps PNG sequence
# Settings: %USERPROFILE%\.claude\clawd-popup.json (see README). Log: %TEMP%\clawd-popup.log
param([string]$Event = "Stop", [string]$Theme = "", [string]$Preview = "", [double]$PreviewT = 1.2, [string]$Record = "")

$ErrorActionPreference = "SilentlyContinue"

# ── Settings: defaults, overridden by %USERPROFILE%\.claude\clawd-popup.json ──
$cfg = @{ theme = "light"; seconds = 7.5; mascot = $true; sound = $true; lang = ""; background = ""; pill = 0.78; border = 2 }
$cfgFile = Join-Path $env:USERPROFILE ".claude\clawd-popup.json"
if (Test-Path $cfgFile) {
    try { (Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cfg[$_.Name] = $_.Value } } catch {}
}
if (-not $Theme) { $Theme = $cfg.theme }
$Seconds = [double]$cfg.seconds; $Mascot = [bool]$cfg.mascot; $Pill = [double]$cfg.pill; $Border = [double]$cfg.border
$lang = if ($cfg.lang) { $cfg.lang } elseif ((Get-UICulture).TwoLetterISOLanguageName -eq 'vi') { 'vi' } else { 'en' }
$text = @{
    en = @{ done = "Claude is done"; wait = "Claude needs you" }
    vi = @{ done = "Claude đã trả lời"; wait = "Claude đang chờ bạn" }
}[$lang]; if (-not $text) { $text = @{ done = "Claude is done"; wait = "Claude needs you" } }

$cache = Join-Path $env:LOCALAPPDATA "clawd-popup"; [void](New-Item -ItemType Directory -Force $cache)
$log = Join-Path $env:TEMP "clawd-popup.log"        # two lines per popup; look here if one doesn't appear
$pidFile = Join-Path $env:TEMP "clawd-popup.pid"    # pid of the newest popup; older ones see it change and step aside
$hover = $false; $life = $null; $deadline = 0
if ((Get-Item $log -ErrorAction SilentlyContinue).Length -gt 64KB) { Set-Content $log (Get-Content $log -Tail 200) }

$themes = @{
    light = @{ Bg = '#FFFFFF'; Text = '#1A1A19'; Sub = '#5F5C57'; Done = '#D97757'; Wait = '#D9901A' }
    paper = @{ Bg = '#FAF9F5'; Text = '#1F1E1D'; Sub = '#6F6B62'; Done = '#C96442'; Wait = '#B7791F' }
    dark  = @{ Bg = '#1F1E1D'; Text = '#F5F4EE'; Sub = '#A8A29A'; Done = '#D97757'; Wait = '#E0A030' }
    navy  = @{ Bg = '#0F172A'; Text = '#F1F5F9'; Sub = '#94A3B8'; Done = '#E5B754'; Wait = '#F97316' }
}
$t = $themes[$Theme]; if (-not $t) { $t = $themes.light }

# Hook JSON arrives on stdin; a manual run has an interactive stdin, which must not be read (it would block).
$payload = $null
if ([Console]::IsInputRedirected) {
    [Console]::InputEncoding = [System.Text.Encoding]::UTF8
    try { $payload = [Console]::In.ReadToEnd() | ConvertFrom-Json } catch {}
}
$project = if ($payload -and $payload.cwd) { Split-Path -Leaf $payload.cwd } else { "Claude Code" }

if ($Event -eq "Notification") {
    $status = $text.wait; $accent = $t.Wait; $wav = "$env:windir\Media\Windows Notify Calendar.wav"
} else {
    $status = $text.done; $accent = $t.Done; $wav = "$env:windir\Media\Windows Notify Messaging.wav"
}

# ── Find the window to jump back to ──
# Attach to claude.exe's console: in Windows Terminal that console is a hidden pseudo-window owned by the real
# terminal window; in a classic console it is the window itself. Hosts such as VS Code own no such window, so
# fall back to the nearest ancestor process that has a visible main window.
$terminal = [IntPtr]::Zero
try {
    # Win32 helpers, compiled once into a cached DLL (an inline compile costs ~150 ms per popup).
    # Bump the version in the file name whenever this source changes.
    $winSrc = @'
[DllImport("kernel32.dll")] public static extern bool FreeConsole();
[DllImport("kernel32.dll")] public static extern bool AttachConsole(uint pid);
[DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern System.IntPtr GetAncestor(System.IntPtr h, uint flags);
[DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr h);
[StructLayout(LayoutKind.Sequential)] struct PBI { public System.IntPtr R1, Peb, R2a, R2b, Pid, ParentPid; }
[DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(System.IntPtr h, int cls, ref PBI pbi, int len, out int ret);
// Parent process id straight from the kernel: ~0.1 ms, vs ~150 ms per WMI (Get-CimInstance) lookup.
public static int Parent(int pid) {
    try { using (var p = System.Diagnostics.Process.GetProcessById(pid)) {
        var pbi = new PBI(); int ret;
        return NtQueryInformationProcess(p.Handle, 0, ref pbi, Marshal.SizeOf(pbi), out ret) == 0 ? pbi.ParentPid.ToInt32() : 0;
    } } catch { return 0; }
}
'@
    $dll = Join-Path $cache "ClawdPopup.Win.v1.dll"
    try {
        if (-not (Test-Path $dll)) { Add-Type -Namespace ClawdPopup -Name Win -MemberDefinition $winSrc -OutputAssembly $dll -OutputType Library }
        Add-Type -Path $dll
    } catch { Add-Type -Namespace ClawdPopup -Name Win -MemberDefinition $winSrc }  # e.g. two first runs racing on the file
    $id = $PID; $claudePid = 0
    for ($i = 0; $i -lt 15 -and $id -gt 0; $i++) {
        $name = (Get-Process -Id $id -ErrorAction SilentlyContinue).ProcessName; if (-not $name) { break }
        if ($name -in 'claude', 'node') { $claudePid = $id; break }
        $id = [ClawdPopup.Win]::Parent($id)
    }
    if ($claudePid) {
        [void][ClawdPopup.Win]::FreeConsole()
        if ([ClawdPopup.Win]::AttachConsole([uint32]$claudePid)) {
            $c = [ClawdPopup.Win]::GetConsoleWindow()
            $terminal = [ClawdPopup.Win]::GetAncestor($c, 3)  # GA_ROOTOWNER
            if ($terminal -eq [IntPtr]::Zero) { $terminal = $c }
        }
        if (-not [ClawdPopup.Win]::IsWindowVisible($terminal)) {
            $terminal = [IntPtr]::Zero; $id = [ClawdPopup.Win]::Parent($claudePid)
            for ($i = 0; $i -lt 12 -and $id -gt 0 -and $terminal -eq [IntPtr]::Zero; $i++) {
                $h = (Get-Process -Id $id -ErrorAction SilentlyContinue).MainWindowHandle
                if ($h -and $h -ne [IntPtr]::Zero) { $terminal = $h } else { $id = [ClawdPopup.Win]::Parent($id) }
            }
        }
    }
} catch {}

try {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    $mascotVis = if ($Mascot) { 'Visible' } else { 'Collapsed' }
    $sparkPath = "M0,-6 L1.4,-1.4 6,0 1.4,1.4 0,6 -1.4,1.4 -6,0 -1.4,-1.4 Z"
    # Layout: Stage (70 px, where Clawd walks) above the 320x60 card. Ground line = card top = y 70.
    [xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" Topmost="True"
        ShowInTaskbar="False" ShowActivated="False" ResizeMode="NoResize" SizeToContent="WidthAndHeight"
        Opacity="0" Left="-2000" Top="-2000"
        FontFamily="Segoe UI Variable Text, Segoe UI" UseLayoutRounding="True">
  <Grid x:Name="Root">
    <Grid x:Name="Group" RenderTransformOrigin="1,0.75">
      <Grid.RenderTransform><TransformGroup><ScaleTransform x:Name="Zoom" ScaleX="0.86" ScaleY="0.86"/><TranslateTransform x:Name="Slide" X="70"/></TransformGroup></Grid.RenderTransform>
      <Grid.RowDefinitions><RowDefinition Height="70"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>

      <Border x:Name="Card" Grid.Row="1" Margin="14,0,14,16" Width="320" Height="60" CornerRadius="14" Background="$($t.Bg)" BorderBrush="$accent" BorderThickness="$Border" Cursor="Hand">
        <Border.Effect><DropShadowEffect x:Name="Glow" BlurRadius="20" ShadowDepth="2" Direction="270" Opacity="0.35" Color="$accent"/></Border.Effect>
        <Grid>
          <Grid.Clip><RectangleGeometry Rect="0,0,316,56" RadiusX="12" RadiusY="12"/></Grid.Clip>
          <Rectangle Width="64" Height="130" HorizontalAlignment="Left" VerticalAlignment="Center" IsHitTestVisible="False">
            <Rectangle.Fill><LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
              <GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#99FFFFFF" Offset="0.5"/><GradientStop Color="#00FFFFFF" Offset="1"/>
            </LinearGradientBrush></Rectangle.Fill>
            <Rectangle.RenderTransform><TransformGroup><RotateTransform Angle="22"/><TranslateTransform x:Name="SheenMove" X="-120"/></TransformGroup></Rectangle.RenderTransform>
          </Rectangle>
          <Border x:Name="PillBox" CornerRadius="10" Padding="11,6" Margin="12,0" HorizontalAlignment="Left" VerticalAlignment="Center">
            <StackPanel Orientation="Horizontal">
              <Ellipse Width="8" Height="8" Fill="$accent" VerticalAlignment="Center" Margin="0,1,9,0"/>
              <TextBlock FontSize="13.5" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" MaxWidth="270">
                <Run x:Name="Status" Foreground="$($t.Text)" FontWeight="SemiBold"/><Run Text="  ·  " Foreground="$($t.Sub)"/><Run x:Name="Project" Foreground="$($t.Sub)"/><Run Text="  ·  " Foreground="$($t.Sub)"/><Run x:Name="Time" Foreground="$($t.Sub)"/>
              </TextBlock>
            </StackPanel>
          </Border>
        </Grid>
      </Border>

      <Canvas x:Name="Stage" Grid.Row="0" Width="348" Height="70" Visibility="$mascotVis" IsHitTestVisible="False">
        <Ellipse x:Name="Shadow" Width="60" Height="6" Canvas.Top="67" Fill="#000000" Opacity="0" RenderTransformOrigin="0.5,0.5">
          <Ellipse.RenderTransform><TransformGroup><ScaleTransform x:Name="ShadowScale"/><TranslateTransform x:Name="ShadowMove"/></TransformGroup></Ellipse.RenderTransform>
        </Ellipse>
        <Canvas x:Name="Clawd" Width="72" Height="30" Canvas.Top="40" RenderOptions.EdgeMode="Aliased" RenderTransformOrigin="0.5,1">
          <Canvas.RenderTransform><TransformGroup><ScaleTransform x:Name="ClawdScale" ScaleX="0" ScaleY="0"/><TranslateTransform x:Name="ClawdMove"/></TransformGroup></Canvas.RenderTransform>
        </Canvas>
        <!-- Pixel speech bubble with "!" (aliased rects: matches Clawd and is cheap to redraw). -->
        <Canvas x:Name="Bubble" Width="20" Height="24" Canvas.Top="12" RenderOptions.EdgeMode="Aliased" RenderTransformOrigin="0.5,1">
          <Canvas.RenderTransform><TransformGroup><ScaleTransform x:Name="BubbleS" ScaleX="0" ScaleY="0"/><TranslateTransform x:Name="BubbleT"/></TransformGroup></Canvas.RenderTransform>
          <Rectangle Canvas.Left="2" Width="16" Height="20" Fill="$accent"/><Rectangle Canvas.Top="2" Width="20" Height="16" Fill="$accent"/>
          <Rectangle Canvas.Left="2" Canvas.Top="2" Width="16" Height="16" Fill="#FFFFFF"/>
          <Rectangle Canvas.Left="4" Canvas.Top="20" Width="4" Height="2" Fill="$accent"/><Rectangle Canvas.Left="4" Canvas.Top="22" Width="2" Height="2" Fill="$accent"/>
          <Rectangle Canvas.Left="8" Canvas.Top="4" Width="4" Height="7" Fill="$accent"/><Rectangle Canvas.Left="8" Canvas.Top="13" Width="4" Height="3" Fill="$accent"/>
        </Canvas>
        <Path x:Name="Spark0" Data="$sparkPath" Fill="#FFC94D"><Path.RenderTransform><TransformGroup><ScaleTransform x:Name="Spark0S" ScaleX="0" ScaleY="0"/><RotateTransform x:Name="Spark0R"/><TranslateTransform x:Name="Spark0T"/></TransformGroup></Path.RenderTransform></Path>
        <Path x:Name="Spark1" Data="$sparkPath" Fill="#FFFFFF" Stroke="$accent" StrokeThickness="0.6"><Path.RenderTransform><TransformGroup><ScaleTransform x:Name="Spark1S" ScaleX="0" ScaleY="0"/><RotateTransform x:Name="Spark1R"/><TranslateTransform x:Name="Spark1T"/></TransformGroup></Path.RenderTransform></Path>
        <Path x:Name="Spark2" Data="$sparkPath" Fill="$accent"><Path.RenderTransform><TransformGroup><ScaleTransform x:Name="Spark2S" ScaleX="0" ScaleY="0"/><RotateTransform x:Name="Spark2R"/><TranslateTransform x:Name="Spark2T"/></TransformGroup></Path.RenderTransform></Path>
      </Canvas>
    </Grid>
  </Grid>
</Window>
"@
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    # Text goes in through properties, never into the XAML string, so it can't break the markup.
    $w.FindName("Status").Text = $status
    $w.FindName("Project").Text = $project
    $w.FindName("Time").Text = (Get-Date -Format "HH:mm")
    $group = $w.FindName("Group"); $card = $w.FindName("Card")
    $zoom = $w.FindName("Zoom"); $slide = $w.FindName("Slide")
    $n = @{}; foreach ($k in 'ClawdScale', 'ClawdMove', 'ShadowScale', 'ShadowMove', 'Shadow', 'Spark0S', 'Spark0R', 'Spark0T',
                              'Spark1S', 'Spark1R', 'Spark1T', 'Spark2S', 'Spark2R', 'Spark2T', 'Glow', 'SheenMove', 'BubbleS', 'BubbleT') { $n[$k] = $w.FindName($k) }

    # Optional background picture, static and fully clear; the text sits in a frosted pill so it stays readable.
    $bgPath = $cfg.background
    if (-not $bgPath) {
        $bgPath = (Get-ChildItem (Join-Path $env:USERPROFILE ".claude") -File | Where-Object { $_.Name -match '^clawd-popup-bg\.(jpg|jpeg|png|bmp)$' } | Select-Object -First 1).FullName
    }
    if ($bgPath -and (Test-Path $bgPath)) {
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit(); $bmp.CacheOption = 'OnLoad'; $bmp.UriSource = [Uri]$bgPath; $bmp.DecodePixelWidth = 900; $bmp.EndInit()
        $card.Background = New-Object System.Windows.Media.ImageBrush $bmp -Property @{ Stretch = 'UniformToFill' }
        $c = [System.Windows.Media.ColorConverter]::ConvertFromString($t.Bg); $c.A = [byte](255 * $Pill)
        $w.FindName("PillBox").Background = New-Object System.Windows.Media.SolidColorBrush $c
    }

    # ── Clawd, pixel by pixel, from the terminal logo. Grid 18 x 5 cells, each cell 4 x 6 px
    #    (terminal half-blocks are taller than wide):
    #   y0  ...############...      y1 = same row with the two eyes
    #   y2  .################.      arms = the 2-cell stubs on each side
    #   y3  ...############...      (shaded)
    #   y4  ....#.#....#.#....      legs
    $PW = 4; $PH = 6
    $clawd = $w.FindName("Clawd")
    $mkBrush = { param($hex) $b = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($hex)); $b.Freeze(); $b }
    $cBody = & $mkBrush '#D97757'; $cShade = & $mkBrush '#C4673F'; $cLeg = & $mkBrush '#B45A36'; $cEye = & $mkBrush '#1F1E1D'
    $cell = { param($col, $row, $cols, $rows, $brush)
        $r = New-Object System.Windows.Shapes.Rectangle
        $r.Width = $cols * $PW; $r.Height = $rows * $PH; $r.Fill = $brush
        [System.Windows.Controls.Canvas]::SetLeft($r, $col * $PW); [System.Windows.Controls.Canvas]::SetTop($r, $row * $PH)
        [void]$clawd.Children.Add($r); $r }
    [void](& $cell 3 0 12 2 $cBody); [void](& $cell 3 2 12 1 $cBody); [void](& $cell 3 3 12 1 $cShade)
    $eyeL = & $cell 5 1 1 1 $cEye; $eyeR = & $cell 12 1 1 1 $cEye
    $armL = @((& $cell 1 2 1 1 $cBody), (& $cell 2 2 1 1 $cBody)); $armR = @((& $cell 15 2 1 1 $cBody), (& $cell 16 2 1 1 $cBody))
    $legs = @((& $cell 4 4 1 1 $cLeg), (& $cell 6 4 1 1 $cLeg), (& $cell 11 4 1 1 $cLeg), (& $cell 13 4 1 1 $cLeg))
    $put = { param($r, $col, $row) [System.Windows.Controls.Canvas]::SetLeft($r, $col * $PW); [System.Windows.Controls.Canvas]::SetTop($r, $row * $PH) }
    # Arm poses: down = stub beside the belly; up = raised diagonally (\o/).
    $setArms = { param([bool]$upL, [bool]$upR)
        if ($upL) { & $put $armL[0] 1 0; & $put $armL[1] 2 1 } else { & $put $armL[0] 1 2; & $put $armL[1] 2 2 }
        if ($upR) { & $put $armR[0] 16 0; & $put $armR[1] 15 1 } else { & $put $armR[0] 16 2; & $put $armR[1] 15 2 }
    }

    # ── Choreography: a pure function of time tt (seconds), evaluated on every rendered frame. ──
    # PowerShell variable names are case-insensitive: keep every name here distinct ignoring case.
    $PI = [Math]::PI
    $xRight = 288; $xLeft = 58; $xMid = 180                     # Clawd centre x on the stage
    $tDropEnd = 0.55; $tWalkLEnd = 2.85; $tJumpEnd = 3.6; $tWalkREnd = 5.9; $tMidEnd = 1.75
    $STEP = 0.11                                                # pixel-art walk: legs swap every 110 ms
    $waiting = $Event -eq "Notification"
    $sparks = @(@{ dx = -32; dy = -38; d = 0 }, @{ dx = 22; dy = -50; d = 0.1 }, @{ dx = 40; dy = -22; d = 0.2 })
    $smooth = { param($p) $p * $p * (3 - 2 * $p) }
    $update = { param([double]$tt)
        if ($tt -lt 0) { return }
        $x = $xRight; $y = 0; $squash = 1; $look = -1; $walking = $false; $upL = $false; $upR = $false; $k = -1; $bub = 0
        if ($tt -lt $tDropEnd) {
            # Drops in from above, lands with a tiny bounce, arms up on the way down.
            $p = $tt / $tDropEnd
            if ($p -lt 0.7) { $q = $p / 0.7; $y = -56 * (1 - $q * $q); $upL = $true; $upR = $true }
            else { $q = ($p - 0.7) / 0.3; $y = -5 * [Math]::Sin($PI * $q); $squash = 1 - 0.12 * [Math]::Sin($PI * [Math]::Min(1, $q * 2.2)) }
        } elseif ($waiting) {
            # Needs you: walks to the middle, then a 1.4 s beat (hop with arms up, then waves) under a "!" bubble.
            if ($tt -lt $tMidEnd) {
                $p = ($tt - $tDropEnd) / ($tMidEnd - $tDropEnd); $x = $xRight + ($xMid - $xRight) * (& $smooth $p); $walking = $true
            } else {
                $att = $tt - $tMidEnd; $pp = ($att % 1.4); $x = $xMid; $look = 0
                if ($pp -lt 0.36) { $hp = $pp / 0.36; $y = -12 * 4 * $hp * (1 - $hp); $upL = $true; $upR = $true }
                else { $wave = [Math]::Floor(($pp - 0.36) / 0.26) % 2; $upL = $wave -eq 0; $upR = -not $upL }
                $q = [Math]::Min(1, $att / 0.28); $bub = 1 + 2.7 * [Math]::Pow($q - 1, 3) + 1.7 * [Math]::Pow($q - 1, 2)  # easeOutBack
            }
        } elseif ($tt -lt $tWalkLEnd) {
            $p = ($tt - $tDropEnd) / ($tWalkLEnd - $tDropEnd); $x = $xRight + ($xLeft - $xRight) * (& $smooth $p); $walking = $true
        } elseif ($tt -lt $tJumpEnd) {
            # Happy jump at the far end: arms up, sparkles, eyes swing to the new direction at the top.
            $p = ($tt - $tWalkLEnd) / ($tJumpEnd - $tWalkLEnd); $x = $xLeft
            $y = -18 * 4 * $p * (1 - $p); $upL = $true; $upR = $true; $look = if ($p -lt 0.5) { -1 } else { 1 }
            $k = $tt - $tWalkLEnd
            if ($p -gt 0.92) { $squash = 0.9 }
        } elseif ($tt -lt $tWalkREnd) {
            $p = ($tt - $tJumpEnd) / ($tWalkREnd - $tJumpEnd); $x = $xLeft + ($xRight - $xLeft) * (& $smooth $p); $walking = $true; $look = 1
        } else {
            # Idle: looks at you and waves the right arm.
            $look = 0; $wv = $tt - $tWalkREnd; $upR = ($wv -lt 0.9) -and ([Math]::Floor($wv / 0.15) % 2 -eq 0)
        }
        if (-not $waiting -and $tt -ge $tJumpEnd -and $tt -lt $tJumpEnd + 0.9) { $k = $tt - $tWalkLEnd }
        $n.BubbleS.ScaleX = $bub; $n.BubbleS.ScaleY = $bub
        $n.BubbleT.X = [Math]::Round($x + 6); $n.BubbleT.Y = [Math]::Round($y)

        # Walk cycle: alternate leg pairs + 1 px body bob, frame-stepped like real pixel art.
        $frame = [Math]::Floor($tt / $STEP) % 2
        for ($j = 0; $j -lt 4; $j++) { $legs[$j].Visibility = if ($walking -and (($j % 2) -eq $frame)) { 'Hidden' } else { 'Visible' } }
        if ($walking -and $frame -eq 1) { $y -= 1 }
        & $setArms $upL $upR
        $blink = $false; foreach ($bt in 1.5, 4.6, 6.6) { if ($tt -ge $bt -and $tt -lt $bt + 0.13) { $blink = $true } }
        $eyeBrush = if ($blink) { $cBody } else { $cEye }
        $eyeL.Fill = $eyeBrush; $eyeR.Fill = $eyeBrush
        & $put $eyeL (5 + $look) 1; & $put $eyeR (12 + $look) 1

        $pop = [Math]::Min(1, $tt / 0.08)
        $n.ClawdScale.ScaleX = $pop / $squash; $n.ClawdScale.ScaleY = $pop * $squash
        $n.ClawdMove.X = [Math]::Round($x - 36); $n.ClawdMove.Y = [Math]::Round($y)   # whole pixels keep the art crisp
        $hgt = [Math]::Min(1, -$y / 40); $ss = 1 - 0.5 * $hgt
        $n.ShadowScale.ScaleX = $ss; $n.ShadowScale.ScaleY = $ss
        $n.ShadowMove.X = $x - 30; $n.Shadow.Opacity = 0.18 * (1 - 0.6 * $hgt)
        for ($j = 0; $j -lt 3; $j++) {
            $sp = $sparks[$j]; $kj = ($k - 0.2 - $sp.d) / 0.75
            $s = if ($k -ge 0 -and $kj -gt 0 -and $kj -lt 1) { 1.45 * [Math]::Sin($PI * $kj) } else { 0 }
            $n["Spark${j}S"].ScaleX = $s; $n["Spark${j}S"].ScaleY = $s; $n["Spark${j}R"].Angle = 140 * $kj
            $n["Spark${j}T"].X = $xLeft + $sp.dx; $n["Spark${j}T"].Y = 70 + $sp.dy - 8 * $kj
        }
    }

    # Card motion as plain math too, so -Record can replay exactly what the live animations do.
    $backOut = { param($p) $u = 1 - $p; 1 - ($u * $u * $u - $u * 0.45 * [Math]::Sin($PI * $u)) }
    $cardAt = { param([double]$tc)
        $tEnd = $Seconds
        if ($tc -lt $tEnd) {
            $e = & $backOut ([Math]::Min(1, $tc / 0.52))
            $slide.X = 70 * (1 - $e); $zoom.ScaleX = 0.86 + 0.14 * $e; $zoom.ScaleY = $zoom.ScaleX
            $group.Opacity = 1 - [Math]::Pow(1 - [Math]::Min(1, $tc / 0.22), 3)
        } else {
            $p = [Math]::Min(1, ($tc - $tEnd) / 0.26); $e = $p * $p * $p
            $slide.X = 90 * $e; $zoom.ScaleX = 1 - 0.1 * $e; $zoom.ScaleY = $zoom.ScaleX; $group.Opacity = 1 - $e
        }
        $p = [Math]::Max(0, [Math]::Min(1, ($tc - 0.3) / 0.8)); $n.SheenMove.X = -120 + 520 * (1 - [Math]::Cos($PI * $p)) / 2
        $n.Glow.Opacity = if ($tc -lt 0.3) { 0.35 } elseif ($tc -lt 0.65) { 0.35 + 0.6 * ($tc - 0.3) / 0.35 } elseif ($tc -lt 1.5) { 0.95 - 0.55 * ($tc - 0.65) / 0.85 } else { 0.4 }
    }

    $ms = { param($v) [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds($v)) }
    $SX = [System.Windows.Media.ScaleTransform]::ScaleXProperty; $SY = [System.Windows.Media.ScaleTransform]::ScaleYProperty
    $TX = [System.Windows.Media.TranslateTransform]::XProperty;  $OP = [System.Windows.UIElement]::OpacityProperty
    # anim <from> <to> <ms> [easing] [delayMs]: one DoubleAnimation; from = $null animates from the current value.
    $anim = { param($from, $to, $v, $ease, $delay)
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation
        if ($null -ne $from) { $a.From = $from }; $a.To = $to; $a.Duration = & $ms $v
        if ($ease) { $a.EasingFunction = $ease }; if ($delay) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }; $a }
    $closing = $false
    $clock = [Diagnostics.Stopwatch]::new()
    $frames = 0
    $onFrame = [EventHandler]{ $script:frames++; & $update ($clock.Elapsed.TotalSeconds - 0.35) }
    # Exit: slides back out to the right while shrinking and fading (Clawd rides along).
    $close = {
        if ($script:closing) { return }; $script:closing = $true
        $in = New-Object System.Windows.Media.Animation.CubicEase -Property @{ EasingMode = 'EaseIn' }
        $slide.BeginAnimation($TX, (& $anim $null 90 260 $in))
        $zoom.BeginAnimation($SX, (& $anim $null 0.9 260 $in)); $zoom.BeginAnimation($SY, (& $anim $null 0.9 260 $in))
        $fade = & $anim $null 0 240 $in
        $fade.Add_Completed({
            [System.Windows.Media.CompositionTarget]::remove_Rendering($onFrame)
            Add-Content $log ("{0} {1} fps={2:N0}" -f (Get-Date -Format s), $Event, ($script:frames / [Math]::Max(0.1, $clock.Elapsed.TotalSeconds)))
            $w.Close() })
        $group.BeginAnimation($OP, $fade)
    }

    $snap = { param($path, $bg)
        $root = $w.FindName("Root"); $root.Background = $bg; $w.UpdateLayout()
        $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap ([int]$root.ActualWidth * 2), ([int]$root.ActualHeight * 2), 192, 192, ([System.Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($root)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [IO.File]::Create($path); $enc.Save($fs); $fs.Close()
    }

    # Hooks start hidden (STARTF_USESHOWWINDOW = SW_HIDE) and Windows may apply that to the process's FIRST
    # ShowWindow call, i.e. the popup. Spend that first call here, before WPF shows the window.
    $w.Add_SourceInitialized({
        $hw = (New-Object System.Windows.Interop.WindowInteropHelper $w).Handle
        [void][ClawdPopup.Win]::ShowWindow($hw, 0)
    })
    $w.Add_ContentRendered({
        $hw = (New-Object System.Windows.Interop.WindowInteropHelper $w).Handle
        Add-Content $log "$(Get-Date -Format s) $Event shown visible=$([ClawdPopup.Win]::IsWindowVisible($hw)) terminal=$terminal"
        $area = [System.Windows.SystemParameters]::WorkArea
        $w.Left = $area.Right - $w.ActualWidth
        $w.Top = $area.Bottom - $w.ActualHeight
        if ($Preview) {
            $w.Opacity = 1; $slide.X = 0; $zoom.ScaleX = 1; $zoom.ScaleY = 1
            & $update $PreviewT; & $snap $Preview ([System.Windows.Media.Brushes]::Gray); $w.Close(); return
        }
        if ($Record) {
            # Offscreen-quality frames for README GIFs: soft backdrop, 30 fps, entrance to exit.
            $w.Opacity = 1; [void](New-Item -ItemType Directory -Force $Record)
            $bd = New-Object System.Windows.Media.LinearGradientBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#EDE6DA')), ([System.Windows.Media.ColorConverter]::ConvertFromString('#D9D2E6')), 20
            $total = [int](($Seconds + 0.4) * 30)
            for ($fi = 0; $fi -lt $total; $fi++) {
                $tc = $fi / 30; & $cardAt $tc; if ($Mascot) { & $update ($tc - 0.35) }
                & $snap (Join-Path $Record ("f{0:D4}.png" -f $fi)) $bd
            }
            $w.Close(); return
        }
        if ($cfg.sound -and (Test-Path $wav)) { (New-Object System.Media.SoundPlayer $wav).Play() }
        # Entrance: slides in from the right edge, grows with a small overshoot ("pop"), fades in.
        $w.Opacity = 1
        $back = New-Object System.Windows.Media.Animation.BackEase -Property @{ EasingMode = 'EaseOut'; Amplitude = 0.45 }
        $out = New-Object System.Windows.Media.Animation.CubicEase -Property @{ EasingMode = 'EaseOut' }
        $inOut = New-Object System.Windows.Media.Animation.SineEase -Property @{ EasingMode = 'EaseInOut' }
        $group.BeginAnimation($OP, (& $anim 0 1 220 $out))
        $slide.BeginAnimation($TX, (& $anim 70 0 520 $back))
        $zoom.BeginAnimation($SX, (& $anim 0.86 1 520 $back)); $zoom.BeginAnimation($SY, (& $anim 0.86 1 520 $back))
        # Sheen sweeps across once; the accent glow pulses with it.
        $n.SheenMove.BeginAnimation($TX, (& $anim -120 400 800 $inOut 300))
        $glow = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
        $glow.KeyFrames.Add((New-Object System.Windows.Media.Animation.LinearDoubleKeyFrame 0.35, ([TimeSpan]::FromMilliseconds(300))))
        $glow.KeyFrames.Add((New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame 0.95, ([TimeSpan]::FromMilliseconds(650)), $out))
        $glow.KeyFrames.Add((New-Object System.Windows.Media.Animation.EasingDoubleKeyFrame 0.4, ([TimeSpan]::FromMilliseconds(1500)), $inOut))
        $n.Glow.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, $glow)
        $n.Glow.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::BlurRadiusProperty, (& $anim 34 20 1200 $out 400))
        if ($Mascot) { $clock.Start(); [System.Windows.Media.CompositionTarget]::add_Rendering($onFrame) }
        # One 200 ms ticker decides when to leave: a newer popup took over (pid file changed), or time is up and
        # the mouse isn't resting on the card. $timer itself is gone by tick time, so the tick uses its sender.
        Set-Content $pidFile $PID
        $script:life = [Diagnostics.Stopwatch]::StartNew(); $script:deadline = $Seconds
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(200)
        $timer.Add_Tick({ param($s)
            $replaced = (Get-Content $pidFile -ErrorAction SilentlyContinue) -ne "$PID"
            if ($replaced -or (-not $script:hover -and $script:life.Elapsed.TotalSeconds -ge $script:deadline)) { $s.Stop(); & $close }
        })
        $timer.Start()
    })
    # Hover: the popup stays while the mouse rests on it (and glows a bit), then leaves 1.5 s after the mouse does.
    $card.Add_MouseEnter({
        $script:hover = $true
        $n.Glow.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, (& $anim $null 0.8 180))
    })
    $card.Add_MouseLeave({
        $script:hover = $false
        if ($script:life) { $script:deadline = [Math]::Max($script:deadline, $script:life.Elapsed.TotalSeconds + 1.5) }
        $n.Glow.BeginAnimation([System.Windows.Media.Effects.DropShadowEffect]::OpacityProperty, (& $anim $null 0.4 300))
    })
    # Click = jump to the Claude session's window. The click makes this popup foreground, which is what lets
    # SetForegroundWindow hand focus over. Windows Terminal: brings the right window, not a specific tab.
    $card.Add_MouseLeftButtonUp({
        if ($terminal -ne [IntPtr]::Zero) {
            if ([ClawdPopup.Win]::IsIconic($terminal)) { [void][ClawdPopup.Win]::ShowWindow($terminal, 9) }  # SW_RESTORE
            [void][ClawdPopup.Win]::SetForegroundWindow($terminal)
        }
        & $close
    })

    $app = New-Object System.Windows.Application
    $app.ShutdownMode = 'OnMainWindowClose'
    [void]$app.Run($w)
} catch {
    Add-Content $log "$(Get-Date -Format s) $Event ERROR $($_.Exception.Message) @ line $($_.InvocationInfo.ScriptLineNumber)"
    [System.Media.SystemSounds]::Asterisk.Play()
}
exit 0
