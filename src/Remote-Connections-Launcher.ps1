<#
.SYNOPSIS
    Remote Connections Launcher - Your Remote Desktop, VNC, SSH and WinSCP connections in one list.

.DESCRIPTION
    PowerShell/WPF tool for opening your Remote Desktop, VNC, SSH and WinSCP connections from one list.

    Keeps your remote connections in one list and opens each with the right program: Remote
    Desktop Connection, a VNC viewer, SSH (in Windows Terminal) or WinSCP. Shows which computers
    are on, wakes them with Wake-on-LAN, and brings in the connections WinSCP and Remote Desktop
    already know about. No passwords are kept.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Remote Connections Launcher v<version>\" release folders, their zips and
                                        "Remote Connections Launcher.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\Remote Connections Launcher

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Remote Connections Launcher v<version>".
$script:AppName     = 'Remote Connections Launcher'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for opening your Remote Desktop, VNC, SSH and WinSCP connections from one list'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Remote-Connections-Launcher'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Remote-Connections-Launcher'   # taskbar ID; the shortcut made by New-RemoteConnectionsLauncherShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Remote Connections Launcher v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own, so data kept there would be left behind by the next
       version). RCL_DATA_DIR overrides it (for tests). #>
    if ($env:RCL_DATA_DIR) { return $env:RCL_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:ItemsPath    = Join-Path $script:DataDir 'connections.json'
$script:BackupsDir   = Join-Path $script:DataDir 'Backups'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.IO.Compression, System.IO.Compression.FileSystem

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look         = 'Light'      # Light, Dark or System
        VncViewer    = ''           # empty: the first VNC viewer found
        WinScpPath   = ''           # empty: where WinSCP is installed
        SshIn        = 'Terminal'   # Terminal (Windows Terminal, when it's there) or Console
        CheckOnStart = '1'          # knock on each computer's port when the app opens
        Sort         = 'Name'       # Name, Used, Recent or Group
        Window   = ''         # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows), used from the next start.
#  The colour is fixed: it's chosen when the app is built, not in Settings.
#  The light and dark shades are worked out from it. (RCL_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # deliberate: the Windows light/dark setting cannot be read, so the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#6A4C93'   # Plum, picked by Jason 2026-12-14
if ($env:RCL_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:RCL_PREVIEW_ACCENT }
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#121418' 0.45); Hover = (Get-Mix $script:AccentColour '#121418' 0.22); Band = (Get-Mix $script:AccentColour '#121418' 0.16) }
} else {
    @{ Accent = $script:AccentColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.16); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.07); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#868C99'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('RclDwm' -as [type])) { Add-Type -Namespace '' -Name 'RclDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][RclDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Remote-Connections-Launcher.ico'

# The little x inside a type-in box empties it (any TextBox using the ClearBox style).
[Windows.EventManager]::RegisterClassHandler([Windows.Controls.TextBox], [Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [Windows.Controls.Button] -and $e.OriginalSource.Name -eq 'ClearX') { $s.Clear(); [void]$s.Focus(); $e.Handled = $true }
    })

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes (ClearBox has
# its own clear button), tick boxes, round choice buttons, drop-down lists, list rows, menus and the calendar.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ClearBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Height" Value="32"/><Setter Property="Padding" Value="8,0,30,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <Grid>
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
            <Button x:Name="ClearX" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Top"
                    Margin="0,4,4,0" Width="22" Height="22" Padding="0" Cursor="Hand" ToolTip="Clear" Focusable="False">
              <Button.Template><ControlTemplate TargetType="Button">
                <Border x:Name="C" Background="Transparent" CornerRadius="4"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
                <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="C" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
              </ControlTemplate></Button.Template>
            </Button>
          </Grid>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="Text" Value=""><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsReadOnly" Value="True"><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/><Setter TargetName="ClearX" Property="Visibility" Value="Collapsed"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Accent}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style x:Key="MiniList" TargetType="ListBox">
      <Setter Property="BorderThickness" Value="1"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="Background" Value="{Field}"/><Setter Property="Padding" Value="3"/>
      <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Disabled"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBox">
        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" Padding="{TemplateBinding Padding}">
          <ScrollViewer Focusable="False" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
        </Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Remote-Connections-Launcher.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Connections and settings: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Remote Connections Launcher keeps all your Remote Desktop, VNC, SSH and WinSCP connections in one list, and opens each one with the right program in one go. A dot on each one shows whether the computer is on, and Wake it can switch on a computer that's set up for Wake-on-LAN.
## Adding a connection
Add connection (or Ctrl+N) opens a form: a name for it, how to connect (Remote Desktop, VNC, SSH or WinSCP), the computer's name or IP address, and the user name. When the list is empty, Add a connection does the same as Add connection.
- Leave the port empty for the usual one (3389 for Remote Desktop, 5900 for VNC, 22 for SSH and SFTP).
- A group (such as Home or Work) lets you show one group at a time. Tick Favourite (always at the top) to keep it at the top of the list.
- For Remote Desktop you can choose full screen or a window size, and whether to use all your monitors.
- For WinSCP you choose the type (SFTP, SCP, FTP, FTPS or WebDAV) and a folder to open; or type the name of a site you've saved in WinSCP, and WinSCP opens it with all its own settings.
- Add a copy makes a new connection from the one you've picked, so the same computer can be on the list with Remote Desktop and WinSCP, say.
## Bringing them in
Bring in adds connections this PC already knows about: the sites saved in WinSCP, the computers Remote Desktop Connection has connected to, or .rdp files. You tick the ones to add, then press Add ticked; ones already on the list can't be ticked. Nothing is changed in WinSCP or Remote Desktop.
## Passwords
No passwords are kept here. Remote Desktop, WinSCP, SSH and your VNC viewer ask for them, or remember them, as they always do.

=== Connecting
## Opening one
Double-click a connection, press Enter, or pick it and press Open.
- Remote Desktop uses Windows' own Remote Desktop Connection.
- SSH opens in Windows Terminal when it's there (Settings can give it a window of its own).
- VNC uses the first viewer found: TightVNC, RealVNC, TigerVNC or UltraVNC; Settings can choose another.
- WinSCP needs WinSCP installed (winscp.net).
## Is it on?
When the app opens, and when you press Check who's on (or F5), it knocks quickly on each computer's port. A green dot means it answered; a grey one means it didn't (it may be off, asleep, or not let that program in). Settings can turn off the check at start.
## Wake it
Put a computer's network card address (such as 00-11-22-33-44-55) in its details and Wake it sends the Wake-on-LAN call to switch it on. The computer has to have Wake-on-LAN turned on, and be on the same network. The app looks again after 30 and 90 seconds to see if it's on.
## The list
- The tabs show every connection, or just one kind.
- Favourites are always at the top; Sort puts the rest by name, most used, last opened or group.
- Find shows only the connections with all the words you type; Clear empties it.
- Copy address copies the picked connection's address (such as you@server or you@server:2222) so you can paste it somewhere else.

=== More
## Export and backup
Backup saves the list as a spreadsheet that opens in Excel, or saves everything in one zip, and Restore puts a backup back, saving what you had first.
## Where your list is kept
Everything is kept on this PC in %APPDATA%\Remote Connections Launcher: connections.json, settings.json, the .rdp files it makes for Remote Desktop and the Backups folder. About shows the full path.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region DATA
# ---------------------------------------------------------------------------
#  The list: connections.json in the data folder. No passwords are kept:
#  Remote Desktop, WinSCP, SSH and the VNC viewer ask for (or remember) their own.
# ---------------------------------------------------------------------------
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:UK = [Globalization.CultureInfo]::GetCultureInfo('en-GB')
$script:Items = New-Object 'System.Collections.Generic.List[object]'
$script:Kinds = [ordered]@{ RDP = 'Remote Desktop'; VNC = 'VNC'; SSH = 'SSH'; WinSCP = 'WinSCP' }
$script:KindGlyphs = @{ RDP = [char]0xE7F4; VNC = [char]0xE7F8; SSH = [char]0xE756; WinSCP = [char]0xE8B7 }
$script:DefaultPorts = @{ RDP = 3389; VNC = 5900; SSH = 22; WinSCP = 22 }
$script:Protocols = [ordered]@{ sftp = 'SFTP'; scp = 'SCP'; ftp = 'FTP'; ftps = 'FTPS'; webdav = 'WebDAV' }
$script:ProtocolPorts = @{ sftp = 22; scp = 22; ftp = 21; ftps = 990; webdav = 80 }
$script:Screens = [ordered]@{ Full = 'Full screen'; '1920x1080' = '1920 x 1080 window'; '1600x900' = '1600 x 900 window'; '1280x720' = '1280 x 720 window' }

function New-Id { return [guid]::NewGuid().ToString('N') }
function Get-Plural([int]$N, [string]$Word) { if ($N -eq 1) { return "1 $Word" } else { return "$N $($Word)s" } }

function ConvertTo-Item($o) {
    <# A connection from connections.json (or a fresh one), with every field present. #>
    $kind = if ($script:Kinds.Contains("$($o.Kind)")) { [string]$o.Kind } else { 'RDP' }
    $proto = if ($script:Protocols.Contains("$($o.Protocol)")) { [string]$o.Protocol } else { 'sftp' }
    return [pscustomobject][ordered]@{
        Id = if ($o.Id) { [string]$o.Id } else { New-Id }
        Name = [string]$o.Name; Kind = $kind; Host = ([string]$o.Host).Trim()
        Port = if ("$($o.Port)" -match '^\d{1,5}$' -and [int]$o.Port -ge 1 -and [int]$o.Port -le 65535) { [string]$o.Port } else { '' }
        User = [string]$o.User; Group = [string]$o.Group
        Protocol = $proto
        Folder = [string]$o.Folder                     # WinSCP: the folder to open on the other computer
        Site = [string]$o.Site                         # WinSCP: a site saved in WinSCP, opened by its name (keeps its own settings)
        Screen = if ($script:Screens.Contains("$($o.Screen)")) { [string]$o.Screen } else { 'Full' }
        AllScreens = [bool]$o.AllScreens               # Remote Desktop: use every monitor
        Mac = [string]$o.Mac                           # for Wake it
        Notes = [string]$o.Notes
        Favourite = [bool]$o.Favourite
        LastUsed = [string]$o.LastUsed
        Uses = [int]("0$($o.Uses)" -replace '\D', '')
    }
}

function Read-Items {
    $script:Items.Clear()
    if (-not (Test-Path -LiteralPath $script:ItemsPath)) { return }
    $raw = Get-Content -LiteralPath $script:ItemsPath -Raw -Encoding UTF8
    if (-not "$raw".Trim()) { return }
    foreach ($o in @($raw | ConvertFrom-Json)) { foreach ($x in @($o)) { if ($x.Host) { $script:Items.Add((ConvertTo-Item $x)) } } }
}

function Save-Items {
    $json = if ($script:Items.Count) { ConvertTo-Json -InputObject $script:Items.ToArray() -Depth 6 } else { '[]' }
    $tmp = "$script:ItemsPath.tmp"
    [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding $false))
    if (Test-Path -LiteralPath $script:ItemsPath) { [IO.File]::Replace($tmp, $script:ItemsPath, [NullString]::Value) } else { [IO.File]::Move($tmp, $script:ItemsPath) }
}

function Get-Port($Item) {
    if ($Item.Port) { return [int]$Item.Port }
    if ($Item.Kind -eq 'WinSCP') { return $script:ProtocolPorts[$Item.Protocol] }
    return $script:DefaultPorts[$Item.Kind]
}
function Get-DisplayName($Item) { if ($Item.Name) { return $Item.Name } else { return $Item.Host } }
function Get-Address($Item) {
    <# user@host:port, leaving out the port when it's the usual one. #>
    $h = if ($Item.Host -match ':' -and $Item.Host -notmatch '^\[') { "[$($Item.Host)]" } else { $Item.Host }   # IPv6
    $a = if ($Item.User) { "$($Item.User)@$h" } else { $h }
    $usual = if ($Item.Kind -eq 'WinSCP') { $script:ProtocolPorts[$Item.Protocol] } else { $script:DefaultPorts[$Item.Kind] }
    if ($Item.Port -and [int]$Item.Port -ne $usual) { $a += ":$($Item.Port)" }
    return $a
}
function Get-KindText($Item) {
    if ($Item.Kind -eq 'WinSCP') { return "WinSCP ($($script:Protocols[$Item.Protocol]))" }
    return $script:Kinds[$Item.Kind]
}

function Test-HostText([string]$Text) {
    <# A computer name, a web address or an IP address: letters, digits, dots, dashes, underscores and colons, no spaces. #>
    return ("$Text".Trim() -match '^[\w.\-:\[\]%]+$')
}
function ConvertTo-Mac([string]$Text) {
    <# 'aa-bb-cc-dd-ee-ff', 'AABBCCDDEEFF' or 'aa:bb:...' -> 'AA-BB-CC-DD-EE-FF', '' when empty, $null when it isn't one. #>
    $t = ("$Text" -replace '[\s:\-.]', '').ToUpperInvariant()
    if (-not $t) { return '' }
    if ($t -notmatch '^[0-9A-F]{12}$') { return $null }
    return (($t -split '(..)' | Where-Object { $_ }) -join '-')
}

function Get-UsedValue([string]$Field) {
    return @($script:Items | ForEach-Object { $_.$Field } | Where-Object { $_ -and "$_".Trim() } | ForEach-Object { "$_".Trim() } | Sort-Object -Unique)
}

function New-MenuResource([Windows.FrameworkElement]$Anchor) {
    $rd = New-Object Windows.ResourceDictionary
    $win = [Windows.Window]::GetWindow($Anchor)
    if ($win) { $rd.MergedDictionaries.Add($win.Resources) }
    return $rd
}
function Show-ValueMenu {
    <# A drop-down of earlier values under a small arrow button; picking one fills the box. #>
    param([Windows.Controls.Button]$Button, [Windows.Controls.TextBox]$Box, [string[]]$Values, [string]$Empty)
    $menu = New-Object Windows.Controls.ContextMenu
    $menu.Resources = New-MenuResource $Button
    if (-not $Values.Count) { $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $Empty; $mi.IsEnabled = $false; [void]$menu.Items.Add($mi) }
    foreach ($v in $Values) {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $v; $mi.Tag = $Box
        $mi.Add_Click({ $this.Tag.Text = [string]$this.Header; $this.Tag.Focus() | Out-Null; $this.Tag.CaretIndex = $this.Tag.Text.Length })
        [void]$menu.Items.Add($mi)
    }
    $menu.PlacementTarget = $Box; $menu.Placement = 'Bottom'; $menu.MinWidth = $Box.ActualWidth
    $menu.IsOpen = $true
}

# ---------------------------------------------------------------------------
#  The programs that open the connections
# ---------------------------------------------------------------------------
$script:VncViewers = @(
    @{ Name = 'TightVNC Viewer'; Paths = @('TightVNC\tvnviewer.exe'); Style = 'Plain' },
    @{ Name = 'RealVNC Viewer'; Paths = @('RealVNC\VNC Viewer\vncviewer.exe'); Style = 'Plain' },
    @{ Name = 'TigerVNC Viewer'; Paths = @('TigerVNC\vncviewer.exe', 'TigerVNC Viewer\vncviewer.exe'); Style = 'Plain' },
    @{ Name = 'UltraVNC Viewer'; Paths = @('uvnc bvba\UltraVNC\vncviewer.exe', 'UltraVNC\vncviewer.exe'); Style = 'Connect' }
)
function Get-ProgramFolders {
    if ($env:RCL_PROGRAMS_DIR) { return @($env:RCL_PROGRAMS_DIR) }   # tests: stand-in programs
    return @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}, (Join-Path $env:LOCALAPPDATA 'Programs')) | Where-Object { $_ } | Select-Object -Unique)
}
function Find-Vnc {
    <# The VNC viewer: the one set in Settings, else the first one found. @{ Name; Path; Style } or $null. #>
    $set = "$($script:Settings.VncViewer)"
    if ($set -and (Test-Path -LiteralPath $set)) {
        $style = if ((Split-Path -Parent $set) -match 'ultra|uvnc') { 'Connect' } else { 'Plain' }
        return @{ Name = [IO.Path]::GetFileNameWithoutExtension($set); Path = $set; Style = $style }
    }
    foreach ($v in $script:VncViewers) {
        foreach ($root in Get-ProgramFolders) { foreach ($p in $v.Paths) { $f = Join-Path $root $p; if (Test-Path -LiteralPath $f) { return @{ Name = $v.Name; Path = $f; Style = $v.Style } } } }
    }
    return $null
}
function Find-WinScp {
    $set = "$($script:Settings.WinScpPath)"
    if ($set -and (Test-Path -LiteralPath $set)) { return $set }
    foreach ($root in Get-ProgramFolders) { $f = Join-Path $root 'WinSCP\WinSCP.exe'; if (Test-Path -LiteralPath $f) { return $f } }
    if (-not $env:RCL_PROGRAMS_DIR) {
        foreach ($k in 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\winscp3_is1', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\winscp3_is1', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\winscp3_is1') {
            try { $d = (Get-ItemProperty -LiteralPath $k -ErrorAction Stop).InstallLocation; if ($d -and (Test-Path -LiteralPath (Join-Path $d 'WinSCP.exe'))) { return (Join-Path $d 'WinSCP.exe') } } catch { Write-Verbose 'not here' }
        }
    }
    return $null
}
function Find-Ssh {
    if ($env:RCL_PROGRAMS_DIR) { $f = Join-Path $env:RCL_PROGRAMS_DIR 'ssh.exe'; if (Test-Path -LiteralPath $f) { return $f } else { return $null } }
    $f = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    if (Test-Path -LiteralPath $f) { return $f }
    $c = Get-Command ssh.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    return $null
}
function Find-Terminal {
    <# Windows Terminal, when it's there (SSH opens in a tab of it); else $null and SSH gets its own console window. #>
    if ($env:RCL_PROGRAMS_DIR) { $f = Join-Path $env:RCL_PROGRAMS_DIR 'wt.exe'; if (Test-Path -LiteralPath $f) { return $f } else { return $null } }
    if ($script:Settings.SshIn -eq 'Console') { return $null }
    $f = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\wt.exe'
    if (Test-Path -LiteralPath $f) { return $f }
    return $null
}

function Get-RdpFileText($Item) {
    <# A .rdp file for this connection: the computer, the user name, the screen size and the monitors. #>
    $lines = New-Object System.Collections.ArrayList
    $addr = if ($Item.Port -and [int]$Item.Port -ne 3389) { "$($Item.Host):$($Item.Port)" } else { $Item.Host }
    [void]$lines.Add("full address:s:$addr")
    if ($Item.User) { [void]$lines.Add("username:s:$($Item.User)") }
    if ($Item.Screen -eq 'Full') { [void]$lines.Add('screen mode id:i:2') }
    else {
        $wh = $Item.Screen -split 'x'
        [void]$lines.Add('screen mode id:i:1'); [void]$lines.Add("desktopwidth:i:$($wh[0])"); [void]$lines.Add("desktopheight:i:$($wh[1])")
    }
    [void]$lines.Add("use multimon:i:$(if ($Item.AllScreens) { 1 } else { 0 })")
    [void]$lines.Add('prompt for credentials:i:0')
    [void]$lines.Add('authentication level:i:2')
    return ($lines -join "`r`n") + "`r`n"
}

function Get-LaunchCommand($Item) {
    <# What opens the connection: @{ File; Args; What } or @{ Problem } when the program isn't there. #>
    switch ($Item.Kind) {
        'RDP' {
            $dir = Join-Path $script:DataDir 'Remote Desktop'
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            $rdp = Join-Path $dir "$($Item.Id).rdp"
            [IO.File]::WriteAllText($rdp, (Get-RdpFileText $Item), (New-Object Text.UnicodeEncoding $false, $true))
            $mstsc = if ($env:RCL_PROGRAMS_DIR) { Join-Path $env:RCL_PROGRAMS_DIR 'mstsc.exe' } else { Join-Path $env:SystemRoot 'System32\mstsc.exe' }
            if (-not (Test-Path -LiteralPath $mstsc)) { return @{ Problem = "Remote Desktop Connection (mstsc.exe) isn't on this PC." } }
            return @{ File = $mstsc; Args = "`"$rdp`""; What = 'Remote Desktop' }
        }
        'VNC' {
            $v = Find-Vnc
            if (-not $v) { return @{ Problem = "No VNC viewer was found. Install one (TightVNC, RealVNC, TigerVNC or UltraVNC), or choose yours in Settings." } }
            $target = "$($Item.Host)::$(Get-Port $Item)"
            $a = if ($v.Style -eq 'Connect') { "-connect $target" } else { $target }
            return @{ File = $v.Path; Args = $a; What = $v.Name }
        }
        'SSH' {
            $ssh = Find-Ssh
            if (-not $ssh) { return @{ Problem = "SSH isn't on this PC. Add it in Windows Settings > System > Optional features > OpenSSH Client." } }
            $target = if ($Item.User) { "$($Item.User)@$($Item.Host)" } else { $Item.Host }
            $sa = "$target -p $(Get-Port $Item)"
            $wt = Find-Terminal
            if ($wt) { return @{ File = $wt; Args = "new-tab --title `"$((Get-DisplayName $Item) -replace '"', '')`" `"$ssh`" $sa"; What = 'Windows Terminal' } }
            return @{ File = $ssh; Args = $sa; What = 'SSH' }
        }
        'WinSCP' {
            $exe = Find-WinScp
            if (-not $exe) { return @{ Problem = "WinSCP wasn't found. Install it from winscp.net, or choose WinSCP.exe in Settings." } }
            if ($Item.Site) { return @{ File = $exe; Args = "`"$($Item.Site)`""; What = 'WinSCP' } }
            $u = if ($Item.User) { [Uri]::EscapeDataString($Item.User) + '@' } else { '' }
            $h = if ($Item.Host -match ':' -and $Item.Host -notmatch '^\[') { "[$($Item.Host)]" } else { $Item.Host }
            $f = "$($Item.Folder)".Trim().Replace('\', '/')
            if ($f -and -not $f.StartsWith('/')) { $f = "/$f" }
            if ($f -and -not $f.EndsWith('/')) { $f += '/' }
            if (-not $f) { $f = '/' }
            $f = (($f -split '/') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
            $scheme = if ($Item.Protocol -eq 'webdav') { 'dav' } else { $Item.Protocol }
            return @{ File = $exe; Args = "`"$($scheme)://$u$($h):$(Get-Port $Item)$f`""; What = 'WinSCP' }
        }
    }
}

function Start-Connection($Item) {
    $c = Get-LaunchCommand $Item
    if ($c.Problem) { Set-Status $c.Problem 'Bad'; return $false }
    if ($env:RCL_LAUNCH_LOG) { Add-Content -LiteralPath $env:RCL_LAUNCH_LOG -Value "$($c.File) $($c.Args)" -Encoding UTF8 }   # tests: note it, don't start anything
    else { Start-Process -FilePath $c.File -ArgumentList $c.Args }
    $Item.LastUsed = (Get-Date).ToString('yyyy-MM-dd HH:mm', $script:Inv)
    $Item.Uses++
    Save-Items
    Write-AppLog "Opened $(Get-DisplayName $Item) with $($c.What)"
    Set-Status "Opening $(Get-DisplayName $Item) with $($c.What)..." 'Good'
    return $true
}

function Send-WakeUp([string]$Mac) {
    <# Wake-on-LAN: the magic packet (6 x FF, then the address 16 times) to the whole network, on ports 9 and 7. #>
    $bytes = [byte[]]@($Mac -split '-' | ForEach-Object { [Convert]::ToByte($_, 16) })
    $packet = [byte[]](@(0xFF) * 6 + (@($bytes) * 16))
    $udp = New-Object Net.Sockets.UdpClient
    try {
        $udp.EnableBroadcast = $true
        foreach ($port in 9, 7) { [void]$udp.Send($packet, $packet.Length, (New-Object Net.IPEndPoint ([Net.IPAddress]::Broadcast), $port)) }
    } finally { $udp.Close() }
}

# ---------------------------------------------------------------------------
#  Is it on? A quick knock on each connection's port, in the background
# ---------------------------------------------------------------------------
$script:Online = @{}     # Id -> 'On', 'Off' or 'Checking'
$script:CheckJobs = New-Object System.Collections.ArrayList
$script:CheckPool = $null
$script:KnockScript = {
    param($HostName, $Port, $Ms)
    $c = New-Object Net.Sockets.TcpClient
    try {
        $t = $c.ConnectAsync($HostName, [int]$Port)
        if ($t.Wait([int]$Ms) -and $c.Connected) { return 'On' } else { return 'Off' }
    } catch { return 'Off' } finally { $c.Close() }  # deliberate: runs in a background runspace (no log there); no answer means Off
}
function Start-OnlineCheck {
    <# Checks every connection (or the ones given) at once; the list updates as the answers come. #>
    param([object[]]$Only)
    if (-not $script:CheckPool) { $script:CheckPool = [RunspaceFactory]::CreateRunspacePool(1, 16); $script:CheckPool.Open() }
    $list = if ($Only) { $Only } else { $script:Items.ToArray() }
    foreach ($i in $list) {
        if (@($script:CheckJobs | Where-Object { $_.Id -eq $i.Id }).Count) { continue }
        $script:Online[$i.Id] = 'Checking'
        $ps = [PowerShell]::Create(); $ps.RunspacePool = $script:CheckPool
        [void]$ps.AddScript($script:KnockScript).AddArgument($i.Host).AddArgument((Get-Port $i)).AddArgument(1500)
        [void]$script:CheckJobs.Add([pscustomobject]@{ Id = $i.Id; PS = $ps; Handle = $ps.BeginInvoke() })
    }
    if ($script:CheckTimer -and $script:CheckJobs.Count) { $script:CheckTimer.Start() }
}
function Receive-OnlineCheck {
    <# Collects finished knocks (from a timer). #>
    $done = @($script:CheckJobs | Where-Object { $_.Handle.IsCompleted })
    foreach ($j in $done) {
        $r = 'Off'
        try { $o = $j.PS.EndInvoke($j.Handle); if (@($o).Count) { $r = [string]@($o)[-1] } } catch { $r = 'Off' }  # deliberate: a check that failed counts as Off; this runs from a timer
        $j.PS.Dispose()
        $script:Online[$j.Id] = $r
        $script:CheckJobs.Remove($j)
    }
    if ($done.Count) { Update-OnlineDots }
    if (-not $script:CheckJobs.Count) { $script:CheckTimer.Stop() }
}
#endregion DATA

#region IMPORT
# ---------------------------------------------------------------------------
#  Bring in connections this PC already knows: WinSCP's saved sites, the computers
#  Remote Desktop has connected to, and .rdp files. Nothing is changed in those places.
# ---------------------------------------------------------------------------
function Get-RegRoot {
    <# HKCU:\Software (RCL_REG_ROOT points it at a made-up key, for tests). #>
    if ($env:RCL_REG_ROOT) { return $env:RCL_REG_ROOT }
    return 'HKCU:\Software'
}

function ConvertFrom-WinScpSite([string]$Name, $Values) {
    <# One WinSCP site (its name as WinSCP stores it, and its values) as a connection, or $null. #>
    $real = [Uri]::UnescapeDataString($Name)
    if ($real -eq 'Default Settings' -or -not $Values.HostName) { return $null }
    $proto = switch ([int]("0$($Values.FSProtocol)")) { 0 { 'scp' } 5 { if ([int]("0$($Values.Ftps)") -gt 0) { 'ftps' } else { 'ftp' } } 6 { 'webdav' } default { 'sftp' } }
    if ("$($Values.FSProtocol)" -eq '') { $proto = 'sftp' }
    $port = if ("$($Values.PortNumber)" -match '^\d+$' -and [int]$Values.PortNumber -ne $script:ProtocolPorts[$proto]) { [string]$Values.PortNumber } else { '' }
    $parts = $real -split '/'
    return ConvertTo-Item ([pscustomobject]@{
            Name = $parts[-1]; Kind = 'WinSCP'; Host = [string]$Values.HostName; Port = $port; User = [string]$Values.UserName
            Protocol = $proto; Folder = [string]$Values.RemoteDirectory; Site = $real
            Group = if ($parts.Count -gt 1) { ($parts[0..($parts.Count - 2)] -join ' / ') } else { '' } })
}

function Get-WinScpSites {
    <# WinSCP's saved sites: from the registry, and from WinSCP.ini when WinSCP keeps them in a file. #>
    $found = New-Object System.Collections.ArrayList
    $key = Join-Path (Get-RegRoot) 'Martin Prikryl\WinSCP 2\Sessions'
    if (Test-Path -LiteralPath $key) {
        foreach ($k in Get-ChildItem -LiteralPath $key) {
            $c = ConvertFrom-WinScpSite $k.PSChildName (Get-ItemProperty -LiteralPath $k.PSPath)
            if ($c) { [void]$found.Add($c) }
        }
    }
    $inis = @()
    if ($env:RCL_WINSCP_INI) { $inis = @($env:RCL_WINSCP_INI) }
    else {
        $exe = Find-WinScp
        if ($exe) { $inis += Join-Path (Split-Path -Parent $exe) 'WinSCP.ini' }
        $inis += Join-Path $env:APPDATA 'WinSCP.ini'
    }
    foreach ($ini in ($inis | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $ini)) { continue }
        $name = $null; $vals = @{}
        $flush = { if ($name) { $c = ConvertFrom-WinScpSite $name ([pscustomobject]$vals); if ($c) { [void]$found.Add($c) } } }
        foreach ($line in [IO.File]::ReadAllLines($ini)) {
            if ($line -match '^\s*\[(.+)\]\s*$') {
                & $flush
                $name = if ($Matches[1] -match '^Sessions\\(.+)$') { $Matches[1] } else { $null }
                $vals = @{}
            } elseif ($name -and $line -match '^\s*([^=]+?)\s*=(.*)$') { $vals[$Matches[1]] = $Matches[2].Trim() }
        }
        & $flush
    }
    return , $found
}

function Get-RdpRecent {
    <# The computers Remote Desktop Connection has connected to (with the user name it remembers). #>
    $found = New-Object System.Collections.ArrayList
    $key = Join-Path (Get-RegRoot) 'Microsoft\Terminal Server Client\Servers'
    if (Test-Path -LiteralPath $key) {
        foreach ($k in Get-ChildItem -LiteralPath $key) {
            $h = $k.PSChildName; $port = ''
            if ($h -match '^(.+):(\d+)$' -and $h -notmatch '::') { $h = $Matches[1]; $port = $Matches[2] }
            $u = (Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue).UsernameHint
            [void]$found.Add((ConvertTo-Item ([pscustomobject]@{ Name = $h; Kind = 'RDP'; Host = $h; Port = $port; User = [string]$u })))
        }
    }
    return , $found
}

function ConvertFrom-RdpFile([string]$Path) {
    <# A .rdp file as a connection, or $null when it has no computer in it. #>
    $v = @{}
    foreach ($line in [IO.File]::ReadAllLines($Path)) { if ($line -match '^\s*([^:]+):[is]:(.*)$') { $v[$Matches[1].Trim().ToLowerInvariant()] = $Matches[2].Trim() } }
    $addr = "$($v['full address'])"
    if (-not $addr) { return $null }
    $h = $addr; $port = ''
    if ($addr -match '^(.+):(\d+)$' -and $addr -notmatch '::') { $h = $Matches[1]; $port = $Matches[2] }
    if ($v['server port'] -match '^\d+$' -and -not $port -and [int]$v['server port'] -ne 3389) { $port = $v['server port'] }
    $screen = 'Full'
    if ($v['screen mode id'] -eq '1' -and "$($v['desktopwidth'])x$($v['desktopheight'])" -in $script:Screens.Keys) { $screen = "$($v['desktopwidth'])x$($v['desktopheight'])" }
    return ConvertTo-Item ([pscustomobject]@{ Name = [IO.Path]::GetFileNameWithoutExtension($Path); Kind = 'RDP'; Host = $h; Port = $port; User = [string]$v['username']; Screen = $screen; AllScreens = ($v['use multimon'] -eq '1') })
}

function Test-AlreadyListed($Item) {
    foreach ($i in $script:Items) {
        if ($i.Kind -eq $Item.Kind -and $i.Host -eq $Item.Host -and (Get-Port $i) -eq (Get-Port $Item) -and $i.User -eq $Item.User) { return $true }
    }
    return $false
}

$script:ImportXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="760" Height="580" ResizeMode="CanResize" MinWidth="600" MinHeight="400" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="22,14,22,16">
    <TextBlock x:Name="ImIntro" DockPanel.Dock="Top" TextWrapping="Wrap" Margin="0,0,0,10"/>
    <DockPanel DockPanel.Dock="Bottom" Margin="0,14,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnAdd" Content="Add ticked" Style="{StaticResource Accent}" MinWidth="110" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
        <Button x:Name="BtnAll" Content="Tick all" Style="{StaticResource Small}"/>
        <Button x:Name="BtnNone" Content="Tick none" Style="{StaticResource Small}"/>
      </StackPanel>
    </DockPanel>
    <Border BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
      <ListBox x:Name="ImList" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
        <ListBox.ItemTemplate><DataTemplate>
          <CheckBox IsChecked="{Binding Tick, Mode=TwoWay}" IsEnabled="{Binding CanTick}" Margin="4,3">
            <StackPanel>
              <TextBlock Text="{Binding Title}" FontWeight="SemiBold"/>
              <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12"/>
            </StackPanel>
          </CheckBox>
        </DataTemplate></ListBox.ItemTemplate>
      </ListBox>
    </Border>
  </DockPanel>
</Window>
'@

function Show-ImportList {
    <# Ticks for each connection found; the ones already on the list can't be ticked. Returns how many were added. #>
    param([object[]]$Found, [string]$From)
    if (-not @($Found).Count) { [void](Show-AppMessage "No connections were found in $From." 'Bring in'); return 0 }
    $w = New-XamlWindow $script:ImportXaml $script:Window
    $w.Title = "Bring in from $From"
    $f = @{}; foreach ($n in 'ImIntro', 'ImList', 'BtnAdd', 'BtnCancel', 'BtnAll', 'BtnNone') { $f[$n] = $w.FindName($n) }
    $rows = @(foreach ($c in $Found) {
            $have = Test-AlreadyListed $c
            [pscustomobject]@{ Item = $c; Tick = -not $have; CanTick = -not $have; Title = Get-DisplayName $c
                Info = "$(Get-KindText $c)  ·  $(Get-Address $c)$(if ($c.Group) { "  ·  $($c.Group)" })$(if ($have) { '  ·  already on your list' })" }
        })
    $new = @($rows | Where-Object { $_.CanTick }).Count
    $f.ImIntro.Text = "Found $(Get-Plural $rows.Count 'connection') in $From$(if ($new -lt $rows.Count) { ", $new of them new" }). Tick the ones to add. Passwords aren't brought in: the program asks for them, or remembers them, as it does now."
    $f.ImList.ItemsSource = $rows
    $state = @{ Added = 0 }
    $f.BtnAll.Add_Click({ foreach ($r in $rows) { if ($r.CanTick) { $r.Tick = $true } }; $f.ImList.Items.Refresh() })
    $f.BtnNone.Add_Click({ foreach ($r in $rows) { $r.Tick = $false }; $f.ImList.Items.Refresh() })
    $f.BtnCancel.Add_Click({ $w.Close() })
    $f.BtnAdd.Add_Click({
            foreach ($r in $rows) { if ($r.Tick -and $r.CanTick) { $script:Items.Add($r.Item); $state.Added++ } }
            $w.Close()
        })
    if ($script:ImportHook) { & $script:ImportHook $w $f $rows }   # tests
    [void]$w.ShowDialog()
    if ($state.Added) { Save-Items }
    return $state.Added
}

function Import-Connections([string]$From, [string[]]$Files) {
    switch ($From) {
        'WinSCP' { $n = Show-ImportList (Get-WinScpSites) 'WinSCP''s saved sites' }
        'RDP' { $n = Show-ImportList (Get-RdpRecent) 'Remote Desktop''s recent computers' }
        'Files' {
            if (-not $Files) {
                $dlg = New-Object Microsoft.Win32.OpenFileDialog
                $dlg.Title = 'Choose .rdp files'; $dlg.Filter = 'Remote Desktop files (*.rdp)|*.rdp'; $dlg.Multiselect = $true
                if (-not $dlg.ShowDialog($script:Window)) { return }
                $Files = $dlg.FileNames
            }
            $list = New-Object System.Collections.ArrayList
            foreach ($p in $Files) { try { $c = ConvertFrom-RdpFile $p; if ($c) { [void]$list.Add($c) } } catch { Write-AppLog "Couldn't read $($p): $($_.Exception.Message)" } }
            $n = Show-ImportList $list.ToArray() 'the .rdp files'
        }
    }
    if ($n) { Show-Items; Set-Status "Added $(Get-Plural $n 'connection')." 'Good'; Start-OnlineCheck }
}
#endregion IMPORT

#region EXPORT
# ---------------------------------------------------------------------------
#  A spreadsheet of the list, and backups
# ---------------------------------------------------------------------------
function Get-ExcelText([string]$Value) {
    <# Excel turns 1-2 into a date and 007 into 7: values like those are written as ="..." so they stay as typed. #>
    $v = "$Value"
    if ($v -match '^\s*[-+]?[\d\s./:,-]+\s*$' -and $v -notmatch '^[1-9]\d{0,14}$') { return '="' + $v.Replace('"', '""') + '"' }
    if ($v -match '^[=+\-@]') { return '="' + $v.Replace('"', '""') + '"' }
    return $v
}
function Get-SavePath([string]$Title, [string]$Filter, [string]$Name, [string]$Path) {
    if ($Path) { return $Path }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = $Title; $dlg.Filter = $Filter; $dlg.FileName = $Name
    if ($dlg.ShowDialog($script:Window)) { return $dlg.FileName }
    return $null
}
function Export-ItemsCsv {
    param([string]$Path)
    $file = Get-SavePath 'Save the list as a spreadsheet' 'CSV spreadsheet (opens in Excel)|*.csv' "Remote connections $((Get-Date).ToString('yyyy-MM-dd')).csv" $Path
    if (-not $file) { return }
    $q = { param($s) '"' + (Get-ExcelText (("$s") -replace "`r?`n", ' ')).Replace('"', '""') + '"' }
    $sb = New-Object Text.StringBuilder
    [void]$sb.AppendLine('"Name","Kind","Computer","Port","User","Group","WinSCP site","Folder","Wake-on-LAN address","Last used","Notes"')
    foreach ($i in ($script:Items.ToArray() | Sort-Object Group, Name)) {
        [void]$sb.AppendLine((@($i.Name, (Get-KindText $i), $i.Host, (Get-Port $i), $i.User, $i.Group, $i.Site, $i.Folder, $i.Mac, $i.LastUsed, $i.Notes) | ForEach-Object { & $q $_ }) -join ',')
    }
    [IO.File]::WriteAllText($file, $sb.ToString(), (New-Object Text.UTF8Encoding $true))
    Set-Status "Saved $(Get-Plural $script:Items.Count 'connection') to $file." 'Good'
}
function New-BackupZip([string]$Path) {
    Save-Items
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force }
    $zip = [IO.Compression.ZipFile]::Open($Path, 'Create')
    try {
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $script:ItemsPath, 'connections.json')
        if (Test-Path -LiteralPath $script:SettingsPath) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $script:SettingsPath, 'settings.json') }
    } finally { $zip.Dispose() }
}
function Save-Backup {
    param([string]$Path)
    $file = Get-SavePath 'Save a backup' 'Backup (zip)|*.zip' "$script:AppName backup $((Get-Date).ToString('yyyy-MM-dd')).zip" $Path
    if (-not $file) { return }
    New-BackupZip $file
    Set-Status "Backup saved: $file ($(Get-Plural $script:Items.Count 'connection'))." 'Good'
}
function Restore-Backup {
    param([string]$Path, [switch]$Yes)
    $file = $Path
    if (-not $file) {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = 'Restore a backup'; $dlg.Filter = 'Backup (zip)|*.zip'
        if (-not $dlg.ShowDialog($script:Window)) { return }
        $file = $dlg.FileName
    }
    $zip = $null; $before = ''
    try {
        $zip = [IO.Compression.ZipFile]::OpenRead($file)
        $entry = $zip.GetEntry('connections.json')
        if (-not $entry) { [void](Show-AppMessage "That zip isn't a $script:AppName backup (it has no connections.json)." 'Restore'); return }
        $sr = New-Object IO.StreamReader $entry.Open(); $json = $sr.ReadToEnd(); $sr.Close()
        $count = @(@($json | ConvertFrom-Json) | ForEach-Object { $_ } | Where-Object { $_.Host }).Count
        if (-not $Yes -and -not (Show-AppMessage "Put back the $(Get-Plural $count 'connection') in this backup? What you have now ($(Get-Plural $script:Items.Count 'connection')) is replaced, but it's saved first in the Backups folder, just in case." 'Restore' 'Restore' 'Cancel')) { return }
        if (-not (Test-Path -LiteralPath $script:BackupsDir)) { New-Item -ItemType Directory -Path $script:BackupsDir -Force | Out-Null }
        $before = Join-Path $script:BackupsDir "Before restore $((Get-Date).ToString('yyyy-MM-dd HHmmss')).zip"
        New-BackupZip $before
        [IO.File]::WriteAllText($script:ItemsPath, $json, (New-Object Text.UTF8Encoding $false))
    } finally { if ($zip) { $zip.Dispose() } }
    Read-Items; Show-Items; Start-OnlineCheck
    Set-Status "Restored $(Get-Plural $script:Items.Count 'connection'). What you had before is in $before." 'Good'
}
#endregion EXPORT


#region FORMS
# ---------------------------------------------------------------------------
#  Add or change a connection; Settings
# ---------------------------------------------------------------------------
$script:ItemXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="640" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="200"/></Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock Text="Name" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdName" Style="{StaticResource ClearBox}" ToolTip="What you call it, such as Media server (or leave it empty to use the computer's name)"/>
      </StackPanel>
      <StackPanel Grid.Column="2">
        <TextBlock Text="Connect with" Style="{StaticResource Label}"/>
        <ComboBox x:Name="EdKind" Margin="0"/>
      </StackPanel>
    </Grid>
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="110"/></Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock Text="Computer" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdHost" Style="{StaticResource ClearBox}" ToolTip="Its name or IP address, such as 192.168.1.20 or nas.local"/>
      </StackPanel>
      <StackPanel Grid.Column="2">
        <TextBlock Text="Port" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdPort" Style="{StaticResource ClearBox}"/>
      </StackPanel>
    </Grid>
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <StackPanel>
        <TextBlock Text="User name" Style="{StaticResource Label}"/>
        <TextBox x:Name="EdUser" Style="{StaticResource ClearBox}" ToolTip="Or leave it empty to be asked"/>
      </StackPanel>
      <StackPanel Grid.Column="2">
        <TextBlock Text="Group" Style="{StaticResource Label}"/>
        <DockPanel>
          <Button x:Name="BtnGroup" DockPanel.Dock="Right" Style="{StaticResource Icon}" Content="&#xE70D;" Margin="6,0,0,0" ToolTip="Groups you've used"/>
          <TextBox x:Name="EdGroup" Style="{StaticResource ClearBox}" ToolTip="Such as Home or Work (or leave it empty)"/>
        </DockPanel>
      </StackPanel>
    </Grid>
    <StackPanel x:Name="RdpPanel">
      <TextBlock Text="Screen" Style="{StaticResource Label}"/>
      <DockPanel>
        <CheckBox x:Name="EdAllScreens" DockPanel.Dock="Right" Content="Use all my monitors" VerticalAlignment="Center" Margin="14,0,0,0"/>
        <ComboBox x:Name="EdScreen" Margin="0"/>
      </DockPanel>
    </StackPanel>
    <StackPanel x:Name="ScpPanel">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="140"/><ColumnDefinition Width="12"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <StackPanel>
          <TextBlock Text="Type" Style="{StaticResource Label}"/>
          <ComboBox x:Name="EdProtocol" Margin="0"/>
        </StackPanel>
        <StackPanel Grid.Column="2">
          <TextBlock Text="Folder to open" Style="{StaticResource Label}"/>
          <TextBox x:Name="EdFolder" Style="{StaticResource ClearBox}" ToolTip="On the other computer, such as /home/me or /volume1/media (or leave it empty)"/>
        </StackPanel>
      </Grid>
      <TextBlock Text="Or a site saved in WinSCP" Style="{StaticResource Label}"/>
      <TextBox x:Name="EdSite" Style="{StaticResource ClearBox}" ToolTip="Its name in WinSCP's Login box: when it's set, WinSCP opens that site with all its own settings"/>
    </StackPanel>
    <TextBlock Text="Network card address, for Wake it" Style="{StaticResource Label}"/>
    <TextBox x:Name="EdMac" Style="{StaticResource ClearBox}" ToolTip="Such as 00-11-22-33-44-55: lets Wake it switch the computer on over the network (or leave it empty)"/>
    <TextBlock Text="Notes" Style="{StaticResource Label}"/>
    <TextBox x:Name="EdNotes" Style="{StaticResource ClearBox}" Height="64" AcceptsReturn="True" TextWrapping="Wrap" VerticalContentAlignment="Top" Padding="8,6,30,6" VerticalScrollBarVisibility="Auto"/>
    <CheckBox x:Name="EdFavourite" Content="Favourite (always at the top)" Margin="0,12,0,0"/>
    <DockPanel Margin="0,18,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="EdMessage" Foreground="{Bad}" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-EditItem {
    <# The form for a new connection ($Item = $null) or an existing one. Returns the connection saved, or $null. #>
    param($Item, $Copy)
    $w = New-XamlWindow $script:ItemXaml $script:Window
    $w.Title = if ($Item) { "Change: $(Get-DisplayName $Item)" } elseif ($Copy) { 'Add a copy' } else { 'Add a connection' }
    $f = @{}
    foreach ($n in 'EdName', 'EdKind', 'EdHost', 'EdPort', 'EdUser', 'EdGroup', 'BtnGroup', 'RdpPanel', 'EdScreen', 'EdAllScreens', 'ScpPanel', 'EdProtocol', 'EdFolder', 'EdSite',
                   'EdMac', 'EdNotes', 'EdFavourite', 'EdMessage', 'BtnSave', 'BtnCancel') { $f[$n] = $w.FindName($n) }
    $src = if ($Item) { $Item } elseif ($Copy) { $Copy } else { ConvertTo-Item ([pscustomobject]@{ Host = '' }) }
    $kinds = @($script:Kinds.Keys); $protos = @($script:Protocols.Keys); $screens = @($script:Screens.Keys)
    foreach ($k in $kinds) { [void]$f.EdKind.Items.Add($script:Kinds[$k]) }
    foreach ($k in $protos) { [void]$f.EdProtocol.Items.Add($script:Protocols[$k]) }
    foreach ($k in $screens) { [void]$f.EdScreen.Items.Add($script:Screens[$k]) }
    $f.EdName.Text = if ($Copy) { "$($src.Name) (copy)".Trim() } else { $src.Name }
    $f.EdKind.SelectedIndex = [array]::IndexOf($kinds, $src.Kind)
    $f.EdHost.Text = $src.Host; $f.EdPort.Text = $src.Port; $f.EdUser.Text = $src.User; $f.EdGroup.Text = $src.Group
    $f.EdProtocol.SelectedIndex = [array]::IndexOf($protos, $src.Protocol); $f.EdFolder.Text = $src.Folder; $f.EdSite.Text = $src.Site
    $f.EdScreen.SelectedIndex = [array]::IndexOf($screens, $src.Screen); $f.EdAllScreens.IsChecked = $src.AllScreens
    $f.EdMac.Text = $src.Mac; $f.EdNotes.Text = $src.Notes; $f.EdFavourite.IsChecked = $src.Favourite
    $state = @{ Saved = $null }
    $showKind = {
        $k = $kinds[[Math]::Max(0, $f.EdKind.SelectedIndex)]
        $f.RdpPanel.Visibility = if ($k -eq 'RDP') { 'Visible' } else { 'Collapsed' }
        $f.ScpPanel.Visibility = if ($k -eq 'WinSCP') { 'Visible' } else { 'Collapsed' }
        $usual = if ($k -eq 'WinSCP') { $script:ProtocolPorts[$protos[[Math]::Max(0, $f.EdProtocol.SelectedIndex)]] } else { $script:DefaultPorts[$k] }
        $f.EdPort.ToolTip = "Leave it empty for the usual port ($usual)"
    }
    & $showKind
    $f.EdKind.Add_SelectionChanged($showKind); $f.EdProtocol.Add_SelectionChanged($showKind)
    $f.BtnGroup.Add_Click({ Show-ValueMenu $f.BtnGroup $f.EdGroup (Get-UsedValue 'Group') 'No groups used yet' })
    $f.BtnCancel.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            $say = { param($Text, $Box) $f.EdMessage.Text = $Text; if ($Box) { $Box.Focus() | Out-Null } }
            $h = $f.EdHost.Text.Trim()
            if (-not $h) { & $say 'Which computer? Type its name or IP address.' $f.EdHost; return }
            if (-not (Test-HostText $h)) { & $say 'The computer: just its name or IP address, with no spaces (such as 192.168.1.20).' $f.EdHost; return }
            $port = $f.EdPort.Text.Trim()
            if ($port -and ($port -notmatch '^\d{1,5}$' -or [int]$port -lt 1 -or [int]$port -gt 65535)) { & $say 'The port is a number from 1 to 65535, or leave it empty for the usual one.' $f.EdPort; return }
            $mac = ConvertTo-Mac $f.EdMac.Text
            if ($null -eq $mac) { & $say 'The network card address is 12 letters and digits, such as 00-11-22-33-44-55 (or leave it empty).' $f.EdMac; return }
            $t = if ($Item) { $Item } else { ConvertTo-Item ([pscustomobject]@{ Host = $h }) }
            $t.Name = $f.EdName.Text.Trim(); $t.Kind = $kinds[$f.EdKind.SelectedIndex]; $t.Host = $h; $t.Port = $port
            $t.User = $f.EdUser.Text.Trim(); $t.Group = $f.EdGroup.Text.Trim()
            $t.Protocol = $protos[[Math]::Max(0, $f.EdProtocol.SelectedIndex)]; $t.Folder = $f.EdFolder.Text.Trim(); $t.Site = $f.EdSite.Text.Trim()
            $t.Screen = $screens[[Math]::Max(0, $f.EdScreen.SelectedIndex)]; $t.AllScreens = [bool]$f.EdAllScreens.IsChecked
            $t.Mac = $mac; $t.Notes = $f.EdNotes.Text.Trim(); $t.Favourite = [bool]$f.EdFavourite.IsChecked
            $state.Saved = $t
            $w.Close()
        })
    $w.Add_ContentRendered({ $(if ($Item) { $f.EdName } else { $f.EdHost }).Focus() | Out-Null })
    if ($script:FormHook) { & $script:FormHook $w $f }   # tests
    [void]$w.ShowDialog()
    return $state.Saved
}

$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="680" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="Programs" Style="{StaticResource Section}"/>
    <TextBlock Text="VNC viewer" Style="{StaticResource Label}"/>
    <DockPanel>
      <Button x:Name="BtnVnc" DockPanel.Dock="Right" Content="Choose..." Style="{StaticResource Small}" Margin="6,0,0,0"/>
      <TextBox x:Name="StVnc" Style="{StaticResource ClearBox}" ToolTip="Empty: the first one found (TightVNC, RealVNC, TigerVNC or UltraVNC)"/>
    </DockPanel>
    <TextBlock x:Name="StVncFound" Foreground="{Soft}" FontSize="12" Margin="0,4,0,0" TextWrapping="Wrap"/>
    <TextBlock Text="WinSCP" Style="{StaticResource Label}"/>
    <DockPanel>
      <Button x:Name="BtnWinScp" DockPanel.Dock="Right" Content="Choose..." Style="{StaticResource Small}" Margin="6,0,0,0"/>
      <TextBox x:Name="StWinScp" Style="{StaticResource ClearBox}" ToolTip="Empty: where WinSCP is installed"/>
    </DockPanel>
    <TextBlock x:Name="StWinScpFound" Foreground="{Soft}" FontSize="12" Margin="0,4,0,0" TextWrapping="Wrap"/>
    <TextBlock Text="SSH opens in" Style="{StaticResource Label}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StSshWt" Content="Windows Terminal, when it's there" GroupName="Ssh" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSshConsole" Content="A window of its own" GroupName="Ssh" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="When it opens" Style="{StaticResource Section}"/>
    <CheckBox x:Name="StCheck" Content="Check which computers are on (a quick knock on each one's port)" Margin="0,4,0,0"/>
    <TextBlock Text="Look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts." Foreground="{Soft}" FontSize="12" Margin="0,10,0,0"/>
    <DockPanel Margin="0,18,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnClose" Content="Close" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    <# Settings: stays open after Save (house rule); Close shuts it. #>
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'BtnVnc', 'StVnc', 'StVncFound', 'BtnWinScp', 'StWinScp', 'StWinScpFound', 'StSshWt', 'StSshConsole', 'StCheck', 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnClose') { $f[$n] = $w.FindName($n) }
    $f.StVnc.Text = $script:Settings.VncViewer; $f.StWinScp.Text = $script:Settings.WinScpPath
    if ($script:Settings.SshIn -eq 'Console') { $f.StSshConsole.IsChecked = $true } else { $f.StSshWt.IsChecked = $true }
    $f.StCheck.IsChecked = ($script:Settings.CheckOnStart -ne '0')
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'System' { $f.StSystem.IsChecked = $true } default { $f.StLight.IsChecked = $true } }
    $showFound = {
        $v = Find-Vnc; $s = Find-WinScp
        $f.StVncFound.Text = if ($f.StVnc.Text.Trim() -and -not (Test-Path -LiteralPath $f.StVnc.Text.Trim())) { 'That file isn''t there.' } elseif ($f.StVnc.Text.Trim()) { '' } elseif ($v) { "Found: $($v.Name), $($v.Path)" } else { 'No VNC viewer found yet.' }
        $f.StWinScpFound.Text = if ($f.StWinScp.Text.Trim() -and -not (Test-Path -LiteralPath $f.StWinScp.Text.Trim())) { 'That file isn''t there.' } elseif ($f.StWinScp.Text.Trim()) { '' } elseif ($s) { "Found: $s" } else { 'WinSCP wasn''t found.' }
        $f.StMessage.Text = ''
    }
    & $showFound
    foreach ($b in $f.StVnc, $f.StWinScp) { $b.Add_TextChanged($showFound) }
    $pick = {
        param($Box, $Title)
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Title = $Title; $dlg.Filter = 'Programs (*.exe)|*.exe'
        if ($dlg.ShowDialog($w)) { $Box.Text = $dlg.FileName }
    }
    $f.BtnVnc.Add_Click({ & $pick $f.StVnc 'Choose your VNC viewer' })
    $f.BtnWinScp.Add_Click({ & $pick $f.StWinScp 'Choose WinSCP.exe' })
    $f.BtnClose.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            foreach ($b in $f.StVnc, $f.StWinScp) {
                if ($b.Text.Trim() -and -not (Test-Path -LiteralPath $b.Text.Trim())) { $f.StMessage.Foreground = Get-Brush 'Bad'; $f.StMessage.Text = 'A program isn''t where it says: choose it again, or empty the box.'; $b.Focus() | Out-Null; return }
            }
            $script:Settings.VncViewer = $f.StVnc.Text.Trim(); $script:Settings.WinScpPath = $f.StWinScp.Text.Trim()
            $script:Settings.SshIn = if ($f.StSshConsole.IsChecked) { 'Console' } else { 'Terminal' }
            $script:Settings.CheckOnStart = if ($f.StCheck.IsChecked) { '1' } else { '0' }
            $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StSystem.IsChecked) { 'System' } else { 'Light' }
            Save-AppSetting
            Show-Items
            $f.StMessage.Foreground = Get-Brush 'Good'
            $f.StMessage.Text = if ($script:Settings.Look -ne $script:StartLook) { 'Saved. The new look is used the next time the app starts.' } else { 'Saved.' }
        })
    if ($script:FormHook) { & $script:FormHook $w $f }
    [void]$w.ShowDialog()
}
#endregion FORMS


#region SCREEN
# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1320" Height="860" MinWidth="940" MinHeight="560" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <DataTemplate x:Key="RowTemplate">
      <DockPanel>
        <Grid DockPanel.Dock="Left" Width="44" Height="44" Margin="0,0,14,0">
          <Border CornerRadius="6" Background="{Band}">
            <TextBlock Text="{Binding Glyph}" FontFamily="Segoe MDL2 Assets" FontSize="19" Foreground="{Accent}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <Ellipse Width="13" Height="13" Fill="{Binding Dot}" Stroke="{Card}" StrokeThickness="2" HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,-3,-3" ToolTip="{Binding DotText}"/>
        </Grid>
        <StackPanel DockPanel.Dock="Right" VerticalAlignment="Center" Margin="12,0,6,0" MinWidth="150">
          <TextBlock Text="{Binding KindText}" HorizontalAlignment="Right" FontSize="13"/>
          <TextBlock Text="{Binding DotText}" Foreground="{Binding DotInk}" HorizontalAlignment="Right" FontSize="12" Margin="0,2,0,0"/>
        </StackPanel>
        <StackPanel VerticalAlignment="Center">
          <StackPanel Orientation="Horizontal">
            <TextBlock Text="&#xE735;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Accent}" VerticalAlignment="Center" Margin="0,1,6,0" Visibility="{Binding Star}"/>
            <TextBlock Text="{Binding Title}" FontWeight="SemiBold" FontSize="15" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
          <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
        </StackPanel>
      </DockPanel>
    </DataTemplate>
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnCheck" Content="Check who's on" ToolTip="A quick knock on each computer's port (F5)"/>
          <Button x:Name="BtnImport" Content="Bring in..." ToolTip="Add connections from WinSCP, Remote Desktop's recent computers or .rdp files"/>
          <Button x:Name="BtnMore" Content="Backup..." ToolTip="A spreadsheet of the list; save or restore a backup"/>
          <Button x:Name="BtnAdd" Style="{StaticResource Accent}" Margin="0" ToolTip="Ctrl+N">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE710;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Add connection"/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Remote Connections Launcher" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="400"/></Grid.ColumnDefinitions>
      <DockPanel>
        <ListBox x:Name="LstTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" Margin="0,0,0,8" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
          <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          <ListBox.ItemContainerStyle>
            <Style TargetType="ListBoxItem">
              <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="15"/>
              <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
                <Border x:Name="P" Background="Transparent" CornerRadius="6" Padding="10,5,10,3" Margin="0,0,6,4">
                  <StackPanel>
                    <ContentPresenter Margin="0,0,0,4"/>
                    <Border x:Name="U" Height="3" CornerRadius="2" Background="Transparent"/>
                  </StackPanel>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
                  <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="U" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="Background" Value="{Card}"/></Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate></Setter.Value></Setter>
            </Style>
          </ListBox.ItemContainerStyle>
          <ListBox.ItemTemplate><DataTemplate>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="{Binding Name}"/>
              <TextBlock Text="{Binding Count}" FontSize="12" FontWeight="Normal" Opacity="0.7" VerticalAlignment="Center" Margin="6,1,0,0"/>
            </StackPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <TextBlock Text="Group" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,8,0"/>
            <ComboBox x:Name="CmbGroup" Width="150" Margin="0"/>
            <TextBlock Text="Sort" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,8,0"/>
            <ComboBox x:Name="CmbSort" Width="140" Margin="0"/>
          </StackPanel>
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only connections with these words (name, computer, user, group and notes)"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>
        <Border Style="{StaticResource Card}" Padding="8">
          <Grid>
            <StackPanel x:Name="EmptyPanel" Margin="12,10" Visibility="Collapsed">
              <TextBlock x:Name="TxtEmpty" Foreground="{Soft}" TextWrapping="Wrap"/>
              <WrapPanel x:Name="EmptyButtons" Margin="0,14,0,0">
                <Button x:Name="BtnEmptyAdd" Content="Add a connection" Style="{StaticResource Accent}"/>
                <Button x:Name="BtnEmptyImport" Content="Bring in..."/>
              </WrapPanel>
            </StackPanel>
            <ListBox x:Name="LstItems" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     ItemTemplate="{StaticResource RowTemplate}" VirtualizingPanel.ScrollUnit="Pixel"/>
          </Grid>
        </Border>
      </DockPanel>

      <Border Grid.Column="2" Style="{StaticResource Card}">
        <Grid Margin="18,14,8,14">
          <TextBlock x:Name="TxtPick" Text="Pick a connection to open it, wake the computer up or change it. A double-click (or Enter) opens it straight away." Foreground="{Soft}" TextWrapping="Wrap" Margin="0,0,10,0"/>
          <ScrollViewer x:Name="DetailPanel" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
            <StackPanel Margin="0,0,10,0">
              <DockPanel>
                <Border DockPanel.Dock="Left" Width="64" Height="64" CornerRadius="8" Background="{Band}" Margin="0,0,14,0">
                  <TextBlock x:Name="DtGlyph" FontFamily="Segoe MDL2 Assets" FontSize="28" Foreground="{Accent}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <StackPanel VerticalAlignment="Center">
                  <TextBlock x:Name="DtTitle" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap"/>
                  <TextBlock x:Name="DtKind" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,2,0,0"/>
                </StackPanel>
              </DockPanel>
              <Border CornerRadius="8" Background="{Band}" Padding="14,10" Margin="0,14,0,0">
                <StackPanel>
                  <TextBlock x:Name="DtAddress" FontWeight="SemiBold" TextWrapping="Wrap"/>
                  <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
                    <Ellipse x:Name="DtDot" Width="10" Height="10" VerticalAlignment="Center" Margin="0,1,8,0"/>
                    <TextBlock x:Name="DtOnline" FontSize="13"/>
                  </StackPanel>
                </StackPanel>
              </Border>
              <Button x:Name="BtnOpen" Style="{StaticResource Accent}" HorizontalAlignment="Stretch" Margin="0,12,0,8" Padding="12,9">
                <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8A7;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock x:Name="TxtOpen" Text="Open"/></StackPanel>
              </Button>
              <WrapPanel>
                <Button x:Name="BtnWake" Content="Wake it" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Switch the computer on over the network (Wake-on-LAN)"/>
                <Button x:Name="BtnCheckOne" Content="Check" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Is it on now?"/>
                <Button x:Name="BtnCopy" Content="Copy address" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnFav" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnEdit" Content="Change..." Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnCopyItem" Content="Add a copy..." Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="A new connection with these details, to change (another port, user or program)"/>
                <Button x:Name="BtnRemove" Content="Remove" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Take it off the list (Delete)"/>
              </WrapPanel>
              <TextBlock Text="Details" Style="{StaticResource Section}"/>
              <TextBlock x:Name="DtFacts" TextWrapping="Wrap" LineHeight="22"/>
              <StackPanel x:Name="NotesPanel">
                <TextBlock Text="Notes" Style="{StaticResource Section}"/>
                <TextBlock x:Name="DtNotes" TextWrapping="Wrap" LineHeight="21"/>
              </StackPanel>
            </StackPanel>
          </ScrollViewer>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    <# The line at the bottom. Good news (such as "Opening ...") clears itself after 10 seconds, so it isn't
       still there after the connection is closed; problems stay until the next message. #>
    if (-not $script:UI) { return }
    $script:UI.TxtStatus.Text = $Text
    $script:UI.TxtStatus.Foreground = Get-Brush $Tone
    if (-not $script:StatusTimer) {
        $script:StatusTimer = New-Object Windows.Threading.DispatcherTimer
        $script:StatusTimer.Interval = [TimeSpan]::FromSeconds(10)
        $script:StatusTimer.Add_Tick({ $script:StatusTimer.Stop(); $script:UI.TxtStatus.Text = '' })
    }
    $script:StatusTimer.Stop()
    if ($Text -and $Tone -in 'Good', 'Soft') { $script:StatusTimer.Start() }
}
function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function Get-OnlineLook($Item) {
    switch ($script:Online[$Item.Id]) {
        'On' { return @{ Dot = 'Good'; Ink = 'Good'; Text = 'On' } }
        'Off' { return @{ Dot = 'Line'; Ink = 'Soft'; Text = "Not answering" } }
        'Checking' { return @{ Dot = 'Band'; Ink = 'Soft'; Text = 'Checking...' } }
        default { return @{ Dot = 'Band'; Ink = 'Soft'; Text = '' } }
    }
}
function Format-LastUsed([string]$Stored) {
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($Stored, 'yyyy-MM-dd HH:mm', $script:Inv, 'None', [ref]$d)) { return '' }
    $days = ((Get-Date).Date - $d.Date).Days
    if ($days -eq 0) { return "today at $($d.ToString('HH:mm'))" }
    if ($days -eq 1) { return "yesterday at $($d.ToString('HH:mm'))" }
    return $d.ToString('ddd d MMM yyyy', $script:UK)
}

function New-Row($Item) {
    $o = Get-OnlineLook $Item
    $info = @((Get-Address $Item), $Item.Group) | Where-Object { $_ }
    return [pscustomobject]@{
        Item = $Item; Title = Get-DisplayName $Item; Glyph = [string]$script:KindGlyphs[$Item.Kind]; Info = $info -join '  ·  '
        KindText = Get-KindText $Item; Dot = Get-Brush $o.Dot; DotInk = Get-Brush $o.Ink; DotText = $o.Text
        Star = if ($Item.Favourite) { 'Visible' } else { 'Collapsed' }
    }
}

function Update-GroupList {
    $ui = $script:UI
    $keep = [string]$ui.CmbGroup.SelectedItem
    $script:GroupLoading = $true
    $ui.CmbGroup.Items.Clear()
    [void]$ui.CmbGroup.Items.Add('All groups')
    foreach ($g in (Get-UsedValue 'Group')) { [void]$ui.CmbGroup.Items.Add($g) }
    $ui.CmbGroup.SelectedItem = if ($keep -and $ui.CmbGroup.Items.Contains($keep)) { $keep } else { 'All groups' }
    $script:GroupLoading = $false
}

function Show-Items {
    param($Select)
    $ui = $script:UI
    if (-not $ui) { return }
    if (-not $Select -and $ui.LstItems.SelectedItem) { $Select = $ui.LstItems.SelectedItem.Item }
    Update-GroupList
    $group = if ($ui.CmbGroup.SelectedIndex -gt 0) { [string]$ui.CmbGroup.SelectedItem } else { '' }
    $words = @($ui.TxtFind.Text.Trim().ToLowerInvariant() -split '\s+' | Where-Object { $_ })
    $base = @($script:Items.ToArray() | Where-Object {
            $i = $_
            if ($group -and $i.Group -ne $group) { return $false }
            $t = (@($i.Name, $i.Host, $i.User, $i.Group, $i.Site, $i.Notes) -join ' ').ToLowerInvariant()
            foreach ($w in $words) { if (-not $t.Contains($w)) { return $false } }
            return $true
        })
    $keys = @(, @('All', 'All')) + @($script:Kinds.Keys | ForEach-Object { , @($_, $script:Kinds[$_]) })
    $tabs = foreach ($t in $keys) {
        $n = @($base | Where-Object { $t[0] -eq 'All' -or $_.Kind -eq $t[0] }).Count
        if ($t[0] -eq 'All' -or $n -or $script:Tab -eq $t[0]) { [pscustomobject]@{ Key = $t[0]; Name = $t[1]; Count = $n } }
    }
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = @($tabs)
    $ui.LstTabs.SelectedItem = @($tabs | Where-Object { $_.Key -eq $script:Tab })[0]
    $script:TabsLoading = $false
    $rows = @($base | Where-Object { $script:Tab -eq 'All' -or $_.Kind -eq $script:Tab } | ForEach-Object { New-Row $_ })
    $rows = @(switch ($script:Settings.Sort) {
            'Used' { $rows | Sort-Object @{ e = { -not $_.Item.Favourite } }, @{ e = { $_.Item.Uses }; Descending = $true }, Title }
            'Recent' { $rows | Sort-Object @{ e = { -not $_.Item.Favourite } }, @{ e = { $_.Item.LastUsed }; Descending = $true }, Title }
            'Group' { $rows | Sort-Object @{ e = { -not $_.Item.Favourite } }, @{ e = { if ($_.Item.Group) { "0$($_.Item.Group)" } else { '1' } } }, Title }
            default { $rows | Sort-Object @{ e = { -not $_.Item.Favourite } }, Title }
        })
    $script:Loading = $true
    $ui.LstItems.ItemsSource = $rows
    $pick = @($rows | Where-Object { $Select -and $_.Item -eq $Select })[0]
    if ($pick) { $ui.LstItems.SelectedItem = $pick; $ui.LstItems.ScrollIntoView($pick) }
    $script:Loading = $false
    $on = @($script:Items | Where-Object { $script:Online[$_.Id] -eq 'On' }).Count
    $checked = @($script:Items | Where-Object { $script:Online[$_.Id] -in 'On', 'Off' }).Count
    $ui.TxtSummary.Text = "$(Get-Plural $script:Items.Count 'connection')$(if ($checked) { "  ·  $on on" })"
    $ui.EmptyPanel.Visibility = if ($rows.Count) { 'Collapsed' } else { 'Visible' }
    $ui.LstItems.Visibility = if ($rows.Count) { 'Visible' } else { 'Collapsed' }
    $ui.EmptyButtons.Visibility = if ($script:Items.Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtEmpty.Text = if (-not $script:Items.Count) { "Nothing on the list yet. Add a connection, or bring in the ones WinSCP and Remote Desktop already know about." }
        else { 'Nothing matches. Clear empties the find box; Group > All groups shows every group.' }
    Show-Detail
}

function Update-OnlineDots {
    <# New answers from the knocks: just the dots and words change. #>
    Show-Items
}

function Get-SelectedItem { $r = $script:UI.LstItems.SelectedItem; if ($r) { return $r.Item } else { return $null } }

function Show-Detail {
    $ui = $script:UI
    $i = Get-SelectedItem
    $ui.DetailPanel.Visibility = if ($i) { 'Visible' } else { 'Collapsed' }
    $ui.TxtPick.Visibility = if ($i) { 'Collapsed' } else { 'Visible' }
    if (-not $i) { return }
    $ui.DtGlyph.Text = [string]$script:KindGlyphs[$i.Kind]
    $ui.DtTitle.Text = Get-DisplayName $i
    $ui.DtKind.Text = (@((Get-KindText $i), $i.Group) | Where-Object { $_ }) -join '  ·  '
    $ui.DtAddress.Text = Get-Address $i
    $o = Get-OnlineLook $i
    $ui.DtDot.Fill = Get-Brush $o.Dot
    $ui.DtOnline.Text = if ($o.Text) { "$($o.Text) (port $(Get-Port $i))" } else { "Not checked yet (port $(Get-Port $i))" }
    $ui.DtOnline.Foreground = Get-Brush $o.Ink
    $c = Get-LaunchCommand $i
    $ui.TxtOpen.Text = if ($c.Problem) { 'Open' } else { "Open with $($c.What)" }
    $ui.BtnOpen.ToolTip = if ($c.Problem) { $c.Problem } else { 'Enter, or a double-click on the list' }
    $ui.BtnWake.Visibility = if ($i.Mac) { 'Visible' } else { 'Collapsed' }
    $ui.BtnFav.Content = if ($i.Favourite) { 'Not a favourite' } else { 'Favourite' }
    $facts = New-Object System.Collections.ArrayList
    [void]$facts.Add("Computer: $($i.Host)")
    [void]$facts.Add("Port: $(Get-Port $i)$(if (-not $i.Port) { ' (the usual one)' })")
    if ($i.User) { [void]$facts.Add("User: $($i.User)") }
    if ($i.Kind -eq 'RDP') { [void]$facts.Add("Screen: $($script:Screens[$i.Screen])$(if ($i.AllScreens) { ', all monitors' })") }
    if ($i.Kind -eq 'WinSCP' -and $i.Site) { [void]$facts.Add("WinSCP site: $($i.Site)") }
    if ($i.Kind -eq 'WinSCP' -and $i.Folder) { [void]$facts.Add("Folder: $($i.Folder)") }
    if ($i.Mac) { [void]$facts.Add("Network card: $($i.Mac)") }
    $u = Format-LastUsed $i.LastUsed
    [void]$facts.Add($(if ($u) { "Last opened $u ($(if ($i.Uses -eq 1) { 'once' } else { "$($i.Uses) times" }))" } else { 'Not opened from here yet' }))
    $ui.DtFacts.Text = $facts -join "`n"
    $ui.DtNotes.Text = $i.Notes
    $ui.NotesPanel.Visibility = if ($i.Notes) { 'Visible' } else { 'Collapsed' }
}

function Open-Selected { $i = Get-SelectedItem; if ($i) { if (Start-Connection $i) { Show-Items -Select $i } } }
function Add-Connection($Copy) {
    $new = Show-EditItem $null $Copy
    if (-not $new) { return }
    $script:Items.Add($new); Save-Items
    if ($script:Tab -ne 'All' -and $script:Tab -ne $new.Kind) { $script:Tab = $new.Kind }
    Show-Items -Select $new
    Set-Status "Added $(Get-DisplayName $new)." 'Good'
    Start-OnlineCheck -Only @($new)
}
function Edit-Connection {
    $i = Get-SelectedItem; if (-not $i) { return }
    if (Show-EditItem $i) {
        Save-Items
        if ($script:Tab -ne 'All' -and $script:Tab -ne $i.Kind) { $script:Tab = $i.Kind }
        Show-Items -Select $i; Set-Status "Saved $(Get-DisplayName $i)." 'Good'
        Start-OnlineCheck -Only @($i)
    }
}
function Remove-Connection {
    $i = Get-SelectedItem; if (-not $i) { return }
    if (-not (Show-AppMessage "Take $(Get-DisplayName $i) off the list? (Nothing changes on the computer itself, or in WinSCP or Remote Desktop.)" 'Remove' 'Remove' 'Cancel')) { return }
    [void]$script:Items.Remove($i); Save-Items
    $rdp = Join-Path $script:DataDir "Remote Desktop\$($i.Id).rdp"
    if (Test-Path -LiteralPath $rdp) { Remove-Item -LiteralPath $rdp -Force -ErrorAction SilentlyContinue }
    Show-Items; Set-Status "Removed $(Get-DisplayName $i)."
}
function Invoke-Wake {
    $i = Get-SelectedItem; if (-not $i -or -not $i.Mac) { return }
    if ($env:RCL_LAUNCH_LOG) { Add-Content -LiteralPath $env:RCL_LAUNCH_LOG -Value "wake $($i.Mac)" -Encoding UTF8 } else { Send-WakeUp $i.Mac }
    Set-Status "Sent the wake-up call to $(Get-DisplayName $i). A computer can take a minute or two to start; Check shows when it's on." 'Good'
    # Look again in 30 and 90 seconds.
    foreach ($s in 30, 90) {
        $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromSeconds($s); $t.Tag = $i
        $t.Add_Tick({ $this.Stop(); Start-OnlineCheck -Only @($this.Tag) })
        $t.Start()
    }
}

function Show-MenuOn([Windows.Controls.Button]$Button, [object[]]$Items) {
    $menu = New-Object Windows.Controls.ContextMenu
    $menu.Resources = New-MenuResource $Button
    for ($n = 0; $n -lt $Items.Count; $n += 2) {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $Items[$n]; $mi.Tag = $Items[$n + 1]
        $mi.Add_Click({ $a = $this.Tag; Invoke-Safely { & $a } })
        [void]$menu.Items.Add($mi)
    }
    $menu.PlacementTarget = $Button; $menu.Placement = 'Bottom'
    $menu.IsOpen = $true
}
#endregion SCREEN


# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
$script:StartLook = $script:Settings.Look
$script:Tab = 'All'
try {
    Read-Items
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, 1320)
    $window.Height = [Math]::Min($area.Height, 860)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 900 -and $ht -ge 500 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnCheck', 'BtnImport', 'BtnMore', 'BtnAdd', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'LstTabs', 'CmbGroup', 'CmbSort',
                   'BtnClearFind', 'TxtFind', 'TxtFindHint', 'EmptyPanel', 'TxtEmpty', 'EmptyButtons', 'BtnEmptyAdd', 'BtnEmptyImport', 'LstItems', 'TxtPick', 'DetailPanel',
                   'DtGlyph', 'DtTitle', 'DtKind', 'DtAddress', 'DtDot', 'DtOnline', 'BtnOpen', 'TxtOpen', 'BtnWake', 'BtnCheckOne', 'BtnCopy', 'BtnFav', 'BtnEdit', 'BtnCopyItem', 'BtnRemove',
                   'DtFacts', 'NotesPanel', 'DtNotes') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Remote-Connections-Launcher.png'
    $script:SortKeys = [ordered]@{ Name = 'Name'; Used = 'Most used'; Recent = 'Last opened'; Group = 'Group' }
    foreach ($k in $script:SortKeys.Keys) { [void]$ui.CmbSort.Items.Add($script:SortKeys[$k]) }
    $ui.CmbSort.SelectedIndex = [Math]::Max(0, [array]::IndexOf(@($script:SortKeys.Keys), "$($script:Settings.Sort)"))
    $script:CheckTimer = New-Object Windows.Threading.DispatcherTimer
    $script:CheckTimer.Interval = [TimeSpan]::FromMilliseconds(250)
    $script:CheckTimer.Add_Tick({ Invoke-Safely { Receive-OnlineCheck } })

    $importMenu = { Show-MenuOn $this @("WinSCP's saved sites...", { Import-Connections 'WinSCP' }, "Remote Desktop's recent computers...", { Import-Connections 'RDP' }, '.rdp files...', { Import-Connections 'Files' }) }
    $ui.BtnImport.Add_Click($importMenu); $ui.BtnEmptyImport.Add_Click($importMenu)
    $ui.BtnMore.Add_Click({ Show-MenuOn $ui.BtnMore @('The list (spreadsheet)...', { Export-ItemsCsv }, 'Save a backup (zip)...', { Save-Backup }, 'Restore a backup...', { Restore-Backup }) })
    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.BtnAdd.Add_Click({ Invoke-Safely { Add-Connection } })
    $ui.BtnEmptyAdd.Add_Click({ Invoke-Safely { Add-Connection } })
    $ui.BtnCheck.Add_Click({ Invoke-Safely { Start-OnlineCheck; Show-Items } })
    $ui.LstTabs.Add_SelectionChanged({ if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }; $script:Tab = $ui.LstTabs.SelectedItem.Key; Invoke-Safely { Show-Items } })
    $ui.CmbGroup.Add_SelectionChanged({ if (-not $script:GroupLoading -and $script:UI) { Invoke-Safely { Show-Items } } })
    $ui.CmbSort.Add_SelectionChanged({ $script:Settings.Sort = @($script:SortKeys.Keys)[$ui.CmbSort.SelectedIndex]; if ($script:UI.LstTabs) { Invoke-Safely { Show-Items } } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; $ui.TxtFind.Focus() | Out-Null })
    $ui.TxtFind.Add_TextChanged({ $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; Invoke-Safely { Show-Items } })
    $ui.LstItems.Add_SelectionChanged({ if (-not $script:Loading) { Invoke-Safely { Show-Detail } } })
    $ui.LstItems.Add_MouseDoubleClick({ Invoke-Safely { Open-Selected } })
    $ui.LstItems.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; Invoke-Safely { Open-Selected } } elseif ($e.Key -eq 'Delete') { $e.Handled = $true; Invoke-Safely { Remove-Connection } } })
    $ui.BtnOpen.Add_Click({ Invoke-Safely { Open-Selected } })
    $ui.BtnWake.Add_Click({ Invoke-Safely { Invoke-Wake } })
    $ui.BtnCheckOne.Add_Click({ $i = Get-SelectedItem; if ($i) { Invoke-Safely { Start-OnlineCheck -Only @($i); Show-Detail } } })
    $ui.BtnCopy.Add_Click({ $i = Get-SelectedItem; if ($i) { try { [Windows.Clipboard]::SetText((Get-Address $i)); Set-Status "Copied $(Get-Address $i)." 'Good' } catch { Set-Status "Couldn't copy: $($_.Exception.Message)" 'Bad' } } })
    $ui.BtnFav.Add_Click({ $i = Get-SelectedItem; if ($i) { $i.Favourite = -not $i.Favourite; Save-Items; Show-Items -Select $i } })
    $ui.BtnEdit.Add_Click({ Invoke-Safely { Edit-Connection } })
    $ui.BtnCopyItem.Add_Click({ $i = Get-SelectedItem; if ($i) { Invoke-Safely { Add-Connection $i } } })
    $ui.BtnRemove.Add_Click({ Invoke-Safely { Remove-Connection } })
    $window.Add_PreviewKeyDown({
            param($s, $e)
            $ctrl = [Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Control
            if ($ctrl -and $e.Key -eq 'N') { $e.Handled = $true; Invoke-Safely { Add-Connection } }
            elseif ($ctrl -and $e.Key -eq 'F') { $e.Handled = $true; $ui.TxtFind.Focus() | Out-Null; $ui.TxtFind.SelectAll() }
            elseif ($e.Key -eq 'F5') { $e.Handled = $true; Invoke-Safely { Start-OnlineCheck; Show-Items } }
            elseif ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help }
        })
    $window.Add_ContentRendered({
            Invoke-Safely {
                Show-Items
                if ($script:Settings.CheckOnStart -ne '0' -and $script:Items.Count -and -not $env:RCL_NO_CHECK) { Start-OnlineCheck; Show-Items }
                if ($env:RCL_TEST_HOOK) { . $env:RCL_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
            $script:CheckTimer.Stop()
            if ($script:CheckPool) { try { $script:CheckPool.Close() } catch { Write-Verbose 'pool already closed' } }
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
