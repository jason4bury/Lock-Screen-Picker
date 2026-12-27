<#
.SYNOPSIS
    Lock Screen Picker - Choose the Windows lock screen picture from your own wallpapers, or have it change by itself.

.DESCRIPTION
    PowerShell/WPF tool for choosing or rotating the Windows lock screen picture from your own wallpaper folders.

    Shows the pictures in your wallpaper folders and puts the one you pick on the lock screen (with
    Windows' own LockScreen API, no admin). It can also change the picture by itself each time you
    sign in, every hour or every day, leave pictures out, and copy the Windows Spotlight pictures
    into a folder of your own.

.PARAMETER Next
    Put the next picture on the lock screen and stop, with no window (the Startup link and the
    Task Scheduler task use this).

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Lock Screen Picker v<version>\" release folders, their zips and
                                        "Lock Screen Picker.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\Lock Screen Picker

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Next)

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Lock Screen Picker v<version>".
$script:AppName     = 'Lock Screen Picker'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for choosing or rotating the Windows lock screen picture from your own wallpaper folders'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Lock-Screen-Picker'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Lock-Screen-Picker'   # taskbar ID; the shortcut made by New-LockScreenPickerShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Lock Screen Picker v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"") + @(if ($Next) { '-Next' })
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
       version). LSP_DATA_DIR overrides it (for tests). #>
    if ($env:LSP_DATA_DIR) { return $env:LSP_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:StatePath    = Join-Path $script:DataDir 'pictures.json'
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
        Look     = 'Light'    # Light, Dark or System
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
#  The light and dark shades are worked out from it. (LSP_PREVIEW_ACCENT is only for making colour previews.)
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no Windows look setting saved: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:AccentColour = '#4A5A70'   # Slate, picked by Jason 2026-12-14
if ($env:LSP_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:LSP_PREVIEW_ACCENT }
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
        if (-not ('LspDwm' -as [type])) { Add-Type -Namespace '' -Name 'LspDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][LspDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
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
$script:AppIcon = Get-AssetImage 'Lock-Screen-Picker.ico'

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
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Lock-Screen-Picker.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Pictures list and settings: $script:DataDir"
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
Lock Screen Picker puts your own wallpapers on the Windows lock screen: pick one, or have it change by itself each time you sign in, every hour or every day.
## Your wallpaper folders
- Add folder chooses a folder of pictures; the folders inside it are looked through too. JPG, PNG and BMP pictures are used.
- Remove folder takes a folder off the list; its pictures stay where they are.
- Look again (F5) finds pictures added since.
- Before there are any folders, the Add a folder... button in the middle does the same as Add folder.
## Picking one
- Pick a picture and press Use this one now (or double-click it, or press Enter). Press Windows+L to see it.
- Next picture now puts the next one on straight away.
- Show in folder shows the picked picture in File Explorer.

=== Changing by itself
## Change it by itself
Choose Each time I sign in, Every hour or Every day at a time.
- Sign-in uses a link in your Startup folder; every hour and every day use a task in Task Scheduler, made just for you. Both run Lock Screen Picker with no window, so nothing pops up.
- If the PC was off at the time, the task catches up when it starts.
- Off: only when I choose takes the link and the task away again, so the picture only changes when you pick one.
Which one next: Any, at random (not one of the last ten used) or In name order.
## Leaving pictures out
- Leave it out (or Delete) keeps a picture from coming up when it changes by itself; you can still use it yourself.
- The Left out tab lists them, and Put it back lets one come up again.
- Used lately lists the last 30 pictures put on the lock screen.
## Spotlight pictures
Windows Spotlight shows a new photo on the lock screen most days, and keeps the latest ones in a hidden folder with no names.
- Spotlight pictures copies the big landscape ones into a folder you choose, as JPG pictures, and adds that folder, so they can come up here too.
- Save the one on now saves a copy of the picture on the lock screen now.

=== More
## Good to know
- Using a picture from here switches the lock screen from Windows Spotlight or a slideshow to Picture. To go back, open Windows Settings > Personalisation > Lock screen.
- A picture the size of your screen (or bigger, and the same shape) looks best.
- If your PC is run by work or school, a policy may choose the lock screen picture, and then Windows ignores changes from here.
## Look
Settings has the app's own look: Light, Dark or The same as Windows (it follows Windows' own light or dark setting). The new look is used the next time the app starts.
## Where things are kept
Everything is kept on this PC in %APPDATA%\Lock Screen Picker: pictures.json (the folders, the pictures left out, how it changes and the ones used lately) and settings.json. About shows the full path. Your pictures are never moved or changed.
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

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

#region DATA
# ---------------------------------------------------------------------------
#  What it remembers: pictures.json in the data folder (the folders, the pictures
#  left out, how it changes by itself, and the pictures used lately).
# ---------------------------------------------------------------------------
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:UK = [Globalization.CultureInfo]::GetCultureInfo('en-GB')
$script:PictureTypes = @('.jpg', '.jpeg', '.png', '.bmp')
$script:Rotations = [ordered]@{ Off = 'Off'; SignIn = 'Each time I sign in'; Hourly = 'Every hour'; Daily = 'Every day at' }
$script:TaskName = 'Lock Screen Picker'
$script:StartupLinkName = 'Lock Screen Picker (next picture).lnk'

if (-not ('LockScreenPicker.Pic' -as [type])) {
    Add-Type -TypeDefinition @'
using System.ComponentModel;
namespace LockScreenPicker {
    public class Pic : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        void Say(string n) { var h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }
        public string Path { get; set; }
        public string Name { get; set; }
        public string Folder { get; set; }
        public long Bytes { get; set; }
        public System.DateTime Changed { get; set; }
        object thumb; public object Thumb { get { return thumb; } set { thumb = value; Say("Thumb"); } }
        string badge; public string Badge { get { return badge; } set { badge = value; Say("Badge"); Say("BadgeShown"); } }
        public string BadgeShown { get { return string.IsNullOrEmpty(badge) ? "Collapsed" : "Visible"; } }
        string size; public string Size { get { return size; } set { size = value; Say("Size"); } }
    }
}
'@
}

function Get-Plural([int]$N, [string]$Word) { if ($N -eq 1) { return "1 $Word" } else { return "$N $($Word)s" } }

function Read-State {
    $s = [ordered]@{ Folders = @(); LeftOut = @(); Rotation = 'Off'; DailyAt = '08:00'; Order = 'Shuffle'; History = @() }
    if (Test-Path -LiteralPath $script:StatePath) {
        try {
            $j = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.Folders) { $s.Folders = @($j.Folders | ForEach-Object { [string]$_ } | Where-Object { $_ }) }
            if ($j.LeftOut) { $s.LeftOut = @($j.LeftOut | ForEach-Object { [string]$_ } | Where-Object { $_ }) }
            if ($script:Rotations.Contains("$($j.Rotation)")) { $s.Rotation = [string]$j.Rotation }
            if ("$($j.DailyAt)" -match '^([01]\d|2[0-3]):[0-5]\d$') { $s.DailyAt = [string]$j.DailyAt }
            if ("$($j.Order)" -in 'Shuffle', 'InOrder') { $s.Order = [string]$j.Order }
            if ($j.History) { $s.History = @($j.History | Where-Object { $_.Path } | ForEach-Object { [pscustomobject]@{ Path = [string]$_.Path; When = [string]$_.When } }) }
        } catch { Write-AppLog "pictures.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}
function Save-State {
    $o = [pscustomobject]@{ Folders = @($script:State.Folders); LeftOut = @($script:State.LeftOut); Rotation = $script:State.Rotation; DailyAt = $script:State.DailyAt; Order = $script:State.Order; History = @($script:State.History) }
    $tmp = "$script:StatePath.tmp"
    [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $o -Depth 4), (New-Object Text.UTF8Encoding $false))
    if (Test-Path -LiteralPath $script:StatePath) { [IO.File]::Replace($tmp, $script:StatePath, [NullString]::Value) } else { [IO.File]::Move($tmp, $script:StatePath) }
}

function Test-LeftOut([string]$Path) { return ($script:State.LeftOut -contains $Path) }

function Get-AllPictures {
    <# Every picture in the folders (and the folders inside them), sorted by name; each one once. #>
    $seen = @{}
    $list = New-Object System.Collections.ArrayList
    foreach ($f in $script:State.Folders) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        foreach ($fi in (Get-ChildItem -LiteralPath $f -File -Recurse -ErrorAction SilentlyContinue)) {
            if ($script:PictureTypes -notcontains $fi.Extension.ToLowerInvariant()) { continue }
            if ($seen.ContainsKey($fi.FullName)) { continue }
            $seen[$fi.FullName] = $true
            $p = New-Object LockScreenPicker.Pic
            $p.Path = $fi.FullName; $p.Name = $fi.BaseName; $p.Folder = $fi.DirectoryName; $p.Bytes = $fi.Length; $p.Changed = $fi.LastWriteTime
            [void]$list.Add($p)
        }
    }
    return @($list | Sort-Object Name, Path)
}

function Get-NextPicture {
    <# The next one to use: at random (not one of the last few used) or the one after the last, in name order. Leaves out the ones left out. #>
    param([object[]]$All)
    $pool = @($All | Where-Object { -not (Test-LeftOut $_.Path) })
    if (-not $pool.Count) { return $null }
    $last = if (@($script:State.History).Count) { @($script:State.History)[0].Path } else { '' }
    if ($script:State.Order -eq 'InOrder') {
        # The one after the last one used, in the whole list (so a picture left out since doesn't send it back to the start).
        $at = -1
        for ($n = 0; $n -lt $All.Count; $n++) { if ($All[$n].Path -eq $last) { $at = $n; break } }
        for ($k = 1; $k -le $All.Count; $k++) { $c = $All[($at + $k) % $All.Count]; if (-not (Test-LeftOut $c.Path)) { return $c } }
        return $pool[0]
    }
    $recent = @(@($script:State.History) | Select-Object -First ([Math]::Min(10, [Math]::Max(0, $pool.Count - 1))) | ForEach-Object Path)
    $fresh = @($pool | Where-Object { $recent -notcontains $_.Path })
    if (-not $fresh.Count) { $fresh = @($pool | Where-Object { $_.Path -ne $last }) }
    if (-not $fresh.Count) { $fresh = $pool }
    return ($fresh | Get-Random)
}

# ---------------------------------------------------------------------------
#  The Windows lock screen (Windows' own LockScreen API; no admin needed)
# ---------------------------------------------------------------------------
$script:WinRtReady = $false
function Initialize-WinRt {
    if ($script:WinRtReady) { return }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.System.UserProfile.LockScreen, Windows.System.UserProfile, ContentType = WindowsRuntime]
    $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
    $m = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
    $script:AsTaskOp = @($m | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    $script:AsTaskAction = @($m | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' })[0]
    $script:WinRtReady = $true
}
function Wait-WinRt($Op, [type]$Type) {
    $t = $script:AsTaskOp.MakeGenericMethod($Type).Invoke($null, @($Op))
    [void]$t.Wait(30000)
    return $t.Result
}
function Wait-WinRtAction($Action) {
    $t = $script:AsTaskAction.Invoke($null, @($Action))
    if (-not $t.Wait(30000)) { throw 'Windows took too long to answer.' }
    if ($t.Exception) { throw $t.Exception.InnerException }
}

function Set-LockScreenPicture([string]$Path) {
    <# Puts the picture on the lock screen and notes it. LSP_SET_LOG (tests) notes it instead. #>
    if (-not (Test-Path -LiteralPath $Path)) { throw "The picture isn't there any more: $Path" }
    if ($env:LSP_SET_LOG) { Add-Content -LiteralPath $env:LSP_SET_LOG -Value $Path -Encoding UTF8 }
    else {
        Initialize-WinRt
        $file = Wait-WinRt ([Windows.Storage.StorageFile]::GetFileFromPathAsync($Path)) ([Windows.Storage.StorageFile])
        Wait-WinRtAction ([Windows.System.UserProfile.LockScreen]::SetImageFileAsync($file))
    }
    $script:State.History = @([pscustomobject]@{ Path = $Path; When = (Get-Date).ToString('yyyy-MM-dd HH:mm', $script:Inv) }) + @(@($script:State.History) | Where-Object { $_.Path -ne $Path } | Select-Object -First 29)
    Save-State
    Write-AppLog "Lock screen set to $Path"
}

function Get-LockScreenImage {
    <# The picture on the lock screen now, as a frozen image ($null if Windows won't say). LSP_NOW_PICTURE (tests) stands in for it. #>
    try {
        if ($env:LSP_NOW_PICTURE) { $bytes = [IO.File]::ReadAllBytes($env:LSP_NOW_PICTURE) }
        else {
            Initialize-WinRt
            $s = [Windows.System.UserProfile.LockScreen]::GetImageStream()
            if (-not $s) { return $null }
            $net = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($s)
            $ms = New-Object IO.MemoryStream; $net.CopyTo($ms); $net.Dispose()
            $bytes = $ms.ToArray()
        }
        $script:NowBytes = $bytes
        $bi = New-Object Windows.Media.Imaging.BitmapImage
        $bi.BeginInit(); $bi.StreamSource = New-Object IO.MemoryStream (, $bytes); $bi.DecodePixelWidth = 720; $bi.CacheOption = 'OnLoad'; $bi.EndInit(); $bi.Freeze()
        return $bi
    } catch { Write-AppLog "Couldn't read the lock screen picture: $($_.Exception.Message)"; return $null }
}

# ---------------------------------------------------------------------------
#  Changing by itself: a link in the Startup folder (at sign-in), or a task in
#  Task Scheduler (every hour or every day). Both run this script with -Next,
#  with no window, and are made only for you (no admin).
# ---------------------------------------------------------------------------
function Get-StartupDir { if ($env:LSP_STARTUP_DIR) { return $env:LSP_STARTUP_DIR }; return [Environment]::GetFolderPath('Startup') }
function Get-NextCommand {
    <# conhost --headless: PowerShell runs with no window at all. #>
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    return @{ File = (Join-Path $env:SystemRoot 'System32\conhost.exe'); Args = "--headless `"$ps`" -NoProfile -ExecutionPolicy Bypass -STA -File `"$PSCommandPath`" -Next" }
}
function Set-StartupLink([bool]$On) {
    $link = Join-Path (Get-StartupDir) $script:StartupLinkName
    if (-not $On) { if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force }; return }
    $c = Get-NextCommand
    $sh = New-Object -ComObject WScript.Shell
    $l = $sh.CreateShortcut($link)
    $l.TargetPath = $c.File; $l.Arguments = $c.Args; $l.WorkingDirectory = $script:ProgramDir
    $l.Description = 'Lock Screen Picker: the next lock screen picture'
    if ($script:AssetsDir) { $ico = Join-Path $script:AssetsDir 'Lock-Screen-Picker.ico'; if (Test-Path -LiteralPath $ico) { $l.IconLocation = $ico } }
    $l.Save()
}
function Set-RotationTask {
    <# Every hour or every day at a time; $null takes the task away. LSP_TASK_LOG (tests) notes what would be done instead. #>
    param([string]$Every, [string]$At)
    if ($env:LSP_TASK_LOG) { Add-Content -LiteralPath $env:LSP_TASK_LOG -Value "task: $(if ($Every) { "$Every $At" } else { 'removed' })" -Encoding UTF8; return }
    $have = Get-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -ErrorAction SilentlyContinue
    if (-not $Every) { if ($have) { Unregister-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -Confirm:$false }; return }
    $c = Get-NextCommand
    $action = New-ScheduledTaskAction -Execute $c.File -Argument $c.Args -WorkingDirectory $script:ProgramDir
    $time = [datetime]::ParseExact($At, 'HH:mm', $script:Inv)
    $trigger = New-ScheduledTaskTrigger -Daily -At $time
    if ($Every -eq 'Hourly') {
        $rep = (New-ScheduledTaskTrigger -Once -At $time -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration (New-TimeSpan -Days 1)).Repetition
        $trigger.Repetition = $rep
    }
    $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $who = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
    $task = New-ScheduledTask -Action $action -Trigger $trigger -Settings $set -Principal $who -Description 'Lock Screen Picker: puts the next picture on the lock screen.'
    [void](Register-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -InputObject $task -Force)
}
function Update-Rotation {
    <# Makes the Startup link and the task match the choice (and point at this copy of the app). #>
    $r = $script:State.Rotation
    Set-StartupLink ($r -eq 'SignIn')
    if ($r -in 'Hourly', 'Daily') { Set-RotationTask -Every $r -At $(if ($r -eq 'Hourly') { '00:00' } else { $script:State.DailyAt }) }
    else { Set-RotationTask -Every $null }
}

# ---------------------------------------------------------------------------
#  Windows Spotlight pictures: Windows keeps the ones it shows in a hidden
#  folder, without names. These copy the big landscape ones to a folder you choose.
# ---------------------------------------------------------------------------
function Get-SpotlightDir {
    if ($env:LSP_SPOTLIGHT_DIR) { return $env:LSP_SPOTLIGHT_DIR }
    return (Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.Windows.ContentDeliveryManager_cw5n1h2txyewy\LocalState\Assets')
}
function Get-PictureSize([string]$Path) {
    <# Width and height, read from the file's header only; $null when it isn't a picture. #>
    $fs = $null
    try {
        $fs = [IO.File]::OpenRead($Path)
        $d = [Windows.Media.Imaging.BitmapDecoder]::Create($fs, [Windows.Media.Imaging.BitmapCreateOptions]::DelayCreation, [Windows.Media.Imaging.BitmapCacheOption]::None)
        return @{ W = $d.Frames[0].PixelWidth; H = $d.Frames[0].PixelHeight; Jpeg = ($d -is [Windows.Media.Imaging.JpegBitmapDecoder]) }
    } catch { <# Spotlight keeps other files too: not a picture #> return $null } finally { if ($fs) { $fs.Dispose() } }
}
function Save-SpotlightPictures([string]$To) {
    <# Copies the Spotlight pictures at least 1920 wide and wider than tall, as .jpg, skipping ones already copied. Returns how many. #>
    $from = Get-SpotlightDir
    if (-not (Test-Path -LiteralPath $from)) { return -1 }
    $n = 0
    foreach ($f in Get-ChildItem -LiteralPath $from -File -ErrorAction SilentlyContinue) {
        if ($f.Length -lt 100KB) { continue }
        $sz = Get-PictureSize $f.FullName
        if (-not $sz -or -not $sz.Jpeg -or $sz.W -lt 1920 -or $sz.W -le $sz.H) { continue }
        $dest = Join-Path $To "Spotlight $($f.Name.Substring(0, [Math]::Min(12, $f.Name.Length))).jpg"
        if (Test-Path -LiteralPath $dest) { continue }
        Copy-Item -LiteralPath $f.FullName -Destination $dest
        $n++
    }
    return $n
}

function Format-Bytes([long]$B) { if ($B -ge 1MB) { return ('{0:N1} MB' -f ($B / 1MB)) } else { return ('{0:N0} KB' -f [Math]::Max(1, $B / 1KB)) } }
function Format-When([string]$Stored) {
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($Stored, 'yyyy-MM-dd HH:mm', $script:Inv, 'None', [ref]$d)) { return '' }
    $days = ((Get-Date).Date - $d.Date).Days
    if ($days -eq 0) { return "today at $($d.ToString('HH:mm'))" }
    if ($days -eq 1) { return "yesterday at $($d.ToString('HH:mm'))" }
    return $d.ToString('ddd d MMM yyyy, HH:mm', $script:UK)
}
#endregion DATA

#region SETTINGS
$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="520" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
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
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}; foreach ($n in 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnClose') { $f[$n] = $w.FindName($n) }
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'System' { $f.StSystem.IsChecked = $true } default { $f.StLight.IsChecked = $true } }
    foreach ($b in $f.StLight, $f.StDark, $f.StSystem) { $b.Add_Click({ $f.StMessage.Text = '' }) }
    $f.BtnClose.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StSystem.IsChecked) { 'System' } else { 'Light' }
            Save-AppSetting
            $f.StMessage.Foreground = Get-Brush 'Good'
            $f.StMessage.Text = if ($script:Settings.Look -ne $script:StartLook) { 'Saved. The new look is used the next time the app starts.' } else { 'Saved.' }
        })
    [void]$w.ShowDialog()
}
#endregion SETTINGS

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1720" Height="1100" MinWidth="1060" MinHeight="640" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSpotlight" Content="Spotlight pictures..." ToolTip="Copy the Windows Spotlight pictures this PC has shown into a folder of your own"/>
          <Button x:Name="BtnSaveNow" Content="Save the one on now..." ToolTip="Save a copy of the picture on the lock screen now"/>
          <Button x:Name="BtnNext" Style="{StaticResource Accent}" Margin="0" ToolTip="Put the next picture on the lock screen now">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72A;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Next picture now"/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Lock Screen Picker" FontSize="20" FontWeight="SemiBold"/>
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
      <Grid.ColumnDefinitions><ColumnDefinition Width="380"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>

      <!-- Left: what's on now, how it changes, the folders -->
      <ScrollViewer VerticalScrollBarVisibility="Auto">
        <StackPanel>
          <Border Style="{StaticResource Card}" Padding="14,10,14,14">
            <StackPanel>
              <TextBlock Text="On the lock screen now" Style="{StaticResource Section}" Margin="0,2,0,8"/>
              <Border CornerRadius="6" Background="{Band}" Height="170" ClipToBounds="True">
                <Grid>
                  <TextBlock Text="&#xE72E;" FontFamily="Segoe MDL2 Assets" FontSize="36" Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                  <Image x:Name="ImgNow" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality"/>
                </Grid>
              </Border>
              <TextBlock x:Name="TxtNow" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,8,0,0"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}" Padding="14,10,14,14" Margin="0,12,0,0">
            <StackPanel>
              <TextBlock Text="Change it by itself" Style="{StaticResource Section}" Margin="0,2,0,6"/>
              <RadioButton x:Name="RbOff" Content="Off: only when I choose" GroupName="Rot" Margin="0,4,0,0"/>
              <RadioButton x:Name="RbSignIn" Content="Each time I sign in" GroupName="Rot" Margin="0,8,0,0"/>
              <RadioButton x:Name="RbHourly" Content="Every hour" GroupName="Rot" Margin="0,8,0,0"/>
              <DockPanel Margin="0,8,0,0">
                <RadioButton x:Name="RbDaily" Content="Every day at" GroupName="Rot" VerticalAlignment="Center"/>
                <ComboBox x:Name="CmbAt" Width="96" Margin="10,0,0,0" HorizontalAlignment="Left"/>
              </DockPanel>
              <TextBlock Text="Which one next" Style="{StaticResource Label}"/>
              <StackPanel Orientation="Horizontal">
                <RadioButton x:Name="RbShuffle" Content="Any, at random" GroupName="Ord" Margin="0,4,22,0"/>
                <RadioButton x:Name="RbInOrder" Content="In name order" GroupName="Ord" Margin="0,4,0,0"/>
              </StackPanel>
              <TextBlock x:Name="TxtRotation" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,10,0,0"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Card}" Padding="14,10,14,14" Margin="0,12,0,0">
            <StackPanel>
              <TextBlock Text="Your wallpaper folders" Style="{StaticResource Section}" Margin="0,2,0,6"/>
              <ListBox x:Name="LstFolders" Style="{StaticResource MiniList}" Height="96">
                <ListBox.ItemTemplate><DataTemplate>
                  <StackPanel Margin="4,2" ToolTip="{Binding Path}">
                    <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Path}" FontSize="11" Foreground="{Soft}" TextTrimming="CharacterEllipsis"/>
                  </StackPanel>
                </DataTemplate></ListBox.ItemTemplate>
              </ListBox>
              <WrapPanel Margin="0,8,0,0">
                <Button x:Name="BtnAddFolder" Content="Add folder..." Style="{StaticResource Small}" Margin="0,0,6,0"/>
                <Button x:Name="BtnRemoveFolder" Content="Remove folder" Style="{StaticResource Small}" Margin="0,0,6,0" IsEnabled="False" ToolTip="Take the folder off the list (the pictures stay where they are)"/>
                <Button x:Name="BtnRescan" Content="Look again" Style="{StaticResource Small}" Margin="0" ToolTip="Find pictures added to the folders since (F5)"/>
              </WrapPanel>
            </StackPanel>
          </Border>
        </StackPanel>
      </ScrollViewer>

      <!-- Right: the pictures -->
      <DockPanel Grid.Column="2">
        <ListBox x:Name="LstTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" Foreground="{Ink}" Margin="0,0,0,8" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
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
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only pictures with these words in their name or folder"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>
        <!-- The picked picture -->
        <Border DockPanel.Dock="Bottom" Style="{StaticResource Card}" Padding="14,10" Margin="0,10,0,0">
          <Grid>
            <TextBlock x:Name="TxtPick" Text="Pick a picture to put it on the lock screen now, or to leave it out of the change-by-itself pictures. A double-click uses it straight away." Foreground="{Soft}" TextWrapping="Wrap" VerticalAlignment="Center"/>
            <DockPanel x:Name="PickPanel" Visibility="Collapsed">
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                <Button x:Name="BtnUse" Content="Use this one now" Style="{StaticResource Accent}" ToolTip="Put it on the lock screen (Enter)"/>
                <Button x:Name="BtnLeaveOut" Style="{StaticResource Small}"/>
                <Button x:Name="BtnOpenPic" Content="Open" Style="{StaticResource Small}" ToolTip="Open the picture"/>
                <Button x:Name="BtnShowFile" Content="Show in folder" Style="{StaticResource Small}" Margin="0"/>
              </StackPanel>
              <StackPanel VerticalAlignment="Center">
                <TextBlock x:Name="DtName" FontWeight="SemiBold" FontSize="15" TextTrimming="CharacterEllipsis"/>
                <TextBlock x:Name="DtInfo" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
              </StackPanel>
            </DockPanel>
          </Grid>
        </Border>
        <Border Style="{StaticResource Card}" Padding="8">
          <Grid>
            <StackPanel x:Name="EmptyPanel" Margin="12,10" Visibility="Collapsed">
              <TextBlock x:Name="TxtEmpty" Foreground="{Soft}" TextWrapping="Wrap"/>
              <StackPanel x:Name="EmptyButtons" Orientation="Horizontal" Margin="0,14,0,0">
                <Button x:Name="BtnEmptyAdd" Content="Add a folder..." Style="{StaticResource Accent}"/>
              </StackPanel>
            </StackPanel>
            <ListBox x:Name="LstPics" BorderThickness="0" Background="Transparent" Foreground="{Ink}" ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.ScrollUnit="Pixel">
              <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
              <ListBox.ItemContainerStyle>
                <Style TargetType="ListBoxItem">
                  <Setter Property="Cursor" Value="Hand"/>
                  <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
                    <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="3" CornerRadius="8" Padding="4" Margin="2">
                      <ContentPresenter/>
                    </Border>
                    <ControlTemplate.Triggers>
                      <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
                      <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
                    </ControlTemplate.Triggers>
                  </ControlTemplate></Setter.Value></Setter>
                </Style>
              </ListBox.ItemContainerStyle>
              <ListBox.ItemTemplate><DataTemplate>
                <StackPanel Width="224">
                  <Border Height="126" CornerRadius="5" Background="{Band}" ClipToBounds="True">
                    <Grid>
                      <Image Source="{Binding Thumb}" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality"/>
                      <Border Background="{Page}" Opacity="0.92" CornerRadius="4" Padding="7,2" Margin="6" HorizontalAlignment="Left" VerticalAlignment="Top" Visibility="{Binding BadgeShown}">
                        <TextBlock Text="{Binding Badge}" FontSize="11" FontWeight="SemiBold"/>
                      </Border>
                    </Grid>
                  </Border>
                  <TextBlock Text="{Binding Name}" FontSize="12" Margin="2,5,2,0" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Size}" FontSize="11" Foreground="{Soft}" Margin="2,1,2,0" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </Border>
      </DockPanel>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    if (-not $script:UI) { return }
    $script:UI.TxtStatus.Text = $Text
    $script:UI.TxtStatus.Foreground = Get-Brush $Tone
}
function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

# Thumbnails are made a few at a time in the background of the window, so it never freezes.
$script:ThumbQueue = New-Object System.Collections.Queue
function Start-Thumbs([object[]]$Pics) {
    $script:ThumbQueue.Clear()
    foreach ($p in $Pics) { if (-not $p.Thumb) { $script:ThumbQueue.Enqueue($p) } }
    if ($script:ThumbQueue.Count) { $script:ThumbTimer.Start() }
}
function Step-Thumbs {
    $until = [DateTime]::Now.AddMilliseconds(40)
    while ($script:ThumbQueue.Count -and [DateTime]::Now -lt $until) {
        $p = $script:ThumbQueue.Dequeue()
        if ($p.Thumb) { continue }
        try {
            $bytes = [IO.File]::ReadAllBytes($p.Path)
            $bi = New-Object Windows.Media.Imaging.BitmapImage
            $bi.BeginInit(); $bi.StreamSource = New-Object IO.MemoryStream (, $bytes); $bi.DecodePixelWidth = 300; $bi.CacheOption = 'OnLoad'; $bi.EndInit(); $bi.Freeze()
            $p.Thumb = $bi
            $sz = Get-PictureSize $p.Path
            $p.Size = if ($sz) { "$($sz.W) x $($sz.H)  ·  $(Format-Bytes $p.Bytes)$(if ($sz.H -gt $sz.W) { '  ·  portrait' })" } else { Format-Bytes $p.Bytes }
        } catch { $p.Size = "Can't be opened"; Write-AppLog "Thumbnail for $($p.Path): $($_.Exception.Message)" }
    }
    if (-not $script:ThumbQueue.Count) { $script:ThumbTimer.Stop() }
}

function Update-Badges {
    $last = if (@($script:State.History).Count) { @($script:State.History)[0].Path } else { '' }
    foreach ($p in $script:Pics) {
        $p.Badge = if ($p.Path -eq $last) { 'On now' } elseif (Test-LeftOut $p.Path) { 'Left out' } else { '' }
    }
}

function Read-Pictures {
    <# Looks through the folders again (keeping the thumbnails already made). #>
    $old = @{}; foreach ($p in @($script:Pics)) { if ($p.Thumb) { $old[$p.Path] = $p } }
    $script:Pics = @(Get-AllPictures | ForEach-Object { if ($old.ContainsKey($_.Path) -and $old[$_.Path].Changed -eq $_.Changed) { $old[$_.Path] } else { $_ } })
    Update-Badges
}

function Show-Folders {
    $ui = $script:UI
    $ui.LstFolders.ItemsSource = @($script:State.Folders | ForEach-Object { [pscustomobject]@{ Name = $(if (Split-Path -Leaf $_) { Split-Path -Leaf $_ } else { $_ }); Path = $_ } })
    $ui.BtnRemoveFolder.IsEnabled = $false
}

function Show-Pictures {
    param($Select)
    $ui = $script:UI
    if (-not $Select -and $ui.LstPics.SelectedItem) { $Select = $ui.LstPics.SelectedItem }
    $words = @($ui.TxtFind.Text.Trim().ToLowerInvariant() -split '\s+' | Where-Object { $_ })
    $base = @($script:Pics | Where-Object {
            $t = "$($_.Name) $($_.Folder)".ToLowerInvariant()
            foreach ($w in $words) { if (-not $t.Contains($w)) { return $false } }
            return $true
        })
    $used = @(@($script:State.History) | ForEach-Object Path)
    $out = @($base | Where-Object { Test-LeftOut $_.Path })
    $recent = @(foreach ($u in $used) { $base | Where-Object { $_.Path -eq $u } | Select-Object -First 1 })
    $tabs = @(
        [pscustomobject]@{ Key = 'All'; Name = 'Pictures'; Count = $base.Count },
        [pscustomobject]@{ Key = 'Out'; Name = 'Left out'; Count = $out.Count },
        [pscustomobject]@{ Key = 'Recent'; Name = 'Used lately'; Count = $recent.Count })
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = $tabs
    $ui.LstTabs.SelectedItem = @($tabs | Where-Object { $_.Key -eq $script:Tab })[0]
    $script:TabsLoading = $false
    $show = switch ($script:Tab) { 'Out' { $out } 'Recent' { $recent } default { $base } }
    $script:Loading = $true
    # A typed list, so the window sees the pictures themselves (not PowerShell wrappers) and redraws each thumbnail when it's ready.
    $items = New-Object 'System.Collections.Generic.List[LockScreenPicker.Pic]'
    foreach ($p in $show) { $items.Add($p) }
    $ui.LstPics.ItemsSource = $items
    if ($Select -and @($show) -contains $Select) { $ui.LstPics.SelectedItem = $Select; $ui.LstPics.ScrollIntoView($Select) }
    $script:Loading = $false
    Start-Thumbs @($show)
    $ui.TxtSummary.Text = "$(Get-Plural @($script:Pics).Count 'picture') in $(Get-Plural @($script:State.Folders).Count 'folder')$(if ($out.Count) { "  ·  $($out.Count) left out" })  ·  changes: $($script:Rotations[$script:State.Rotation].ToLowerInvariant())$(if ($script:State.Rotation -eq 'Daily') { " $($script:State.DailyAt)" })"
    $ui.EmptyPanel.Visibility = if (@($show).Count) { 'Collapsed' } else { 'Visible' }
    $ui.LstPics.Visibility = if (@($show).Count) { 'Visible' } else { 'Collapsed' }
    $ui.EmptyButtons.Visibility = if (@($script:State.Folders).Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtEmpty.Text = if (-not @($script:State.Folders).Count) { 'Add a folder of your wallpapers (JPG, PNG or BMP pictures; the folders inside it are looked through too). Then pick one for the lock screen, or have it change by itself.' }
        elseif (-not @($script:Pics).Count) { 'No pictures were found in the folders. Lock Screen Picker uses JPG, PNG and BMP pictures.' }
        elseif ($words.Count) { 'Nothing matches. Clear empties the find box.' }
        elseif ($script:Tab -eq 'Out') { 'Nothing is left out: every picture can come up when it changes by itself.' }
        elseif ($script:Tab -eq 'Recent') { 'No pictures used yet.' }
        else { 'Nothing here.' }
    Show-Picked
}

function Show-Picked {
    $ui = $script:UI
    $p = $ui.LstPics.SelectedItem
    $ui.PickPanel.Visibility = if ($p) { 'Visible' } else { 'Collapsed' }
    $ui.TxtPick.Visibility = if ($p) { 'Collapsed' } else { 'Visible' }
    if (-not $p) { return }
    $ui.DtName.Text = $p.Name; $ui.DtInfo.ToolTip = $p.Path
    $h = @($script:State.History | Where-Object { $_.Path -eq $p.Path })[0]
    $ui.DtInfo.Text = (@($p.Size, "in $(Split-Path -Leaf $p.Folder)", $(if ($h) { "used $(Format-When $h.When)" } else { '' })) | Where-Object { $_ }) -join '  ·  '
    $ui.BtnLeaveOut.Content = if (Test-LeftOut $p.Path) { 'Put it back' } else { 'Leave it out' }
    $ui.BtnLeaveOut.ToolTip = if (Test-LeftOut $p.Path) { 'Let it come up again when the picture changes by itself' } else { "Don't use it when the picture changes by itself (Delete)" }
}

function Show-Now {
    $ui = $script:UI
    $ui.ImgNow.Source = Get-LockScreenImage
    $h = @($script:State.History)[0]
    $ui.TxtNow.Text = if ($h) { "Put there by Lock Screen Picker $(Format-When $h.When): $([IO.Path]::GetFileName($h.Path))" } else { 'Not put there by Lock Screen Picker yet.' }
}

function Show-Rotation {
    $ui = $script:UI
    $script:RotLoading = $true
    switch ($script:State.Rotation) { 'SignIn' { $ui.RbSignIn.IsChecked = $true } 'Hourly' { $ui.RbHourly.IsChecked = $true } 'Daily' { $ui.RbDaily.IsChecked = $true } default { $ui.RbOff.IsChecked = $true } }
    $ui.CmbAt.SelectedItem = $script:State.DailyAt
    if ($script:State.Order -eq 'InOrder') { $ui.RbInOrder.IsChecked = $true } else { $ui.RbShuffle.IsChecked = $true }
    $ui.CmbAt.IsEnabled = ($script:State.Rotation -eq 'Daily')
    $script:RotLoading = $false
    $ui.TxtRotation.Text = switch ($script:State.Rotation) {
        'SignIn' { 'A new picture is put on the lock screen each time you sign in to Windows (a link in your Startup folder does it, with no window).' }
        'Hourly' { 'A new picture every hour, from a task in Task Scheduler made just for you. If the PC was off, it catches up when it starts.' }
        'Daily' { "A new picture every day at $($script:State.DailyAt), from a task in Task Scheduler made just for you. If the PC was off then, it catches up when it starts." }
        default { 'The lock screen keeps its picture until you choose another here.' }
    }
}

function Save-Rotation {
    <# The radio buttons and time were changed: remember, and make the link or task match. #>
    if ($script:RotLoading) { return }
    $ui = $script:UI
    $script:State.Rotation = if ($ui.RbSignIn.IsChecked) { 'SignIn' } elseif ($ui.RbHourly.IsChecked) { 'Hourly' } elseif ($ui.RbDaily.IsChecked) { 'Daily' } else { 'Off' }
    if ($ui.CmbAt.SelectedItem) { $script:State.DailyAt = [string]$ui.CmbAt.SelectedItem }
    $script:State.Order = if ($ui.RbInOrder.IsChecked) { 'InOrder' } else { 'Shuffle' }
    Save-State
    try { Update-Rotation; Set-Status "Saved: $($script:Rotations[$script:State.Rotation].ToLowerInvariant())$(if ($script:State.Rotation -eq 'Daily') { " $($script:State.DailyAt)" })." 'Good' }
    catch { Write-AppLog "Couldn't set up the change: $($_.Exception.Message)"; Set-Status "Couldn't set that up: $($_.Exception.Message)" 'Bad' }
    Show-Rotation; Show-Pictures
}

function Use-Picture($Pic) {
    if (-not $Pic) { return }
    Set-LockScreenPicture $Pic.Path
    Update-Badges; Show-Now; Show-Pictures -Select $Pic
    Set-Status "$($Pic.Name) is on the lock screen now (Windows+L to see it)." 'Good'
}
function Use-Next {
    $p = Get-NextPicture $script:Pics
    if (-not $p) { Set-Status $(if (@($script:Pics).Count) { 'Every picture is left out: put one back first.' } else { 'Add a folder of pictures first.' }) 'Bad'; return }
    Use-Picture $p
}
function Switch-LeftOut {
    $p = $script:UI.LstPics.SelectedItem; if (-not $p) { return }
    if (Test-LeftOut $p.Path) { $script:State.LeftOut = @($script:State.LeftOut | Where-Object { $_ -ne $p.Path }); $m = "$($p.Name) can come up again." }
    else { $script:State.LeftOut = @($script:State.LeftOut) + $p.Path; $m = "$($p.Name) is left out." }
    Save-State; Update-Badges; Show-Pictures -Select $p; Set-Status $m 'Good'
}

function Add-PictureFolder {
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Choose a folder of wallpapers'
    if ($dlg.ShowDialog($script:Window) -ne 'OK' -or -not $dlg.SelectedPath) { return }
    $p = $dlg.SelectedPath
    if (@($script:State.Folders | Where-Object { $_ -ieq $p }).Count) { Set-Status 'That folder is on the list already.' 'Warn'; return }
    $script:State.Folders = @($script:State.Folders) + $p
    Save-State; Show-Folders; Read-Pictures; Show-Pictures
    Set-Status "Added $(Split-Path -Leaf $p). Found $(Get-Plural @($script:Pics).Count 'picture') in all." 'Good'
}
function Remove-PictureFolder {
    $f = [string]$script:UI.LstFolders.SelectedItem.Path; if (-not $f) { return }
    $script:State.Folders = @($script:State.Folders | Where-Object { $_ -ne $f })
    Save-State; Show-Folders; Read-Pictures; Show-Pictures
    Set-Status "Took $(Split-Path -Leaf $f) off the list (its pictures are still there)." 'Good'
}

function Save-NowPicture {
    param([string]$Path)
    if (-not $script:NowBytes) { [void](Get-LockScreenImage) }
    if (-not $script:NowBytes) { Set-Status "Windows didn't give the lock screen picture." 'Bad'; return }
    $file = $Path
    if (-not $file) {
        $dlg = New-Object Microsoft.Win32.SaveFileDialog
        $dlg.Title = 'Save the lock screen picture'; $dlg.Filter = 'JPEG picture|*.jpg'; $dlg.FileName = "Lock screen $((Get-Date).ToString('yyyy-MM-dd HHmm')).jpg"
        if (-not $dlg.ShowDialog($script:Window)) { return }
        $file = $dlg.FileName
    }
    [IO.File]::WriteAllBytes($file, $script:NowBytes)
    Set-Status "Saved $file." 'Good'
}

function Copy-Spotlight {
    param([string]$To)
    if (-not $To) {
        if (-not (Show-AppMessage "Windows Spotlight shows a new photo on the lock screen most days, and keeps the latest ones in a hidden folder, with no names. This copies the big landscape ones (1920 pixels wide or more) into a folder you choose, as JPG pictures, so they can be wallpapers here too. Ones copied before are skipped." 'Spotlight pictures' 'Choose a folder...' 'Cancel')) { return }
        $dlg = New-Object HomeTools.FolderDialog
        $dlg.Description = 'Choose where to copy the Spotlight pictures'
        if ($dlg.ShowDialog($script:Window) -ne 'OK' -or -not $dlg.SelectedPath) { return }
        $To = $dlg.SelectedPath
    }
    $n = Save-SpotlightPictures $To
    if ($n -lt 0) { Set-Status "There's no Spotlight folder on this PC (Spotlight may never have been on)." 'Warn'; return }
    $onList = @($script:State.Folders | Where-Object { $To -ieq $_ -or $To.StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) }).Count
    if ($n -and -not $onList) { $script:State.Folders = @($script:State.Folders) + $To; Save-State; Show-Folders }
    Read-Pictures; Show-Pictures
    Set-Status $(if ($n) { "Copied $(Get-Plural $n 'Spotlight picture') to $To$(if (-not $onList) { ', and added the folder' })." } else { 'No new Spotlight pictures to copy.' }) 'Good'
}

function Show-MenuOn([Windows.Controls.Button]$Button, [object[]]$Items) {
    $menu = New-Object Windows.Controls.ContextMenu
    $rd = New-Object Windows.ResourceDictionary; $rd.MergedDictionaries.Add($script:Window.Resources); $menu.Resources = $rd
    for ($n = 0; $n -lt $Items.Count; $n += 2) {
        $mi = New-Object Windows.Controls.MenuItem; $mi.Header = $Items[$n]; $mi.Tag = $Items[$n + 1]
        $mi.Add_Click({ $a = $this.Tag; Invoke-Safely { & $a } })
        [void]$menu.Items.Add($mi)
    }
    $menu.PlacementTarget = $Button; $menu.Placement = 'Bottom'; $menu.IsOpen = $true
}
#endregion SCREEN


# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
$script:State = Read-State
if ($Next) {
    # Run by the Startup link or the task: the next picture, no window.
    try {
        $p = Get-NextPicture @(Get-AllPictures)
        if ($p) { Set-LockScreenPicture $p.Path } else { Write-AppLog 'Next: no pictures to use.' }
    } catch { Write-AppLog "Next: $($_.Exception.Message)"; exit 1 }
    exit 0
}

$script:StartLook = $script:Settings.Look
$script:Tab = 'All'
$script:Pics = @()
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, 1720)
    $window.Height = [Math]::Min($area.Height, 1100)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 1000 -and $ht -ge 600 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnSpotlight', 'BtnSaveNow', 'BtnNext', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'ImgNow', 'TxtNow',
                   'RbOff', 'RbSignIn', 'RbHourly', 'RbDaily', 'CmbAt', 'RbShuffle', 'RbInOrder', 'TxtRotation', 'LstFolders', 'BtnAddFolder', 'BtnRemoveFolder', 'BtnRescan',
                   'LstTabs', 'BtnClearFind', 'TxtFind', 'TxtFindHint', 'TxtPick', 'PickPanel', 'BtnUse', 'BtnLeaveOut', 'BtnOpenPic', 'BtnShowFile', 'DtName', 'DtInfo',
                   'EmptyPanel', 'TxtEmpty', 'EmptyButtons', 'BtnEmptyAdd', 'LstPics') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Lock-Screen-Picker.png'
    for ($h = 0; $h -lt 24; $h++) { foreach ($m in '00', '30') { [void]$ui.CmbAt.Items.Add(('{0:00}:{1}' -f $h, $m)) } }
    if (-not $ui.CmbAt.Items.Contains($script:State.DailyAt)) { [void]$ui.CmbAt.Items.Add($script:State.DailyAt) }
    $script:ThumbTimer = New-Object Windows.Threading.DispatcherTimer
    $script:ThumbTimer.Interval = [TimeSpan]::FromMilliseconds(15)
    $script:ThumbTimer.Add_Tick({ Step-Thumbs })

    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.BtnNext.Add_Click({ Invoke-Safely { Use-Next } })
    $ui.BtnSaveNow.Add_Click({ Invoke-Safely { Save-NowPicture } })
    $ui.BtnSpotlight.Add_Click({ Invoke-Safely { Copy-Spotlight } })
    foreach ($rb in $ui.RbOff, $ui.RbSignIn, $ui.RbHourly, $ui.RbDaily, $ui.RbShuffle, $ui.RbInOrder) { $rb.Add_Checked({ Invoke-Safely { Save-Rotation } }) }
    $ui.CmbAt.Add_SelectionChanged({ Invoke-Safely { Save-Rotation } })
    $ui.LstFolders.Add_SelectionChanged({ $ui.BtnRemoveFolder.IsEnabled = $null -ne $ui.LstFolders.SelectedItem })
    $ui.BtnAddFolder.Add_Click({ Invoke-Safely { Add-PictureFolder } })
    $ui.BtnEmptyAdd.Add_Click({ Invoke-Safely { Add-PictureFolder } })
    $ui.BtnRemoveFolder.Add_Click({ Invoke-Safely { Remove-PictureFolder } })
    $ui.BtnRescan.Add_Click({ Invoke-Safely { Read-Pictures; Show-Pictures; Set-Status "Found $(Get-Plural @($script:Pics).Count 'picture')." 'Good' } })
    $ui.LstTabs.Add_SelectionChanged({ if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }; $script:Tab = $ui.LstTabs.SelectedItem.Key; Invoke-Safely { Show-Pictures } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; $ui.TxtFind.Focus() | Out-Null })
    $ui.TxtFind.Add_TextChanged({ $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; Invoke-Safely { Show-Pictures } })
    $ui.LstPics.Add_SelectionChanged({ if (-not $script:Loading) { Show-Picked } })
    $ui.LstPics.Add_MouseDoubleClick({ Invoke-Safely { Use-Picture $ui.LstPics.SelectedItem } })
    $ui.LstPics.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { $e.Handled = $true; Invoke-Safely { Use-Picture $ui.LstPics.SelectedItem } } elseif ($e.Key -eq 'Delete') { $e.Handled = $true; Invoke-Safely { Switch-LeftOut } } })
    $ui.BtnUse.Add_Click({ Invoke-Safely { Use-Picture $ui.LstPics.SelectedItem } })
    $ui.BtnLeaveOut.Add_Click({ Invoke-Safely { Switch-LeftOut } })
    $ui.BtnOpenPic.Add_Click({ $p = $ui.LstPics.SelectedItem; if ($p) { try { Start-Process -FilePath $p.Path } catch { Set-Status "Couldn't open it: $($_.Exception.Message)" 'Bad' } } })
    $ui.BtnShowFile.Add_Click({ $p = $ui.LstPics.SelectedItem; if ($p) { Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$($p.Path)`"" } })
    $window.Add_PreviewKeyDown({
            param($s, $e)
            $ctrl = [Windows.Input.Keyboard]::Modifiers -band [Windows.Input.ModifierKeys]::Control
            if ($ctrl -and $e.Key -eq 'F') { $e.Handled = $true; $ui.TxtFind.Focus() | Out-Null; $ui.TxtFind.SelectAll() }
            elseif ($e.Key -eq 'F5') { $e.Handled = $true; Invoke-Safely { Read-Pictures; Show-Pictures } }
            elseif ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help }
        })
    $window.Add_ContentRendered({
            Invoke-Safely {
                Show-Rotation; Show-Folders; Show-Now
                Read-Pictures; Show-Pictures
                # Point the link or task at this copy of the app (a new version is in a new folder).
                if ($script:State.Rotation -ne 'Off') { try { Update-Rotation } catch { Write-AppLog "Couldn't refresh the change: $($_.Exception.Message)" } }
                if ($env:LSP_TEST_HOOK) { . $env:LSP_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
            $script:ThumbTimer.Stop()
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
