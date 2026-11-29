#Requires -Version 5.1
<#
    Windows AIO Builder
    Windows 7 / 8 / 8.1 / 10 / 11 ISO'larını tek bir kurulum ISO'sunda birleştirir.
    Sürücü ve dil paketi entegrasyonu, Windows 11 kontrol atlama, WIM/ESD, SWM bölme.
    Gereksinimler: Windows 10/11, PowerShell 5.1, yönetici yetkisi, ISO için Windows ADK (oscdimg.exe)
#>
param(
    [switch]$NoElevate,
    [switch]$HideConsole,
    [string]$Snapshot,
    [string[]]$TestIsos,  # test: verilen ISO'ları gerçek arayüz akışıyla tara, sonra görüntü al
    [string]$AppDir,     # EXE başlatıcısından: exe'nin bulunduğu klasör (tools\ burada)
    [string]$AppIcon     # EXE başlatıcısından: simgesi pencereye uygulanacak exe
)

$AppVersion = '1.5.0'
$ScriptPath = $PSCommandPath
$ScriptDir  = if ($AppDir -and (Test-Path -LiteralPath $AppDir)) { $AppDir } else { Split-Path -Parent $PSCommandPath }
$ToolsDir   = Join-Path $ScriptDir 'tools'

# ============================================================ Arayüz dili
# Varsayılan İngilizce. Türkçe dışındaki dillerde betik, dosyanın sonundaki çeviri tablosu
# uygulanmış geçici bir kopyasıyla çalışır (arayüz, iletiler, günlük ve arka plan işleri birlikte).
$I18nApplied = $false
$UiLang = 'en'
try { $__l = (Get-ItemProperty -Path 'HKCU:\Software\WindowsAIOBuilder' -Name Lang -ErrorAction Stop).Lang; if ($__l -in 'en', 'tr') { $UiLang = $__l } } catch { }
if ($env:AIO_LANG -in 'en', 'tr') { $UiLang = $env:AIO_LANG }
if (-not $I18nApplied -and $UiLang -ne 'tr' -and $PSCommandPath) {
    $__i18nFile = $null
    try {
        $__src = [IO.File]::ReadAllText($PSCommandPath)
        $__tag = '<' + '#I18N:'
        $__cut = $__src.IndexOf($__tag)
        $__m = [regex]::Match($__src, [regex]::Escape($__tag + $UiLang) + '\r?\n(.*?)\r?\nI18N#>', 'Singleline')
        if ($__cut -gt 0 -and $__m.Success) {
            $__map = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
            foreach ($__ln in ($__m.Groups[1].Value -split '\r?\n')) { $__i = $__ln.IndexOf("`t"); if ($__i -gt 0) { $__map[$__ln.Substring(0, $__i)] = $__ln.Substring($__i + 1) } }
            $__rx = New-Object regex ((@($__map.Keys | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) })) -join '|')
            $__code = $__rx.Replace($__src.Substring(0, $__cut), [Text.RegularExpressions.MatchEvaluator]{ param($x) $__map[$x.Value] })
            $__code = ([regex]'\$I18nApplied = \$false').Replace($__code, '$I18nApplied = $true', 1)
            $__code = ([regex]'\$ScriptPath = \$PSCommandPath').Replace($__code, ('$ScriptPath = ''' + $PSCommandPath.Replace("'", "''") + ''''), 1)
            $__dir = Join-Path $env:TEMP 'WindowsAIOBuilder_i18n'
            New-Item -ItemType Directory -Path $__dir -Force | Out-Null
            $__i18nFile = Join-Path $__dir ("AIO-Builder.$UiLang." + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.ps1')
            [IO.File]::WriteAllText($__i18nFile, $__code, (New-Object Text.UTF8Encoding $true))
        }
    } catch { $__i18nFile = $null }
    if ($__i18nFile) {
        $__args = @{} + $PSBoundParameters
        if (-not $__args.ContainsKey('AppDir')) { $__args['AppDir'] = Split-Path -Parent $PSCommandPath }
        Remove-Variable -Name __src, __code, __map, __rx, __m, __cut, __tag, __ln, __i, __dir -ErrorAction SilentlyContinue
        try { & $__i18nFile @__args } finally { Remove-Item -LiteralPath $__i18nFile -Force -ErrorAction SilentlyContinue }
        exit
    }
}

# ============================================================ Yönetici yetkisi
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin -and -not $NoElevate -and -not $Snapshot) {
    try {
        $elArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$ScriptPath`"", '-HideConsole', '-AppDir', "`"$($ScriptDir.TrimEnd('\'))`"")
        if ($AppIcon) { $elArgs += @('-AppIcon', "`"$AppIcon`"") }
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden -ArgumentList $elArgs
    } catch {
        Add-Type -AssemblyName PresentationFramework
        [void][System.Windows.MessageBox]::Show('Bu program yönetici yetkisi gerektirir (DISM kullanır).',
            'Windows AIO Builder', 'OK', 'Error')
    }
    exit
}

if ($HideConsole) {
    try {
        Add-Type -Name Win32 -Namespace AIONative -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
'@
        [void][AIONative.Win32]::ShowWindow([AIONative.Win32]::GetConsoleWindow(), 0)
    } catch { }
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

# ============================================================ Veri modelleri
if (-not ('AIO.EditionItem' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.ComponentModel;
namespace AIO {
    public class Notify : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        protected void On(string n) { var h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }
    }
    public class EditionItem : Notify {
        bool _sel = true; string _name;
        public bool Selected { get { return _sel; } set { _sel = value; On("Selected"); } }
        public string DisplayName { get { return _name; } set { _name = value; On("DisplayName"); } }
        public string IsoPath { get; set; }
        public string IsoName { get; set; }
        public string ImageRel { get; set; }
        public int Index { get; set; }
        public string Family { get; set; }
        public string Arch { get; set; }
        public string Build { get; set; }
        public long Size { get; set; }
        public string SizeText { get; set; }
        public string EditionId { get; set; }
        public string Lang { get; set; }
        string _prof = "(Geçerli seçimler)"; string _te = ""; string _key = "";
        public string Profile { get { return _prof; } set { _prof = value; On("Profile"); } }
        public string TargetEdition { get { return _te; } set { _te = value; On("TargetEdition"); } }
        public string ProductKey { get { return _key; } set { _key = value; On("ProductKey"); } }
    }
    public class ServiceItem : Notify {
        string _n = "Değiştirme";
        public string Name { get; set; }
        public string Display { get; set; }
        public string Original { get; set; }
        public string NewStart { get { return _n; } set { _n = value; On("NewStart"); } }
    }
    public class UserItem : Notify {
        string _n = ""; string _p = ""; string _g = "Administrators";
        public string Name { get { return _n; } set { _n = value; On("Name"); } }
        public string Password { get { return _p; } set { _p = value; On("Password"); } }
        public string Group { get { return _g; } set { _g = value; On("Group"); } }
    }
    public class SetupLang : Notify {
        string _title;
        public string Title { get { return _title; } set { _title = value; On("Title"); } }
        public string IsoPath { get; set; }
        public string IsoName { get; set; }
        public string Lang { get; set; }
        public string Family { get; set; }
        public string Arch { get; set; }
    }
    public class PathItem : Notify {
        string _t = "Tümü"; string _a = "Tümü"; string _w = "Kurulum sonu (SİSTEM)"; string _i;
        public string Path { get; set; }
        public string Info { get { return _i; } set { _i = value; On("Info"); } }
        public string When { get { return _w; } set { _w = value; On("When"); } }
        public string Lang { get; set; }
        public string Target { get { return _t; } set { _t = value; On("Target"); } }
        public string ArchTarget { get { return _a; } set { _a = value; On("ArchTarget"); } }
    }
    public class CatUpdateItem : Notify {
        bool _s;
        public bool Selected { get { return _s; } set { _s = value; On("Selected"); } }
        public string Product { get; set; }
        public string Kind { get; set; }
        public string Title { get; set; }
        public string Kb { get; set; }
        public string DateText { get; set; }
        public string SizeText { get; set; }
        public string Id { get; set; }
        public string Family { get; set; }
        public string Build { get; set; }
        public string Arch { get; set; }
        public int Order { get; set; }
        public string Sort { get; set; }
        public long Size { get; set; }
    }
    public class NamedItem {
        public string Id { get; set; }
        public string Name { get; set; }
        public override string ToString() { return Name; }
    }
    public class IsoSource {
        public string Path { get; set; }
        public string Label { get; set; }
        public string Family { get; set; }
        public string Arch { get; set; }
        public string Lang { get; set; }
        public override string ToString() { return Label; }
    }
}
'@
}

# ============================================================ Arayüz (XAML)
$xamlText = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:sys="clr-namespace:System;assembly=mscorlib"
        Title="Windows AIO Builder" Width="1220" Height="800" MinWidth="1020" MinHeight="660"
        WindowStartupLocation="CenterScreen" WindowStyle="None" ResizeMode="CanResize" AllowDrop="True"
        Background="#F3EFE6" Foreground="#1F1C16" FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13"
        UseLayoutRounding="True" TextOptions.TextFormattingMode="Display">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="48" ResizeBorderThickness="6" CornerRadius="0" GlassFrameThickness="0" UseAeroCaptionButtons="False"/>
  </WindowChrome.WindowChrome>

  <Window.Resources>
    <SolidColorBrush x:Key="Card"   Color="#FFFDF8"/>
    <SolidColorBrush x:Key="Card2"  Color="#EFE9DC"/>
    <SolidColorBrush x:Key="Line"   Color="#E2DACB"/>
    <SolidColorBrush x:Key="Text"   Color="#1F1C16"/>
    <SolidColorBrush x:Key="Sub"    Color="#6E675A"/>
    <SolidColorBrush x:Key="Accent" Color="#E8590C"/>
    <SolidColorBrush x:Key="AccentHi" Color="#C2410C"/>

    <x:Array x:Key="Targets" Type="sys:String">
      <sys:String>Tümü</sys:String>
      <sys:String>Windows 7</sys:String>
      <sys:String>Windows 8</sys:String>
      <sys:String>Windows 8.1</sys:String>
      <sys:String>Windows 10</sys:String>
      <sys:String>Windows 11</sys:String>
    </x:Array>
    <x:Array x:Key="Archs" Type="sys:String">
      <sys:String>Tümü</sys:String>
      <sys:String>x64</sys:String>
      <sys:String>x86</sys:String>
    </x:Array>
    <x:Array x:Key="StartTypes" Type="sys:String">
      <sys:String>Değiştirme</sys:String>
      <sys:String>Otomatik</sys:String>
      <sys:String>Otomatik (gecikmeli)</sys:String>
      <sys:String>El ile</sys:String>
      <sys:String>Devre dışı</sys:String>
    </x:Array>
    <x:Array x:Key="PostWhen" Type="sys:String">
      <sys:String>Kurulum sonu (SİSTEM)</sys:String>
      <sys:String>İlk oturum (kullanıcı)</sys:String>
    </x:Array>
    <x:Array x:Key="UserGroups" Type="sys:String">
      <sys:String>Administrators</sys:String>
      <sys:String>Users</sys:String>
    </x:Array>

    <Style x:Key="ThumbS" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Thumb"><Border CornerRadius="4" Background="#CFC6B4"/></ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="10"/>
      <Setter Property="MinWidth" Value="10"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ScrollBar">
          <Track x:Name="PART_Track" Orientation="Vertical" IsDirectionReversed="True">
            <Track.Thumb><Thumb Style="{StaticResource ThumbS}" Margin="2"/></Track.Thumb>
          </Track>
        </ControlTemplate>
      </Setter.Value></Setter>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Width" Value="Auto"/>
          <Setter Property="MinWidth" Value="0"/>
          <Setter Property="Height" Value="10"/>
          <Setter Property="Template"><Setter.Value>
            <ControlTemplate TargetType="ScrollBar">
              <Track x:Name="PART_Track" Orientation="Horizontal">
                <Track.Thumb><Thumb Style="{StaticResource ThumbS}" Margin="2"/></Track.Thumb>
              </Track>
            </ControlTemplate>
          </Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>

    <Style TargetType="Button">
      <Setter Property="Background" Value="{StaticResource Card2}"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/>
      <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="Margin" Value="0,0,8,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                  BorderThickness="1" CornerRadius="4" Padding="{TemplateBinding Padding}">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="#1F1C16"/></Trigger>
            <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.8"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="AccentButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{StaticResource Accent}"/>
      <Setter Property="BorderBrush" Value="{StaticResource Accent}"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="DangerButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#FBE3E1"/>
      <Setter Property="BorderBrush" Value="#E5A39D"/>
      <Setter Property="Foreground" Value="#B3261E"/>
    </Style>
    <Style x:Key="CapBtn" TargetType="Button">
      <Setter Property="Width" Value="46"/>
      <Setter Property="Height" Value="48"/>
      <Setter Property="Foreground" Value="{StaticResource Sub}"/>
      <Setter Property="WindowChrome.IsHitTestVisibleInChrome" Value="True"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="Transparent">
            <TextBlock Text="{TemplateBinding Content}" FontFamily="Segoe MDL2 Assets" FontSize="10"
                       HorizontalAlignment="Center" VerticalAlignment="Center" Foreground="{TemplateBinding Foreground}"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#EFE9DC"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="CapClose" TargetType="Button" BasedOn="{StaticResource CapBtn}">
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="Transparent">
            <TextBlock x:Name="t" Text="{TemplateBinding Content}" FontFamily="Segoe MDL2 Assets" FontSize="10"
                       HorizontalAlignment="Center" VerticalAlignment="Center" Foreground="{TemplateBinding Foreground}"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True">
              <Setter TargetName="b" Property="Background" Value="#C42B1C"/>
              <Setter TargetName="t" Property="Foreground" Value="White"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>

    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#B5AD9C"/>
      <Setter Property="Margin" Value="0"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="GroupName" Value="nav"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Border x:Name="b" Background="Transparent" Padding="22,8,12,8">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition/></Grid.ColumnDefinitions>
              <Border x:Name="bar" Width="4" Background="#E8590C" HorizontalAlignment="Left" Margin="-22,-8,0,-8" Visibility="Hidden"/>
              <TextBlock x:Name="num" Text="{TemplateBinding Tag}" FontFamily="Bahnschrift" FontSize="13" Foreground="#6B6456" VerticalAlignment="Center"/>
              <ContentPresenter Grid.Column="1" VerticalAlignment="Center"/>
            </Grid>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True">
              <Setter TargetName="b" Property="Background" Value="#211E17"/>
              <Setter Property="Foreground" Value="#EDE6D6"/>
            </Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="b" Property="Background" Value="#2A261D"/>
              <Setter TargetName="bar" Property="Visibility" Value="Visible"/>
              <Setter TargetName="num" Property="Foreground" Value="#E8590C"/>
              <Setter Property="Foreground" Value="#FFF8EC"/>
              <Setter Property="FontWeight" Value="SemiBold"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{StaticResource Text}"/>
      <Setter Property="Margin" Value="0,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="CheckBox">
          <Grid Background="Transparent">
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition/></Grid.ColumnDefinitions>
            <Border x:Name="box" Width="18" Height="18" CornerRadius="4" BorderThickness="1.5" BorderBrush="#B9AF9B"
                    Background="Transparent" VerticalAlignment="Center">
              <Path x:Name="mark" Data="M3,8 L6.5,11.5 L13,4.5" Stroke="White" StrokeThickness="2" Visibility="Collapsed"/>
            </Border>
            <ContentPresenter x:Name="cp" Grid.Column="1" Margin="10,0,0,0" VerticalAlignment="Center"/>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="Content" Value="{x:Null}"><Setter TargetName="cp" Property="Margin" Value="0"/></Trigger>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="box" Property="BorderBrush" Value="{StaticResource AccentHi}"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="box" Property="Background" Value="{StaticResource Accent}"/>
              <Setter TargetName="box" Property="BorderBrush" Value="{StaticResource Accent}"/>
              <Setter TargetName="mark" Property="Visibility" Value="Visible"/>
            </Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>

    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/>
      <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
      <Setter Property="CaretBrush" Value="#1F1C16"/>
      <Setter Property="SelectionBrush" Value="{StaticResource Accent}"/>
      <Setter Property="Padding" Value="8,7"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="TextBox">
          <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="4">
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Accent}"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.5"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="CellEdit" TargetType="TextBox">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="#1F1C16"/>
      <Setter Property="CaretBrush" Value="#1F1C16"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="0"/>
    </Style>

    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{StaticResource Text}"/>
      <Setter Property="Padding" Value="10,7"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ComboBoxItem">
          <Border x:Name="b" Background="Transparent" Padding="{TemplateBinding Padding}" CornerRadius="5" Margin="4,1">
            <ContentPresenter/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsSelected" Value="True"><Setter TargetName="b" Property="Background" Value="#FCE3D3"/></Trigger>
            <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="b" Property="Background" Value="#FAD3BC"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{StaticResource Text}"/>
      <Setter Property="MinHeight" Value="34"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ComboBox">
          <Grid>
            <ToggleButton Focusable="False" ClickMode="Press"
                          IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
              <ToggleButton.Template>
                <ControlTemplate TargetType="ToggleButton">
                  <Border x:Name="bd" Background="#FFFFFF" BorderBrush="#E2DACB" BorderThickness="1" CornerRadius="4">
                    <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="#6E675A"
                               HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
                  </Border>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bd" Property="BorderBrush" Value="#E8590C"/></Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
              </ToggleButton.Template>
            </ToggleButton>
            <ContentPresenter IsHitTestVisible="False" Content="{TemplateBinding SelectionBoxItem}"
                              ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                              Margin="10,0,32,0" VerticalAlignment="Center" HorizontalAlignment="Left"/>
            <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
              <Border Background="#FFFDF8" BorderBrush="#E2DACB" BorderThickness="1" CornerRadius="4" Padding="0,4"
                      MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}" MaxHeight="320" Margin="0,4,0,0">
                <ScrollViewer><ItemsPresenter/></ScrollViewer>
              </Border>
            </Popup>
          </Grid>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>

    <Style TargetType="DataGrid">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="RowBackground" Value="Transparent"/>
      <Setter Property="AlternatingRowBackground" Value="#FAF7F0"/>
      <Setter Property="GridLinesVisibility" Value="None"/>
      <Setter Property="HeadersVisibility" Value="Column"/>
      <Setter Property="RowHeight" Value="36"/>
      <Setter Property="AutoGenerateColumns" Value="False"/>
      <Setter Property="CanUserAddRows" Value="False"/>
      <Setter Property="CanUserDeleteRows" Value="False"/>
      <Setter Property="CanUserResizeRows" Value="False"/>
      <Setter Property="CanUserReorderColumns" Value="False"/>
      <Setter Property="SelectionMode" Value="Extended"/>
    </Style>
    <Style TargetType="DataGridColumnHeader">
      <Setter Property="Background" Value="#EFE9DC"/>
      <Setter Property="Foreground" Value="{StaticResource Sub}"/>
      <Setter Property="Padding" Value="10,9"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
      <Setter Property="BorderThickness" Value="0,0,0,1"/>
    </Style>
    <Style TargetType="DataGridCell">
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="10,0"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="DataGridCell">
          <Border Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}">
            <ContentPresenter VerticalAlignment="Center"/>
          </Border>
        </ControlTemplate>
      </Setter.Value></Setter>
      <Style.Triggers>
        <Trigger Property="IsSelected" Value="True">
          <Setter Property="Background" Value="#FCE3D3"/>
          <Setter Property="Foreground" Value="#1F1C16"/>
        </Trigger>
      </Style.Triggers>
    </Style>

    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="8"/>
      <Setter Property="Foreground" Value="{StaticResource Accent}"/>
      <Setter Property="Background" Value="#EFE9DC"/>
      <Setter Property="BorderThickness" Value="0"/>
    </Style>

    <Style x:Key="CardBorder" TargetType="Border">
      <Setter Property="Background" Value="{StaticResource Card}"/>
      <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="6"/>
      <Setter Property="Padding" Value="20"/>
      <Setter Property="Margin" Value="0,0,0,14"/>
    </Style>
    <Style x:Key="DlCard" TargetType="Border" BasedOn="{StaticResource CardBorder}">
      <Setter Property="Width" Value="300"/>
      <Setter Property="MinHeight" Value="186"/>
      <Setter Property="Padding" Value="18"/>
      <Setter Property="Margin" Value="0,0,14,14"/>
    </Style>
    <Style x:Key="CardTitle" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Bahnschrift"/>
      <Setter Property="FontSize" Value="16.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Bahnschrift"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="{StaticResource Sub}"/>
      <Setter Property="Margin" Value="2,6,0,10"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{StaticResource Sub}"/>
      <Setter Property="Margin" Value="0,14,0,6"/>
    </Style>
    <Style x:Key="Hint" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{StaticResource Sub}"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
      <Setter Property="LineHeight" Value="18"/>
    </Style>
    <Style x:Key="Badge" TargetType="Border">
      <Setter Property="CornerRadius" Value="3"/>
      <Setter Property="Padding" Value="8,2"/>
      <Setter Property="Margin" Value="8,0,0,0"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
  </Window.Resources>

  <Border x:Name="Root" BorderBrush="#17150F" BorderThickness="1" Background="#F3EFE6">
    <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="250"/><ColumnDefinition/></Grid.ColumnDefinitions>
      <Grid.RowDefinitions><RowDefinition Height="84"/><RowDefinition/></Grid.RowDefinitions>

      <!-- ============ Kenar çubuğu ============ -->
      <Border Grid.RowSpan="2" Background="#17150F">
        <DockPanel>
          <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="22,22,20,22">
            <Border Width="40" Height="40" CornerRadius="5" Background="#E8590C">
              <Grid>
                <Ellipse Width="26" Height="26" Stroke="#17150F" StrokeThickness="6"/>
                <Ellipse Width="5" Height="5" Fill="#17150F"/>
              </Grid>
            </Border>
            <StackPanel Margin="12,0,0,0" VerticalAlignment="Center">
              <TextBlock Text="AIO BUILDER" FontFamily="Bahnschrift" FontSize="18" FontWeight="SemiBold" Foreground="#F3EFE6"/>
              <TextBlock Text="Windows 7 → 11 birleştirici" FontSize="11" Foreground="#8C8576"/>
            </StackPanel>
          </StackPanel>

          <Border DockPanel.Dock="Bottom" Margin="16,0,16,16" BorderBrush="#2E2A21" BorderThickness="1" CornerRadius="4" Padding="14,12">
            <StackPanel>
              <TextBlock x:Name="TxtAdmin" FontSize="12"/>
              <TextBlock x:Name="TxtTool" FontSize="12" Margin="0,4,0,0" TextWrapping="Wrap"/>
              <TextBlock x:Name="TxtVersion" FontSize="11" Foreground="#6B6456" Margin="0,8,0,0" FontFamily="Bahnschrift"/>
            </StackPanel>
          </Border>

          <StackPanel>
            <TextBlock Text="İŞ AKIŞI" FontFamily="Bahnschrift" FontSize="11" Foreground="#6B6456" Margin="24,0,0,8"/>
            <RadioButton x:Name="NavSources"   Style="{StaticResource Nav}" Tag="01" Content="Kaynak ISO'lar" IsChecked="True"/>
            <RadioButton x:Name="NavEditions"  Style="{StaticResource Nav}" Tag="02" Content="Sürüm Ayarları"/>
            <RadioButton x:Name="NavDrivers"   Style="{StaticResource Nav}" Tag="03" Content="Sürücüler"/>
            <RadioButton x:Name="NavLangs"     Style="{StaticResource Nav}" Tag="04" Content="Diller"/>
            <RadioButton x:Name="NavUpdates"   Style="{StaticResource Nav}" Tag="05" Content="Güncellemeler"/>
            <RadioButton x:Name="NavComponents" Style="{StaticResource Nav}" Tag="06" Content="Bileşenler"/>
            <RadioButton x:Name="NavTweaks"    Style="{StaticResource Nav}" Tag="07" Content="İnce Ayarlar"/>
            <RadioButton x:Name="NavPersonal"  Style="{StaticResource Nav}" Tag="08" Content="Kişiselleştirme"/>
            <RadioButton x:Name="NavUnattend"  Style="{StaticResource Nav}" Tag="09" Content="Katılımsız Kurulum"/>
            <RadioButton x:Name="NavSettings"  Style="{StaticResource Nav}" Tag="10" Content="Ayarlar"/>
            <RadioButton x:Name="NavDownloads" Style="{StaticResource Nav}" Tag="11" Content="İndirmeler"/>
            <RadioButton x:Name="NavBuild"     Style="{StaticResource Nav}" Tag="12" Content="Oluştur"/>
          </StackPanel>
        </DockPanel>
      </Border>

      <!-- ============ Başlık çubuğu ============ -->
      <Grid Grid.Column="1">
        <StackPanel VerticalAlignment="Bottom" Margin="30,0,0,8">
          <TextBlock x:Name="PageStep" Text="ADIM 01 / 12" FontFamily="Bahnschrift" FontSize="11.5" Foreground="#E8590C"/>
          <StackPanel Orientation="Horizontal">
            <TextBlock x:Name="PageTitle" Text="Kaynak ISO'lar" FontFamily="Bahnschrift" FontSize="27" FontWeight="SemiBold"/>
            <TextBlock x:Name="PageSub" Foreground="#6E675A" FontSize="12" VerticalAlignment="Bottom" Margin="14,0,0,6"/>
          </StackPanel>
        </StackPanel>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Top">
          <Button x:Name="BtnMin"   Style="{StaticResource CapBtn}" Content="&#xE921;"/>
          <Button x:Name="BtnMax"   Style="{StaticResource CapBtn}" Content="&#xE922;"/>
          <Button x:Name="BtnClose" Style="{StaticResource CapClose}" Content="&#xE8BB;"/>
        </StackPanel>
      </Grid>

      <!-- ============ Sayfalar ============ -->
      <TabControl x:Name="Pages" Grid.Column="1" Grid.Row="1" Background="Transparent" BorderThickness="0">
        <TabControl.Template>
          <ControlTemplate TargetType="TabControl"><ContentPresenter ContentSource="SelectedContent"/></ControlTemplate>
        </TabControl.Template>
        <TabControl.ItemContainerStyle>
          <Style TargetType="TabItem"><Setter Property="Visibility" Value="Collapsed"/></Style>
        </TabControl.ItemContainerStyle>

        <!-- 0: Kaynak ISO'lar -->
        <TabItem>
          <Grid Margin="28,10,28,22">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <TextBlock Style="{StaticResource Hint}" FontSize="13"
                       Text="Birleştirmek istediğin Windows ISO dosyalarını ekle (sürükle-bırak da olur). Her ISO'daki sürümler listelenir; AIO'ya girecekleri işaretle, sırasını ve adını düzenle."/>
            <WrapPanel Grid.Row="1" Margin="0,14,0,12">
              <Button x:Name="BtnAddIso" Style="{StaticResource AccentButton}" Content="+  ISO Ekle"/>
              <Button x:Name="BtnRemoveIso" Content="Seçili ISO'yu Kaldır"/>
              <Button x:Name="BtnSelAll" Content="Tümünü Seç"/>
              <Button x:Name="BtnSelNone" Content="Hiçbiri"/>
              <Button x:Name="BtnUp" Content="▲  Yukarı"/>
              <Button x:Name="BtnDown" Content="▼  Aşağı"/>
            </WrapPanel>
            <Border Grid.Row="2" Style="{StaticResource CardBorder}" Padding="2" Margin="0">
              <Grid>
                <DataGrid x:Name="GridEditions">
                  <DataGrid.Columns>
                    <DataGridTemplateColumn Header="" Width="46" CanUserResize="False">
                      <DataGridTemplateColumn.CellTemplate>
                        <DataTemplate>
                          <CheckBox IsChecked="{Binding Selected, UpdateSourceTrigger=PropertyChanged}" Margin="0" HorizontalAlignment="Center"/>
                        </DataTemplate>
                      </DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTextColumn Header="SÜRÜM" Binding="{Binding Family}" IsReadOnly="True" Width="105"/>
                    <DataGridTextColumn Header="AIO'DAKİ ADI  (çift tıkla: düzenle)" Binding="{Binding DisplayName, UpdateSourceTrigger=PropertyChanged}"
                                        EditingElementStyle="{StaticResource CellEdit}" Width="2*"/>
                    <DataGridTextColumn Header="MİMARİ" Binding="{Binding Arch}" IsReadOnly="True" Width="72"/>
                    <DataGridTextColumn Header="DİL" Binding="{Binding Lang}" IsReadOnly="True" Width="70"/>
                    <DataGridTextColumn Header="BUILD" Binding="{Binding Build}" IsReadOnly="True" Width="120"/>
                    <DataGridTextColumn Header="BOYUT" Binding="{Binding SizeText}" IsReadOnly="True" Width="82"/>
                    <DataGridTextColumn Header="KAYNAK ISO" Binding="{Binding IsoName}" IsReadOnly="True" Width="1.3*"/>
                  </DataGrid.Columns>
                </DataGrid>
                <StackPanel x:Name="EmptySources" VerticalAlignment="Center" HorizontalAlignment="Center" IsHitTestVisible="False">
                  <TextBlock Text="&#xE838;" FontFamily="Segoe MDL2 Assets" FontSize="40" Foreground="#CFC6B4" HorizontalAlignment="Center"/>
                  <TextBlock Text="Henüz ISO eklenmedi" FontSize="15" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,14,0,4"/>
                  <TextBlock Text="“ISO Ekle” düğmesini kullan ya da .iso dosyalarını pencereye sürükle." Foreground="#6E675A" HorizontalAlignment="Center"/>
                </StackPanel>
              </Grid>
            </Border>
            <TextBlock Grid.Row="3" x:Name="TxtSourceSummary" Margin="2,12,0,0" Foreground="#6E675A"/>
          </Grid>
        </TabItem>

        <!-- Sürüm Ayarları -->
        <TabItem>
          <Grid Margin="28,10,28,22">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <TextBlock Style="{StaticResource Hint}" FontSize="13" Margin="0,0,0,12"
                       Text="Seçili her sürüm için ayrı ayar profili, sürüm yükseltme (DISM /Set-Edition) ve ürün anahtarı belirleyebilirsin. Profil, Bileşenler ve İnce Ayarlar sayfalarındaki seçimleri kapsar; '(Özelleştirme yok)' seçilen sürüme bileşen, ince ayar ve kişiselleştirme uygulanmaz (sürücü, güncelleme ve diller yine eklenir)."/>
            <Border Grid.Row="1" Style="{StaticResource CardBorder}" Padding="2" Margin="0">
              <Grid>
                <DataGrid x:Name="GridEdSettings">
                  <DataGrid.Columns>
                    <DataGridTextColumn Header="AIO'DAKİ ADI" Binding="{Binding DisplayName}" IsReadOnly="True" Width="1.4*"/>
                    <DataGridTextColumn Header="SÜRÜM" Binding="{Binding Family}" IsReadOnly="True" Width="95"/>
                    <DataGridTextColumn Header="BUILD" Binding="{Binding Build}" IsReadOnly="True" Width="115"/>
                    <DataGridTemplateColumn Header="AYAR PROFİLİ" Width="190">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{DynamicResource ProfileList}" SelectedItem="{Binding Profile, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTemplateColumn Header="SÜRÜMÜ YÜKSELT" Width="180">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{DynamicResource EditionTargets}" DisplayMemberPath="Name" SelectedValuePath="Id"
                                  SelectedValue="{Binding TargetEdition, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTextColumn Header="ÜRÜN ANAHTARI" Binding="{Binding ProductKey, UpdateSourceTrigger=PropertyChanged}"
                                        EditingElementStyle="{StaticResource CellEdit}" Width="1.2*"/>
                  </DataGrid.Columns>
                </DataGrid>
                <TextBlock x:Name="EmptyEdSettings" Text="Seçili sürüm yok. Önce Kaynak ISO'lar sayfasından sürüm seç." Foreground="#9A9284"
                           HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
              </Grid>
            </Border>
            <Border Grid.Row="2" Style="{StaticResource CardBorder}" Margin="0,14,0,0" Padding="20,14">
              <StackPanel>
                <TextBlock Text="Ayar profilleri" Style="{StaticResource CardTitle}"/>
                <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,8" Text="Bileşenler ve İnce Ayarlar sayfalarında seçim yap, sonra burada profil olarak kaydet. Profil, sürümlere yukarıdaki listeden atanır. Profili yükleyip değiştirdikten sonra aynı adla yeniden kaydedebilirsin."/>
                <WrapPanel>
                  <TextBox x:Name="TxtProfileName" Width="200" Margin="0,0,8,0"/>
                  <Button x:Name="BtnProfileSave" Style="{StaticResource AccentButton}" Content="Geçerli seçimleri profil olarak kaydet"/>
                  <ComboBox x:Name="CmbProfiles" Width="200" Margin="16,0,8,0"/>
                  <Button x:Name="BtnProfileLoad" Content="Seçimlere yükle"/>
                  <Button x:Name="BtnProfileDelete" Content="Sil" Margin="0"/>
                </WrapPanel>
              </StackPanel>
            </Border>
          </Grid>
        </TabItem>

        <!-- 1: Sürücüler -->
        <TabItem>
          <Grid Margin="28,10,28,22">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <TextBlock Style="{StaticResource Hint}" FontSize="13"
                       Text="İçinde .inf dosyaları olan sürücü klasörlerini ekle (alt klasörler de taranır). Her klasör için hangi Windows sürümüne ve mimariye ekleneceğini seç. Windows 7'yi yeni donanıma kuracaksan USB 3.x ve NVMe sürücüleri neredeyse zorunludur."/>
            <WrapPanel Grid.Row="1" Margin="0,14,0,12">
              <Button x:Name="BtnAddDriver" Style="{StaticResource AccentButton}" Content="+  Sürücü Klasörü Ekle"/>
              <Button x:Name="BtnRemoveDriver" Content="Seçiliyi Kaldır"/>
              <Button x:Name="BtnHostDrivers" Content="⤓  Bu bilgisayarın sürücülerini ekle"/>
            </WrapPanel>
            <Border Grid.Row="2" Style="{StaticResource CardBorder}" Padding="2" Margin="0">
              <Grid>
                <DataGrid x:Name="GridDrivers">
                  <DataGrid.Columns>
                    <DataGridTextColumn Header="KLASÖR" Binding="{Binding Path}" IsReadOnly="True" Width="*"/>
                    <DataGridTextColumn Header=".INF" Binding="{Binding Info}" IsReadOnly="True" Width="70"/>
                    <DataGridTemplateColumn Header="HEDEF SÜRÜM" Width="160">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{StaticResource Targets}" SelectedItem="{Binding Target, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTemplateColumn Header="MİMARİ" Width="110">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{StaticResource Archs}" SelectedItem="{Binding ArchTarget, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                  </DataGrid.Columns>
                </DataGrid>
                <StackPanel x:Name="EmptyDrivers" VerticalAlignment="Center" HorizontalAlignment="Center" IsHitTestVisible="False">
                  <TextBlock Text="&#xE772;" FontFamily="Segoe MDL2 Assets" FontSize="40" Foreground="#CFC6B4" HorizontalAlignment="Center"/>
                  <TextBlock Text="Sürücü eklenmedi (isteğe bağlı)" FontSize="15" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,14,0,4"/>
                  <TextBlock Text="Klasör ekle ya da klasörleri pencereye sürükle." Foreground="#6E675A" HorizontalAlignment="Center"/>
                </StackPanel>
              </Grid>
            </Border>
            <Border Grid.Row="3" Style="{StaticResource CardBorder}" Margin="0,14,0,0" Padding="20,14">
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="1.15*"/><ColumnDefinition Width="28"/><ColumnDefinition/></Grid.ColumnDefinitions>
                <StackPanel>
                  <StackPanel Orientation="Horizontal">
                    <TextBlock Text="Otomatik depolama sürücüleri" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#DCEFE2"><TextBlock Text="Microsoft Update Catalog" FontSize="11" Foreground="#1E7A46"/></Border>
                  </StackPanel>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,4"
                             Text="Oluştururken en güncel sürüm indirilir, Microsoft imzası doğrulanır; hem kurulum ortamına hem kurulan sisteme eklenir."/>
                  <CheckBox x:Name="ChkAutoIntelVMD" IsChecked="True" Content="Intel RST / VMD · NVMe RAID (11. nesil ve sonrası) · Win 10/11"/>
                  <CheckBox x:Name="ChkAutoIntelRST" Content="Intel RST RAID (eski, 6.–10. nesil) · Win 10/11"/>
                  <CheckBox x:Name="ChkAutoAMD" IsChecked="True" Content="AMD RAID / NVMe RAID (RAIDXpert2) · Win 10/11"/>
                  <CheckBox x:Name="ChkAutoWin7" IsChecked="True" Content="Windows 7 NVMe · KB3020369 + KB3125574 (~490 MB, bir kez)"/>
                  <CheckBox x:Name="ChkAutoIntelUsb3" IsChecked="True" Content="Windows 7 USB 3 · Intel 8/9/100/200 serisi (arşiv kopyası, imza kontrollü)"/>
                  <CheckBox x:Name="ChkAutoFresco" Content="Windows 7 USB 3 · Fresco Logic (eklenti USB 3 kartları)"/>
                </StackPanel>
                <StackPanel Grid.Column="2">
                  <TextBlock Text="Elle eklenen sürücüler" Style="{StaticResource CardTitle}" Margin="0,0,0,8"/>
                  <CheckBox x:Name="ChkDrvInstall" IsChecked="True" Content="Kurulan sisteme ekle (install.wim)"/>
                  <CheckBox x:Name="ChkDrvBoot" Content="Kurulum ortamına da ekle (boot.wim)"/>
                  <CheckBox x:Name="ChkDrvUnsigned" Content="İmzasız sürücüleri de ekle (/ForceUnsigned)"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,0"
                             Text="Windows 7 NVMe: KB2990941 artık katalogda yok; yerine aynı sürücünün yeni sürümünü içeren KB3125574 kolaylık paketi kullanılır (SP1 gerekir). Windows 7 kurulumunu NVMe'ye yapmak için temel ISO Windows 10 olmalı."/>
                </StackPanel>
              </Grid>
            </Border>
          </Grid>
        </TabItem>

        <!-- 2: Diller -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><Grid Margin="28,10,28,22">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="200"/></Grid.RowDefinitions>
            <Border Style="{StaticResource CardBorder}" Margin="0,0,0,14" Padding="20,14" BorderBrush="#E8590C" BorderThickness="1.5">
              <StackPanel>
                <TextBlock Text="Dil Paketi Yükleme" Style="{StaticResource CardTitle}" FontSize="17"/>
                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="24"/><ColumnDefinition/></Grid.ColumnDefinitions>
                  <StackPanel>
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="İnternetten indir" Style="{StaticResource CardTitle}"/>
                      <Border Style="{StaticResource Badge}" Background="#DCEFE2"><TextBlock Text="UUP dump → Microsoft" FontSize="11" Foreground="#1E7A46"/></Border>
                    </StackPanel>
                    <DockPanel Margin="0,8,0,0">
                      <CheckBox x:Name="ChkUupLang" DockPanel.Dock="Left" Content="Diller:" VerticalAlignment="Center" Margin="0,0,10,0"/>
                      <TextBox x:Name="TxtUupLangs" Text="en-us"/>
                    </DockPanel>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0" Text="Windows 10 22H2 ve Windows 11 için; virgülle ayır (ör. tr-tr, de-de, en-gb). Seçili sürümlerin build'ine uygun paket ve aşağıda işaretli dil özellikleri Microsoft sunucularından iner; SHA-1 ve imza doğrulanır."/>
                  </StackPanel>
                  <StackPanel Grid.Column="2">
                    <TextBlock Text="Ya da yerel kaynak (ISO / klasör)" Style="{StaticResource CardTitle}"/>
                    <DockPanel Margin="0,8,0,0">
                      <Button x:Name="BtnFodDir" DockPanel.Dock="Right" Content="Klasör" Margin="8,0,0,0"/>
                      <Button x:Name="BtnFodIso" DockPanel.Dock="Right" Content="ISO" Margin="8,0,0,0"/>
                      <TextBox x:Name="TxtFodSrc"/>
                    </DockPanel>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0" Text="'Languages and Optional Features' ISO'su (imajla aynı build). Arayüz dil paketi (LXP) yalnızca buradan eklenebilir."/>
                  </StackPanel>
                </Grid>
                <TextBlock Text="Eklenecek dil özellikleri" Style="{StaticResource Label}" Margin="0,10,0,0"/>
                <WrapPanel Margin="0,4,0,0">
                  <CheckBox x:Name="ChkFodBasic" IsChecked="True" Content="Temel (yazım denetimi)" Margin="0,4,18,4"/>
                  <CheckBox x:Name="ChkFodHand" Content="El yazısı" Margin="0,4,18,4"/>
                  <CheckBox x:Name="ChkFodOcr" IsChecked="True" Content="OCR" Margin="0,4,18,4"/>
                  <CheckBox x:Name="ChkFodSpeech" Content="Konuşma tanıma" Margin="0,4,18,4"/>
                  <CheckBox x:Name="ChkFodTts" Content="Metin okuma" Margin="0,4,18,4"/>
                  <CheckBox x:Name="ChkFodLxp" IsChecked="True" Content="Arayüz dil paketi (LXP · yalnızca yerel kaynak)" Margin="0,4,18,4"/>
                </WrapPanel>
                <Border Height="1" Background="#E2DACB" Margin="0,12,0,12"/>
                <CheckBox x:Name="ChkLangChoice" IsChecked="True" Margin="0,10,0,0"
                          Content="Eklenen diller kurulumda seçilebilsin: ilk ekrandaki &quot;Yüklenecek dil&quot; listesine eklenir (lang.ini, kurulum ortamına da)"/>
                <Grid Margin="0,10,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="140"/><ColumnDefinition/></Grid.ColumnDefinitions>
                  <CheckBox x:Name="ChkSetLang" Content="Varsayılan dil ve bölge yap:" VerticalAlignment="Center"/>
                  <TextBox x:Name="TxtDefLang" Grid.Column="1" Text="en-US" Margin="12,0,0,0" VerticalAlignment="Center"/>
                  <TextBlock Grid.Column="2" Style="{StaticResource Hint}" VerticalAlignment="Center" Margin="14,0,0,0"
                             Text="Dil paketi eklenen imajlarda arayüz, bölge, klavye ve saat dilimi bu dile ayarlanır (DISM /Set-AllIntl)."/>
                </Grid>
              </StackPanel>
            </Border>
            <Border Grid.Row="1" Style="{StaticResource CardBorder}" Padding="18,14" Margin="0,0,0,14">
              <StackPanel>
                <DockPanel>
                  <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                    <ComboBox x:Name="CmbLangIso" Width="330"/>
                    <Button x:Name="BtnAddSetupLang" Style="{StaticResource AccentButton}" Content="+  Kurulum Dili Ekle" Margin="8,0,8,0"/>
                    <Button x:Name="BtnRemoveSetupLang" Content="Kaldır" Margin="0"/>
                  </StackPanel>
                  <StackPanel Margin="0,0,16,0">
                    <TextBlock Text="Kurulum Dilleri  ·  önyükleme menüsü" Style="{StaticResource CardTitle}"/>
                    <TextBlock x:Name="TxtBaseLang" Style="{StaticResource Hint}" Margin="0,4,0,0"/>
                  </StackPanel>
                </DockPanel>
                <TextBlock Style="{StaticResource Hint}" Margin="0,10,0,0"
                           Text="Her kurulum dili için o dildeki bir Windows ISO'sunun kurulum ortamı eklenir. Bilgisayar açılırken dil menüsü çıkar; seçilen dil kurulumun ilk ekranından sonuna kadar kullanılır. ISO'yu önce Kaynak ISO'lar sayfasından ekle (sürümlerini seçmek zorunda değilsin)."/>
                <Grid Margin="0,10,0,0" Height="128">
                  <DataGrid x:Name="GridSetupLangs" RowHeight="32">
                    <DataGrid.Columns>
                      <DataGridTextColumn Header="DİL" Binding="{Binding Lang}" IsReadOnly="True" Width="80"/>
                      <DataGridTextColumn Header="MENÜDE GÖRÜNECEK AD  (düzenlenebilir)" Binding="{Binding Title, UpdateSourceTrigger=PropertyChanged}"
                                          EditingElementStyle="{StaticResource CellEdit}" Width="*"/>
                      <DataGridTextColumn Header="KURULUM ORTAMI" Binding="{Binding Family}" IsReadOnly="True" Width="140"/>
                      <DataGridTextColumn Header="KAYNAK ISO" Binding="{Binding IsoName}" IsReadOnly="True" Width="*"/>
                    </DataGrid.Columns>
                  </DataGrid>
                  <TextBlock x:Name="EmptySetupLangs" Text="Ek kurulum dili yok: kurulum yalnızca temel ISO'nun dilinde açılır." Foreground="#9A9284"
                             HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
                </Grid>
                <CheckBox x:Name="ChkSetupUnattend" IsChecked="True" Margin="0,10,0,0"
                          Content="Menüde seçilen dil kurulan Windows'ta da kullanılsın (karşılama ekranı, bölge, klavye, arayüz)"/>
              </StackPanel>
            </Border>
            <DockPanel Grid.Row="2" Margin="0,0,0,10">
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                <Button x:Name="BtnAddLang" Style="{StaticResource AccentButton}" Content="+  Dil Paketi Ekle (.cab)"/>
                <Button x:Name="BtnRemoveLang" Content="Seçiliyi Kaldır" Margin="0"/>
              </StackPanel>
              <StackPanel Margin="2,0,16,0">
                <TextBlock Text="Sistem Dil Paketleri  ·  kurulan Windows'a" Style="{StaticResource CardTitle}"/>
                <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0"
                           Text="Windows 7/8/8.1: lp.cab · Windows 10/11: Microsoft-Windows-Client-Language-Pack_x64_xx-xx.cab. Paket, imajın build ve mimarisiyle aynı olmalı; uyumsuzlar atlanır."/>
              </StackPanel>
            </DockPanel>
            <Border Grid.Row="3" Style="{StaticResource CardBorder}" Padding="2" Margin="0">
              <Grid>
                <DataGrid x:Name="GridLangs">
                  <DataGrid.Columns>
                    <DataGridTextColumn Header="DİL" Binding="{Binding Lang}" IsReadOnly="True" Width="80"/>
                    <DataGridTextColumn Header="PAKET" Binding="{Binding Path}" IsReadOnly="True" Width="*"/>
                    <DataGridTemplateColumn Header="HEDEF SÜRÜM" Width="160">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{StaticResource Targets}" SelectedItem="{Binding Target, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTemplateColumn Header="MİMARİ" Width="110">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{StaticResource Archs}" SelectedItem="{Binding ArchTarget, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                  </DataGrid.Columns>
                </DataGrid>
                <StackPanel x:Name="EmptyLangs" VerticalAlignment="Center" HorizontalAlignment="Center" IsHitTestVisible="False">
                  <TextBlock Text="&#xE774;" FontFamily="Segoe MDL2 Assets" FontSize="40" Foreground="#CFC6B4" HorizontalAlignment="Center"/>
                  <TextBlock Text="Dil paketi eklenmedi (isteğe bağlı)" FontSize="15" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,14,0,4"/>
                  <TextBlock Text=".cab dosyalarını ekle ya da pencereye sürükle." Foreground="#6E675A" HorizontalAlignment="Center"/>
                </StackPanel>
              </Grid>
            </Border>
          </Grid></ScrollViewer>
        </TabItem>

        <!-- 3: Güncellemeler -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><Grid Margin="28,10,28,22">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="230"/></Grid.RowDefinitions>
            <Border Grid.Row="1" Style="{StaticResource CardBorder}" Padding="20,14" Margin="0,0,0,14">
              <StackPanel>
                <DockPanel>
                  <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                    <Button x:Name="BtnCatUpdList" Style="{StaticResource AccentButton}" Content="Güncellemeleri listele" Padding="12,6"/>
                    <Button x:Name="BtnCatUpdNone" Content="Seçimi temizle" Padding="10,6" Margin="0"/>
                  </StackPanel>
                  <StackPanel>
                    <TextBlock Text="Kaynak ISO'lara uygun güncelleme listesi" Style="{StaticResource CardTitle}"/>
                    <TextBlock x:Name="TxtCatUpdInfo" Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Seçili sürümlerin build ve mimarisine göre Microsoft Update Catalog'daki toplu güncellemeler (son aylar, önizlemeler dahil), .NET güncellemeleri, servis yığını ve Windows 7 / 8.1 son güncellemeleri listelenir. İşaretlediklerin oluşturma sırasında indirilir, Microsoft imzası doğrulanır ve yalnızca uygun imajlara eklenir."/>
                  </StackPanel>
                </DockPanel>
                <Grid Height="250" Margin="0,10,0,0">
                  <DataGrid x:Name="GridCatUpd">
                    <DataGrid.Columns>
                      <DataGridTemplateColumn Header="" Width="40">
                        <DataGridTemplateColumn.CellTemplate><DataTemplate>
                          <CheckBox IsChecked="{Binding Selected, UpdateSourceTrigger=PropertyChanged}" HorizontalAlignment="Center"/>
                        </DataTemplate></DataGridTemplateColumn.CellTemplate>
                      </DataGridTemplateColumn>
                      <DataGridTextColumn Header="SİSTEM" Binding="{Binding Product}" IsReadOnly="True" Width="170"/>
                      <DataGridTextColumn Header="TÜR" Binding="{Binding Kind}" IsReadOnly="True" Width="150"/>
                      <DataGridTextColumn Header="KB" Binding="{Binding Kb}" IsReadOnly="True" Width="90"/>
                      <DataGridTextColumn Header="TARİH" Binding="{Binding DateText}" IsReadOnly="True" Width="90"/>
                      <DataGridTextColumn Header="BOYUT" Binding="{Binding SizeText}" IsReadOnly="True" Width="80"/>
                      <DataGridTextColumn Header="BAŞLIK" Binding="{Binding Title}" IsReadOnly="True" Width="*"/>
                    </DataGrid.Columns>
                  </DataGrid>
                  <TextBlock x:Name="EmptyCatUpd" Text="Liste boş: Kaynak ISO'lardan sürüm seç, sonra “Güncellemeleri listele”ye bas." Foreground="#9A9284"
                             HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
                </Grid>
              </StackPanel>
            </Border>
            <Border Style="{StaticResource CardBorder}" Padding="20,14">
              <StackPanel>
                <StackPanel Orientation="Horizontal">
                  <TextBlock Text="Otomatik toplu güncelleme" Style="{StaticResource CardTitle}"/>
                  <Border Style="{StaticResource Badge}" Background="#DCEFE2"><TextBlock Text="Microsoft Update Catalog" FontSize="11" Foreground="#1E7A46"/></Border>
                </StackPanel>
                <CheckBox x:Name="ChkAutoCU" Margin="0,10,0,4" Content="En son toplu güncellemeyi (LCU) indir ve ekle: Windows 10 22H2 ve Windows 11 (22H2 → 26H2)"/>
                <TextBlock Style="{StaticResource Hint}" Text="Her imajın build ve mimarisine uygun güncelleme bulunur; Windows 11 24H2+ için gereken ara (checkpoint) güncellemeler de indirilir. Boyut 1–5 GB olabilir; dosyalar önbellekte saklanır. Microsoft imzası doğrulanır."/>
                <CheckBox x:Name="ChkAutoNetCU" Margin="0,10,0,0" Content=".NET Framework toplu güncellemesi: Windows 10 22H2 ve Windows 11 (3.5 için de geçerli)"/>
                <CheckBox x:Name="ChkAutoLegacy" Content="Windows 7 ve 8.1 son güncellemeleri (Win 7: 2020-01 toplu + SHA-2 + servis yığını · Win 8.1: 2023-01 toplu + servis yığını)"/>
                <CheckBox x:Name="ChkAutoDefender" Content="Microsoft Defender güncellemesi (platform, motor, virüs tanımları) · Windows 10 / 11 · ~250 MB"/>
                <TextBlock Style="{StaticResource Hint}" Text="Defender paketi Microsoft'un resmi imaj güncelleme aracıyla (DefenderUpdateWinImage.ps1) uygulanır; böylece kurulan sistem ilk açılışta güncel tanımlarla korunur."/>
              </StackPanel>
            </Border>
            <DockPanel Grid.Row="2" Margin="0,0,0,10">
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                <Button x:Name="BtnAddUpdate" Style="{StaticResource AccentButton}" Content="+  Güncelleme Ekle (.msu/.cab)"/>
                <Button x:Name="BtnRemoveUpdate" Content="Seçiliyi Kaldır" Margin="0"/>
              </StackPanel>
              <StackPanel Margin="2,0,16,0">
                <TextBlock Text="Elle eklenen güncellemeler" Style="{StaticResource CardTitle}"/>
                <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0" Text="Listedeki sırayla eklenir (önce servis yığını, sonra toplu güncelleme). Uygun olmayan paketler o imajda atlanır."/>
              </StackPanel>
            </DockPanel>
            <Border Grid.Row="3" Style="{StaticResource CardBorder}" Padding="2" Margin="0">
              <Grid>
                <DataGrid x:Name="GridUpdates">
                  <DataGrid.Columns>
                    <DataGridTextColumn Header="DOSYA" Binding="{Binding Path}" IsReadOnly="True" Width="*"/>
                    <DataGridTextColumn Header="KB" Binding="{Binding Lang}" IsReadOnly="True" Width="100"/>
                    <DataGridTemplateColumn Header="HEDEF SÜRÜM" Width="160">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{StaticResource Targets}" SelectedItem="{Binding Target, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                    <DataGridTemplateColumn Header="MİMARİ" Width="110">
                      <DataGridTemplateColumn.CellTemplate><DataTemplate>
                        <ComboBox ItemsSource="{StaticResource Archs}" SelectedItem="{Binding ArchTarget, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                      </DataTemplate></DataGridTemplateColumn.CellTemplate>
                    </DataGridTemplateColumn>
                  </DataGrid.Columns>
                </DataGrid>
                <StackPanel x:Name="EmptyUpdates" VerticalAlignment="Center" HorizontalAlignment="Center" IsHitTestVisible="False">
                  <TextBlock Text="&#xE895;" FontFamily="Segoe MDL2 Assets" FontSize="40" Foreground="#CFC6B4" HorizontalAlignment="Center"/>
                  <TextBlock Text="Elle eklenen güncelleme yok (isteğe bağlı)" FontSize="15" FontWeight="SemiBold" HorizontalAlignment="Center" Margin="0,14,0,4"/>
                  <TextBlock Text=".msu / .cab dosyalarını ekle ya da pencereye sürükle." Foreground="#6E675A" HorizontalAlignment="Center"/>
                </StackPanel>
              </Grid>
            </Border>
          </Grid></ScrollViewer>
        </TabItem>

        <!-- 4: Bileşenler -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel Margin="28,10,28,22">
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnAppxRecommended" Content="Önerilenleri seç" Padding="12,6"/>
                      <Button x:Name="BtnAppxNone" Content="Temizle" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <TextBlock Text="Hazır uygulamaları kaldır (Appx)" Style="{StaticResource CardTitle}"/>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Windows 8 / 8.1 / 10 / 11 imajlarından kaldırılır; yeni kullanıcılara yüklenmez. Mağazadan sonra yeniden kurulabilir."/>
                    </StackPanel>
                  </DockPanel>
                  <WrapPanel x:Name="PanelAppx" Margin="0,10,0,0" ItemWidth="300"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="28"/><ColumnDefinition/></Grid.ColumnDefinitions>
                  <StackPanel>
                    <TextBlock Text="Windows özelliklerini aç" Style="{StaticResource CardTitle}"/>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,6" Text=".NET 3.5 kaynak ISO'nun sources\sxs klasöründen kurulur."/>
                    <StackPanel x:Name="PanelFeatOn"/>
                  </StackPanel>
                  <StackPanel Grid.Column="2">
                    <TextBlock Text="Windows özelliklerini kapat" Style="{StaticResource CardTitle}"/>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,6" Text="Özellik o sürümde yoksa atlanır."/>
                    <StackPanel x:Name="PanelFeatOff"/>
                  </StackPanel>
                </Grid>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="İsteğe bağlı bileşenleri kaldır (Windows 10 / 11)" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0" Text="Ayarlar → İsteğe bağlı özellikler'den sonradan yeniden eklenebilir."/>
                  <WrapPanel x:Name="PanelCaps" Margin="0,10,0,0" ItemWidth="300"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="İmaj temizliği ve boyut" Style="{StaticResource CardTitle}" Margin="0,0,0,6"/>
                  <CheckBox x:Name="ChkCleanupImage" Content="Bileşen deposunu temizle (/StartComponentCleanup /ResetBase) · Win 8.1/10/11; güncellemeler sonradan kaldırılamaz"/>
                  <CheckBox x:Name="ChkRemoveWinRE" Content="Kurtarma ortamını (WinRE) kaldır · imaj başına ~500 MB küçülür, sistem kurtarma menüsü olmaz"/>
                  <CheckBox x:Name="ChkRebuildWim" IsChecked="True" Content="Düzenlemeden sonra install.wim'i yeniden oluştur (boşa çıkan alanı geri kazanır)"/>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 5: İnce Ayarlar -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel Margin="28,10,28,22">
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnTweaksRecommended" Content="Önerilenleri seç" Padding="12,6"/>
                      <Button x:Name="BtnTweaksNone" Content="Temizle" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <TextBlock Text="Sistem ayarları (kayıt defteri)" Style="{StaticResource CardTitle}"/>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="İmajın kayıt defterine çevrimdışı yazılır; kurulan sistemde ve tüm yeni kullanıcılarda geçerli olur. Bir ayar o Windows sürümünde yoksa etkisizdir."/>
                    </StackPanel>
                  </DockPanel>
                  <WrapPanel x:Name="PanelTweaks" Margin="0,10,0,0" ItemWidth="460"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Hizmetleri devre dışı bırak" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0" Text="Hizmet o sürümde yoksa atlanır. Kurulumdan sonra services.msc'den yeniden açılabilir."/>
                  <WrapPanel x:Name="PanelServices" Margin="0,10,0,0" ItemWidth="300"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnSvcFromImage" Style="{StaticResource AccentButton}" Content="Seçili ilk sürümden oku" Padding="12,6"/>
                      <Button x:Name="BtnSvcLocal" Content="Bu bilgisayardan oku" Padding="12,6"/>
                      <Button x:Name="BtnSvcReset" Content="Değişiklikleri sıfırla" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <TextBlock Text="Tüm hizmetler · başlangıç türü" Style="{StaticResource CardTitle}"/>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Hizmet listesini bir imajdan (birkaç dakika, imaj salt okunur bağlanır) veya bu bilgisayardan oku; istediklerinin başlangıç türünü değiştir. Değişiklik, hizmetin bulunduğu tüm sürümlere uygulanır."/>
                    </StackPanel>
                  </DockPanel>
                  <DockPanel Margin="0,10,0,6">
                    <TextBlock x:Name="TxtSvcCount" DockPanel.Dock="Right" Style="{StaticResource Hint}" VerticalAlignment="Center" Margin="12,0,0,0"/>
                    <TextBlock Text="Ara:" VerticalAlignment="Center" Margin="0,0,8,0" Foreground="#6E675A"/>
                    <TextBox x:Name="TxtSvcFilter"/>
                  </DockPanel>
                  <Grid Height="320">
                    <DataGrid x:Name="GridServices">
                      <DataGrid.Columns>
                        <DataGridTextColumn Header="HİZMET" Binding="{Binding Name}" IsReadOnly="True" Width="170"/>
                        <DataGridTextColumn Header="GÖRÜNEN AD" Binding="{Binding Display}" IsReadOnly="True" Width="*"/>
                        <DataGridTextColumn Header="ŞU AN" Binding="{Binding Original}" IsReadOnly="True" Width="140"/>
                        <DataGridTemplateColumn Header="YENİ" Width="170">
                          <DataGridTemplateColumn.CellTemplate><DataTemplate>
                            <ComboBox ItemsSource="{StaticResource StartTypes}" SelectedItem="{Binding NewStart, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                          </DataTemplate></DataGridTemplateColumn.CellTemplate>
                        </DataGridTemplateColumn>
                      </DataGrid.Columns>
                    </DataGrid>
                    <TextBlock x:Name="EmptyServices" Text="Hizmet listesi henüz okunmadı." Foreground="#9A9284" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
                  </Grid>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- Kişiselleştirme -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel Margin="28,10,28,22">
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnAddCopyFile" Style="{StaticResource AccentButton}" Content="+  Dosya" Padding="12,6"/>
                      <Button x:Name="BtnAddCopyFolder" Style="{StaticResource AccentButton}" Content="+  Klasör" Padding="12,6"/>
                      <Button x:Name="BtnRemoveCopy" Content="Kaldır" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <TextBlock Text="İmaja dosya ve klasör kopyala" Style="{StaticResource CardTitle}"/>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Hedef, kurulan sistemdeki yoldur ve C:\ ile başlamalı (ör. C:\Users\Public\Desktop = herkesin masaüstü, C:\Araçlar). Dosyalar imajın içine gömülür."/>
                    </StackPanel>
                  </DockPanel>
                  <Grid Height="150" Margin="0,10,0,0">
                    <DataGrid x:Name="GridCopy">
                      <DataGrid.Columns>
                        <DataGridTextColumn Header="KAYNAK" Binding="{Binding Path}" IsReadOnly="True" Width="*"/>
                        <DataGridTextColumn Header="HEDEF (kurulan sistemde, çift tıkla)" Binding="{Binding Info, UpdateSourceTrigger=PropertyChanged}" EditingElementStyle="{StaticResource CellEdit}" Width="*"/>
                        <DataGridTemplateColumn Header="HEDEF SÜRÜM" Width="150">
                          <DataGridTemplateColumn.CellTemplate><DataTemplate>
                            <ComboBox ItemsSource="{StaticResource Targets}" SelectedItem="{Binding Target, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                          </DataTemplate></DataGridTemplateColumn.CellTemplate>
                        </DataGridTemplateColumn>
                      </DataGrid.Columns>
                    </DataGrid>
                    <TextBlock x:Name="EmptyCopy" Text="Kopyalanacak dosya yok." Foreground="#9A9284" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
                  </Grid>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnAddReg" Style="{StaticResource AccentButton}" Content="+  .reg Ekle" Padding="12,6"/>
                      <Button x:Name="BtnRemoveReg" Content="Kaldır" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <TextBlock Text="Kayıt defteri dosyalarını imaja işle (.reg)" Style="{StaticResource CardTitle}"/>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Kurulumdan önce imajın kayıt defterine yazılır. HKEY_LOCAL_MACHINE\SOFTWARE / SYSTEM, HKEY_CLASSES_ROOT ve HKEY_CURRENT_USER (tüm yeni kullanıcılar) desteklenir; diğer anahtarlar atlanır."/>
                    </StackPanel>
                  </DockPanel>
                  <Grid Height="120" Margin="0,10,0,0">
                    <DataGrid x:Name="GridReg">
                      <DataGrid.Columns>
                        <DataGridTextColumn Header="DOSYA" Binding="{Binding Path}" IsReadOnly="True" Width="*"/>
                        <DataGridTemplateColumn Header="HEDEF SÜRÜM" Width="150">
                          <DataGridTemplateColumn.CellTemplate><DataTemplate>
                            <ComboBox ItemsSource="{StaticResource Targets}" SelectedItem="{Binding Target, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                          </DataTemplate></DataGridTemplateColumn.CellTemplate>
                        </DataGridTemplateColumn>
                      </DataGrid.Columns>
                    </DataGrid>
                    <TextBlock x:Name="EmptyReg" Text=".reg dosyası yok." Foreground="#9A9284" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
                  </Grid>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Varsayılan uygulamalar ve Başlat düzeni" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Label}" Text="Varsayılan uygulama ilişkilendirmeleri (.xml) · Windows 8 / 10 / 11"/>
                  <DockPanel>
                    <Button x:Name="BtnExportAssoc" DockPanel.Dock="Right" Content="Bu bilgisayardan dışa aktar" Margin="8,0,0,0"/>
                    <Button x:Name="BtnBrowseAssoc" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtAssoc"/>
                  </DockPanel>
                  <TextBlock Style="{StaticResource Label}" Text="Başlat ve görev çubuğu düzeni (LayoutModification.xml) · Windows 10 Başlat + görev çubuğu, Windows 11 görev çubuğu"/>
                  <DockPanel>
                    <Button x:Name="BtnBrowseLayoutXml" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtLayoutXml"/>
                  </DockPanel>
                  <TextBlock Style="{StaticResource Label}" Text="Windows 11 Başlat sabitlemeleri (LayoutModification.json)"/>
                  <DockPanel>
                    <Button x:Name="BtnExportLayout" DockPanel.Dock="Right" Content="Bu bilgisayardan dışa aktar" Margin="8,0,0,0"/>
                    <Button x:Name="BtnBrowseLayoutJson" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtLayoutJson"/>
                  </DockPanel>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,0" Text="Düzenler yalnızca yeni kullanıcı hesaplarına uygulanır (varsayılan kullanıcı profili)."/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="OEM bilgileri (Sistem bilgisi sayfası)" Style="{StaticResource CardTitle}"/>
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="20"/><ColumnDefinition/></Grid.ColumnDefinitions>
                    <StackPanel>
                      <TextBlock Style="{StaticResource Label}" Text="Üretici"/>
                      <TextBox x:Name="TxtOemMfr"/>
                      <TextBlock Style="{StaticResource Label}" Text="Destek web sitesi"/>
                      <TextBox x:Name="TxtOemUrl"/>
                      <TextBlock Style="{StaticResource Label}" Text="Destek saatleri"/>
                      <TextBox x:Name="TxtOemHours"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                      <TextBlock Style="{StaticResource Label}" Text="Model"/>
                      <TextBox x:Name="TxtOemModel"/>
                      <TextBlock Style="{StaticResource Label}" Text="Destek telefonu"/>
                      <TextBox x:Name="TxtOemPhone"/>
                      <TextBlock Style="{StaticResource Label}" Text="Logo (.bmp, 120×120 önerilir)"/>
                      <DockPanel>
                        <Button x:Name="BtnBrowseOemLogo" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                        <TextBox x:Name="TxtOemLogo"/>
                      </DockPanel>
                    </StackPanel>
                  </Grid>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Duvar kâğıdı ve kilit ekranı" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Label}" Text="Varsayılan masaüstü arka planı (.jpg / .png / .bmp) · yeni kullanıcılar değiştirebilir"/>
                  <DockPanel>
                    <Button x:Name="BtnBrowseWallpaper" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtWallpaper"/>
                  </DockPanel>
                  <TextBlock Style="{StaticResource Label}" Text="Kilit ekranı resmi (.jpg / .png) · Windows 10 / 11"/>
                  <DockPanel>
                    <Button x:Name="BtnBrowseLock" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtLockscreen"/>
                  </DockPanel>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 6: Katılımsız Kurulum -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel Margin="28,10,28,22">
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <CheckBox x:Name="ChkUnattend" Margin="0,0,0,4" FontSize="14" Content="Katılımsız kurulum yanıt dosyası oluştur"/>
                  <TextBlock Style="{StaticResource Hint}" Text="Kurulum ortamına gömülür. Sürüm seçimi ve disk bölümlendirme yine kurulumda sorulur; aşağıdaki adımlar otomatik geçilir. Windows 7 de AIO'daysa yalnızca Windows 7 ile uyumlu ayarlar kullanılır."/>
                  <Grid Margin="0,6,0,0">
                    <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="20"/><ColumnDefinition/></Grid.ColumnDefinitions>
                    <StackPanel>
                      <TextBlock Style="{StaticResource Label}" Text="Yerel kullanıcı adı (boşsa kurulumda sorulur)"/>
                      <TextBox x:Name="TxtUaUser"/>
                      <TextBlock Style="{StaticResource Label}" Text="Bilgisayar adı (boşsa otomatik)"/>
                      <TextBox x:Name="TxtUaComputer"/>
                      <TextBlock Style="{StaticResource Label}" Text="Ürün anahtarı (isteğe bağlı; girilirse sürümü belirler)"/>
                      <TextBox x:Name="TxtUaKey"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                      <TextBlock Style="{StaticResource Label}" Text="Parola (boş bırakılabilir; yanıt dosyasında açık metin saklanır)"/>
                      <TextBox x:Name="TxtUaPass"/>
                      <TextBlock Style="{StaticResource Label}" Text="Saat dilimi"/>
                      <ComboBox x:Name="CmbUaTz"/>
                      <TextBlock Style="{StaticResource Label}" Text=" "/>
                      <CheckBox x:Name="ChkUaAutoLogon" Content="İlk açılışta bu kullanıcıyla otomatik oturum aç (1 kez)"/>
                    </StackPanel>
                  </Grid>
                  <CheckBox x:Name="ChkUaEula" IsChecked="True" Margin="0,12,0,0" Content="Lisans sözleşmesi sayfasını geç"/>
                  <CheckBox x:Name="ChkUaOobe" IsChecked="True" Content="Karşılama (OOBE) ekranlarını geç: gizlilik, Microsoft hesabı, kablosuz ağ, OEM kaydı"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnAddUser" Style="{StaticResource AccentButton}" Content="+  Kullanıcı" Padding="12,6"/>
                      <Button x:Name="BtnRemoveUser" Content="Kaldır" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <TextBlock Text="Ek kullanıcı hesapları" Style="{StaticResource CardTitle}"/>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Yanıt dosyası açıkken yukarıdaki kullanıcıya ek olarak oluşturulur. Hücrelere çift tıklayarak düzenle. Parolalar yanıt dosyasında açık metin saklanır ve ön ayara kaydedilmez."/>
                    </StackPanel>
                  </DockPanel>
                  <Grid Height="130" Margin="0,10,0,0">
                    <DataGrid x:Name="GridUsers">
                      <DataGrid.Columns>
                        <DataGridTextColumn Header="KULLANICI ADI" Binding="{Binding Name, UpdateSourceTrigger=PropertyChanged}" EditingElementStyle="{StaticResource CellEdit}" Width="*"/>
                        <DataGridTextColumn Header="PAROLA" Binding="{Binding Password, UpdateSourceTrigger=PropertyChanged}" EditingElementStyle="{StaticResource CellEdit}" Width="*"/>
                        <DataGridTemplateColumn Header="GRUP" Width="170">
                          <DataGridTemplateColumn.CellTemplate><DataTemplate>
                            <ComboBox ItemsSource="{StaticResource UserGroups}" SelectedItem="{Binding Group, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                          </DataTemplate></DataGridTemplateColumn.CellTemplate>
                        </DataGridTemplateColumn>
                      </DataGrid.Columns>
                    </DataGrid>
                    <TextBlock x:Name="EmptyUsers" Text="Ek kullanıcı yok." Foreground="#9A9284" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
                  </Grid>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="28"/><ColumnDefinition/></Grid.ColumnDefinitions>
                  <StackPanel>
                    <TextBlock Text="Kablosuz ağ (Wi-Fi) profili" Style="{StaticResource CardTitle}"/>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0" Text="Kurulum bitince eklenir; ağ menzildeyse otomatik bağlanır. Parola kurulum sonrası betikte bulunur ve kullanıldıktan sonra silinir."/>
                    <TextBlock Style="{StaticResource Label}" Text="Ağ adı (SSID)"/>
                    <TextBox x:Name="TxtWifiSsid"/>
                    <TextBlock Style="{StaticResource Label}" Text="Parola"/>
                    <TextBox x:Name="TxtWifiPass"/>
                    <TextBlock Style="{StaticResource Label}" Text="Güvenlik"/>
                    <ComboBox x:Name="CmbWifiAuth">
                      <ComboBoxItem Content="WPA2-Kişisel (AES)" IsSelected="True"/>
                      <ComboBoxItem Content="WPA3-Kişisel (SAE)"/>
                      <ComboBoxItem Content="Açık (parolasız)"/>
                    </ComboBox>
                  </StackPanel>
                  <StackPanel Grid.Column="2">
                    <TextBlock Text="Etki alanı / çalışma grubu" Style="{StaticResource CardTitle}"/>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,4,0,0" Text="Yanıt dosyası açıkken uygulanır. Etki alanına katılma Pro ve üstü sürümlerde çalışır; kurulum sırasında etki alanı denetleyicisine erişim gerekir."/>
                    <TextBlock Style="{StaticResource Label}" Text="Katılım"/>
                    <ComboBox x:Name="CmbJoin">
                      <ComboBoxItem Content="Değiştirme" IsSelected="True"/>
                      <ComboBoxItem Content="Çalışma grubuna katıl"/>
                      <ComboBoxItem Content="Etki alanına katıl"/>
                    </ComboBox>
                    <TextBlock Style="{StaticResource Label}" Text="Çalışma grubu / etki alanı adı"/>
                    <TextBox x:Name="TxtJoinName"/>
                    <TextBlock Style="{StaticResource Label}" Text="Etki alanı kullanıcısı (katılma yetkili) · parola"/>
                    <Grid>
                      <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="8"/><ColumnDefinition/></Grid.ColumnDefinitions>
                      <TextBox x:Name="TxtJoinUser"/>
                      <TextBox x:Name="TxtJoinPass" Grid.Column="2"/>
                    </Grid>
                    <TextBlock Style="{StaticResource Label}" Text="OU (isteğe bağlı, ör. OU=PC,DC=sirket,DC=local)"/>
                    <TextBox x:Name="TxtJoinOU"/>
                  </StackPanel>
                </Grid>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnAddPost" Style="{StaticResource AccentButton}" Content="+  Dosya Ekle" Padding="12,6"/>
                      <Button x:Name="BtnRemovePost" Content="Kaldır" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <TextBlock Text="Kurulumdan sonra çalıştır" Style="{StaticResource CardTitle}"/>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Program (.exe/.msi), betik (.cmd/.bat/.ps1) veya .reg dosyaları sırayla çalışır. 'Kurulum sonu': oturum açılmadan önce SİSTEM hesabıyla (SetupComplete.cmd). 'İlk oturum': ilk yönetici oturumu açıldığında, o kullanıcı olarak (HKCU ayarları ve kullanıcı gerektiren kurulumlar için). .exe için sessiz kurulum parametresini yaz (ör. /S, /quiet). Not: OEM ürün anahtarıyla etkinleşen sistemlerde Windows SetupComplete.cmd'yi çalıştırmaz."/>
                    </StackPanel>
                  </DockPanel>
                  <Grid Height="180" Margin="0,10,0,0">
                    <DataGrid x:Name="GridPost">
                      <DataGrid.Columns>
                        <DataGridTextColumn Header="DOSYA" Binding="{Binding Path}" IsReadOnly="True" Width="*"/>
                        <DataGridTextColumn Header="PARAMETRELER  (düzenlenebilir)" Binding="{Binding Info, UpdateSourceTrigger=PropertyChanged}" EditingElementStyle="{StaticResource CellEdit}" Width="220"/>
                        <DataGridTemplateColumn Header="NE ZAMAN" Width="190">
                          <DataGridTemplateColumn.CellTemplate><DataTemplate>
                            <ComboBox ItemsSource="{StaticResource PostWhen}" SelectedItem="{Binding When, UpdateSourceTrigger=PropertyChanged}" MinHeight="28"/>
                          </DataTemplate></DataGridTemplateColumn.CellTemplate>
                        </DataGridTemplateColumn>
                      </DataGrid.Columns>
                    </DataGrid>
                    <TextBlock x:Name="EmptyPost" Text="Kurulum sonrası çalışacak dosya yok." Foreground="#9A9284" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False"/>
                  </Grid>
                  <CheckBox x:Name="ChkPostCleanup" IsChecked="True" Margin="0,10,0,0" Content="Bitince C:\AIOSetup klasörünü sil"/>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 7: Ayarlar -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel Margin="28,10,28,22">
              <Border Style="{StaticResource CardBorder}" Padding="20,14">
                <DockPanel>
                  <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                    <Button x:Name="BtnSavePreset" Content="Ön ayarı kaydet"/>
                    <Button x:Name="BtnLoadPreset" Style="{StaticResource AccentButton}" Content="Ön ayar yükle" Margin="0"/>
                  </StackPanel>
                  <StackPanel>
                    <TextBlock Text="Ön ayarlar" Style="{StaticResource CardTitle}"/>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Tüm seçimleri (sürücüler, diller, güncellemeler, bileşenler, ince ayarlar, katılımsız kurulum) bir .json dosyasına kaydet, sonra tek tıkla geri yükle. ISO listesi ve parola kaydedilmez."/>
                  </StackPanel>
                </DockPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Kurulum Ortamı" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Label}" Text="Temel ISO (kurulum programı ve önyükleme dosyaları bu ISO'dan alınır)"/>
                  <ComboBox x:Name="CmbBase"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,0"
                             Text="Öneri: Windows 10 ISO'su. Windows 10 kurulum programı 7, 8, 8.1, 10 ve 11 imajlarını kurabilir ve Windows 11 donanım kontrollerini uygulamaz. Tüm seçili imajlar temel ISO ile aynı mimaride (x64 veya x86) olmalıdır."/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Çıktı" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Label}" Text="Çıktı ISO dosyası"/>
                  <DockPanel>
                    <Button x:Name="BtnBrowseOut" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtOutIso"/>
                  </DockPanel>
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition Width="260"/><ColumnDefinition Width="20"/><ColumnDefinition/></Grid.ColumnDefinitions>
                    <StackPanel>
                      <TextBlock Style="{StaticResource Label}" Text="Birim etiketi"/>
                      <TextBox x:Name="TxtLabel" Text="WIN_AIO" MaxLength="32"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2">
                      <TextBlock Style="{StaticResource Label}" Text="Sıkıştırma"/>
                      <ComboBox x:Name="CmbCompress">
                        <ComboBoxItem Content="WIM · maksimum (hızlı, her kurulumla uyumlu)" IsSelected="True"/>
                        <ComboBoxItem Content="ESD · recovery (en küçük boyut, çok yavaş)"/>
                      </ComboBox>
                    </StackPanel>
                  </Grid>
                  <TextBlock Style="{StaticResource Label}" Text="Çalışma klasörü (geçici dosyalar, birkaç on GB boş alan gerekebilir)"/>
                  <DockPanel>
                    <Button x:Name="BtnBrowseWork" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtWorkDir"/>
                  </DockPanel>
                  <TextBlock x:Name="TxtFree" Style="{StaticResource Hint}" Margin="0,6,0,0"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Seçenekler" Style="{StaticResource CardTitle}" Margin="0,0,0,8"/>
                  <CheckBox x:Name="ChkRemoveEi" IsChecked="True" Content="ei.cfg ve PID.txt dosyalarını kaldır (kurulumda tüm sürümler listelensin)"/>
                  <CheckBox x:Name="ChkBypass" IsChecked="True" Content="Windows 11 donanım kontrollerini atla (TPM, Secure Boot, RAM, CPU): Windows 11 kurulum ortamlarına uygulanır"/>
                  <CheckBox x:Name="ChkSplit" Content="install.wim 4 GB'tan büyükse böl (FAT32 USB bellek için .swm)"/>
                  <CheckBox x:Name="ChkCleanup" IsChecked="True" Content="İşlem bitince geçici dosyaları temizle"/>
                  <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
                    <TextBlock Text="Tema" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <ComboBox x:Name="CmbTheme" Width="170">
                      <ComboBoxItem Content="Gri" Tag="Gray"/>
                      <ComboBoxItem Content="Sıcak (krem)" Tag="Warm"/>
                    </ComboBox>
                    <TextBlock Text="Dil / Language" VerticalAlignment="Center" Margin="18,0,10,0"/>
                    <ComboBox x:Name="CmbUiLang" Width="150">
                      <ComboBoxItem Content="English" Tag="en"/>
                      <ComboBoxItem Content="Türkçe" Tag="tr"/>
                    </ComboBox>
                    <Button x:Name="BtnThemeRestart" Content="Uygula ve yeniden başlat" Margin="8,0,0,0" Visibility="Collapsed"/>
                  </StackPanel>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Araçlar" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Label}" Text="oscdimg.exe (Windows ADK · Deployment Tools)"/>
                  <DockPanel>
                    <Button x:Name="BtnAdk" DockPanel.Dock="Right" Content="ADK'yı İndir  ↗" Margin="8,0,0,0" Tag="https://learn.microsoft.com/windows-hardware/get-started/adk-install"/>
                    <Button x:Name="BtnBrowseOsc" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtOscdimg"/>
                  </DockPanel>
                  <TextBlock x:Name="TxtOscStatus" Style="{StaticResource Hint}" Margin="0,6,0,0"/>
                  <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
                    <Button x:Name="BtnInstallAdk" Content="⤓  Windows ADK'yı otomatik indir ve kur"/>
                    <TextBlock Style="{StaticResource Hint}" VerticalAlignment="Center" Margin="4,0,0,0"
                               Text="Microsoft'tan indirir, imzayı doğrular, yalnızca Deployment Tools'u sessizce kurar."/>
                  </StackPanel>
                  <CheckBox x:Name="ChkFolderOnly" Margin="0,12,0,0" Content="ISO oluşturma, sadece kurulum klasörünü hazırla (Rufus/Ventoy vb. ile kullanmak için)"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}" BorderBrush="#E8590C" BorderThickness="1.5">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <StackPanel>
                    <TextBlock Text="Hakkında" Style="{StaticResource CardTitle}"/>
                    <TextBlock x:Name="TxtAboutVer" FontFamily="Bahnschrift" FontSize="14" Margin="0,8,0,0"/>
                    <TextBlock Text="Geliştiren: Can Abanoz" FontSize="14" FontWeight="SemiBold" Margin="0,4,0,0"/>
                    <TextBlock Text="✉  canabanoz@gmail.com" FontSize="13" Margin="0,4,0,0"/>
                    <TextBlock Style="{StaticResource Hint}" Margin="0,6,0,0" Text="Ücretsiz ve açık kaynak (MIT lisansı). Bir hata bulduysan, bir fikrin varsa ya da program işine yaradıysa GitHub'da ya da e-postayla yazman beni çok sevindirir."/>
                  </StackPanel>
                  <StackPanel Grid.Column="1" VerticalAlignment="Top" Margin="16,0,0,0">
                    <Button Style="{StaticResource AccentButton}" Content="GitHub sayfası  ↗" Tag="https://github.com/canabanoz06/windows-aio-builder" Margin="0,0,0,8"/>
                    <Button Content="Geri bildirim / hata bildir  ↗" Tag="https://github.com/canabanoz06/windows-aio-builder/issues/new/choose" Margin="0,0,0,8"/>
                    <Button Content="✉  E-posta gönder  ↗" Tag="mailto:canabanoz@gmail.com?subject=Windows%20AIO%20Builder" Margin="0,0,0,8"/>
                    <Button Content="☕  Bana bir kahve ısmarla  ↗" Tag="https://buymeacoffee.com/lancelotcan" Background="#FFDD00" BorderBrush="#FFDD00" Foreground="#1F1C16" FontWeight="SemiBold" Margin="0"/>
                  </StackPanel>
                </Grid>
              </Border>
              <Border Style="{StaticResource CardBorder}">
                <StackPanel>
                  <TextBlock Text="Teşekkürler" Style="{StaticResource CardTitle}"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,6,0,0" FontSize="13" Text="UUP dump ekibine çok teşekkürler! Windows 11 build listeleri, dil paketi dosya listeleri ve UUP'den ISO dönüştürme paketi uupdump.net sayesinde mümkün. Lütfen projelerini destekleyin."/>
                  <Button Content="uupdump.net  ↗" Tag="https://uupdump.net" HorizontalAlignment="Left" Margin="0,8,0,0"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,12,0,0" Text="Ayrıca: abbodi1406 (uup-converter-wimlib), wimlib, 7-Zip ve Microsoft (Update Catalog, Windows ADK, Medya Oluşturma Aracı kataloğu)."/>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 4: İndirmeler -->
        <TabItem>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel Margin="28,10,14,22">
              <Border Style="{StaticResource CardBorder}" Margin="0,0,14,18" BorderBrush="#E8590C" BorderThickness="1.5">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnIsoCatalog" Content="Listeyi getir" Padding="12,6"/>
                      <Button x:Name="BtnIsoDl" Style="{StaticResource AccentButton}" Content="⤓  İndir, ISO yap ve ekle" Padding="14,6"/>
                      <Button x:Name="BtnIsoCancel" Style="{StaticResource DangerButton}" Content="İptal" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <StackPanel Orientation="Horizontal">
                        <TextBlock Text="Windows ISO'sunu indir ve ekle" Style="{StaticResource CardTitle}"/>
                        <Border Style="{StaticResource Badge}" Background="#DCEFE2"><TextBlock Text="Microsoft sunucuları · SHA-1" FontSize="11" Foreground="#1E7A46"/></Border>
                      </StackPanel>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Medya Oluşturma Aracı'nın resmi kataloğundaki tam kurulum imajı indirilir, doğrulanır, ISO'ya çevrilir ve Kaynak ISO'lar listesine eklenir. Ek program gerekmez. Windows 7 / 8.1 bu yolla indirilemez."/>
                    </StackPanel>
                  </DockPanel>
                  <Grid Margin="0,12,0,0">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="1.3*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="1.5*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="0.6*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="1.2*"/></Grid.ColumnDefinitions>
                    <StackPanel><TextBlock Style="{StaticResource Label}" Margin="0,0,0,6" Text="Sürüm"/><ComboBox x:Name="CmbIsoProduct" DisplayMemberPath="Name" SelectedValuePath="Id"/></StackPanel>
                    <StackPanel Grid.Column="2"><TextBlock Style="{StaticResource Label}" Margin="0,0,0,6" Text="Dil"/><ComboBox x:Name="CmbIsoLang" DisplayMemberPath="Name" SelectedValuePath="Id"/></StackPanel>
                    <StackPanel Grid.Column="4"><TextBlock Style="{StaticResource Label}" Margin="0,0,0,6" Text="Mimari"/><ComboBox x:Name="CmbIsoArch"/></StackPanel>
                    <StackPanel Grid.Column="6"><TextBlock Style="{StaticResource Label}" Margin="0,0,0,6" Text="Tür"/>
                      <ComboBox x:Name="CmbIsoType">
                        <ComboBoxItem Content="Bireysel (Home/Pro/Education)" IsSelected="True"/>
                        <ComboBoxItem Content="Kurumsal (Enterprise)"/>
                      </ComboBox>
                    </StackPanel>
                  </Grid>
                  <TextBlock Style="{StaticResource Label}" Text="ISO'nun kaydedileceği klasör"/>
                  <DockPanel>
                    <CheckBox x:Name="ChkIsoKeepEsd" DockPanel.Dock="Right" Content="İndirilen .esd'yi sakla" Margin="14,0,0,0" VerticalAlignment="Center"/>
                    <Button x:Name="BtnIsoDir" DockPanel.Dock="Right" Content="Gözat" Margin="8,0,0,0"/>
                    <TextBox x:Name="TxtIsoDir"/>
                  </DockPanel>
                  <TextBlock x:Name="TxtIsoInfo" Style="{StaticResource Hint}" Margin="0,10,0,0" Text="Seçenekleri görmek için “Listeyi getir”e bas."/>
                  <ProgressBar x:Name="PbIso" Margin="0,10,0,0" Maximum="100" Visibility="Collapsed"/>
                  <TextBlock x:Name="TxtIsoStatus" Style="{StaticResource Hint}" Margin="0,6,0,0" Foreground="#3A352B"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource CardBorder}" Margin="0,0,14,18" BorderBrush="#2F5DB3" BorderThickness="1.5">
                <StackPanel>
                  <DockPanel>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top">
                      <Button x:Name="BtnUupList" Content="Build listesini getir" Padding="12,6"/>
                      <Button x:Name="BtnUupIsoDl" Style="{StaticResource AccentButton}" Content="⤓  UUP'den ISO yap ve ekle" Padding="14,6"/>
                      <Button x:Name="BtnUupCancel" Style="{StaticResource DangerButton}" Content="İptal" Padding="12,6" Margin="0"/>
                    </StackPanel>
                    <StackPanel>
                      <StackPanel Orientation="Horizontal">
                        <TextBlock Text="Windows 11 · UUP dump" Style="{StaticResource CardTitle}"/>
                        <Border Style="{StaticResource Badge}" Background="#DDE6F7"><TextBlock Text="tüm build'ler · SHA-1" FontSize="11" Foreground="#2F5DB3"/></Border>
                      </StackPanel>
                      <TextBlock Style="{StaticResource Hint}" Margin="0,4,16,0" Text="Windows 11'in tüm sürümleri (21H2 → en yenisi, istersen Insider), tüm diller ve sürümler. Windows dosyaları Microsoft'un Windows Update sunucularından iner, her birinin SHA-1 değeri doğrulanır. Parçaları ISO'ya birleştirmek için UUP dump'ın açık kaynak dönüştürücüsü (abbodi1406 · wimlib) uupdump.net'ten indirilip SHA-256 ile doğrulanır ve çalıştırılır."/>
                    </StackPanel>
                  </DockPanel>
                  <Grid Margin="0,12,0,0">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="2.2*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="1.3*"/></Grid.ColumnDefinitions>
                    <StackPanel>
                      <DockPanel Margin="0,0,0,6">
                        <CheckBox x:Name="ChkUupInsider" DockPanel.Dock="Right" Content="Insider build'lerini de göster" FontSize="12"/>
                        <TextBlock Style="{StaticResource Label}" Margin="0" Text="Build"/>
                      </DockPanel>
                      <ComboBox x:Name="CmbUupBuild" DisplayMemberPath="Name" SelectedValuePath="Id"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2"><TextBlock Style="{StaticResource Label}" Margin="0,0,0,6" Text="Dil"/><ComboBox x:Name="CmbUupLang" DisplayMemberPath="Name" SelectedValuePath="Id"/></StackPanel>
                  </Grid>
                  <TextBlock Style="{StaticResource Label}" Text="Sürümler (UUP'deki asıl sürümler)"/>
                  <WrapPanel x:Name="PnlUupEditions"/>
                  <TextBlock Style="{StaticResource Label}" Text="Ek sürümler (Pro'dan türetilir · DISM)"/>
                  <WrapPanel x:Name="PnlUupVirtual">
                    <CheckBox Tag="Education" Content="Education" Margin="0,0,16,6"/>
                    <CheckBox Tag="ProfessionalEducation" Content="Pro Education" Margin="0,0,16,6"/>
                    <CheckBox Tag="ProfessionalWorkstation" Content="Pro for Workstations" Margin="0,0,16,6"/>
                    <CheckBox Tag="Enterprise" Content="Enterprise" Margin="0,0,16,6"/>
                    <CheckBox Tag="IoTEnterprise" Content="IoT Enterprise" Margin="0,0,16,6"/>
                    <CheckBox Tag="ServerRdsh" Content="Enterprise multi-session" Margin="0,0,16,6"/>
                  </WrapPanel>
                  <WrapPanel Margin="0,6,0,0">
                    <CheckBox x:Name="ChkUupUpdates" IsChecked="True" Content="Build'in güncellemelerini ISO'ya işle" Margin="0,0,18,6"/>
                    <CheckBox x:Name="ChkUupApps" IsChecked="True" Content="Mağaza uygulamalarını ekle" Margin="0,0,18,6"/>
                    <CheckBox x:Name="ChkUupNetFx" Content=".NET Framework 3.5'i aç" Margin="0,0,18,6"/>
                    <CheckBox x:Name="ChkUupKeep" Content="İndirilen UUP dosyalarını sakla" Margin="0,0,18,6"/>
                  </WrapPanel>
                  <TextBlock x:Name="TxtUupInfo" Style="{StaticResource Hint}" Margin="0,6,0,0" Text="Build'leri görmek için “Build listesini getir”e bas. ISO, yukarıdaki kayıt klasörüne yazılır."/>
                  <ProgressBar x:Name="PbUup" Margin="0,10,0,0" Maximum="100" Visibility="Collapsed"/>
                  <TextBlock x:Name="TxtUupStatus" Style="{StaticResource Hint}" Margin="0,6,0,0" Foreground="#3A352B"/>
                </StackPanel>
              </Border>
              <Border Background="#FBEBD0" BorderBrush="#E7C489" BorderThickness="1" CornerRadius="10" Padding="16,12" Margin="0,0,14,18">
                <TextBlock TextWrapping="Wrap" Foreground="#7A4B06" FontSize="12.5"
                           Text="⚠  ISO'ları yalnızca resmi ya da güvenilir kaynaklardan indir. Üçüncü taraf sitelerdeki değiştirilmiş ISO'lar zararlı yazılım içerebilir. Microsoft, Windows 7 / 8 / 8.1 için genel indirmeyi kaldırdı; bunları geçerli lisansınla Visual Studio Abonelikleri üzerinden veya kendi arşivinden temin et."/>
              </Border>

              <TextBlock Text="WINDOWS DİSK İMAJLARI" Style="{StaticResource Section}"/>
              <WrapPanel>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Windows 11" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#DCEFE2"><TextBlock Text="Resmi" FontSize="11" Foreground="#1E7A46"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="İndirme sayfasını aç  ↗" Tag="https://www.microsoft.com/software-download/windows11"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="“Windows 11 Disk Görüntüsü (ISO) İndir” bölümünden sürümü ve dili seçip x64 ISO'yu indir."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Windows 10" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#DCEFE2"><TextBlock Text="Resmi" FontSize="11" Foreground="#1E7A46"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="İndirme sayfasını aç  ↗" Tag="https://www.microsoft.com/software-download/windows10"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Medya Oluşturma Aracı'nı indir, “Başka bir bilgisayar için yükleme medyası oluştur → ISO dosyası” seç. x64 ve x86 desteklenir."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Windows 8.1 / 8" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#FBE7CF"><TextBlock Text="Genel indirme kapalı" FontSize="11" Foreground="#B45309"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Visual Studio Abonelikleri  ↗" Tag="https://my.visualstudio.com/Downloads"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Desteğin bitmesiyle Microsoft genel indirmeyi kaldırdı. Abonelik/lisans portalından ya da kendi orijinal arşivinden kullan."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Windows 7" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#FBE7CF"><TextBlock Text="Genel indirme kapalı" FontSize="11" Foreground="#B45309"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Visual Studio Abonelikleri  ↗" Tag="https://my.visualstudio.com/Downloads"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="SP1 içeren orijinal ISO kullan. Yeni donanımda kurulum için Sürücüler sayfasından USB 3 / NVMe sürücüsü ekle."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Dil Paketleri" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#E3E9F7"><TextBlock Text="Resmi" FontSize="11" Foreground="#2F5DB3"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Visual Studio Abonelikleri  ↗" Tag="https://my.visualstudio.com/Downloads"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Program Windows 10 22H2 / 11 dil paketlerini kendisi indirebilir (Diller → İnternetten indir). Elle: “Languages and Optional Features” ISO'su."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="UUP dump" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#EFE9DC"><TextBlock Text="Topluluk" FontSize="11" Foreground="#6E675A"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Siteyi aç  ↗" Tag="https://uupdump.net"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Windows Update dosyalarını listeler; dosyalar Microsoft sunucularından iner. Her sürüm ve dil için ISO da oluşturabilir."/>
                </DockPanel></Border>
              </WrapPanel>

              <TextBlock Text="ARAÇLAR" Style="{StaticResource Section}"/>
              <WrapPanel>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Windows ADK" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#E3E9F7"><TextBlock Text="Gerekli" FontSize="11" Foreground="#2F5DB3"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Sayfayı aç  ↗" Tag="https://learn.microsoft.com/windows-hardware/get-started/adk-install"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="ISO oluşturmak için oscdimg.exe gerekir. Kurulumda yalnızca “Deployment Tools” bileşenini seçmen yeterli."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Fido" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#EFE9DC"><TextBlock Text="Açık kaynak" FontSize="11" Foreground="#6E675A"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="GitHub'da aç  ↗" Tag="https://github.com/pbatard/Fido"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Rufus geliştiricisinin PowerShell betiği; Microsoft sunucularından doğrudan ISO bağlantısı alır."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <StackPanel DockPanel.Dock="Top" Orientation="Horizontal">
                    <TextBlock Text="Rufus" Style="{StaticResource CardTitle}"/>
                    <Border Style="{StaticResource Badge}" Background="#EFE9DC"><TextBlock Text="USB" FontSize="11" Foreground="#6E675A"/></Border>
                  </StackPanel>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Sayfayı aç  ↗" Tag="https://rufus.ie"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Oluşan AIO ISO'yu önyüklenebilir USB belleğe yazmak için."/>
                </DockPanel></Border>
              </WrapPanel>

              <TextBlock Text="SÜRÜCÜ KAYNAKLARI" Style="{StaticResource Section}"/>
              <WrapPanel>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <TextBlock DockPanel.Dock="Top" Text="Microsoft Update Catalog" Style="{StaticResource CardTitle}"/>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Kataloğu aç  ↗" Tag="https://www.catalog.update.microsoft.com"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Sürücü ve güncellemeler. Windows 7 NVMe desteği için KB2990941 ve KB3087873 aranabilir."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <TextBlock DockPanel.Dock="Top" Text="Intel" Style="{StaticResource CardTitle}"/>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="İndirme merkezi  ↗" Tag="https://www.intel.com/content/www/us/en/download-center/home.html"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Chipset, Rapid Storage (RST/VMD), ağ ve grafik sürücüleri."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <TextBlock DockPanel.Dock="Top" Text="AMD" Style="{StaticResource CardTitle}"/>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Sürücüler  ↗" Tag="https://www.amd.com/en/support/download/drivers.html"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="Chipset, RAID/NVMe ve Radeon grafik sürücüleri."/>
                </DockPanel></Border>
                <Border Style="{StaticResource DlCard}"><DockPanel>
                  <TextBlock DockPanel.Dock="Top" Text="NVIDIA" Style="{StaticResource CardTitle}"/>
                  <Button DockPanel.Dock="Bottom" HorizontalAlignment="Left" Content="Sürücüler  ↗" Tag="https://www.nvidia.com/Download/index.aspx"/>
                  <TextBlock Style="{StaticResource Hint}" Margin="0,8,0,12" Text="GeForce / Quadro grafik sürücüleri."/>
                </DockPanel></Border>
              </WrapPanel>
            </StackPanel>
          </ScrollViewer>
        </TabItem>

        <!-- 5: Oluştur -->
        <TabItem>
          <Grid Margin="28,10,28,22">
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition/></Grid.RowDefinitions>
            <Border Style="{StaticResource CardBorder}">
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <StackPanel>
                  <TextBlock Text="Özet" Style="{StaticResource CardTitle}" Margin="0,0,0,10"/>
                  <TextBlock x:Name="TxtSummary" TextWrapping="Wrap" LineHeight="22" Foreground="#3A352B"/>
                </StackPanel>
                <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="20,0,0,0">
                  <Button x:Name="BtnStart" Style="{StaticResource AccentButton}" Content="▶   AIO Oluştur" FontSize="15" Padding="30,13" Margin="0,0,0,10"/>
                  <Button x:Name="BtnCancel" Style="{StaticResource DangerButton}" Content="İptal" IsEnabled="False" Margin="0"/>
                </StackPanel>
              </Grid>
            </Border>
            <Border Grid.Row="1" Style="{StaticResource CardBorder}" Padding="20,16">
              <StackPanel>
                <Grid>
                  <TextBlock x:Name="TxtStep" Text="Hazır" FontWeight="SemiBold"/>
                  <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                    <TextBlock x:Name="TxtElapsed" Foreground="#6E675A" Margin="0,0,16,0"/>
                    <TextBlock x:Name="TxtPercent" Text="0%" FontWeight="SemiBold" Foreground="#C2410C"/>
                  </StackPanel>
                </Grid>
                <ProgressBar x:Name="PbMain" Margin="0,10,0,0" Maximum="100"/>
                <TextBlock x:Name="TxtSub" Style="{StaticResource Hint}" Margin="0,8,0,0"/>
                <Grid Margin="0,14,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="24"/><ColumnDefinition/></Grid.ColumnDefinitions>
                  <StackPanel>
                    <Grid>
                      <TextBlock Text="⤓  İndirme" FontWeight="SemiBold" Foreground="#2F5DB3"/>
                      <TextBlock x:Name="TxtDlPct" HorizontalAlignment="Right" Text="—" Foreground="#2F5DB3"/>
                    </Grid>
                    <ProgressBar x:Name="PbDl" Margin="0,6,0,0" Maximum="100" Height="6" Foreground="#2F5DB3"/>
                    <TextBlock x:Name="TxtDl" Style="{StaticResource Hint}" Margin="0,6,0,0" Text="Bekleniyor" TextTrimming="CharacterEllipsis"/>
                  </StackPanel>
                  <StackPanel Grid.Column="2">
                    <Grid>
                      <TextBlock Text="⚙  Yükleme / işleme" FontWeight="SemiBold" Foreground="#1E7A46"/>
                      <TextBlock x:Name="TxtInstPct" HorizontalAlignment="Right" Text="—" Foreground="#1E7A46"/>
                    </Grid>
                    <ProgressBar x:Name="PbInst" Margin="0,6,0,0" Maximum="100" Height="6" Foreground="#1E7A46"/>
                    <TextBlock x:Name="TxtInst" Style="{StaticResource Hint}" Margin="0,6,0,0" Text="Bekleniyor" TextTrimming="CharacterEllipsis"/>
                  </StackPanel>
                </Grid>
              </StackPanel>
            </Border>
            <Border Grid.Row="2" Style="{StaticResource CardBorder}" Padding="0" Margin="0">
              <DockPanel>
                <Grid DockPanel.Dock="Top" Margin="20,12,12,8">
                  <TextBlock Text="Günlük" Style="{StaticResource CardTitle}" VerticalAlignment="Center"/>
                  <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                    <Button x:Name="BtnOpenOut" Content="Çıktı klasörünü aç" Padding="12,6"/>
                    <Button x:Name="BtnSaveLog" Content="Günlüğü kaydet" Padding="12,6" Margin="0"/>
                  </StackPanel>
                </Grid>
                <RichTextBox x:Name="RtbLog" IsReadOnly="True" Background="#1B1913" BorderThickness="0" Foreground="#E9E2D0"
                             FontFamily="Cascadia Mono, Consolas" FontSize="12" Padding="14,10" VerticalScrollBarVisibility="Auto">
                  <FlowDocument PagePadding="0"><Paragraph x:Name="LogPara" Margin="0" LineHeight="18"/></FlowDocument>
                </RichTextBox>
              </DockPanel>
            </Border>
          </Grid>
        </TabItem>
      </TabControl>
    </Grid>
  </Border>
</Window>
'@

# Tema: HKCU\Software\WindowsAIOBuilder\Theme = Gray (varsayılan) | Warm
$ThemeKey = 'HKCU:\Software\WindowsAIOBuilder'
$Theme = 'Gray'
try { $t = (Get-ItemProperty -Path $ThemeKey -Name Theme -ErrorAction Stop).Theme; if ($t -in 'Gray', 'Warm') { $Theme = $t } } catch { }
$GrayMap = [ordered]@{
    '#F3EFE6' = '#E7E9EC'; '#FFFDF8' = '#F8F9FA'; '#EFE9DC' = '#E2E5E9'; '#FAF7F0' = '#F2F3F5'; '#FFF8EC' = '#F4F5F7'
    '#EDE6D6' = '#DDE0E4'; '#E2DACB' = '#D2D6DB'; '#CFC6B4' = '#BCC1C8'; '#B9AF9B' = '#A8AEB6'; '#B5AD9C' = '#A4AAB2'
    '#9A9284' = '#8A9099'; '#8C8576' = '#7C828B'; '#6E675A' = '#5E646C'; '#6B6456' = '#5B6169'; '#3A352B' = '#33373C'
    '#2E2A21' = '#3A3E44'; '#2A261D' = '#33373D'; '#211E17' = '#2A2D32'; '#1F1C16' = '#1C1E21'; '#17150F' = '#25282C'
    '#1B1913' = '#1E2023'; '#E9E2D0' = '#E3E5E8'; '#7D7564' = '#7A8089'; '#A39A87' = '#9AA0A8'
}
function Convert-Theme([string]$s) {
    if ($Theme -ne 'Gray') { return $s }
    foreach ($k in $GrayMap.Keys) { $s = $s -ireplace [regex]::Escape($k), $GrayMap[$k] }
    return $s
}
[xml]$xaml = Convert-Theme $xamlText
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($node in $xaml.SelectNodes("//*[@*[local-name()='Name']]")) {
    $n = $node.Attributes | Where-Object { $_.LocalName -eq 'Name' } | Select-Object -First 1 -ExpandProperty Value
    $ui[$n] = $window.FindName($n)
}

# ============================================================ Durum
$script:Editions   = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.EditionItem]'
$script:Drivers    = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.PathItem]'
$script:Langs      = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.PathItem]'
$script:IsoSources = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.IsoSource]'
$script:SetupLangs = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.SetupLang]'
$script:Updates    = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.PathItem]'
$script:PostItems  = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.PathItem]'
$script:Sync = [hashtable]::Synchronized(@{
    Queue  = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
    Cancel = $false; Proc = $null; Result = $null
})
$script:Job = $null
$script:BuildRunning = $false
$script:StepNo = 0; $script:StepTotal = 1
$script:StartTime = $null
$script:LastOutput = $null
$script:LogText = New-Object System.Text.StringBuilder

$ui.GridEditions.ItemsSource = $script:Editions
$ui.GridDrivers.ItemsSource  = $script:Drivers
$ui.GridLangs.ItemsSource    = $script:Langs
$ui.CmbBase.ItemsSource      = $script:IsoSources
$ui.CmbLangIso.ItemsSource   = $script:IsoSources
$ui.GridSetupLangs.ItemsSource = $script:SetupLangs
$ui.GridUpdates.ItemsSource  = $script:Updates
$script:CatUpd = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.CatUpdateItem]'
$ui.GridCatUpd.ItemsSource = $script:CatUpd
$ui.GridPost.ItemsSource     = $script:PostItems

# Yeni listeler: kopyalanacak dosyalar, .reg dosyaları, ek kullanıcılar, hizmetler, profiller
$script:CopyItems    = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.PathItem]'
$script:RegItems     = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.PathItem]'
$script:Users        = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.UserItem]'
$script:ServiceItems = New-Object 'System.Collections.ObjectModel.ObservableCollection[AIO.ServiceItem]'
$script:ProfileNames = New-Object 'System.Collections.ObjectModel.ObservableCollection[string]'
$script:Profiles     = @{}
$ProfCurrent = '(Geçerli seçimler)'; $ProfNone = '(Özelleştirme yok)'
$script:ProfileNames.Add($ProfCurrent); $script:ProfileNames.Add($ProfNone)
$ui.GridCopy.ItemsSource     = $script:CopyItems
$ui.GridReg.ItemsSource      = $script:RegItems
$ui.GridUsers.ItemsSource    = $script:Users
$script:SvcView = [System.Windows.Data.ListCollectionView]::new($script:ServiceItems)
$ui.GridServices.ItemsSource = $script:SvcView
$script:EdView = [System.Windows.Data.ListCollectionView]::new($script:Editions)
$script:EdView.Filter = [Predicate[object]]{ param($o) $o.Selected }
$ui.GridEdSettings.ItemsSource = $script:EdView
$window.Resources['ProfileList'] = $script:ProfileNames.psobject.BaseObject
$edTargets = New-Object System.Collections.ArrayList
foreach ($t in @(@('', 'Değiştirme'), @('Professional', 'Pro'), @('ProfessionalWorkstation', 'Pro for Workstations'),
                 @('ProfessionalEducation', 'Pro Education'), @('Education', 'Education'), @('Enterprise', 'Enterprise'), @('Ultimate', 'Ultimate (Win 7)'))) {
    $it = New-Object AIO.NamedItem; $it.Id = $t[0]; $it.Name = $t[1]; [void]$edTargets.Add($it)
}
$window.Resources['EditionTargets'] = $edTargets.psobject.BaseObject
$ui.CmbProfiles.ItemsSource = $script:ProfileNames

# ============================================================ Seçenek katalogları (NTLite benzeri)
$W8Plus  = @('Windows 8', 'Windows 8.1', 'Windows 10', 'Windows 11')
$W81Plus = @('Windows 8.1', 'Windows 10', 'Windows 11')
$W10Plus = @('Windows 10', 'Windows 11')
$W11     = @('Windows 11')

# Hazır uygulamalar: P = paket adı desenleri (-like)
$AppxCatalog = @(
    @{ Id = 'Bing';      Rec = $true;  L = 'Bing Haberler, Hava Durumu, Finans, Spor';  P = @('Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.BingFinance', 'Microsoft.BingSports', 'Microsoft.BingTravel', 'Microsoft.BingFoodAndDrink', 'Microsoft.BingHealthAndFitness', 'Microsoft.BingSearch') }
    @{ Id = 'Games';     Rec = $true;  L = 'Solitaire, Candy Crush ve reklam oyunları'; P = @('Microsoft.MicrosoftSolitaireCollection', 'king.com.*', '*CandyCrush*', '*BubbleWitch*', '*MarchofEmpires*', '*Asphalt*', '*Disney*') }
    @{ Id = 'Office';    Rec = $true;  L = 'Office tanıtımı, OneNote, Sway';             P = @('Microsoft.MicrosoftOfficeHub', 'Microsoft.Office.OneNote', 'Microsoft.Office.Sway') }
    @{ Id = 'Teams';     Rec = $true;  L = 'Teams (kişisel) ve Skype';                   P = @('MicrosoftTeams', 'MSTeams', 'Microsoft.SkypeApp') }
    @{ Id = 'Clipchamp'; Rec = $true;  L = 'Clipchamp video düzenleyici';                P = @('Clipchamp.Clipchamp') }
    @{ Id = 'Help';      Rec = $true;  L = 'İpuçları, Yardım Al, Geri Bildirim Merkezi'; P = @('Microsoft.Getstarted', 'Microsoft.GetHelp', 'Microsoft.WindowsFeedbackHub') }
    @{ Id = 'Mixed';     Rec = $true;  L = 'Karma Gerçeklik, 3D Görüntüleyici, Paint 3D'; P = @('Microsoft.MixedReality.Portal', 'Microsoft.Microsoft3DViewer', 'Microsoft.MSPaint', 'Microsoft.Print3D') }
    @{ Id = 'Cortana';   Rec = $true;  L = 'Cortana';                                    P = @('Microsoft.549981C3F5F10') }
    @{ Id = 'Todo';      Rec = $true;  L = 'To Do, Power Automate, Dev Home';            P = @('Microsoft.Todos', 'Microsoft.PowerAutomateDesktop', 'Microsoft.Windows.DevHome') }
    @{ Id = 'Xbox';      Rec = $false; L = 'Xbox uygulamaları ve Game Bar';              P = @('Microsoft.XboxApp', 'Microsoft.GamingApp', 'Microsoft.XboxGamingOverlay', 'Microsoft.XboxGameOverlay', 'Microsoft.XboxIdentityProvider', 'Microsoft.XboxSpeechToTextOverlay', 'Microsoft.Xbox.TCUI') }
    @{ Id = 'Mail';      Rec = $false; L = 'Posta, Takvim, Kişiler, Outlook (yeni)';     P = @('microsoft.windowscommunicationsapps', 'Microsoft.People', 'Microsoft.OutlookForWindows') }
    @{ Id = 'Media';     Rec = $false; L = 'Groove Müzik, Filmler ve TV';                P = @('Microsoft.ZuneMusic', 'Microsoft.ZuneVideo') }
    @{ Id = 'Maps';      Rec = $false; L = 'Haritalar';                                  P = @('Microsoft.WindowsMaps') }
    @{ Id = 'Phone';     Rec = $false; L = 'Telefon Bağlantısı';                         P = @('Microsoft.YourPhone', 'MicrosoftWindows.CrossDevice') }
    @{ Id = 'Copilot';   Rec = $false; L = 'Copilot uygulaması';                         P = @('Microsoft.Copilot', 'Microsoft.Windows.Ai.Copilot.Provider') }
    @{ Id = 'Family';    Rec = $false; L = 'Microsoft Family, Hızlı Yardım';             P = @('MicrosoftCorporationII.MicrosoftFamily', 'MicrosoftCorporationII.QuickAssist') }
    @{ Id = 'Recorder';  Rec = $false; L = 'Ses Kaydedici, Alarmlar ve Saat';            P = @('Microsoft.WindowsSoundRecorder', 'Microsoft.WindowsAlarms') }
    @{ Id = 'Store';     Rec = $false; L = 'Microsoft Store (önerilmez)';                P = @('Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp') }
)

# Windows özellikleri ({pa} → amd64 / x86)
$FeatOnCatalog = @(
    @{ Id = 'NetFx3';     L = '.NET Framework 3.5 (2.0 ve 3.0 dahil)';  F = 'NetFx3'; Fams = $W8Plus; Src = $true }
    @{ Id = 'DirectPlay'; L = 'DirectPlay (eski oyunlar için)';         F = 'DirectPlay'; Fams = $W8Plus }
    @{ Id = 'WSL';        L = 'Linux için Windows Alt Sistemi (WSL)';   F = 'Microsoft-Windows-Subsystem-Linux'; Fams = $W10Plus }
    @{ Id = 'VMP';        L = 'Sanal Makine Platformu (WSL 2 için)';    F = 'VirtualMachinePlatform'; Fams = $W10Plus }
    @{ Id = 'HyperV';     L = 'Hyper-V (Pro ve üstü)';                  F = 'Microsoft-Hyper-V-All'; Fams = $W8Plus }
    @{ Id = 'Sandbox';    L = 'Windows Sandbox (Pro ve üstü)';          F = 'Containers-DisposableClientVM'; Fams = $W10Plus }
    @{ Id = 'Telnet';     L = 'Telnet istemcisi';                       F = 'TelnetClient'; Fams = '*' }
)
$FeatOffCatalog = @(
    @{ Id = 'SMB1';    Rec = $true; L = 'SMB 1.0 (eski, güvensiz dosya paylaşımı)'; F = 'SMB1Protocol'; Fams = $W81Plus }
    @{ Id = 'PS2';     Rec = $true; L = 'Windows PowerShell 2.0';                   F = 'MicrosoftWindowsPowerShellV2Root'; Fams = $W8Plus }
    @{ Id = 'IE';      L = 'Internet Explorer 11';                  F = 'Internet-Explorer-Optional-{pa}'; Fams = @('Windows 7', 'Windows 8', 'Windows 8.1', 'Windows 10') }
    @{ Id = 'WMP';     L = 'Windows Media Player (eski)';           F = 'WindowsMediaPlayer'; Fams = '*' }
    @{ Id = 'XPS';     L = 'XPS hizmetleri';                        F = 'Printing-XPSServices-Features'; Fams = '*' }
    @{ Id = 'WorkF';   L = 'Çalışma Klasörleri istemcisi';          F = 'WorkFolders-Client'; Fams = $W81Plus }
    @{ Id = 'FaxScan'; L = 'Windows Faks ve Tarama';                F = 'FaxServicesClientPackage'; Fams = '*' }
    @{ Id = 'Recall';  L = 'Recall (Windows 11 24H2+)';             F = 'Recall'; Fams = $W11 }
)

# İsteğe bağlı bileşenler (Capability) – Windows 10/11
$CapsCatalog = @(
    @{ Id = 'IE';      L = 'Internet Explorer';            P = 'Browser.InternetExplorer*' }
    @{ Id = 'Math';    L = 'Matematik Tanıyıcı';           P = 'MathRecognizer*' }
    @{ Id = 'QA';      L = 'Hızlı Yardım (eski)';          P = 'App.Support.QuickAssist*' }
    @{ Id = 'Steps';   L = 'Adım Kaydedici';               P = 'App.StepsRecorder*' }
    @{ Id = 'Face';    L = 'Windows Hello Yüz Tanıma';     P = 'Hello.Face*' }
    @{ Id = 'WordPad'; L = 'WordPad';                      P = 'Microsoft.Windows.WordPad*' }
    @{ Id = 'WMP';     L = 'Windows Media Player (eski)';  P = 'Media.WindowsMediaPlayer*' }
    @{ Id = 'ISE';     L = 'PowerShell ISE';               P = 'Microsoft.Windows.PowerShell.ISE*' }
    @{ Id = 'XPSV';    L = 'XPS Görüntüleyici';            P = 'XPS.Viewer*' }
    @{ Id = 'Fax';     L = 'Faks ve Tarama';               P = 'Print.Fax.Scan*' }
    @{ Id = 'WDisp';   L = 'Kablosuz Ekran';               P = 'App.WirelessDisplay.Connect*' }
    @{ Id = 'Paint';   L = 'Paint (klasik)';               P = 'Microsoft.Windows.MSPaint*' }
)

# Kayıt defteri ince ayarları. Op: @(Kovan, Yol, Ad, Tür, Değer)  Kovan: SOFT, SYS, DEF (varsayılan kullanıcı), UDEF (oturum ekranı)
# Tür 'DEL' değeri siler, 'SVC' hizmeti kapatır (Ad = hizmet adı). Ad '' = (Varsayılan) değer.
$Adv = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$Cdm = 'Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
$TweakCatalog = @(
    @{ Id = 'Telemetry'; Rec = $true; L = 'Telemetriyi en aza indir (DiagTrack kapalı)'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\DataCollection', 'AllowTelemetry', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Windows\DataCollection', 'DoNotShowFeedbackNotifications', 'REG_DWORD', '1'),
        @('SVC', '', 'DiagTrack', 'SVC', '4'), @('SVC', '', 'dmwappushservice', 'SVC', '4')) }
    @{ Id = 'Ads'; Rec = $true; L = 'Reklamları, önerilen uygulamaları ve otomatik uygulama kurulumunu kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\CloudContent', 'DisableWindowsConsumerFeatures', 'REG_DWORD', '1'),
        @('SOFT', 'Policies\Microsoft\Windows\CloudContent', 'DisableSoftLanding', 'REG_DWORD', '1'),
        @('DEF', $Cdm, 'SilentInstalledAppsEnabled', 'REG_DWORD', '0'), @('DEF', $Cdm, 'SystemPaneSuggestionsEnabled', 'REG_DWORD', '0'),
        @('DEF', $Cdm, 'PreInstalledAppsEnabled', 'REG_DWORD', '0'), @('DEF', $Cdm, 'OemPreInstalledAppsEnabled', 'REG_DWORD', '0'),
        @('DEF', $Cdm, 'SoftLandingEnabled', 'REG_DWORD', '0'), @('DEF', $Cdm, 'RotatingLockScreenOverlayEnabled', 'REG_DWORD', '0'),
        @('DEF', $Cdm, 'SubscribedContent-338388Enabled', 'REG_DWORD', '0'), @('DEF', $Cdm, 'SubscribedContent-338389Enabled', 'REG_DWORD', '0'),
        @('DEF', $Cdm, 'SubscribedContent-353694Enabled', 'REG_DWORD', '0'), @('DEF', $Cdm, 'SubscribedContent-353696Enabled', 'REG_DWORD', '0'),
        @('DEF', 'Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo', 'Enabled', 'REG_DWORD', '0')) }
    @{ Id = 'WebSearch'; Rec = $true; L = 'Başlat menüsünde Bing / web aramasını kapat'; Ops = @(
        @('DEF', 'Software\Policies\Microsoft\Windows\Explorer', 'DisableSearchBoxSuggestions', 'REG_DWORD', '1'),
        @('DEF', 'Software\Microsoft\Windows\CurrentVersion\Search', 'BingSearchEnabled', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Windows\Windows Search', 'DisableWebSearch', 'REG_DWORD', '1'),
        @('SOFT', 'Policies\Microsoft\Windows\Windows Search', 'ConnectedSearchUseWeb', 'REG_DWORD', '0')) }
    @{ Id = 'Cortana'; Rec = $true; L = 'Cortana''yı kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\Windows Search', 'AllowCortana', 'REG_DWORD', '0')) }
    @{ Id = 'Copilot'; Rec = $true; L = 'Copilot ve Recall''ı kapat'; Ops = @(
        @('DEF', 'Software\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 'REG_DWORD', '1'),
        @('SOFT', 'Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 'REG_DWORD', '1'),
        @('SOFT', 'Policies\Microsoft\Windows\WindowsAI', 'DisableAIDataAnalysis', 'REG_DWORD', '1'),
        @('SOFT', 'Policies\Microsoft\Windows\WindowsAI', 'AllowRecallEnablement', 'REG_DWORD', '0')) }
    @{ Id = 'Widgets'; Rec = $true; L = 'Pencere öğeleri / Haberler ve İlgi Alanları''nı kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Dsh', 'AllowNewsAndInterests', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Windows\Windows Feeds', 'EnableFeeds', 'REG_DWORD', '0')) }
    @{ Id = 'Chat'; Rec = $true; L = 'Görev çubuğundan Sohbet / Teams simgesini kaldır'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\Windows Chat', 'ChatIcon', 'REG_DWORD', '3')) }
    @{ Id = 'Activity'; Rec = $true; L = 'Etkinlik geçmişini kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\System', 'PublishUserActivities', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Windows\System', 'UploadUserActivities', 'REG_DWORD', '0')) }
    @{ Id = 'EdgeFirst'; Rec = $true; L = 'Edge ilk çalıştırma ekranını gizle'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Edge', 'HideFirstRunExperience', 'REG_DWORD', '1')) }
    @{ Id = 'FileExt'; Rec = $true; L = 'Dosya uzantılarını göster'; Ops = @(@('DEF', $Adv, 'HideFileExt', 'REG_DWORD', '0')) }
    @{ Id = 'Hidden'; L = 'Gizli dosyaları göster'; Ops = @(@('DEF', $Adv, 'Hidden', 'REG_DWORD', '1')) }
    @{ Id = 'ThisPC'; Rec = $true; L = 'Dosya Gezgini "Bu bilgisayar" ile açılsın'; Ops = @(@('DEF', $Adv, 'LaunchTo', 'REG_DWORD', '1')) }
    @{ Id = 'ClassicMenu'; Fams = $W11; L = 'Windows 11: klasik sağ tık menüsü'; Ops = @(
        @('DEF', 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32', '', 'REG_SZ', '')) }
    @{ Id = 'TaskbarLeft'; Fams = $W11; L = 'Windows 11: görev çubuğunu sola hizala'; Ops = @(@('DEF', $Adv, 'TaskbarAl', 'REG_DWORD', '0')) }
    @{ Id = 'StartRec'; Fams = $W11; L = 'Windows 11: Başlat''taki "Önerilenler"i azalt'; Ops = @(
        @('DEF', $Adv, 'Start_TrackDocs', 'REG_DWORD', '0'), @('DEF', $Adv, 'Start_IrisRecommendations', 'REG_DWORD', '0')) }
    @{ Id = 'BypassNRO'; Rec = $true; Fams = $W11; L = 'Windows 11: internetsiz kurulum ve yerel hesaba izin ver (BypassNRO)'; Ops = @(
        @('SOFT', 'Microsoft\Windows\CurrentVersion\OOBE', 'BypassNRO', 'REG_DWORD', '1')) }
    @{ Id = 'UpgradeAny'; Fams = $W11; L = 'Windows 11: desteklenmeyen donanımda yükseltmeye izin ver'; Ops = @(
        @('SYS', 'Setup\MoSetup', 'AllowUpgradesWithUnsupportedTPMOrCPU', 'REG_DWORD', '1')) }
    @{ Id = 'BitLocker'; Rec = $true; Fams = $W10Plus; L = 'Otomatik cihaz şifrelemesini (BitLocker) kapat'; Ops = @(
        @('SYS', 'ControlSet001\Control\BitLocker', 'PreventDeviceEncryption', 'REG_DWORD', '1')) }
    @{ Id = 'OneDrive'; L = 'OneDrive''ın yeni kullanıcılara otomatik kurulmasını engelle'; Ops = @(
        @('DEF', 'Software\Microsoft\Windows\CurrentVersion\Run', 'OneDriveSetup', 'DEL', '')) }
    @{ Id = 'FastStartup'; Fams = $W8Plus; L = 'Hızlı başlatmayı kapat'; Ops = @(
        @('SYS', 'ControlSet001\Control\Session Manager\Power', 'HiberbootEnabled', 'REG_DWORD', '0')) }
    @{ Id = 'Hibernate'; L = 'Hazırda bekletmeyi kapat (hiberfil.sys oluşmaz)'; Ops = @(
        @('SYS', 'ControlSet001\Control\Power', 'HibernateEnabled', 'REG_DWORD', '0')) }
    @{ Id = 'NumLock'; L = 'Açılışta NumLock açık olsun'; Ops = @(
        @('DEF', 'Control Panel\Keyboard', 'InitialKeyboardIndicators', 'REG_SZ', '2'),
        @('UDEF', 'Control Panel\Keyboard', 'InitialKeyboardIndicators', 'REG_SZ', '2')) }
    @{ Id = 'WUReboot'; Rec = $true; L = 'Oturum açıkken güncelleme sonrası otomatik yeniden başlatmayı engelle'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\WindowsUpdate\AU', 'NoAutoRebootWithLoggedOnUsers', 'REG_DWORD', '1')) }
    @{ Id = 'WUDrivers'; L = 'Windows Update''in sürücü güncellemelerini kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\WindowsUpdate', 'ExcludeWUDriversInQualityUpdate', 'REG_DWORD', '1')) }
    @{ Id = 'Reserved'; Fams = $W10Plus; L = 'Ayrılmış depolamayı (~7 GB) kapat'; Ops = @(
        @('SOFT', 'Microsoft\Windows\CurrentVersion\ReserveManager', 'ShippedWithReserves', 'REG_DWORD', '0')) }
    @{ Id = 'GameDVR'; L = 'Oyun DVR / arka plan kaydını kapat'; Ops = @(
        @('DEF', 'System\GameConfigStore', 'GameDVR_Enabled', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Windows\GameDVR', 'AllowGameDVR', 'REG_DWORD', '0')) }
    @{ Id = 'LongPaths'; Fams = $W10Plus; L = 'Uzun dosya yollarına izin ver (260+ karakter)'; Ops = @(
        @('SYS', 'ControlSet001\Control\FileSystem', 'LongPathsEnabled', 'REG_DWORD', '1')) }
    @{ Id = 'Verbose'; L = 'Açılış / kapanışta ayrıntılı durum mesajları'; Ops = @(
        @('SOFT', 'Microsoft\Windows\CurrentVersion\Policies\System', 'VerboseStatus', 'REG_DWORD', '1')) }
    @{ Id = 'SmartScreen'; L = 'SmartScreen''i kapat (önerilmez)'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\System', 'EnableSmartScreen', 'REG_DWORD', '0')) }
    @{ Id = 'UAC'; L = 'Kullanıcı Hesabı Denetimini (UAC) kapat (önerilmez)'; Ops = @(
        @('SOFT', 'Microsoft\Windows\CurrentVersion\Policies\System', 'EnableLUA', 'REG_DWORD', '0')) }
    # ---- Grup ilkeleri: gizlilik
    @{ Id = 'Tailored'; Rec = $true; Fams = $W10Plus; L = 'Tanı verilerine göre "kişiselleştirilmiş deneyimleri" kapat'; Ops = @(
        @('DEF', 'Software\Policies\Microsoft\Windows\CloudContent', 'DisableTailoredExperiencesWithDiagnosticData', 'REG_DWORD', '1'),
        @('DEF', 'Software\Microsoft\Windows\CurrentVersion\Privacy', 'TailoredExperiencesWithDiagnosticDataEnabled', 'REG_DWORD', '0')) }
    @{ Id = 'Siuf'; Rec = $true; Fams = $W10Plus; L = 'Geri bildirim isteklerini kapat'; Ops = @(
        @('DEF', 'Software\Microsoft\Siuf\Rules', 'NumberOfSIUFInPeriod', 'REG_DWORD', '0')) }
    @{ Id = 'Inking'; Fams = $W10Plus; L = 'Yazma ve mürekkep verisi toplamayı kapat'; Ops = @(
        @('DEF', 'Software\Microsoft\InputPersonalization', 'RestrictImplicitTextCollection', 'REG_DWORD', '1'),
        @('DEF', 'Software\Microsoft\InputPersonalization', 'RestrictImplicitInkCollection', 'REG_DWORD', '1'),
        @('SOFT', 'Policies\Microsoft\InputPersonalization', 'AllowInputPersonalization', 'REG_DWORD', '0')) }
    @{ Id = 'AppCompat'; Rec = $true; L = 'Uygulama uyumluluk telemetrisini ve envanterini kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\AppCompat', 'AITEnable', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Windows\AppCompat', 'DisableInventory', 'REG_DWORD', '1')) }
    @{ Id = 'CEIP'; Rec = $true; L = 'Müşteri Deneyimini Geliştirme Programı''nı (CEIP) kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\SQMClient\Windows', 'CEIPEnable', 'REG_DWORD', '0')) }
    @{ Id = 'WERPol'; L = 'Windows Hata Bildirimi''ni ilkeyle kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\Windows Error Reporting', 'Disabled', 'REG_DWORD', '1')) }
    @{ Id = 'Location'; L = 'Konum hizmetlerini ilkeyle kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\LocationAndSensors', 'DisableLocation', 'REG_DWORD', '1')) }
    @{ Id = 'AdvId'; Rec = $true; Fams = $W81Plus; L = 'Reklam kimliğini ilkeyle kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\AdvertisingInfo', 'DisabledByGroupPolicy', 'REG_DWORD', '1')) }
    @{ Id = 'DefSamples'; L = 'Defender: örnek dosyaları Microsoft''a gönderme'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows Defender\Spynet', 'SubmitSamplesConsent', 'REG_DWORD', '2')) }
    # ---- Grup ilkeleri: Windows Update ve Mağaza
    @{ Id = 'WUNotify'; L = 'Windows Update: indirmeden önce bildir (otomatik indirme yok)'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\WindowsUpdate\AU', 'NoAutoUpdate', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Windows\WindowsUpdate\AU', 'AUOptions', 'REG_DWORD', '2')) }
    @{ Id = 'WUOff'; L = 'Windows Update otomatik güncellemelerini kapat (önerilmez)'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\WindowsUpdate\AU', 'NoAutoUpdate', 'REG_DWORD', '1')) }
    @{ Id = 'DelivOpt'; Fams = $W10Plus; L = 'Teslim İyileştirme: diğer bilgisayarlarla eşler arası paylaşımı kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\DeliveryOptimization', 'DODownloadMode', 'REG_DWORD', '0')) }
    @{ Id = 'StoreAuto'; Fams = $W10Plus; L = 'Mağaza uygulamalarının otomatik güncellenmesini kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\WindowsStore', 'AutoDownload', 'REG_DWORD', '2')) }
    # ---- Grup ilkeleri: güvenlik ve sistem
    @{ Id = 'AutoRun'; Rec = $true; L = 'Tüm sürücülerde Otomatik Kullan''ı (AutoRun) kapat'; Ops = @(
        @('SOFT', 'Microsoft\Windows\CurrentVersion\Policies\Explorer', 'NoDriveTypeAutoRun', 'REG_DWORD', '255'),
        @('SOFT', 'Microsoft\Windows\CurrentVersion\Policies\Explorer', 'NoAutorun', 'REG_DWORD', '1')) }
    @{ Id = 'RemoteAssist'; L = 'Uzaktan Yardım''ı kapat'; Ops = @(
        @('SYS', 'ControlSet001\Control\Remote Assistance', 'fAllowToGetHelp', 'REG_DWORD', '0')) }
    @{ Id = 'PSPolicy'; L = 'PowerShell betiklerine izin ver (RemoteSigned)'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\PowerShell', 'EnableScripts', 'REG_DWORD', '1'),
        @('SOFT', 'Policies\Microsoft\Windows\PowerShell', 'ExecutionPolicy', 'REG_SZ', 'RemoteSigned')) }
    @{ Id = 'FirstAnim'; Fams = $W8Plus; L = 'İlk oturum animasyonunu ("Merhaba", "Hazırlanıyor") kapat'; Ops = @(
        @('SOFT', 'Microsoft\Windows\CurrentVersion\Policies\System', 'EnableFirstLogonAnimation', 'REG_DWORD', '0')) }
    @{ Id = 'NoLock'; Fams = $W8Plus; L = 'Kilit ekranını atla (yalnızca Enterprise / Education)'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Windows\Personalization', 'NoLockScreen', 'REG_DWORD', '1')) }
    @{ Id = 'EdgeBg'; Rec = $true; L = 'Edge: başlangıç hızlandırmayı ve arka planda çalışmayı kapat'; Ops = @(
        @('SOFT', 'Policies\Microsoft\Edge', 'StartupBoostEnabled', 'REG_DWORD', '0'),
        @('SOFT', 'Policies\Microsoft\Edge', 'BackgroundModeEnabled', 'REG_DWORD', '0')) }
    @{ Id = 'MeetNow'; Fams = @('Windows 10'); L = 'Windows 10: görev çubuğundan "Şimdi Toplantı Yap"ı kaldır'; Ops = @(
        @('SOFT', 'Microsoft\Windows\CurrentVersion\Policies\Explorer', 'HideSCAMeetNow', 'REG_DWORD', '1')) }
    # ---- Kullanıcı arayüzü
    @{ Id = 'TaskView'; Fams = $W10Plus; L = 'Görev çubuğundan Görev Görünümü düğmesini kaldır'; Ops = @(@('DEF', $Adv, 'ShowTaskViewButton', 'REG_DWORD', '0')) }
    @{ Id = 'SearchIcon'; Fams = $W10Plus; L = 'Görev çubuğunda arama kutusu yerine yalnızca simge'; Ops = @(
        @('DEF', 'Software\Microsoft\Windows\CurrentVersion\Search', 'SearchboxTaskbarMode', 'REG_DWORD', '1')) }
    @{ Id = 'Seconds'; Fams = $W11; L = 'Windows 11: saatte saniyeyi göster'; Ops = @(@('DEF', $Adv, 'ShowSecondsInSystemClock', 'REG_DWORD', '1')) }
    @{ Id = 'EndTask'; Fams = $W11; L = 'Windows 11: görev çubuğu sağ tık menüsüne "Görevi sonlandır" ekle'; Ops = @(
        @('DEF', "$Adv\TaskbarDeveloperSettings", 'TaskbarEndTask', 'REG_DWORD', '1')) }
    @{ Id = 'Compact'; Fams = $W11; L = 'Windows 11: Dosya Gezgini''nde sıkışık görünüm'; Ops = @(@('DEF', $Adv, 'UseCompactMode', 'REG_DWORD', '1')) }
    @{ Id = 'NoShortcutText'; L = 'Kısayol oluştururken "- Kısayol" eki eklenmesin'; Ops = @(
        @('DEF', 'Software\Microsoft\Windows\CurrentVersion\Explorer', 'link', 'REG_BINARY', '00000000')) }
    @{ Id = 'StickyKeys'; Rec = $true; L = '5 kez Shift ile Yapışkan Tuşlar uyarısını kapat'; Ops = @(
        @('DEF', 'Control Panel\Accessibility\StickyKeys', 'Flags', 'REG_SZ', '506')) }
    @{ Id = 'MouseAccel'; L = 'Fare ivmesini (işaretçi hassasiyetini artır) kapat'; Ops = @(
        @('DEF', 'Control Panel\Mouse', 'MouseSpeed', 'REG_SZ', '0'),
        @('DEF', 'Control Panel\Mouse', 'MouseThreshold1', 'REG_SZ', '0'),
        @('DEF', 'Control Panel\Mouse', 'MouseThreshold2', 'REG_SZ', '0')) }
    @{ Id = 'FullPath'; L = 'Dosya Gezgini başlığında tam yolu göster'; Ops = @(
        @('DEF', 'Software\Microsoft\Windows\CurrentVersion\Explorer\CabinetState', 'FullPath', 'REG_DWORD', '1')) }
)

$ServiceCatalog = @(
    @{ Id = 'DiagTrack'; Rec = $true;  L = 'Telemetri (DiagTrack, dmwappushservice)'; N = @('DiagTrack', 'dmwappushservice') }
    @{ Id = 'Maps';      Rec = $true;  L = 'İndirilen Haritalar Yöneticisi';           N = @('MapsBroker') }
    @{ Id = 'Retail';    Rec = $true;  L = 'Perakende Tanıtım';                         N = @('RetailDemo') }
    @{ Id = 'RemoteReg'; Rec = $true;  L = 'Uzak Kayıt Defteri';                        N = @('RemoteRegistry') }
    @{ Id = 'WMPNet';    Rec = $true;  L = 'Windows Media Player Ağ Paylaşımı';         N = @('WMPNetworkSvc') }
    @{ Id = 'Fax';       Rec = $false; L = 'Faks';                                      N = @('Fax') }
    @{ Id = 'WER';       Rec = $false; L = 'Windows Hata Bildirimi';                    N = @('WerSvc') }
    @{ Id = 'Geo';       Rec = $false; L = 'Konum hizmeti';                             N = @('lfsvc') }
    @{ Id = 'Xbox';      Rec = $false; L = 'Xbox hizmetleri';                           N = @('XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc') }
    @{ Id = 'SysMain';   Rec = $false; L = 'SysMain (Superfetch)';                      N = @('SysMain') }
    @{ Id = 'Search';    Rec = $false; L = 'Windows Arama dizinleme';                   N = @('WSearch') }
    @{ Id = 'Spooler';   Rec = $false; L = 'Yazdırma Biriktiricisi (yazıcı yoksa)';     N = @('Spooler') }
    @{ Id = 'Phone';     Rec = $false; L = 'Telefon hizmeti';                           N = @('PhoneSvc') }
    @{ Id = 'Hotspot';   Rec = $false; L = 'Mobil Etkin Nokta';                         N = @('icssvc') }
)

function New-OptBox([string]$name, [string]$label, [bool]$checked = $false) {
    $cb = New-Object System.Windows.Controls.CheckBox
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = $label; $tb.TextWrapping = 'Wrap'
    $cb.Content = $tb; $cb.Name = $name; $cb.IsChecked = $checked
    $cb.Margin = [System.Windows.Thickness]::new(0, 4, 14, 4)
    $ui[$name] = $cb
    return $cb
}
foreach ($x in $AppxCatalog)    { [void]$ui.PanelAppx.Children.Add((New-OptBox "Opt_Appx_$($x.Id)" $x.L)) }
foreach ($x in $FeatOnCatalog)  { [void]$ui.PanelFeatOn.Children.Add((New-OptBox "Opt_FOn_$($x.Id)" $x.L)) }
foreach ($x in $FeatOffCatalog) { [void]$ui.PanelFeatOff.Children.Add((New-OptBox "Opt_FOff_$($x.Id)" $x.L ([bool]$x.Rec))) }
foreach ($x in $CapsCatalog)    { [void]$ui.PanelCaps.Children.Add((New-OptBox "Opt_Cap_$($x.Id)" $x.L)) }
foreach ($x in $TweakCatalog)   { [void]$ui.PanelTweaks.Children.Add((New-OptBox "Opt_Tw_$($x.Id)" $x.L)) }
foreach ($x in $ServiceCatalog) { [void]$ui.PanelServices.Children.Add((New-OptBox "Opt_Svc_$($x.Id)" $x.L)) }

# Saat dilimleri (Windows kimlikleri)
$tzList = New-Object System.Collections.ArrayList
foreach ($tz in [TimeZoneInfo]::GetSystemTimeZones()) {
    $it = New-Object AIO.NamedItem; $it.Id = $tz.Id; $it.Name = $tz.DisplayName; [void]$tzList.Add($it)
}
$ui.CmbUaTz.ItemsSource = $tzList
$ui.CmbUaTz.SelectedItem = ($tzList | Where-Object { $_.Id -eq 'Turkey Standard Time' } | Select-Object -First 1)
if (-not $ui.CmbUaTz.SelectedItem) { $ui.CmbUaTz.SelectedItem = ($tzList | Where-Object { $_.Id -eq [TimeZoneInfo]::Local.Id } | Select-Object -First 1) }

function Test-Opt([string]$name) { return [bool]($ui[$name] -and $ui[$name].IsChecked) }

function Get-ImageSummary {
    $o = Get-ImageOptions
    $p = @()
    $na = @($AppxCatalog | Where-Object { Test-Opt "Opt_Appx_$($_.Id)" }).Count
    if ($na) { $p += "$na uygulama grubu" }
    if ($o.FeatOn.Count) { $p += "$($o.FeatOn.Count) özellik açılacak" }
    if ($o.FeatOff.Count) { $p += "$($o.FeatOff.Count) özellik kapanacak" }
    if ($o.Caps.Count) { $p += "$($o.Caps.Count) bileşen" }
    if ($o.Tweaks.Count) { $p += "$($o.Tweaks.Count) ince ayar" }
    $ns = @($ServiceCatalog | Where-Object { Test-Opt "Opt_Svc_$($_.Id)" }).Count
    if ($ns) { $p += "$ns hizmet" }
    if ($o.RemoveWinRE) { $p += 'WinRE yok' }
    if ($o.CleanupImage) { $p += 'temizlik' }
    if ($p.Count) { return ($p -join ' · ') } else { return 'değişiklik yok' }
}

function Get-UupLangList {
    return @(($ui.TxtUupLangs.Text -split '[,;\s]+') | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ } | Select-Object -Unique)
}

function Get-PersonalSummary {
    $p = Get-PersonalOptions
    $s = @()
    if ($p.Copy.Count) { $s += "$($p.Copy.Count) dosya/klasör" }
    if ($p.Reg.Count) { $s += "$($p.Reg.Count) .reg" }
    if ($p.Assoc) { $s += 'varsayılan uygulamalar' }
    if ($p.LayoutXml -or $p.LayoutJson) { $s += 'Başlat düzeni' }
    if ($p.OemAny) { $s += 'OEM bilgisi' }
    if ($p.Wallpaper) { $s += 'duvar kâğıdı' }
    if ($p.Lockscreen) { $s += 'kilit ekranı' }
    if ($p.Services.Count) { $s += "$($p.Services.Count) hizmet başlangıç türü" }
    if ($s.Count) { return ($s -join ' · ') } else { return 'yok' }
}

# Seçimleri işçiye gönderilecek sade veriye çevirir
function Get-ImageOptions {
    $o = @{}
    $o.Appx = @($AppxCatalog | Where-Object { Test-Opt "Opt_Appx_$($_.Id)" } | ForEach-Object { $_.P }) | ForEach-Object { $_ }
    $o.FeatOn = @($FeatOnCatalog | Where-Object { Test-Opt "Opt_FOn_$($_.Id)" } | ForEach-Object { @{ F = $_.F; Fams = $_.Fams; Src = [bool]$_.Src; L = $_.L } })
    $o.FeatOff = @($FeatOffCatalog | Where-Object { Test-Opt "Opt_FOff_$($_.Id)" } | ForEach-Object { @{ F = $_.F; Fams = $_.Fams; L = $_.L } })
    $o.Caps = @($CapsCatalog | Where-Object { Test-Opt "Opt_Cap_$($_.Id)" } | ForEach-Object { $_.P })
    $o.Tweaks = @($TweakCatalog | Where-Object { Test-Opt "Opt_Tw_$($_.Id)" } | ForEach-Object {
        $ops = $_.Ops
        if ($ops.Count -gt 0 -and $ops[0] -is [string]) { $ops = , $ops }   # tek elemanlı iç içe dizi düzleşmesin
        @{ L = $_.L; Fams = $(if ($_.Fams) { $_.Fams } else { '*' }); Ops = @($ops | ForEach-Object { , @($_) }) } })
    $o.Services = @($ServiceCatalog | Where-Object { Test-Opt "Opt_Svc_$($_.Id)" } | ForEach-Object { $_.N }) | ForEach-Object { $_ }
    $o.Appx = @($o.Appx | Where-Object { $_ }); $o.Services = @($o.Services | Where-Object { $_ })   # boşken @($null) sayısı 1 olmasın
    $o.CleanupImage = Test-Opt 'ChkCleanupImage'
    $o.RemoveWinRE = Test-Opt 'ChkRemoveWinRE'
    $o.Any = ($o.Appx.Count + $o.FeatOn.Count + $o.FeatOff.Count + $o.Caps.Count + $o.Tweaks.Count + $o.Services.Count) -gt 0 -or $o.CleanupImage -or $o.RemoveWinRE
    return $o
}

function Get-UnattendOptions {
    if (-not (Test-Opt 'ChkUnattend')) { return $null }
    $tz = $ui.CmbUaTz.SelectedItem
    $join = $null
    if ($ui.CmbJoin.SelectedIndex -eq 1 -and $ui.TxtJoinName.Text.Trim()) { $join = @{ Mode = 'Workgroup'; Name = $ui.TxtJoinName.Text.Trim() } }
    elseif ($ui.CmbJoin.SelectedIndex -eq 2 -and $ui.TxtJoinName.Text.Trim()) {
        $join = @{ Mode = 'Domain'; Name = $ui.TxtJoinName.Text.Trim(); User = $ui.TxtJoinUser.Text.Trim(); Pass = $ui.TxtJoinPass.Text; OU = $ui.TxtJoinOU.Text.Trim() }
    }
    return @{
        User = $ui.TxtUaUser.Text.Trim(); Pass = $ui.TxtUaPass.Text; Computer = $ui.TxtUaComputer.Text.Trim()
        Key = $ui.TxtUaKey.Text.Trim(); TimeZone = $(if ($tz) { $tz.Id } else { '' })
        AutoLogon = Test-Opt 'ChkUaAutoLogon'; AcceptEula = Test-Opt 'ChkUaEula'; SkipOobe = Test-Opt 'ChkUaOobe'
        Users = @($script:Users | Where-Object { $_.Name.Trim() } | ForEach-Object { @{ Name = $_.Name.Trim(); Pass = $_.Password; Group = $_.Group } })
        Join = $join
    }
}

# ---- Ayar profilleri: Bileşenler + İnce Ayarlar sayfalarındaki onay kutularının durumu
function Get-OptState {
    $s = @{}
    foreach ($k in @($ui.Keys)) {
        if ($k -like 'Opt_*' -or $k -in 'ChkCleanupImage', 'ChkRemoveWinRE') { $s[$k] = [bool]$ui[$k].IsChecked }
    }
    return $s
}
function Set-OptState([hashtable]$s) {
    foreach ($k in @($s.Keys)) { if ($ui[$k]) { $ui[$k].IsChecked = [bool]$s[$k] } }
}
# Bir sürüm için uygulanacak bileşen/ince ayar seçenekleri (profile göre)
function Get-EditionImage([string]$prof) {
    if ($prof -eq $ProfNone) { return @{ Any = $false; None = $true } }
    if (-not $prof -or $prof -eq $ProfCurrent -or -not $script:Profiles.ContainsKey($prof)) { return (Get-ImageOptions) }
    $saved = Get-OptState
    try { Set-OptState $script:Profiles[$prof]; return (Get-ImageOptions) } finally { Set-OptState $saved }
}

# Kişiselleştirme sayfası (tüm sürümler için ortak)
function Get-PersonalOptions {
    $t = { param($n) $ui[$n].Text.Trim() }
    $p = @{
        Copy = @($script:CopyItems | ForEach-Object { @{ Path = $_.Path; Dest = ([string]$_.Info).Trim(); Target = $_.Target; ArchTarget = 'Tümü' } })
        Reg  = @($script:RegItems | ForEach-Object { @{ Path = $_.Path; Target = $_.Target; ArchTarget = 'Tümü' } })
        Assoc = (& $t 'TxtAssoc'); LayoutXml = (& $t 'TxtLayoutXml'); LayoutJson = (& $t 'TxtLayoutJson')
        Wallpaper = (& $t 'TxtWallpaper'); Lockscreen = (& $t 'TxtLockscreen')
        Oem = @{ Manufacturer = (& $t 'TxtOemMfr'); Model = (& $t 'TxtOemModel'); SupportURL = (& $t 'TxtOemUrl')
                 SupportPhone = (& $t 'TxtOemPhone'); SupportHours = (& $t 'TxtOemHours'); Logo = (& $t 'TxtOemLogo') }
        Services = @($script:ServiceItems | Where-Object { $_.NewStart -ne 'Değiştirme' } | ForEach-Object { @{ Name = $_.Name; Start = $_.NewStart } })
    }
    $p.OemAny = [bool](@($p.Oem.Values | Where-Object { $_ }).Count)
    $p.Any = $p.Copy.Count -or $p.Reg.Count -or $p.Assoc -or $p.LayoutXml -or $p.LayoutJson -or $p.Wallpaper -or $p.Lockscreen -or $p.OemAny -or $p.Services.Count
    return $p
}

function Get-PostCommand([string]$file, [string]$argsText) {
    switch -regex ([IO.Path]::GetExtension($file)) {
        '\.msi$'        { return "msiexec /i ""%F%"" $argsText" }
        '\.reg$'        { return "reg import ""%F%""" }
        '\.ps1$'        { return "powershell -NoProfile -ExecutionPolicy Bypass -File ""%F%"" $argsText" }
        '\.(cmd|bat)$'  { return "call ""%F%"" $argsText" }
        default         { return "start """" /wait ""%F%"" $argsText" }
    }
}

function Add-UpdateFile([string]$path) {
    if ($script:Updates | Where-Object { $_.Path -eq $path }) { return }
    $it = New-Object AIO.PathItem
    $it.Path = $path
    $it.Lang = if ($path -match '(?i)(KB\d{6,8})') { $matches[1].ToUpper() } else { '' }
    $n = [IO.Path]::GetFileName($path)
    if ($n -match '(?i)windows6\.1') { $it.Target = 'Windows 7' }
    elseif ($n -match '(?i)windows8\.1') { $it.Target = 'Windows 8.1' }
    elseif ($n -match '(?i)windows8-') { $it.Target = 'Windows 8' }
    elseif ($n -match '(?i)windows11') { $it.Target = 'Windows 11' }
    elseif ($n -match '(?i)windows10') { $it.Target = 'Windows 10' }
    if ($n -match '(?i)x64|amd64') { $it.ArchTarget = 'x64' } elseif ($n -match '(?i)x86') { $it.ArchTarget = 'x86' }
    $script:Updates.Add($it); Update-Empty
}

function Add-PostFile([string]$path) {
    if ($script:PostItems | Where-Object { $_.Path -eq $path }) { return }
    $it = New-Object AIO.PathItem
    $it.Path = $path
    $it.Info = switch -regex ([IO.Path]::GetExtension($path)) { '\.msi$' { '/qn /norestart' } '\.exe$' { '/S' } default { '' } }
    $script:PostItems.Add($it); Update-Empty
}

$LangNames = @{
    'tr-tr' = 'Türkçe'; 'en-us' = 'English (US)'; 'en-gb' = 'English (UK)'; 'de-de' = 'Deutsch'; 'fr-fr' = 'Français'
    'es-es' = 'Español'; 'es-mx' = 'Español (México)'; 'it-it' = 'Italiano'; 'nl-nl' = 'Nederlands'; 'pt-br' = 'Português (Brasil)'
    'pt-pt' = 'Português'; 'pl-pl' = 'Polski'; 'ru-ru' = 'Русский'; 'uk-ua' = 'Українська'; 'cs-cz' = 'Čeština'
    'hu-hu' = 'Magyar'; 'ro-ro' = 'Română'; 'el-gr' = 'Ελληνικά'; 'bg-bg' = 'Български'; 'sv-se' = 'Svenska'
    'da-dk' = 'Dansk'; 'fi-fi' = 'Suomi'; 'nb-no' = 'Norsk'; 'ar-sa' = 'Arabic'; 'he-il' = 'Hebrew'
    'ja-jp' = 'Japanese'; 'ko-kr' = 'Korean'; 'zh-cn' = 'Chinese (Simplified)'; 'zh-tw' = 'Chinese (Traditional)'
}
function Get-LangName([string]$code) {
    if (-not $code) { return '?' }
    $n = $LangNames[$code.ToLower()]
    if ($n) { return "$n ($code)" } else { return $code }
}

$FamilyRank = @{ 'Windows 7' = 7; 'Windows 8' = 8; 'Windows 8.1' = 8.1; 'Windows 10' = 10; 'Windows 11' = 11 }

# ============================================================ Yardımcılar
function Get-Family([string]$version) {
    try { $v = [version]$version } catch { return "Windows ($version)" }
    if ($v.Major -eq 6) {
        switch ($v.Minor) { 1 { return 'Windows 7' } 2 { return 'Windows 8' } 3 { return 'Windows 8.1' } }
    } elseif ($v.Major -eq 10) {
        if ($v.Build -ge 22000) { return 'Windows 11' } else { return 'Windows 10' }
    }
    return "Windows $version"
}

function Format-Size([double]$bytes) {
    if ($bytes -ge 1GB) { return ('{0:N1} GB' -f ($bytes / 1GB)) }
    return ('{0:N0} MB' -f ($bytes / 1MB))
}

function Find-Oscdimg {
    $kits = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools"
    $cands = @(
        (Join-Path $ToolsDir 'oscdimg.exe'), (Join-Path $ScriptDir 'oscdimg.exe'),
        "$kits\amd64\Oscdimg\oscdimg.exe", "$kits\arm64\Oscdimg\oscdimg.exe", "$kits\x86\Oscdimg\oscdimg.exe")
    foreach ($c in $cands) { if (Test-Path -LiteralPath $c) { return $c } }
    $cmd = Get-Command oscdimg.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

function Add-Log([string]$text, [string]$level = 'info') {
    $colors = @{ info = (Convert-Theme '#E9E2D0'); step = '#FF8A3D'; ok = '#7BD88F'; warn = '#F5B94A'; err = '#FF7A6B'; cmd = (Convert-Theme '#7D7564'); tool = (Convert-Theme '#A39A87') }
    $c = $colors[$level]; if (-not $c) { $c = $colors.info }
    $stamp = (Get-Date).ToString('HH:mm:ss')
    $ts = New-Object System.Windows.Documents.Run ("$stamp  ")
    $ts.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#4A5263')
    $run = New-Object System.Windows.Documents.Run $text
    $run.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($c)
    if ($level -eq 'step') { $run.FontWeight = 'SemiBold' }
    $ui.LogPara.Inlines.Add($ts); $ui.LogPara.Inlines.Add($run)
    $ui.LogPara.Inlines.Add((New-Object System.Windows.Documents.LineBreak))
    [void]$script:LogText.AppendLine("$stamp  $text")
    $ui.RtbLog.ScrollToEnd()
}

function Show-Msg([string]$text, [string]$icon = 'Information', [string]$buttons = 'OK') {
    return [System.Windows.MessageBox]::Show($window, $text, 'Windows AIO Builder', $buttons, $icon)
}

function Update-Empty {
    $ui.EmptySources.Visibility = $(if ($script:Editions.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyDrivers.Visibility = $(if ($script:Drivers.Count)  { 'Collapsed' } else { 'Visible' })
    $ui.EmptyLangs.Visibility   = $(if ($script:Langs.Count)    { 'Collapsed' } else { 'Visible' })
    $ui.EmptySetupLangs.Visibility = $(if ($script:SetupLangs.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyUpdates.Visibility = $(if ($script:Updates.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyPost.Visibility    = $(if ($script:PostItems.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyCopy.Visibility    = $(if ($script:CopyItems.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyReg.Visibility     = $(if ($script:RegItems.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyUsers.Visibility   = $(if ($script:Users.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyServices.Visibility = $(if ($script:ServiceItems.Count) { 'Collapsed' } else { 'Visible' })
    $ui.EmptyEdSettings.Visibility = $(if (@($script:Editions | Where-Object Selected).Count) { 'Collapsed' } else { 'Visible' })
    $nChanged = @($script:ServiceItems | Where-Object { $_.NewStart -ne 'Değiştirme' }).Count
    $ui.TxtSvcCount.Text = if ($script:ServiceItems.Count) { "$($script:ServiceItems.Count) hizmet · $nChanged değişiklik" } else { '' }
    $b = $ui.CmbBase.SelectedItem
    $ui.TxtBaseLang.Text = if ($b) { "Varsayılan (menüde ilk sırada): $(Get-LangName $b.Lang) · temel ISO: $($b.Family) $($b.Arch)" } else { 'Önce ISO ekle.' }
    $sel = @($script:Editions | Where-Object Selected)
    if ($script:Editions.Count) {
        $groups = $sel | Group-Object Family | ForEach-Object { "$($_.Name) ×$($_.Count)" }
        $ui.TxtSourceSummary.Text = "$($script:IsoSources.Count) ISO · $($script:Editions.Count) sürüm bulundu · $($sel.Count) seçili" +
            $(if ($groups) { '   (' + ($groups -join ', ') + ')' } else { '' })
    } else { $ui.TxtSourceSummary.Text = '' }
}

function Update-IsoSources {
    $prev = $ui.CmbBase.SelectedItem
    $prevPath = if ($prev) { $prev.Path } else { $null }
    $script:IsoSources.Clear()
    foreach ($g in ($script:Editions | Group-Object IsoPath)) {
        $f = $g.Group[0]
        $s = New-Object AIO.IsoSource
        $s.Path = $g.Name; $s.Family = $f.Family; $s.Arch = $f.Arch; $s.Lang = $f.Lang
        $s.Label = "$($f.Family) $($f.Arch) · $($f.Lang)  ·  $($f.IsoName)"
        $script:IsoSources.Add($s)
    }
    foreach ($sl in @($script:SetupLangs)) {
        if (-not ($script:IsoSources | Where-Object { $_.Path -eq $sl.IsoPath })) { [void]$script:SetupLangs.Remove($sl) }
    }
    $pick = $script:IsoSources | Where-Object { $_.Path -eq $prevPath } | Select-Object -First 1
    if (-not $pick) { $pick = $script:IsoSources | Where-Object { $_.Family -eq 'Windows 10' } | Select-Object -First 1 }
    if (-not $pick) { $pick = $script:IsoSources | Sort-Object { $FamilyRank[$_.Family] } -Descending | Select-Object -First 1 }
    $ui.CmbBase.SelectedItem = $pick
    Update-Empty
}

function Update-Free {
    try {
        $root = [IO.Path]::GetPathRoot($ui.TxtWorkDir.Text)
        $d = New-Object IO.DriveInfo $root
        $ui.TxtFree.Text = "$root sürücüsünde boş alan: $(Format-Size $d.AvailableFreeSpace)"
        if ($d.DriveType -eq 'Network' -or $d.DriveFormat -ne 'NTFS') {
            $ui.TxtFree.Text += "  ·  Dosya sistemi $($d.DriveFormat): imajlar $env:SystemDrive\AIO_Mount klasörüne bağlanacak"
        }
    } catch { $ui.TxtFree.Text = 'Geçerli bir klasör yolu gir.' }
}

function Update-OscStatus {
    $p = $ui.TxtOscdimg.Text
    if ($p -and (Test-Path -LiteralPath $p)) {
        $ui.TxtOscStatus.Text = '✓ oscdimg.exe bulundu.'
        $ui.TxtTool.Text = '● oscdimg hazır'; $ui.TxtTool.Foreground = '#3DD68C'
    } else {
        $ui.TxtOscStatus.Text = 'oscdimg.exe bulunamadı. Windows ADK''yı (Deployment Tools) kur ya da oscdimg.exe''yi programın yanındaki tools klasörüne koy.'
        $ui.TxtTool.Text = '● oscdimg yok (ADK gerekli)'; $ui.TxtTool.Foreground = '#F5A524'
    }
}

function Get-InfCount([string]$path) {
    try { return @(Get-ChildItem -LiteralPath $path -Filter *.inf -Recurse -File -ErrorAction SilentlyContinue).Count } catch { return 0 }
}

function Add-DriverFolder([string]$path) {
    if ($script:Drivers | Where-Object { $_.Path -eq $path }) { return }
    $it = New-Object AIO.PathItem
    $it.Path = $path; $it.Info = [string](Get-InfCount $path)
    if ($path -match '(?i)(win(dows)?[ _-]?7|w7)\b') { $it.Target = 'Windows 7' }
    elseif ($path -match '(?i)win(dows)?[ _-]?8\.1|w81') { $it.Target = 'Windows 8.1' }
    elseif ($path -match '(?i)win(dows)?[ _-]?11|w11') { $it.Target = 'Windows 11' }
    elseif ($path -match '(?i)win(dows)?[ _-]?10|w10') { $it.Target = 'Windows 10' }
    if ($path -match '(?i)x64|amd64|64bit') { $it.ArchTarget = 'x64' } elseif ($path -match '(?i)x86|32bit|i386') { $it.ArchTarget = 'x86' }
    $script:Drivers.Add($it); Update-Empty
}

function Add-LangPack([string]$path) {
    if ($script:Langs | Where-Object { $_.Path -eq $path }) { return }
    $it = New-Object AIO.PathItem
    $it.Path = $path
    $name = Split-Path $path -Leaf
    $full = $path
    $m = [regex]::Match($full, '(?i)\b([a-z]{2,3}-[a-z]{2,4}(-[a-z]{2,4})?)\b(?=[^\\]*$)')
    if (-not $m.Success) { $m = [regex]::Match($full, '(?i)[\\_]([a-z]{2}-[a-z]{2})[\\_.]') }
    $it.Lang = if ($m.Success) { $m.Groups[1].Value.ToLower() } else { '?' }
    if ($full -match '(?i)amd64|x64') { $it.ArchTarget = 'x64' } elseif ($full -match '(?i)x86|i386') { $it.ArchTarget = 'x86' }
    if ($name -match '(?i)Client-Language-Pack') {
        $it.Target = 'Windows 10'
    } elseif ($full -match '(?i)win(dows)?[ _-]?7|w7|7601') { $it.Target = 'Windows 7' }
    elseif ($full -match '(?i)8\.1|w81|9600') { $it.Target = 'Windows 8.1' }
    elseif ($full -match '(?i)win(dows)?[ _-]?11|w11|2[2-9]\d{3}') { $it.Target = 'Windows 11' }
    $script:Langs.Add($it); Update-Empty
}

function Set-Busy([bool]$busy) {
    foreach ($n in 'BtnAddIso','BtnRemoveIso','BtnStart','BtnAddDriver','BtnRemoveDriver','BtnAddLang','BtnRemoveLang','BtnUp','BtnDown','BtnAddSetupLang','BtnRemoveSetupLang','BtnInstallAdk','BtnHostDrivers','BtnAddUpdate','BtnRemoveUpdate','BtnLoadPreset','BtnSvcFromImage','BtnSvcLocal','BtnIsoDl','BtnIsoCatalog','BtnUupList','BtnUupIsoDl','BtnCatUpdList') {
        $ui[$n].IsEnabled = -not $busy
    }
    $ui.BtnCancel.IsEnabled = $busy -and $script:BuildRunning
    $ui.BtnIsoCancel.IsEnabled = $busy -and $script:IsoMode -eq 'Iso'
    $ui.BtnUupCancel.IsEnabled = $busy -and $script:IsoMode -eq 'Uup'
}

# ============================================================ Arka plan işçisi
$WorkerCommon = @'
$ErrorActionPreference = 'Stop'
$script:MountedByUs = New-Object System.Collections.ArrayList
$Dism = Join-Path $env:SystemRoot 'System32\dism.exe'

function Log([string]$t, [string]$lvl = 'info') { $Sync.Queue.Enqueue(@{ Type = 'log'; Text = $t; Level = $lvl }) }
function Test-Cancel { if ($Sync.Cancel) { throw 'İşlem kullanıcı tarafından iptal edildi.' } }
function Q([string]$p) { if ($p.EndsWith('\')) { $p += '.' }; return '"' + $p + '"' }
# DISM imajı yalnızca NTFS (yeniden ayrıştırma noktası destekleyen) yerel bir birime bağlayabilir.
# Çalışma klasörü exFAT/FAT32 (USB bellek) veya ağ sürücüsündeyse bağlama klasörü sistem sürücüsüne alınır.
function Get-MountRoot([string]$work) {
    $fs = '?'
    try {
        $d = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($work)))
        $fs = $d.DriveFormat
        if ($d.DriveType -ne 'Network' -and $fs -eq 'NTFS') { return $work }
    } catch { }
    $fb = Join-Path $env:SystemDrive 'AIO_Mount'
    Log "Çalışma klasörünün sürücüsü ($fs) imaj bağlamayı desteklemiyor; bağlama için $fb kullanılacak" 'warn'
    return $fb
}

$script:ToolOut = New-Object System.Text.StringBuilder
function Write-ToolLine([string]$line) {
    $l = $line.Trim()
    if (-not $l) { return }
    [void]$script:ToolOut.AppendLine($l)
    if ($script:QuietTool -and $l -notmatch '^\[[=\s\d\.,%]*\]$') { return }
    if ($l -match '^\[[=\s\d\.,%]*\]$' -and $l -match '(\d{1,3}(?:[\.,]\d+)?)\s*%|%\s*(\d{1,3}(?:[\.,]\d+)?)') {
        $v = if ($matches[1]) { $matches[1] } else { $matches[2] }
        $Sync.Queue.Enqueue(@{ Type = 'sub'; Value = [double]($v -replace ',', '.') }); return
    }
    if ($l -match '^(\d{1,3})% complete') { $Sync.Queue.Enqueue(@{ Type = 'sub'; Value = [double]$matches[1] }); return }
    Log $l 'tool'
}

function Invoke-Tool([string]$exe, [string]$arguments, [switch]$AllowFail, [switch]$Force, [switch]$Quiet) {
    if (-not $Force) { Test-Cancel }
    $script:QuietTool = [bool]$Quiet
    if (-not $Quiet) { Log ("> " + (Split-Path $exe -Leaf) + " " + $arguments) 'cmd' }
    $act = if ($arguments -match '/(Add-Package|Add-Driver|Add-ProvisionedAppxPackage|Enable-Feature|Disable-Feature|Mount-Image|Unmount-Image|Export-Image|Apply-Image|Capture-Image|Cleanup-Image|Remove-Capability|Set-Edition|Split-Image|Get-ImageInfo)') { $matches[1] } else { '' }
    $pk = if ($arguments -match '/(PackagePath|Driver|ImageFile|SourceImageFile):("[^"]+"|\S+)') { [IO.Path]::GetFileName($matches[2].Trim('"').TrimEnd('\', '.')) } else { '' }
    $Sync.Queue.Enqueue(@{ Type = 'inst'; Value = -2; Text = ((Split-Path $exe -Leaf) + $(if ($act) { " · $act" } else { '' }) + $(if ($pk) { " · $pk" } else { '' })) })
    [void]$script:ToolOut.Clear()
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:ComSpec
    $psi.Arguments = '/c ""' + $exe + '" ' + $arguments + ' 2>&1"'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    $p = [System.Diagnostics.Process]::Start($psi)
    $Sync.Proc = $p
    $sb = New-Object System.Text.StringBuilder
    $r = $p.StandardOutput
    while (($c = $r.Read()) -ge 0) {
        $ch = [char]$c
        if ($ch -eq "`r" -or $ch -eq "`n") { Write-ToolLine $sb.ToString(); [void]$sb.Clear() }
        else { [void]$sb.Append($ch) }
    }
    if ($sb.Length) { Write-ToolLine $sb.ToString() }
    $p.WaitForExit()
    $Sync.Proc = $null
    $script:QuietTool = $false
    $code = $p.ExitCode
    if (-not $Force -and $Sync.Cancel) { throw 'İşlem kullanıcı tarafından iptal edildi.' }
    if ($code -ne 0 -and -not $AllowFail) { throw ((Split-Path $exe -Leaf) + " başarısız oldu (çıkış kodu $code). Ayrıntılar günlükte.") }
    return $code
}

function Mount-Iso([string]$path) {
    $img = Get-DiskImage -ImagePath $path -ErrorAction SilentlyContinue
    if (-not $img -or -not $img.Attached) {
        Mount-DiskImage -ImagePath $path -StorageType ISO -Access ReadOnly | Out-Null
        if (-not $script:MountedByUs.Contains($path)) { [void]$script:MountedByUs.Add($path) }
    }
    for ($i = 0; $i -lt 30; $i++) {
        $vol = Get-DiskImage -ImagePath $path | Get-Volume -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($vol -and $vol.DriveLetter) { return ([string]$vol.DriveLetter + ':\') }
        Start-Sleep -Milliseconds 500
    }
    throw "ISO bağlanamadı veya sürücü harfi atanamadı: $path"
}

function Dismount-AllIsos {
    foreach ($p in @($script:MountedByUs)) {
        try { Dismount-DiskImage -ImagePath $p -ErrorAction SilentlyContinue | Out-Null } catch { }
    }
    $script:MountedByUs.Clear()
}

function Find-InstallImage([string]$root) {
    foreach ($n in 'install.wim', 'install.esd', 'install.swm') {
        $f = Join-Path $root "sources\$n"
        if (Test-Path -LiteralPath $f) { return $f }
    }
    # Bazı özel ISO'larda imaj farklı yerde/adla olabilir
    $alt = Get-ChildItem -LiteralPath (Join-Path $root 'sources') -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in '.wim', '.esd', '.swm' -and $_.Name -notmatch '^(boot|winre)\.' -and $_.Length -gt 300MB } |
        Sort-Object Length -Descending | Select-Object -First 1
    if ($alt) { return $alt.FullName }
    if (-not (Test-Path -LiteralPath (Join-Path $root 'sources'))) { throw 'sources klasörü yok: bu bir Windows kurulum ISO''su değil.' }
    throw 'sources klasöründe install.wim / install.esd / install.swm bulunamadı.'
}

# WIM/ESD/SWM başlığından imaj listesini okur (DISM ve yönetici yetkisi gerekmez).
function Read-WimInfo([string]$path) {
    $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $br = New-Object IO.BinaryReader $fs
        $tag = [Text.Encoding]::ASCII.GetString($br.ReadBytes(8))
        if ($tag -ne "MSWIM`0`0`0") { throw 'Geçerli bir WIM/ESD başlığı değil.' }
        $fs.Position = 72                          # rhXmlData (RESHDR_DISK_SHORT)
        $b = $br.ReadBytes(8)
        $size = [long]0
        for ($i = 6; $i -ge 0; $i--) { $size = ($size -shl 8) -bor [long]$b[$i] }
        $offset = $br.ReadInt64()
        if ($size -le 2 -or $size -gt 64MB -or $offset -le 0 -or ($offset + $size) -gt $fs.Length) { throw 'WIM içindeki XML bilgisi okunamadı.' }
        $fs.Position = $offset
        $bytes = $br.ReadBytes([int]$size)
    } finally { $fs.Dispose() }
    $text = [Text.Encoding]::Unicode.GetString($bytes).TrimStart([char]0xFEFF).TrimEnd([char]0)
    $x = New-Object System.Xml.XmlDocument
    $x.LoadXml($text)
    $list = New-Object System.Collections.ArrayList
    foreach ($img in $x.SelectNodes('/WIM/IMAGE')) {
        $w = $img.SelectSingleNode('WINDOWS')
        $node = { param($p) $n = $img.SelectSingleNode($p); if ($n) { $n.InnerText } else { '' } }
        $archNum = & $node 'WINDOWS/ARCH'
        $arch = switch ($archNum) { '0' { 'x86' } '5' { 'ARM' } '9' { 'x64' } '12' { 'ARM64' } default { $archNum } }
        $ver = @((& $node 'WINDOWS/VERSION/MAJOR'), (& $node 'WINDOWS/VERSION/MINOR'), (& $node 'WINDOWS/VERSION/BUILD'), (& $node 'WINDOWS/VERSION/SPBUILD')) -join '.'
        $lang = & $node 'WINDOWS/LANGUAGES/DEFAULT'
        if (-not $lang) { $lang = & $node 'WINDOWS/LANGUAGES/LANGUAGE' }
        $name = & $node 'NAME'
        if (-not $name) { $name = & $node 'DISPLAYNAME' }
        $bytesTotal = [long]0; [void][long]::TryParse((& $node 'TOTALBYTES'), [ref]$bytesTotal)
        [void]$list.Add(@{ Index = [int]$img.GetAttribute('INDEX'); Name = $name; Version = $ver.Trim('.'); Arch = $arch
                           Size = $bytesTotal; EditionId = (& $node 'WINDOWS/EDITIONID'); Lang = $lang; IsWindows = [bool]$w })
    }
    return ,$list
}

# ---------------- İndirme yardımcıları (Microsoft Update Catalog, imza doğrulamalı)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function Test-MsSignature([string]$file) {
    $s = Get-AuthenticodeSignature -LiteralPath $file
    return ($s.Status -eq 'Valid' -and $s.SignerCertificate.Subject -match 'O=Microsoft Corporation')
}

# Dosyayı indirir, saniyede bir indirme çubuğunu günceller (boyut bilinmiyorsa belirsiz)
function Save-UrlStream([string]$url, [string]$tmp) {
    $name = [IO.Path]::GetFileName($tmp) -replace '\.part$', ''
    $resp = $null; $in = $null; $fs = $null
    try {
        $req = [Net.HttpWebRequest]::Create($url)
        $req.UserAgent = 'WindowsAIOBuilder/1.0'; $req.Timeout = 60000; $req.ReadWriteTimeout = 120000
        $resp = $req.GetResponse()
        $len = [long]$resp.ContentLength
        $in = $resp.GetResponseStream(); $fs = [IO.File]::Create($tmp)
        $buf = New-Object byte[] (1MB); $done = [long]0
        $sw = [Diagnostics.Stopwatch]::StartNew(); $lastT = -1000; $lastB = [long]0
        $Sync.Queue.Enqueue(@{ Type = 'dl'; Value = $(if ($len -gt 0) { 0 } else { -1 }); Text = "$name · başlatılıyor" })
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $fs.Write($buf, 0, $n); $done += $n
            if ($sw.ElapsedMilliseconds - $lastT -ge 700) {
                Test-Cancel
                $dt = [math]::Max(0.001, ($sw.ElapsedMilliseconds - $lastT) / 1000.0); $speed = ($done - $lastB) / $dt
                $lastT = $sw.ElapsedMilliseconds; $lastB = $done
                $pct = if ($len -gt 0) { [math]::Min(100, $done * 100.0 / $len) } else { -1 }
                $sz = if ($len -gt 0) { '{0:N1} / {1:N1} MB' -f ($done / 1MB), ($len / 1MB) } else { '{0:N1} MB' -f ($done / 1MB) }
                $Sync.Queue.Enqueue(@{ Type = 'dl'; Value = $pct; Text = ("{0} · {1} · {2:N1} MB/sn" -f $name, $sz, ($speed / 1MB)) })
            }
        }
        $Sync.Queue.Enqueue(@{ Type = 'dl'; Value = 100; Text = ("{0} · {1:N1} MB indirildi" -f $name, ($done / 1MB)) })
    } finally {
        if ($fs) { $fs.Close() }; if ($in) { $in.Close() }; if ($resp) { $resp.Close() }
    }
}
function Save-Url([string]$url, [string]$dest) {
    Test-Cancel
    if (Test-Path -LiteralPath $dest) { Log "  Önbellekte: $([IO.Path]::GetFileName($dest))"; return }
    $tmp = "$dest.part"
    Log "  İndiriliyor: $url" 'cmd'
    for ($try = 1; ; $try++) {
        try {
            Save-UrlStream $url $tmp
            break
        } catch {
            $resp = $_.Exception.InnerException.Response
            if (-not $resp) { $resp = $_.Exception.Response }
            $code = if ($resp) { [int]$resp.StatusCode } else { 0 }
            # 429 (çok fazla istek) ve 5xx geçicidir: bekleyip tekrar dene
            if ($try -lt 5 -and ($code -eq 429 -or $code -ge 500 -or $code -eq 0)) {
                $wait = 15 * $try
                Log "  Sunucu meşgul (HTTP $code), $wait sn sonra tekrar denenecek ($try/4)" 'warn'
                for ($s = 0; $s -lt $wait; $s++) { Test-Cancel; Start-Sleep -Seconds 1 }
                continue
            }
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
            throw
        }
    }
    Move-Item -LiteralPath $tmp -Destination $dest -Force
}

# Klasördeki tüm .cat ve .sys dosyaları Microsoft veya Intel imzalı mı? Geçersizlerin adlarını döndürür.
function Test-DriverSignatures([string]$dir) {
    $bad = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -File | Where-Object { $_.Extension -in '.cat', '.sys' })) {
        $s = Get-AuthenticodeSignature -LiteralPath $f.FullName
        if ($s.Status -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch 'O=(Microsoft|Intel) Corporation') { $bad += $f.Name }
    }
    return ($bad -join ', ')
}

function Find-CatalogUpdates([string]$query) {
    $u = 'https://www.catalog.update.microsoft.com/Search.aspx?q=' + [uri]::EscapeDataString($query)
    $r = Invoke-WebRequest -UseBasicParsing -Uri $u -TimeoutSec 90
    $list = New-Object System.Collections.ArrayList
    foreach ($m in [regex]::Matches($r.Content, '(?s)<tr id="([0-9a-f\-]{36})_R\d+".*?</tr>')) {
        $cells = @([regex]::Matches($m.Value, '(?s)<td[^>]*>(.*?)</td>') | ForEach-Object {
            ([Net.WebUtility]::HtmlDecode(($_.Groups[1].Value -replace '<[^>]+>', '')) -replace '\s+', ' ').Trim() })
        if ($cells.Count -lt 7) { continue }
        $size = [long]0; if ($cells[6] -match '(\d+)\s*$') { $size = [long]$matches[1] }
        $ver = [version]'0.0'; if ($cells[1] -match '(\d+\.\d+\.\d+\.\d+)') { $ver = [version]$matches[1] }
        $date = [datetime]::MinValue
        [void][datetime]::TryParseExact($cells[4], 'M/d/yyyy', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$date)
        [void]$list.Add([pscustomobject]@{ Id = $m.Groups[1].Value; Title = $cells[1]; Products = $cells[2]; Class = $cells[3]; Date = $date; Version = $ver; Size = $size })
    }
    return ,$list
}

function Get-CatalogUrls([string]$id) {
    $json = '[{"size":0,"languages":"","uidInfo":"' + $id + '","updateID":"' + $id + '"}]'
    $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' `
         -Body ('updateIDs=' + [uri]::EscapeDataString($json)) -ContentType 'application/x-www-form-urlencoded' -TimeoutSec 90
    return @([regex]::Matches($r.Content, "\.url\s*=\s*'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
}

$AutoPackDefs = [ordered]@{
    IntelVMD = @{ Name = 'Intel RST / VMD (NVMe RAID)'; Query = 'Intel Corporation - SCSIAdapter - 20.'; Title = '^Intel Corporation - SCSIAdapter - 20\.'
                  Kind = 'driver'; Targets = @('Windows 10', 'Windows 11'); Arch = 'x64'; Max = 2 }
    IntelRST = @{ Name = 'Intel RST RAID (eski nesil)'; Query = 'Intel Corporation - SCSIAdapter - 17.'; Title = '^Intel Corporation - SCSIAdapter - 17\.'
                  Kind = 'driver'; Targets = @('Windows 10', 'Windows 11'); Arch = 'x64'; Max = 1 }
    AMDRAID  = @{ Name = 'AMD RAID / NVMe RAID'; Query = 'Advanced Micro Devices SCSIAdapter Driver Update'; Title = '^Advanced Micro Devices.*SCSIAdapter'
                  Kind = 'driver'; Targets = @('Windows 10', 'Windows 11'); Arch = 'x64'; Max = 1 }
    # Windows 7 NVMe: KB2990941 artık katalogda yok. KB3125574 (SP1 kolaylık paketi) stornvme 6.1.7601.23403 ve
    # KB3087873'ü içerir; önkoşulu KB3020369 (servis yığını). Sıra önemli: önce KB3020369.
    Win7NVMe = @{ Name = 'Windows 7 NVMe (KB3020369 + KB3125574)'; Kind = 'package'; Targets = @('Windows 7'); Arch = '*'
                  Items = @(
                      @{ Query = 'KB3020369'; TitleX64 = '^Update for Windows 7 for x64-based Systems \(KB3020369\)'; TitleX86 = '^Update for Windows 7 \(KB3020369\)'; Max = 1 },
                      @{ Query = 'KB3125574'; TitleX64 = '^Update for Windows 7 for x64-based Systems \(KB3125574\)'; TitleX86 = '^Update for Windows 7 \(KB3125574\)'; Max = 1 }) }
    Win7Fresco = @{ Name = 'Windows 7 USB 3 · Fresco Logic'; Query = 'Fresco Logic'; Title = '^Fresco Logic - USB'; Products = 'Windows 7'
                  Kind = 'driver'; Targets = @('Windows 7'); Arch = '*'; Max = 2 }
    # Intel bu dosyayı sitesinden kaldırdı; Internet Archive'daki orijinal kopya kullanılır.
    # Bütünlük: SHA-256 sabitlendi + tüm .cat (Microsoft WHQL) ve .sys (Intel) imzaları doğrulanır.
    Win7IntelUSB3 = @{ Name = 'Windows 7 USB 3 · Intel 8/9/100/200 serisi (5.0.4.43v2)'; Kind = 'driver'; Targets = @('Windows 7'); Arch = '*'
                  Url = 'https://web.archive.org/web/20230512152603id_/https://downloadmirror.intel.com/22824/eng/intel(r)_usb_3.0_extensible_host_controller_driver_5.0.4.43_v2.zip'
                  FileName = 'intel_usb3_xhci_5.0.4.43_v2.zip'
                  Sha256 = 'B85F676AC0F0B5D261B580B5E4583424BDE704D83E82892DC118794EB64F1D13'
                  SubDirs = @('Drivers\Win7\{arch}', 'Drivers\HCSwitch\{arch}') }
}

# ---------------- Katılımsız kurulum yanıt dosyası
# $p: Lang (boş olabilir), Arch, Win7 (AIO'da Windows 7 var mı), Opt (katılımsız seçenekleri veya $null)
function New-UnattendXml([hashtable]$p) {
    $x = { param($s) [Security.SecurityElement]::Escape([string]$s) }
    $pa = if ($p.Arch -eq 'x86') { 'x86' } else { 'amd64' }
    $cmp = { param($name) "    <component name=""$name"" processorArchitecture=""$pa"" publicKeyToken=""31bf3856ad364e35"" language=""neutral"" versionScope=""nonSxS"" xmlns:wcm=""http://schemas.microsoft.com/WMIConfig/2002/State"" xmlns:xsi=""http://www.w3.org/2001/XMLSchema-instance"">" }
    $o = $p.Opt
    $Lines = New-Object System.Collections.Generic.List[string]
    $Lines.Add('<?xml version="1.0" encoding="utf-8"?>')
    $Lines.Add('<unattend xmlns="urn:schemas-microsoft-com:unattend">')
    if ($o -and ($o.AcceptEula -or $o.Key)) {
        $Lines.Add('  <settings pass="windowsPE">'); $Lines.Add((& $cmp 'Microsoft-Windows-Setup')); $Lines.Add('      <UserData>')
        if ($o.AcceptEula) { $Lines.Add('        <AcceptEula>true</AcceptEula>') }
        if ($o.Key) { $Lines.Add("        <ProductKey><Key>$(& $x $o.Key)</Key><WillShowUI>OnError</WillShowUI></ProductKey>") }
        $Lines.Add('      </UserData>'); $Lines.Add('    </component>'); $Lines.Add('  </settings>')
    }
    $users = @(if ($o) { @($o.Users) | Where-Object { $_ -and $_.Name } })
    if ($o -and ($o.Computer -or $o.TimeZone -or $o.Join)) {
        $Lines.Add('  <settings pass="specialize">')
        if ($o.Computer -or $o.TimeZone) {
            $Lines.Add((& $cmp 'Microsoft-Windows-Shell-Setup'))
            if ($o.Computer) { $Lines.Add("      <ComputerName>$(& $x $o.Computer)</ComputerName>") }
            if ($o.TimeZone) { $Lines.Add("      <TimeZone>$(& $x $o.TimeZone)</TimeZone>") }
            $Lines.Add('    </component>')
        }
        if ($o.Join) {
            $j = $o.Join
            $Lines.Add((& $cmp 'Microsoft-Windows-UnattendedJoin')); $Lines.Add('      <Identification>')
            if ($j.Mode -eq 'Workgroup') {
                $Lines.Add("        <JoinWorkgroup>$(& $x $j.Name)</JoinWorkgroup>")
            } else {
                $du = [string]$j.User; $dd = $j.Name
                if ($du -match '^([^\\]+)\\(.+)$') { $dd = $matches[1]; $du = $matches[2] }
                elseif ($du -match '^(.+)@(.+)$') { $du = $matches[1]; $dd = $matches[2] }
                $Lines.Add("        <Credentials><Domain>$(& $x $dd)</Domain><Password>$(& $x $j.Pass)</Password><Username>$(& $x $du)</Username></Credentials>")
                $Lines.Add("        <JoinDomain>$(& $x $j.Name)</JoinDomain>")
                if ($j.OU) { $Lines.Add("        <MachineObjectOU>$(& $x $j.OU)</MachineObjectOU>") }
            }
            $Lines.Add('      </Identification>'); $Lines.Add('    </component>')
        }
        $Lines.Add('  </settings>')
    }
    $shell = ($o -and ($o.SkipOobe -or $o.User -or $o.AcceptEula -or $users.Count)) -or $p.Wallpaper
    if ($p.Lang -or $shell) {
        $Lines.Add('  <settings pass="oobeSystem">')
        if ($p.Lang) {
            $lg = & $x $p.Lang
            $Lines.Add((& $cmp 'Microsoft-Windows-International-Core'))
            $Lines.Add("      <InputLocale>$lg</InputLocale>"); $Lines.Add("      <SystemLocale>$lg</SystemLocale>")
            $Lines.Add("      <UILanguage>$lg</UILanguage>"); $Lines.Add("      <UserLocale>$lg</UserLocale>")
            $Lines.Add('    </component>')
        }
        if ($shell) {
            $Lines.Add((& $cmp 'Microsoft-Windows-Shell-Setup'))
            $pwOf = { param($s) "<Password><Value>$(& $x $s)</Value><PlainText>true</PlainText></Password>" }
            if ($o -and $o.User -and $o.AutoLogon) {
                $Lines.Add("      <AutoLogon>$(& $pwOf $o.Pass)<Enabled>true</Enabled><LogonCount>1</LogonCount><Username>$(& $x $o.User)</Username></AutoLogon>")
            }
            if ($o -and ($o.AcceptEula -or $o.SkipOobe)) {
                $Lines.Add('      <OOBE>')
                if ($o.AcceptEula) { $Lines.Add('        <HideEULAPage>true</HideEULAPage>') }
                if ($o.SkipOobe) {
                    if (-not $p.Win7) {
                        $Lines.Add('        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>')
                        $Lines.Add('        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>')
                        if ($o.User -or $users.Count) { $Lines.Add('        <HideLocalAccountScreen>true</HideLocalAccountScreen>') }
                    }
                    $Lines.Add('        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>')
                    if ($p.Win7) { $Lines.Add('        <NetworkLocation>Work</NetworkLocation>') }
                    $Lines.Add('        <ProtectYourPC>3</ProtectYourPC>')
                }
                $Lines.Add('      </OOBE>')
            }
            if ($p.Wallpaper) { $Lines.Add("      <Themes><DesktopBackground>$(& $x $p.Wallpaper)</DesktopBackground></Themes>") }
            $accts = @()
            if ($o -and $o.User) { $accts += @{ Name = $o.User; Pass = $o.Pass; Group = 'Administrators' } }
            $accts += $users
            if ($accts.Count) {
                $Lines.Add('      <UserAccounts><LocalAccounts>')
                foreach ($ac in $accts) {
                    $u = & $x $ac.Name; $g = if ($ac.Group -eq 'Users') { 'Users' } else { 'Administrators' }
                    $Lines.Add("        <LocalAccount wcm:action=""add"">$(& $pwOf $ac.Pass)<DisplayName>$u</DisplayName><Group>$g</Group><Name>$u</Name></LocalAccount>")
                }
                $Lines.Add('      </LocalAccounts></UserAccounts>')
            }
            $Lines.Add('    </component>')
        }
        $Lines.Add('  </settings>')
    }
    $Lines.Add('</unattend>')
    return ($Lines -join "`r`n")
}

# ---------------- En son toplu güncelleme (LCU) – Windows 10 22H2 / Windows 11
$CUTitles = @{ '19041' = 'Windows 10 Version 22H2'; '19042' = 'Windows 10 Version 22H2'; '19043' = 'Windows 10 Version 22H2'
               '19044' = 'Windows 10 Version 22H2'; '19045' = 'Windows 10 Version 22H2'; '22621' = 'Windows 11 Version 22H2'
               '22631' = 'Windows 11 Version 23H2'; '26100' = 'Windows 11 Version 24H2'; '26200' = 'Windows 11 Version 25H2'
               '26300' = 'Windows 11 Version 26H2'; '28000' = 'Windows 11 Version 26H1' }
function Find-LatestCU([string]$build, [string]$arch) {
    $title = $CUTitles[$build]; if (-not $title) { return $null }
    $archText = switch ($arch) { 'x86' { 'x86-based Systems' } 'ARM64' { 'arm64-based Systems' } default { 'x64-based Systems' } }
    $now = Get-Date
    for ($m = 0; $m -lt 6; $m++) {
        $ym = $now.AddMonths(-$m).ToString('yyyy-MM')
        $rows = Find-CatalogUpdates "$ym Cumulative Update for $title for $archText"
        $pat = '^' + [regex]::Escape($ym) + ' (Cumulative|Security) Update (for )?' + [regex]::Escape($title).Replace('\ Version', ',?\ [Vv]ersion') + ' for ' + [regex]::Escape($archText) + ' \(KB\d+\)'
        $hit = @($rows | Where-Object { $_.Title -match $pat -and $_.Title -notmatch 'Preview|\.NET|Dynamic' }) | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}
function Get-LatestCU($editions, [string]$cacheDir) {
    $pk = New-Object System.Collections.ArrayList
    $groups = @($editions | Where-Object { $_.Family -in 'Windows 10', 'Windows 11' } | ForEach-Object {
        $b = ([string]$_.Build).Split('.'); [pscustomobject]@{ Build = $(if ($b.Count -ge 3) { $b[2] } else { '' }); Arch = $_.Arch; Family = $_.Family } }) |
        Sort-Object Build, Arch -Unique
    foreach ($g in $groups) {
        Test-Cancel
        if (-not $CUTitles[$g.Build]) { Log "  Build $($g.Build) ($($g.Family)) için otomatik güncelleme desteklenmiyor" 'warn'; continue }
        try {
            $hit = Find-LatestCU $g.Build $g.Arch
            if (-not $hit) { Log "  $($CUTitles[$g.Build]) $($g.Arch): son 6 ayda toplu güncelleme bulunamadı" 'warn'; continue }
            Log "  $($hit.Title) · $([math]::Round($hit.Size / 1MB)) MB"
            $dir = Join-Path $cacheDir 'CumulativeUpdates'   # ortak: 24H2/25H2 aynı dosyaları paylaşır
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $files = @()
            foreach ($url in (Get-CatalogUrls $hit.Id)) {
                $file = Join-Path $dir ([IO.Path]::GetFileName(([uri]$url).AbsolutePath))
                Save-Url $url $file
                if (-not (Test-MsSignature $file)) { Remove-Item -LiteralPath $file -Force; Log "  İmza doğrulanamadı: $([IO.Path]::GetFileName($file))" 'err'; continue }
                $files += $file
            }
            # Önce ara (checkpoint) güncellemeler: KB numarasına göre artan sıra
            $sorted = $files | Sort-Object { if ([IO.Path]::GetFileName($_) -match '(?i)kb(\d+)') { [int]$matches[1] } else { 0 } }
            foreach ($f in $sorted) { [void]$pk.Add(@{ Path = $f; Target = $g.Family; ArchTarget = $g.Arch; Build = $g.Build }) }
            Log "  Hazır: $(@($sorted).Count) dosya" 'ok'
        } catch { Log "  Toplu güncelleme indirilemedi: $($_.Exception.Message)" 'err' }
    }
    return ,$pk
}

# Katalog satırının dosyalarını indirir, Microsoft imzasını doğrular. Döner: dosya yolları (KB'ye göre artan)
function Save-CatalogItem($row, [string]$dir) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $files = @()
    foreach ($url in (Get-CatalogUrls $row.Id)) {
        $file = Join-Path $dir ([IO.Path]::GetFileName(([uri]$url).AbsolutePath))
        Save-Url $url $file
        if (-not (Test-MsSignature $file)) { Remove-Item -LiteralPath $file -Force; Log "  İmza doğrulanamadı, kullanılmadı: $([IO.Path]::GetFileName($file))" 'err'; continue }
        $files += $file
    }
    return @($files | Sort-Object { if ([IO.Path]::GetFileName($_) -match '(?i)kb(\d+)') { [int]$matches[1] } else { 0 } })
}

# ---------------- .NET Framework toplu güncellemesi (Windows 10 22H2 / Windows 11)
$NetTitles = @{ '19041' = @('3.5 and 4.8', 'Windows 10 Version 22H2'); '19042' = @('3.5 and 4.8', 'Windows 10 Version 22H2')
                '19043' = @('3.5 and 4.8', 'Windows 10 Version 22H2'); '19044' = @('3.5 and 4.8', 'Windows 10 Version 22H2')
                '19045' = @('3.5 and 4.8', 'Windows 10 Version 22H2'); '22621' = @('3.5 and 4.8.1', 'Windows 11, version 22H2')
                '22631' = @('3.5 and 4.8.1', 'Windows 11, version 23H2'); '26100' = @('3.5 and 4.8.1', 'Windows 11, version 24H2')
                '26200' = @('3.5 and 4.8.1', 'Windows 11, version 25H2'); '26300' = @('3.5 and 4.8.1', 'Windows 11, version 26H2')
                '28000' = @('3.5 and 4.8.1', 'Windows 11, version 26H1') }
function Find-LatestNetCU([string]$build, [string]$arch) {
    $t = $NetTitles[$build]; if (-not $t) { return $null }
    # 32-bit başlıklarda mimari yazmaz: "... for Windows 10 Version 22H2 (KB...)"
    $suffix = switch ($arch) { 'x86' { '' } 'ARM64' { ' for ARM64' } default { ' for x64' } }
    $q = "Cumulative Update for .NET Framework $($t[0]) for $($t[1])$suffix"
    $pat = '^\d{4}-\d{2} Cumulative Update for \.NET Framework ' + [regex]::Escape($t[0]) + ' for ' + [regex]::Escape($t[1]) + [regex]::Escape($suffix) + ' \(KB\d+\)$'
    $all = Find-CatalogUpdates $q
    $rows = @($all | Where-Object { $_.Title -match $pat })
    return ($rows | Sort-Object { $_.Title.Substring(0, 7) } -Descending | Select-Object -First 1)
}
function Get-NetCU($editions, [string]$cacheDir) {
    $pk = New-Object System.Collections.ArrayList
    $groups = @($editions | Where-Object { $_.Family -in 'Windows 10', 'Windows 11' } | ForEach-Object {
        $b = ([string]$_.Build).Split('.'); [pscustomobject]@{ Build = $(if ($b.Count -ge 3) { $b[2] } else { '' }); Arch = $_.Arch; Family = $_.Family } }) |
        Sort-Object Build, Arch -Unique
    foreach ($g in $groups) {
        Test-Cancel
        try {
            $hit = Find-LatestNetCU $g.Build $g.Arch
            if (-not $hit) { Log "  .NET: build $($g.Build) $($g.Arch) için güncelleme bulunamadı" 'warn'; continue }
            Log "  $($hit.Title) · $([math]::Round($hit.Size / 1MB)) MB"
            foreach ($f in (Save-CatalogItem $hit (Join-Path $cacheDir 'NetFxUpdates'))) {
                [void]$pk.Add(@{ Path = $f; Target = $g.Family; ArchTarget = $g.Arch; Build = $g.Build; Late = $true })
            }
        } catch { Log "  .NET güncellemesi indirilemedi: $($_.Exception.Message)" 'err' }
    }
    return ,$pk
}

# ---------------- Windows 7 / 8.1 son güncellemeleri (sıra önemlidir)
# Win7: KB4490628 (servis yığını) → KB4474419 (SHA-2) → KB4534310 (2020-01, ESU gerektirmeyen son toplu güncelleme)
# Win8.1: KB5018922 (son servis yığını) → KB5022352 (2023-01, son toplu güncelleme)
$LegacyDefs = @{
    'Windows 7'   = @('KB4490628', 'KB4474419', 'KB4534310')
    'Windows 8.1' = @('KB5018922', 'KB5022352')
}
function Get-LegacyUpdates($editions, [string]$cacheDir) {
    $pk = New-Object System.Collections.ArrayList
    $groups = @($editions | Where-Object { $LegacyDefs.ContainsKey($_.Family) } | ForEach-Object { [pscustomobject]@{ Family = $_.Family; Arch = $_.Arch } }) | Sort-Object Family, Arch -Unique
    foreach ($g in $groups) {
        $archTok = if ($g.Arch -eq 'x86') { 'x86' } else { 'x64' }
        foreach ($kb in $LegacyDefs[$g.Family]) {
            Test-Cancel
            try {
                # Başlıklar bazen yerelleştirilmiş gelir; ürün sütunu ve mimari kelimesiyle eşleştirilir
                $all = Find-CatalogUpdates $kb
                $rows = @($all | Where-Object { $_.Products -eq $g.Family -and $_.Title -match "\b$archTok\b" -and $_.Title -match $kb -and $_.Title -notmatch 'Embedded|Server|Itanium' })
                if (-not $rows.Count) { Log "  $($g.Family) $archTok · $kb katalogda bulunamadı" 'warn'; continue }
                $row = $rows | Sort-Object Size -Descending | Select-Object -First 1
                Log "  $($g.Family) $archTok · $kb · $([math]::Round($row.Size / 1MB)) MB"
                foreach ($f in (Save-CatalogItem $row (Join-Path $cacheDir "Legacy_$($g.Family -replace ' ', '')_$archTok"))) {
                    [void]$pk.Add(@{ Path = $f; Target = $g.Family; ArchTarget = $g.Arch })
                }
            } catch { Log "  $kb indirilemedi: $($_.Exception.Message)" 'err' }
        }
    }
    return ,$pk
}

# ---------------- Seçilebilir güncelleme listesi: her (sistem, build, mimari) için katalogdaki adaylar
# Order: 0 servis yığını / eski zincir, 1 toplu güncelleme, 2 .NET — oluşturmada bu sırayla eklenir
function Get-UpdateCandidates($groups) {
    $out = New-Object System.Collections.ArrayList
    foreach ($g in $groups) {
        Test-Cancel
        $arch = [string]$g.Arch
        $add = {
            param($row, [string]$kind, [bool]$sel, [int]$order, [string]$dir)
            $kb = if ($row.Title -match '\((KB\d+)\)') { $matches[1] } else { '' }
            [void]$out.Add(@{ Family = $g.Family; Build = $g.Build; Arch = $arch; Product = $g.Label; Kind = $kind; Title = $row.Title; Kb = $kb
                              Date = $row.Date; Size = [long]$row.Size; Id = $row.Id; Selected = $sel; Order = $order; Dir = $dir })
        }
        if ($g.Family -in 'Windows 10', 'Windows 11') {
            $t = $CUTitles[$g.Build]
            if (-not $t) { Log "  $($g.Label): bu build için katalog eşlemesi yok (desteklenen: 19045, 22621, 22631, 26100, 26200, 26300, 28000)" 'warn'; continue }
            $archText = switch ($arch) { 'x86' { 'x86-based Systems' } 'ARM64' { 'arm64-based Systems' } default { 'x64-based Systems' } }
            $tp = [regex]::Escape($t).Replace('\ Version', ',?\ [Vv]ersion')
            $all = Find-CatalogUpdates "Cumulative Update for $t for $archText"
            $pat = '^\d{4}-\d{2} (Cumulative|Security) Update( Preview)? (for )?' + $tp + ' for ' + [regex]::Escape($archText) + ' \(KB\d+\)'
            $rows = @($all | Where-Object { $_.Title -match $pat -and $_.Title -notmatch '\.NET|Dynamic' } | Sort-Object { $_.Date } -Descending | Select-Object -First 8)
            $first = $true
            foreach ($r in $rows) {
                $pre = $r.Title -match 'Preview'
                & $add $r $(if ($pre) { 'Toplu (önizleme)' } else { 'Toplu güncelleme' }) ($first -and -not $pre) 1 'CumulativeUpdates'
                if (-not $pre) { $first = $false }
            }
            $nt = $NetTitles[$g.Build]
            if ($nt) {
                $suffix = switch ($arch) { 'x86' { '' } 'ARM64' { ' for ARM64' } default { ' for x64' } }
                $nall = Find-CatalogUpdates "Cumulative Update for .NET Framework $($nt[0]) for $($nt[1])$suffix"
                $npat = '^\d{4}-\d{2} Cumulative Update( Preview)? for \.NET Framework ' + [regex]::Escape($nt[0]) + ' for ' + [regex]::Escape($nt[1]) + [regex]::Escape($suffix) + ' \(KB\d+\)$'
                $first = $true
                foreach ($r in @($nall | Where-Object { $_.Title -match $npat } | Sort-Object { $_.Date } -Descending | Select-Object -First 4)) {
                    $pre = $r.Title -match 'Preview'
                    & $add $r $(if ($pre) { '.NET (önizleme)' } else { '.NET toplu' }) ($first -and -not $pre) 2 'NetFxUpdates'
                    if (-not $pre) { $first = $false }
                }
            }
            if ($g.Build -like '1904*') {
                $sall = Find-CatalogUpdates "Servicing Stack Update for Windows 10 Version 22H2 for $archText"
                foreach ($r in @($sall | Where-Object { $_.Title -match '^\d{4}-\d{2} Servicing Stack Update for Windows 10 Version 22H2 for ' + [regex]::Escape($archText) } | Sort-Object { $_.Date } -Descending | Select-Object -First 1)) {
                    & $add $r 'Servis yığını' $false 0 'CumulativeUpdates'
                }
            }
        } elseif ($LegacyDefs.ContainsKey($g.Family)) {
            $archTok = if ($arch -eq 'x86') { 'x86' } else { 'x64' }
            $o = 0
            foreach ($kb in $LegacyDefs[$g.Family]) {
                Test-Cancel
                $all = Find-CatalogUpdates $kb
                $rows = @($all | Where-Object { $_.Products -eq $g.Family -and $_.Title -match "\b$archTok\b" -and $_.Title -match $kb -and $_.Title -notmatch 'Embedded|Server|Itanium' })
                $row = $rows | Sort-Object Size -Descending | Select-Object -First 1
                if ($row) { & $add $row 'Son güncelleme zinciri' $true $o "Legacy_$($g.Family -replace ' ', '')_$archTok" }
                else { Log "  $($g.Label) · $kb katalogda bulunamadı" 'warn' }
                $o++
            }
        } else { Log "  $($g.Label): bu sistem için katalog listesi yok" 'warn' }
    }
    return ,$out
}

# ---------------- Dil paketlerini internetten indir: UUP dump API dosya listesini verir,
# dosyalar Microsoft'un Windows Update sunucularından (*.microsoft.com) iner; SHA-1 ve Microsoft imzası doğrulanır.
$UupTitles = @{ '19041' = 'Windows 10, version 22H2'; '19042' = 'Windows 10, version 22H2'; '19043' = 'Windows 10, version 22H2'
                '19044' = 'Windows 10, version 22H2'; '19045' = 'Windows 10, version 22H2'; '22621' = 'Windows 11, version 22H2'
                '22631' = 'Windows 11, version 23H2'; '26100' = 'Windows 11, version 24H2'; '26200' = 'Windows 11, version 25H2'
                '26300' = 'Windows 11, version 26H2'; '28000' = 'Windows 11, version 26H1' }
function Invoke-UupApi([string]$path) {
    for ($try = 1; ; $try++) {
        Test-Cancel
        try { return (Invoke-RestMethod -UseBasicParsing -Uri ('https://api.uupdump.net/' + $path) -UserAgent 'WindowsAIOBuilder/1.1' -TimeoutSec 90) }
        catch {
            $resp = $_.Exception.Response
            $code = if ($resp) { [int]$resp.StatusCode } else { 0 }
            # UUP dump yoğunken geçerli isteklere de 400/429 dönebiliyor: her hata birkaç kez yeniden denenir
            if ($try -ge 3) {
                if ($code -ge 400 -and $code -lt 500) { throw "UUP dump isteği reddetti (HTTP $code): dil kodu bu build için yok olabilir ya da site yoğun" }
                throw "UUP dump API yanıt vermedi: $($_.Exception.Message)"
            }
            Log "  UUP dump yanıt vermedi, 10 sn sonra tekrar denenecek ($try/2)" 'warn'
            for ($s = 0; $s -lt 10; $s++) { Test-Cancel; Start-Sleep -Seconds 1 }
        }
    }
}
function Find-UupBuild([string]$build, [string]$arch) {
    $t = $UupTitles[$build]; if (-not $t) { return $null }
    $ua = switch ($arch) { 'x86' { 'x86' } 'ARM64' { 'arm64' } default { 'amd64' } }
    $want = if ($build -like '1904*') { '19045' } else { $build }
    $r = Invoke-UupApi ('listid.php?search=' + [uri]::EscapeDataString($t) + '&sortByDate=1')
    $pat = '^(Feature update to )?' + [regex]::Escape($t) + ' \(' + $want + '\.\d+\)$'
    foreach ($b in @($r.response.builds.PSObject.Properties | ForEach-Object { $_.Value })) {
        if ($b.arch -eq $ua -and $b.title -match $pat) { return $b }
    }
    return $null
}
function Get-UupLangPacks($editions, [string[]]$langs, [string[]]$features, [string]$cacheDir) {
    $out = New-Object System.Collections.ArrayList
    $groups = @($editions | Where-Object { $_.Family -in 'Windows 10', 'Windows 11' } | ForEach-Object {
        $b = ([string]$_.Build).Split('.'); [pscustomobject]@{ Build = $(if ($b.Count -ge 3) { $b[2] } else { '' }); Arch = $_.Arch; Family = $_.Family } }) |
        Sort-Object Build, Arch -Unique
    if (-not $groups.Count) { Log '  Dil paketi indirme: seçili Windows 10/11 imajı yok' 'warn'; return ,$out }
    foreach ($g in $groups) {
        try {
            $ub = Find-UupBuild $g.Build $g.Arch
            if (-not $ub) { Log "  UUP: build $($g.Build) $($g.Arch) için kayıt bulunamadı" 'warn'; continue }
            Log "  UUP: $($ub.title) · $($ub.arch)"
            foreach ($lg in $langs) {
              Test-Cancel
              try {
                $r = Invoke-UupApi "get.php?id=$($ub.uuid)&lang=$lg&edition=professional"
                $files = @($r.response.files.PSObject.Properties)
                if (-not $files.Count) { Log "  $lg bu build için yok (UUP dump: $($r.response.error))" 'warn'; continue }
                $pick = @($files | Where-Object { $_.Name -match '^Microsoft-Windows-Client-Language-?Pack-Package.*\.(esd|cab)$' -and $_.Name -match [regex]::Escape($lg) } | Select-Object -First 1)
                if (-not $pick.Count) { Log "  $lg dil paketi bu build için bulunamadı" 'warn'; continue }
                foreach ($f in $features) { $pick += @($files | Where-Object { $_.Name -like "Microsoft-Windows-LanguageFeatures-$f-$lg-Package*.cab" } | Select-Object -First 1) }
                $dir = Join-Path $cacheDir "UUP\$($ub.build)_$($ub.arch)\$lg"
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                $first = $true
                foreach ($fp in $pick) {
                    $v = $fp.Value; $file = Join-Path $dir $fp.Name
                    if (([uri]$v.url).Host -notlike '*.microsoft.com') { Log "  Microsoft dışı adres reddedildi: $(([uri]$v.url).Host)" 'err'; $first = $false; continue }
                    if ((Test-Path -LiteralPath $file) -and (Get-FileHash -LiteralPath $file -Algorithm SHA1).Hash -ne ([string]$v.sha1).ToUpper()) { Remove-Item -LiteralPath $file -Force }
                    Save-Url $v.url $file
                    $okHash = (Get-FileHash -LiteralPath $file -Algorithm SHA1).Hash -eq ([string]$v.sha1).ToUpper()
                    if (-not $okHash -or -not (Test-MsSignature $file)) {
                        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
                        Log "  Doğrulanamadı, kullanılmadı: $($fp.Name) ($(if (-not $okHash) { 'SHA-1' } else { 'imza' }))" 'err'
                        if ($first) { break }; continue
                    }
                    [void]$out.Add(@{ Path = $file; Target = $g.Family; ArchTarget = $g.Arch; Build = $g.Build; Lang = $lg; Fod = (-not $first) })
                    $first = $false
                }
                $nOk = @($out | Where-Object { $_.Lang -eq $lg -and $_.Build -eq $g.Build }).Count
                if ($nOk) { Log "  Hazır: $lg · $nOk dosya (SHA-1 + Microsoft imzası geçerli)" 'ok' }
              } catch {
                if ($_.Exception.Message -like '*iptal*') { throw }
                Log "  $lg indirilemedi: $($_.Exception.Message)" 'warn'
              }
            }
        } catch { Log "  Dil paketleri indirilemedi ($($g.Build) $($g.Arch)): $($_.Exception.Message)" 'err' }
    }
    return ,$out
}

# ---------------- Windows ISO indirme: Medya Oluşturma Aracı'nın resmi kataloğu (products.cab)
# Katalog HTTPS ile download.microsoft.com'dan gelir; her .esd'nin SHA-1 değeri katalogdadır.
$MctSources = @(
    @{ Key = 'W11'; Name = 'Windows 11 24H2'; Link = 'https://go.microsoft.com/fwlink/?linkid=2156292' },
    @{ Key = 'W10'; Name = 'Windows 10 22H2'; Link = 'https://go.microsoft.com/fwlink/?LinkId=841361' })
function Get-MctCatalog([string]$cacheDir) {
    $list = New-Object System.Collections.ArrayList
    foreach ($s in $MctSources) {
        Test-Cancel
        $dir = Join-Path $cacheDir "MCT\$($s.Key)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $cab = Join-Path $dir 'products.cab'
        $r = Invoke-WebRequest -UseBasicParsing -Uri $s.Link -OutFile $cab -PassThru -UserAgent 'WindowsAIOBuilder/1.2' -TimeoutSec 90
        $final = $r.BaseResponse.ResponseUri
        if ($final.Scheme -ne 'https' -or $final.Host -notlike '*.microsoft.com') { throw "Katalog beklenmeyen bir adresten geldi: $final" }
        $x = Join-Path $dir 'x'
        if (Test-Path -LiteralPath $x) { Remove-Item -LiteralPath $x -Recurse -Force }
        New-Item -ItemType Directory -Path $x -Force | Out-Null
        [void](& (Join-Path $env:SystemRoot 'System32\expand.exe') $cab "-F:*" $x)
        $xf = Get-ChildItem -LiteralPath $x -File | Sort-Object Length -Descending | Select-Object -First 1
        if (-not $xf) { throw "$($s.Name) kataloğu açılamadı." }
        $doc = New-Object System.Xml.XmlDocument
        $doc.LoadXml([IO.File]::ReadAllText($xf.FullName))
        $n = 0
        foreach ($f in $doc.SelectNodes('//File')) {
            $arch = [string]$f.Architecture; $ed = [string]$f.Edition
            if ($arch -notin 'x64', 'x86' -or $ed -notin 'Professional', 'Enterprise') { continue }
            $fn = [string]$f.FileName
            [void]$list.Add(@{ Key = $s.Key; Product = $s.Name; Lang = ([string]$f.LanguageCode).ToLower(); LangName = [string]$f.Language
                               Arch = $arch; Type = $(if ($ed -eq 'Enterprise') { 'business' } else { 'consumer' })
                               Size = [long]$f.Size; Sha1 = ([string]$f.Sha1).ToUpper(); Url = [string]$f.FilePath; FileName = $fn
                               Build = (($fn -split '\.')[0..1] -join '.') })
            $n++
        }
        Log "  $($s.Name): $n indirme seçeneği" 'ok'
    }
    return ,$list
}

# ---------------- UUP dump: Windows 11 build / dil / sürüm listeleri ve UUP → ISO
# Build'in sürüm adı: "Windows 11, version 25H2 (26200.10075)" → 25H2; Insider: "Windows 11 Insider Preview 29712.1000 (rs_prerelease)"
function Get-UupBuildList {
    $r = Invoke-UupApi 'listid.php?search=Windows%2011&sortByDate=1'
    $best = @{}
    foreach ($b in @($r.response.builds.PSObject.Properties | ForEach-Object { $_.Value })) {
        $t = [string]$b.title
        if ($b.arch -notin 'amd64', 'arm64') { continue }
        $ver = $null; $ins = $false
        if ($t -match '^(Feature update to )?Windows 11(, version (\w+))? \((\d{5}\.\d+)\)$') { $ver = if ($matches[3]) { $matches[3] } else { '21H2' } }
        elseif ($t -match '^Windows 11 Insider Preview (\d{5}\.\d+) \(([\w\.]+)\)$') { $ver = "Insider · $($matches[2])"; $ins = $true }
        else { continue }
        try { $bv = [version]([string]$b.build) } catch { continue }
        $k = "$ver|$($b.arch)"
        if (-not $best[$k] -or $bv -gt $best[$k].V) {
            $best[$k] = @{ V = $bv; Id = [string]$b.uuid; Version = $ver; Build = [string]$b.build; Arch = $(if ($b.arch -eq 'amd64') { 'x64' } else { 'ARM64' }); Insider = $ins; Title = $t }
        }
    }
    # Kararlı sürümler önce (yeniden eskiye), Insider'lar sonda
    $all = @($best.Values)
    $ord = @(@{ Expression = { $_.V }; Descending = $true }, @{ Expression = { $_.Arch -eq 'x64' }; Descending = $true })
    $sorted = @($all | Where-Object { -not $_.Insider } | Sort-Object $ord) + @($all | Where-Object { $_.Insider } | Sort-Object $ord)
    return ,$sorted
}
function Get-UupLangsEditions([string]$id, [string]$lang) {
    $res = @{ Langs = @(); Editions = @(); Lang = $lang }
    if (-not $lang) {
        $l = Invoke-UupApi "listlangs.php?id=$id"
        $names = $l.response.langFancyNames
        $res.Langs = @(@($l.response.langList) | Where-Object { $_ -and $_ -ne 'neutral' } | ForEach-Object {
            @{ Id = [string]$_; Name = "$(if ($names -and $names.$_) { $names.$_ } else { $_ })  ($_)" } } | Sort-Object { $_.Name })
        $lang = if ($res.Langs | Where-Object { $_.Id -eq 'en-us' }) { 'en-us' } elseif ($res.Langs.Count) { $res.Langs[0].Id } else { '' }
        $res.Lang = $lang
    }
    if ($lang) {
        $e = Invoke-UupApi "listeditions.php?id=$id&lang=$lang"
        $fn = $e.response.editionFancyNames
        $res.Editions = @(@($e.response.editionList) | Where-Object { $_ } | ForEach-Object {
            @{ Id = ([string]$_).ToLower(); Name = $(if ($fn -and $fn.$_) { [string]$fn.$_ } else { [string]$_ }) } })
    }
    return $res
}
# aria2 giriş dosyası (UUP dump'ın kendi indirme betiğinin kullandığı liste): URL + out= + checksum=sha-1=
function Get-UupAria2List([string]$query) {
    for ($try = 1; ; $try++) {
        Test-Cancel
        try { $txt = (Invoke-WebRequest -UseBasicParsing -Uri "https://uupdump.net/get.php?$query&aria2=2" -UserAgent 'WindowsAIOBuilder/1.4' -TimeoutSec 120).Content; break }
        catch {
            if ($try -ge 4) { throw "UUP dump dosya listesi alınamadı: $($_.Exception.Message)" }
            Log "  UUP dump yanıt vermedi, 15 sn sonra tekrar ($try/3)" 'warn'
            for ($s = 0; $s -lt 15; $s++) { Test-Cancel; Start-Sleep -Seconds 1 }
        }
    }
    if ($txt -is [byte[]]) { $txt = [Text.Encoding]::UTF8.GetString($txt) }
    if ($txt -match '#UUPDUMP_ERROR:\s*(\S+)') { throw "UUP dump: $($matches[1]) (bu set Windows Update sunucularından kaldırılmış olabilir)" }
    $items = New-Object System.Collections.ArrayList; $cur = $null
    foreach ($ln in ($txt -split "`r?`n")) {
        if ($ln -match '^(https?://\S+)$') { $cur = @{ Url = $matches[1]; Out = ''; Sha1 = '' }; [void]$items.Add($cur) }
        elseif ($cur -and $ln -match '^\s+out=(.+)$') { $cur.Out = $matches[1].Trim() }
        elseif ($cur -and $ln -match '^\s+checksum=sha-1=([0-9a-fA-F]{40})') { $cur.Sha1 = $matches[1].ToUpper() }
    }
    return ,$items
}

# Büyük dosya indirme: ilerleme, iptal ve kaldığı yerden devam
# ProgBase/ProgTotal verilirse ilerleme çubuğu toplam üzerinden hesaplanır (çok dosyalı indirme)
function Save-UrlProgress([string]$url, [string]$dest, [long]$expected, [long]$ProgBase = 0, [long]$ProgTotal = 0) {
    $tmp = "$dest.part"
    for ($try = 1; ; $try++) {
        Test-Cancel
        $have = if (Test-Path -LiteralPath $tmp) { (Get-Item -LiteralPath $tmp).Length } else { [long]0 }
        $resp = $null; $in = $null; $fs = $null
        try {
            $req = [Net.HttpWebRequest]::Create($url)
            $req.UserAgent = 'WindowsAIOBuilder/1.2'; $req.Timeout = 60000; $req.ReadWriteTimeout = 120000
            if ($have -gt 0) { $req.AddRange($have) }
            $resp = $req.GetResponse()
            if ($have -gt 0 -and [int]$resp.StatusCode -ne 206) { $have = 0 }   # sunucu devam desteklemiyor: baştan
            if ($have -gt 0) { Log ("  Kaldığı yerden devam: {0:N2} GB" -f ($have / 1GB)) }
            $fs = if ($have -gt 0) { New-Object IO.FileStream($tmp, [IO.FileMode]::Append, [IO.FileAccess]::Write) } else { [IO.File]::Create($tmp) }
            $in = $resp.GetResponseStream()
            $buf = New-Object byte[] (1MB)
            $done = $have; $sw = [Diagnostics.Stopwatch]::StartNew(); $lastT = 0; $lastB = $done
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $fs.Write($buf, 0, $n); $done += $n
                if ($sw.ElapsedMilliseconds - $lastT -ge 1000) {
                    Test-Cancel
                    $speed = ($done - $lastB) / (($sw.ElapsedMilliseconds - $lastT) / 1000.0)
                    $lastT = $sw.ElapsedMilliseconds; $lastB = $done
                    if ($ProgTotal -gt 0) {
                        $Sync.Queue.Enqueue(@{ Type = 'sub'; Dl = $true; Value = [math]::Min(100, ($ProgBase + $done) * 100.0 / $ProgTotal) })
                        $Sync.Queue.Enqueue(@{ Type = 'subtext'; Text = ("{0:N2} / {1:N2} GB · {2:N1} MB/sn" -f (($ProgBase + $done) / 1GB), ($ProgTotal / 1GB), ($speed / 1MB)) })
                        $Sync.Queue.Enqueue(@{ Type = 'dl'; Value = [math]::Min(100, ($ProgBase + $done) * 100.0 / $ProgTotal); Text = ("{0} · {1:N2} / {2:N2} GB · {3:N1} MB/sn" -f [IO.Path]::GetFileName($dest), (($ProgBase + $done) / 1GB), ($ProgTotal / 1GB), ($speed / 1MB)) })
                    } else {
                        if ($expected -gt 0) { $Sync.Queue.Enqueue(@{ Type = 'sub'; Dl = $true; Value = [math]::Min(100, $done * 100.0 / $expected) }) }
                        $Sync.Queue.Enqueue(@{ Type = 'subtext'; Text = ("{0:N2} / {1:N2} GB · {2:N1} MB/sn" -f ($done / 1GB), ($expected / 1GB), ($speed / 1MB)) })
                        $Sync.Queue.Enqueue(@{ Type = 'dl'; Value = $(if ($expected -gt 0) { [math]::Min(100, $done * 100.0 / $expected) } else { -1 }); Text = ("{0} · {1:N2} / {2:N2} GB · {3:N1} MB/sn" -f [IO.Path]::GetFileName($dest), ($done / 1GB), ($expected / 1GB), ($speed / 1MB)) })
                    }
                }
            }
            $fs.Close(); $fs = $null
            if ($expected -gt 0 -and (Get-Item -LiteralPath $tmp).Length -ne $expected) { throw "İndirme eksik kaldı ($done / $expected bayt)." }
            break
        } catch {
            if ($_.Exception.Message -like '*iptal*' -or $Sync.Cancel) { throw }
            $hc = 0; $er = $_.Exception; while ($er) { if ($er.Response) { $hc = [int]$er.Response.StatusCode; break }; $er = $er.InnerException }
            if ($hc -in 401, 403, 404, 410) { throw "HTTP_EXPIRED $hc" }   # imzalı adresin süresi dolmuş: çağıran yeni adres alır
            if ($try -ge 6) { throw "İndirme başarısız: $($_.Exception.Message)" }
            Log "  Bağlantı koptu ($($_.Exception.Message)); 10 sn sonra kaldığı yerden devam edilecek ($try/5)" 'warn'
            for ($s = 0; $s -lt 10; $s++) { Test-Cancel; Start-Sleep -Seconds 1 }
        } finally {
            if ($fs) { $fs.Close() }; if ($in) { $in.Close() }; if ($resp) { $resp.Close() }
        }
    }
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
    Move-Item -LiteralPath $tmp -Destination $dest
}

# ---------------- Microsoft Defender imaj güncellemesi (resmi araç: DefenderUpdateWinImage.ps1)
function Get-DefenderKit([string]$arch, [string]$cacheDir) {
    $id = if ($arch -eq 'x86') { '2144828' } else { '2144531' }
    $dir = Join-Path $cacheDir "Defender_$arch"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $zip = Join-Path $dir ('defender-update-kit-' + (Get-Date -Format 'yyyyMMdd') + '.zip')   # günlük önbellek
    Get-ChildItem -LiteralPath $dir -Filter 'defender-update-kit-*.zip' | Where-Object { $_.FullName -ne $zip } | Remove-Item -Force -ErrorAction SilentlyContinue
    Save-Url "https://go.microsoft.com/fwlink/?linkid=$id" $zip
    $out = $zip -replace '\.zip$', ''
    if (-not (Test-Path -LiteralPath $out)) { Expand-Archive -LiteralPath $zip -DestinationPath $out -Force }
    $ps1 = Get-ChildItem -LiteralPath $out -Filter 'DefenderUpdateWinImage.ps1' -Recurse | Select-Object -First 1
    $cab = Get-ChildItem -LiteralPath $out -Filter 'defender-dism-*.cab' -Recurse | Select-Object -First 1
    if (-not $ps1 -or -not $cab) { throw 'Defender paketinde beklenen dosyalar yok.' }
    foreach ($f in $ps1.FullName, $cab.FullName) {
        if (-not (Test-MsSignature $f)) { throw "Microsoft imzası doğrulanamadı: $([IO.Path]::GetFileName($f))" }
    }
    Log '  Defender paketi hazır (Microsoft imzaları geçerli)' 'ok'
    return @{ Script = $ps1.FullName; Cab = $cab.FullName }
}

# ---------------- .reg dosyasını çevrimdışı kovanlara çevirir (HKLM\AIO_*)
function Convert-RegForOffline([string]$text) {
    $map = @(
        @('HKEY_LOCAL_MACHINE\SOFTWARE', 'HKEY_LOCAL_MACHINE\AIO_SOFT'), @('HKLM\SOFTWARE', 'HKEY_LOCAL_MACHINE\AIO_SOFT'),
        @('HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet', 'HKEY_LOCAL_MACHINE\AIO_SYS\ControlSet001'), @('HKLM\SYSTEM\CurrentControlSet', 'HKEY_LOCAL_MACHINE\AIO_SYS\ControlSet001'),
        @('HKEY_LOCAL_MACHINE\SYSTEM', 'HKEY_LOCAL_MACHINE\AIO_SYS'), @('HKLM\SYSTEM', 'HKEY_LOCAL_MACHINE\AIO_SYS'),
        @('HKEY_CURRENT_USER', 'HKEY_LOCAL_MACHINE\AIO_DEF'), @('HKCU', 'HKEY_LOCAL_MACHINE\AIO_DEF'),
        @('HKEY_USERS\.DEFAULT', 'HKEY_LOCAL_MACHINE\AIO_UDEF'), @('HKU\.DEFAULT', 'HKEY_LOCAL_MACHINE\AIO_UDEF'),
        @('HKEY_CLASSES_ROOT', 'HKEY_LOCAL_MACHINE\AIO_SOFT\Classes'), @('HKCR', 'HKEY_LOCAL_MACHINE\AIO_SOFT\Classes'))
    $out = New-Object System.Collections.Generic.List[string]
    $skip = $false; $kept = 0; $dropped = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match '^\s*\[(-?)([^\]]+)\]\s*$') {
            $del = $matches[1]; $key = $matches[2].Trim(); $new = $null
            foreach ($m in $map) {
                if ($key -eq $m[0] -or $key.StartsWith($m[0] + '\', [StringComparison]::OrdinalIgnoreCase) -or $key -ieq $m[0]) {
                    $new = $m[1] + $key.Substring($m[0].Length); break
                }
            }
            if ($new) { $skip = $false; $kept++; $out.Add("[$del$new]") } else { $skip = $true; $dropped.Add($key) }
            continue
        }
        if (-not $skip) { $out.Add($line) }
    }
    return @{ Text = ($out -join "`r`n"); Kept = $kept; Dropped = @($dropped) }
}

# ---------------- Kurulum sonrası betikleri: SetupComplete.cmd (SİSTEM) + FirstLogon.cmd (ilk yönetici oturumu)
# Döner: $null (yapılacak bir şey yoksa) veya @{ Setup = satırlar; FirstLogon = satırlar|$null; Wifi = xml|$null; Copy = @(@{From; Name}) }
function New-PostSetupFiles($a) {
    $post = @($a.Post | Where-Object { $_ })
    $wifi = if ($a.Wifi -and $a.Wifi.Ssid) { New-WlanXml $a.Wifi.Ssid $a.Wifi.Pass $a.Wifi.Auth } else { $null }
    if (-not $post.Count -and -not $wifi) { return $null }
    $copy = @(); $sys = @(); $usr = @()
    $i = 0
    foreach ($it in $post) {
        $i++
        $safe = ('{0:D2}_' -f $i) + (([IO.Path]::GetFileName($it.Path)) -replace '[^A-Za-z0-9._-]', '_')
        $copy += @{ From = $it.Path; Name = $safe }
        $cmd = @("echo [%TIME%] $safe>>""%LOG%""", (($it.Command -replace '%F%', ('%AIO%\' + $safe)) + ' >>"%LOG%" 2>&1'))
        if ($it.When -and $it.When -notlike 'Kurulum*') { $usr += $cmd } else { $sys += $cmd }
    }
    $setup = @('@echo off', 'set "AIO=%SystemDrive%\AIOSetup"', 'set "LOG=%WINDIR%\Setup\Scripts\AIOSetup.log"',
               'echo [%DATE% %TIME%] AIO kurulum sonrasi basladi>>"%LOG%"', 'cd /d "%AIO%"')
    if ($wifi) {
        $setup += 'echo [%TIME%] Wi-Fi profili>>"%LOG%"'
        $setup += 'netsh wlan add profile filename="%AIO%\wifi.xml" user=all >>"%LOG%" 2>&1'
        $setup += 'del /f /q "%AIO%\wifi.xml"'
    }
    $setup += $sys
    $first = $null
    if ($usr.Count) {
        $first = @('@echo off', 'set "AIO=%SystemDrive%\AIOSetup"', 'set "LOG=%TEMP%\AIOFirstLogon.log"',
                   'echo [%DATE% %TIME%] ilk oturum basladi (%USERNAME%)>>"%LOG%"', 'cd /d "%AIO%"') + $usr
        $first += 'echo [%DATE% %TIME%] bitti>>"%LOG%"'
        if ($a.PostCleanup) { $first += 'cd /d %SystemDrive%\'; $first += 'rd /s /q "%AIO%"' }
        $setup += 'reg add "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce" /v AIOFirstLogon /t REG_SZ /d "cmd /c %AIO%\FirstLogon.cmd" /f >>"%LOG%" 2>&1'
    } elseif ($a.PostCleanup) { $setup += 'cd /d %SystemDrive%\'; $setup += 'rd /s /q "%AIO%"' }
    $setup += 'echo [%DATE% %TIME%] bitti>>"%LOG%"'
    return @{ Setup = $setup; FirstLogon = $first; Wifi = $wifi; Copy = $copy }
}

# ---------------- Kablosuz ağ profili (netsh wlan add profile)
function New-WlanXml([string]$ssid, [string]$pass, [string]$auth) {
    $x = [Security.SecurityElement]::Escape($ssid)
    $hex = -join ([Text.Encoding]::UTF8.GetBytes($ssid) | ForEach-Object { $_.ToString('X2') })
    $sec = switch ($auth) {
        'WPA3SAE' { "<authEncryption><authentication>WPA3SAE</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>$([Security.SecurityElement]::Escape($pass))</keyMaterial></sharedKey>" }
        'open'    { '<authEncryption><authentication>open</authentication><encryption>none</encryption><useOneX>false</useOneX></authEncryption>' }
        default   { "<authEncryption><authentication>WPA2PSK</authentication><encryption>AES</encryption><useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType><protected>false</protected><keyMaterial>$([Security.SecurityElement]::Escape($pass))</keyMaterial></sharedKey>" }
    }
    return @"
<?xml version="1.0"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
  <name>$x</name>
  <SSIDConfig><SSID><hex>$hex</hex><name>$x</name></SSID><nonBroadcast>false</nonBroadcast></SSIDConfig>
  <connectionType>ESS</connectionType>
  <connectionMode>auto</connectionMode>
  <MSM><security>$sec</security></MSM>
</WLANProfile>
"@
}

# Seçili paketleri indirir, imzayı doğrular, açar. Döner: @{ Drivers = [...]; Packages = [...] }
function Get-AutoDrivers([string[]]$keys, [string]$cacheDir, [string]$arch) {
    $drivers = New-Object System.Collections.ArrayList
    $packages = New-Object System.Collections.ArrayList
    $expand = Join-Path $env:SystemRoot 'System32\expand.exe'
    foreach ($k in $keys) {
        $def = $AutoPackDefs[$k]; if (-not $def) { continue }
        Test-Cancel
        if ($def.Arch -ne '*' -and $def.Arch -ne $arch) { Log "  $($def.Name): $arch için yok, atlandı" 'warn'; continue }
        Log "$($def.Name) aranıyor…"
        try {
          if ($def.Url) {
            # Sabit kaynaklı paket: SHA-256 + imza doğrulaması
            $dir = Join-Path $cacheDir $k
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $file = Join-Path $dir $def.FileName
            if ((Test-Path -LiteralPath $file) -and (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $def.Sha256) {
                Remove-Item -LiteralPath $file -Force
            }
            Save-Url $def.Url $file
            $h = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
            if ($h -ne $def.Sha256) {
                Remove-Item -LiteralPath $file -Force
                throw "SHA-256 eşleşmedi (beklenen $($def.Sha256), gelen $h); dosya kullanılmadı."
            }
            Log '  SHA-256 doğrulandı: üreticinin orijinal dosyası' 'ok'
            $out = $file -replace '\.zip$', ''
            if (-not (Test-Path -LiteralPath $out)) { Expand-Archive -LiteralPath $file -DestinationPath $out -Force }
            $a2 = if ($arch -eq 'x86') { 'x86' } else { 'x64' }
            foreach ($sub in $def.SubDirs) {
                $want = '*\' + ($sub -replace '\{arch\}', $a2)
                $p = Get-ChildItem -LiteralPath $out -Recurse -Directory | Where-Object { $_.FullName -like $want } | Select-Object -First 1
                if (-not $p) { Log "  Klasör bulunamadı: $sub" 'warn'; continue }
                $bad = Test-DriverSignatures $p.FullName
                if ($bad) { Log "  İmza doğrulanamadı, kullanılmadı: $bad" 'err'; continue }
                foreach ($t in $def.Targets) { [void]$drivers.Add(@{ Path = $p.FullName; Target = $t; ArchTarget = $a2; Auto = $true }) }
                Log "  Hazır (imzalar geçerli): $($sub -replace '\{arch\}', $a2)" 'ok'
            }
            continue
          }
          $items = if ($def.Items) { $def.Items } else { @($def) }
          foreach ($it in $items) {
            $rows = Find-CatalogUpdates $it.Query
            $pat = if ($it.Title) { $it.Title } elseif ($arch -eq 'x86') { $it.TitleX86 } else { $it.TitleX64 }
            $rows = @($rows | Where-Object { $_.Title -match $pat })
            if ($def.Kind -eq 'driver') {
                $prod = if ($def.Products) { $def.Products } else { 'Windows 1[01]' }
                $rows = @($rows | Where-Object { $_.Products -match $prod })
            }
            if (-not $rows.Count) { Log "  $($it.Query): katalogda bulunamadı" 'warn'; continue }
            $top = ($rows | Sort-Object Version -Descending | Select-Object -First 1).Version
            $pick = @($rows | Where-Object { $_.Version -eq $top } | Sort-Object Size -Unique | Select-Object -First $it.Max)
            Log "  $(if ($top -ne [version]'0.0') { "Sürüm: $top" } else { $pick[0].Title }) · $($pick.Count) paket · $([math]::Round(($pick | Measure-Object Size -Sum).Sum / 1MB, 1)) MB"
            $dir = Join-Path $cacheDir $k
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            foreach ($p in $pick) {
                foreach ($url in (Get-CatalogUrls $p.Id)) {
                    $file = Join-Path $dir ([IO.Path]::GetFileName(([uri]$url).AbsolutePath))
                    Save-Url $url $file
                    if (-not (Test-MsSignature $file)) {
                        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
                        Log "  İmza doğrulanamadı, kullanılmadı: $([IO.Path]::GetFileName($file))" 'err'; continue
                    }
                    $out = $file -replace '\.(cab|msu)$', ''
                    if (-not (Test-Path -LiteralPath $out)) {
                        New-Item -ItemType Directory -Path $out -Force | Out-Null
                        $filter = if ($file -like '*.msu') { 'Windows*.cab' } else { '*' }
                        [void](Invoke-Tool $expand "$(Q $file) -F:$filter $(Q $out)")
                    }
                    if ($def.Kind -eq 'driver') {
                        $at = if ($def.Arch -eq '*') { 'Tümü' } else { $def.Arch }
                        foreach ($t in $def.Targets) { [void]$drivers.Add(@{ Path = $out; Target = $t; ArchTarget = $at; Auto = $true }) }
                        Log "  Hazır: $(@(Get-ChildItem -LiteralPath $out -Filter *.inf -Recurse).Count) .inf · $([IO.Path]::GetFileName($out))" 'ok'
                    } else {
                        foreach ($cab in @(Get-ChildItem -LiteralPath $out -Filter 'Windows*.cab' -File)) {
                            foreach ($t in $def.Targets) { [void]$packages.Add(@{ Path = $cab.FullName; Target = $t; ArchTarget = $arch }) }
                            Log "  Hazır: $($cab.Name)" 'ok'
                        }
                    }
                }
            }
          }
        } catch {
            Log "  $($def.Name) indirilemedi: $($_.Exception.Message)" 'err'
        }
    }
    return @{ Drivers = $drivers; Packages = $packages }
}
'@

$AdkBody = @'
$dir = Join-Path $env:TEMP 'WindowsAIOBuilder'
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$exe = Join-Path $dir 'adksetup.exe'
$Sync.Queue.Enqueue(@{ Type = 'step'; No = 1; Total = 2; Text = 'Windows ADK kurulum programı indiriliyor (Microsoft)' })
if (Test-Path -LiteralPath $exe) { Remove-Item -LiteralPath $exe -Force }
Save-Url 'https://go.microsoft.com/fwlink/?linkid=2289980' $exe
if (-not (Test-MsSignature $exe)) { Remove-Item -LiteralPath $exe -Force; throw 'İndirilen adksetup.exe geçerli bir Microsoft imzası taşımıyor; kurulmadı.' }
Log 'adksetup.exe Microsoft imzası doğrulandı' 'ok'
$Sync.Queue.Enqueue(@{ Type = 'step'; No = 2; Total = 2; Text = 'Deployment Tools kuruluyor (internetten indirir, birkaç dakika sürebilir)' })
Log 'Sessiz kurulum: yalnızca Deployment Tools (oscdimg, DISM araçları)'
$c = Invoke-Tool $exe '/quiet /norestart /ceip off /features OptionId.DeploymentTools' -AllowFail
if ($c -ne 0 -and $c -ne 3010) { throw "ADK kurulumu başarısız (çıkış kodu $c). Günlük: %TEMP%\adk\" }
$kits = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools"
$arch = if ([Environment]::Is64BitOperatingSystem) { 'amd64' } else { 'x86' }
$osc = Join-Path $kits "$arch\Oscdimg\oscdimg.exe"
if (-not (Test-Path -LiteralPath $osc)) { throw 'Kurulum bitti ama oscdimg.exe bulunamadı.' }
Log "✔ Windows ADK kuruldu: $osc" 'ok'
$Sync.Result = @{ Oscdimg = $osc }
'@

$ScanBody = @'
$out = New-Object System.Collections.ArrayList
try {
    foreach ($iso in $JobArgs.Paths) {
        Test-Cancel
        Log "ISO taranıyor: $iso"
        try {
            $root = Mount-Iso $iso
            $img = Find-InstallImage $root
            $rel = $img.Substring($root.Length)
            $list = $null
            try { $list = Read-WimInfo $img }
            catch {
                Log "  WIM başlığı okunamadı ($($_.Exception.Message)), DISM ile deneniyor" 'warn'
                $list = New-Object System.Collections.ArrayList
                foreach ($i in @(Get-WindowsImage -ImagePath $img)) {
                    $d = Get-WindowsImage -ImagePath $img -Index $i.ImageIndex
                    $arch = switch ([string]$d.Architecture) { '0' { 'x86' } '5' { 'ARM' } '9' { 'x64' } '12' { 'ARM64' } default { [string]$d.Architecture } }
                    $lang = ''
                    try { $langs = @($d.Languages); if ($langs.Count) { $lang = ([string]$langs[[int]$d.DefaultLanguageIndex]) -replace '\s*\(.*\)$', '' } } catch { }
                    [void]$list.Add(@{ Index = [int]$d.ImageIndex; Name = [string]$d.ImageName; Version = "$($d.Version)"; Arch = $arch
                                       Size = [long]$d.ImageSize; EditionId = [string]$d.EditionId; Lang = $lang; IsWindows = $true })
                }
            }
            $n = 0
            foreach ($d in $list) {
                if (-not $d.IsWindows -or -not $d.Version) { Log "  [$($d.Index)] $($d.Name): Windows imajı değil, atlandı" 'warn'; continue }
                $d.IsoPath = $iso; $d.ImageRel = $rel
                [void]$out.Add($d); $n++
            }
            Log "  $n sürüm bulundu ($([IO.Path]::GetFileName($img)))" 'ok'
        } catch {
            Log "  Hata: $($_.Exception.Message)" 'err'
        }
    }
} finally {
    Dismount-AllIsos
}
$Sync.Result = $out
'@

$BuildBody = @'
$a = $JobArgs
$work = $a.WorkDir
$media = Join-Path $work 'media'
$mountDir = Join-Path (Get-MountRoot $work) 'mount'
$tmpWim = Join-Path $work 'install_tmp.wim'
$sources = Join-Path $media 'sources'
$state = @{ Mounted = $false; Hive = $false; Ok = $false }
$count = $a.Editions.Count

function Match-Target($item, [string]$family, [string]$arch) {
    ($item.Target -eq 'Tümü' -or $item.Target -eq $family) -and ($item.ArchTarget -eq 'Tümü' -or $item.ArchTarget -eq $arch)
}

$script:StepNo = 0
$total = 4 + $count
function Step([string]$t) {
    $script:StepNo++
    $Sync.Queue.Enqueue(@{ Type = 'step'; No = $script:StepNo; Total = $total; Text = $t })
    Log "■ $t" 'step'
}

$hasWin7 = @($a.Editions | Where-Object { $_.Family -eq 'Windows 7' }).Count -gt 0
function Get-BuildNo($e) { $p = ([string]$e.Build).Split('.'); if ($p.Count -ge 3) { $p[2] } else { '' } }
function Match-Pkg($p, $e) { (Match-Target $p $e.Family $e.Arch) -and (-not $p.Build -or $p.Build -eq (Get-BuildNo $e)) }

# --- otomatik indirmeler (Microsoft Update Catalog): depolama sürücüleri + toplu güncelleme
$autoPkgs = @()
$defKit = $null
$Pers = $a.Personal
$hasAuto = @($a.AutoPacks).Count -gt 0 -or $a.AutoCU -or $a.AutoNetCU -or $a.AutoLegacy -or $a.AutoDefender -or $a.Uup -or @($a.CatUpdates).Count -gt 0
if ($hasAuto) {
    Step 'Sürücü, güncelleme ve dil paketleri indiriliyor'
    if ($a.Uup) {
        Log "Dil paketleri indiriliyor (UUP dump → Microsoft sunucuları): $($a.Uup.Langs -join ', ')"
        $a.Langs = @($a.Langs) + @(Get-UupLangPacks $a.Editions $a.Uup.Langs $a.Uup.Features $a.CacheDir | ForEach-Object { $_ })
    }
    if (@($a.AutoPacks).Count) {
        $res = Get-AutoDrivers $a.AutoPacks $a.CacheDir $a.BaseArch
        $a.Drivers = @($a.Drivers) + @($res.Drivers)
        $autoPkgs = @($res.Packages)
    }
    if ($a.AutoLegacy) {
        Log 'Windows 7 / 8.1 son güncellemeleri aranıyor…'
        $autoPkgs += @(Get-LegacyUpdates $a.Editions $a.CacheDir | ForEach-Object { $_ })
    }
    if ($a.AutoCU) {
        Log 'En son toplu güncellemeler aranıyor…'
        $autoPkgs += @(Get-LatestCU $a.Editions $a.CacheDir | ForEach-Object { $_ })
    }
    if ($a.AutoNetCU) {
        Log '.NET Framework toplu güncellemeleri aranıyor…'
        $autoPkgs += @(Get-NetCU $a.Editions $a.CacheDir | ForEach-Object { $_ })
    }
    if (@($a.CatUpdates).Count) {
        Log "Listeden seçilen güncellemeler indiriliyor: $(@($a.CatUpdates).Count) adet"
        # Sıra: sistem/build/mimari içinde önce servis yığını ve eski zincir, sonra toplu, sonra .NET; aynı türde eskiden yeniye
        foreach ($cu in @($a.CatUpdates | Sort-Object { $_.Family }, { $_.Build }, { $_.Arch }, { $_.Order }, { $_.Sort })) {
            Test-Cancel
            try {
                Log "  $($cu.Product) · $($cu.Kind) · $($cu.Kb) · $([math]::Round($cu.Size / 1MB)) MB"
                $bld = if ($cu.Family -in 'Windows 10', 'Windows 11') { $cu.Build } else { $null }
                foreach ($f in (Save-CatalogItem @{ Id = $cu.Id } (Join-Path $a.CacheDir $cu.Dir))) {
                    $autoPkgs += @(@{ Path = $f; Target = $cu.Family; ArchTarget = $cu.Arch; Build = $bld })
                }
            } catch { Log "  $($cu.Kb) indirilemedi: $($_.Exception.Message)" 'err' }
        }
    }
    if ($a.AutoDefender) {
        if (@($a.Editions | Where-Object { $_.Family -in 'Windows 10', 'Windows 11' }).Count) {
            Log 'Microsoft Defender imaj güncellemesi indiriliyor…'
            try { $defKit = Get-DefenderKit $a.BaseArch $a.CacheDir } catch { Log "  Defender paketi kullanılamadı: $($_.Exception.Message)" 'err' }
        } else { Log '  Defender güncellemesi: seçili Windows 10/11 imajı yok, atlandı' 'warn' }
    }
    # aynı dosya birden çok kez eklenmesin
    $seen = @{}; $autoPkgs = @($autoPkgs | Where-Object { $k = "$($_.Path)|$($_.Target)|$($_.Build)"; if ($seen[$k]) { $false } else { $seen[$k] = $true; $true } })
}

# --- servis planı (her imaj için güncelleme + sürücü + dil + bileşen/ince ayar)
$service = New-Object System.Collections.ArrayList
for ($i = 0; $i -lt $count; $i++) {
    $e = $a.Editions[$i]
    $drv = @($a.Drivers | Where-Object { ($a.DriversInstall -or $_.Auto) -and (Match-Target $_ $e.Family $e.Arch) })
    $pkg = @($autoPkgs | Where-Object { Match-Pkg $_ $e }) + @($a.Updates | Where-Object { Match-Target $_ $e.Family $e.Arch })
    $lng = @($a.Langs | Where-Object { (Match-Target $_ $e.Family $e.Arch) -and (-not $_.Build -or $_.Build -eq (Get-BuildNo $e)) })
    $doPers = (-not $e.Image.None) -and $Pers.Any
    $fod = $a.Fod -and ($e.Family -in 'Windows 10', 'Windows 11') -and ($lng.Count -or $a.DefaultLang)
    if ($drv.Count -or $lng.Count -or $pkg.Count -or $e.Image.Any -or $doPers -or $fod -or $e.TargetEdition -or $e.ProductKey) {
        [void]$service.Add(@{ Index = $i + 1; E = $e; Drivers = $drv; Langs = $lng; Packages = $pkg; Personal = $doPers; Fod = $fod })
    }
}
$defIdx = @(if ($defKit) { for ($i = 0; $i -lt $count; $i++) { if ($a.Editions[$i].Family -in 'Windows 10', 'Windows 11') { $i + 1 } } })
$doRebuild = ($service.Count -gt 0 -or $defIdx.Count -gt 0) -and $a.RebuildWim -and $a.Compression -ne 'esd'

# --- çevrimdışı kayıt defteri ve imaj özelleştirme
$HiveMap = [ordered]@{ SOFT = 'Windows\System32\config\SOFTWARE'; SYS = 'Windows\System32\config\SYSTEM'
                       DEF = 'Users\Default\NTUSER.DAT'; UDEF = 'Windows\System32\config\DEFAULT' }
$state.Hives = @()
function Mount-Hives {
    foreach ($k in $HiveMap.Keys) {
        $f = Join-Path $mountDir $HiveMap[$k]
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $c = Invoke-Tool 'reg.exe' "load HKLM\AIO_$k $(Q $f)" -AllowFail -Quiet
        if ($c -eq 0) { $state.Hives += $k } else { Log "  Kovan yüklenemedi: $k" 'warn' }
    }
}
function Dismount-Hives {
    [GC]::Collect(); [GC]::WaitForPendingFinalizers(); Start-Sleep -Milliseconds 500
    foreach ($k in @($state.Hives)) { [void](Invoke-Tool 'reg.exe' "unload HKLM\AIO_$k" -AllowFail -Force -Quiet) }
    $state.Hives = @()
}
function Disable-Svc([string]$name, [string]$start = '4') {
    if ($state.Hives -notcontains 'SYS') { return $false }
    if (-not (Test-Path -LiteralPath "Registry::HKEY_LOCAL_MACHINE\AIO_SYS\ControlSet001\Services\$name")) { return $false }
    $c = Invoke-Tool 'reg.exe' "add $(Q "HKLM\AIO_SYS\ControlSet001\Services\$name") /v Start /t REG_DWORD /d $start /f" -AllowFail -Quiet
    return ($c -eq 0)
}
function Set-RegOp($op) {
    $h = $op[0]; $path = $op[1]; $name = $op[2]; $type = $op[3]; $val = $op[4]
    if ($type -eq 'SVC') { [void](Disable-Svc $name $val); return }
    if ($state.Hives -notcontains $h) { return }
    $key = "HKLM\AIO_$h\$path"
    if ($type -eq 'DEL') { [void](Invoke-Tool 'reg.exe' "delete $(Q $key) /v $(Q $name) /f" -AllowFail -Quiet); return }
    $v = if ($name) { "/v $(Q $name)" } else { '/ve' }
    $c = Invoke-Tool 'reg.exe' "add $(Q $key) $v /t $type /d $(Q $val) /f" -AllowFail -Quiet
    if ($c -ne 0) { Log "  Kayıt yazılamadı: $key \ $name" 'warn' }
}
function Read-DismList([string]$args2, [string]$keyLabel) {
    [void](Invoke-Tool $Dism "/English /Image:$(Q $mountDir) $args2" -AllowFail -Quiet)
    $items = New-Object System.Collections.ArrayList; $cur = $null
    foreach ($line in ($script:ToolOut.ToString() -split "`r?`n")) {
        if ($line -match "^$keyLabel\s*:\s*(\S+)") { $cur = @{ Name = $matches[1]; State = '' }; [void]$items.Add($cur) }
        elseif ($cur -and $line -match '^State\s*:\s*(.+)$') { $cur.State = $matches[1].Trim() }
    }
    return ,$items
}
# Windows özelliklerini aç: güncellemelerden ÖNCE (ör. .NET 3.5 sonradan gelen .NET toplu güncellemesiyle yamalansın)
function Invoke-FeatureOn($e) {
    $img = $e.Image
    if (-not $img.Any) { return }
    $fam = $e.Family
    $pa = if ($e.Arch -eq 'x86') { 'x86' } else { 'amd64' }
    $famOk = { param($f) ($f -eq '*') -or (@($f) -contains $fam) }
    foreach ($f in @($img.FeatOn)) {
        if (-not (& $famOk $f.Fams)) { continue }
        $src = ''
        if ($f.Src) {
            $r = Mount-Iso $e.IsoPath
            $sxs = Join-Path $r 'sources\sxs'
            if (Test-Path -LiteralPath $sxs) { $src = " /LimitAccess /Source:$(Q $sxs)" }
        }
        $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Enable-Feature /FeatureName:$($f.F -replace '\{pa\}', $pa) /All$src" -AllowFail -Quiet
        if ($c -eq 0 -or $c -eq 3010) { Log "  Açıldı: $($f.L)" 'ok' } else { Log "  Açılamadı: $($f.L) (bu sürümde yok olabilir, kod $c)" 'warn' }
    }
}

# Sürüm yükseltme ve ürün anahtarı
function Invoke-EditionChange($e) {
    if ($e.TargetEdition) {
        [void](Invoke-Tool $Dism "/English /Image:$(Q $mountDir) /Get-TargetEditions" -AllowFail -Quiet)
        $targets = @([regex]::Matches($script:ToolOut.ToString(), '(?m)^Target Edition\s*:\s*(\S+)') | ForEach-Object { $_.Groups[1].Value })
        if ($targets -notcontains $e.TargetEdition) {
            Log "  $($e.TargetEdition) sürümüne yükseltilemez (olası hedefler: $(if ($targets) { $targets -join ', ' } else { 'yok' }))" 'warn'
        } else {
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Set-Edition:$($e.TargetEdition)" -AllowFail
            if ($c -eq 0 -or $c -eq 3010) { Log "  Sürüm yükseltildi: $($e.TargetEdition) (AIO'daki adını da buna göre düzenlemeyi unutma)" 'ok' }
            else { Log "  Sürüm yükseltilemedi (kod $c)" 'warn' }
        }
    }
    if ($e.ProductKey) {
        $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Set-ProductKey:$($e.ProductKey)" -AllowFail -Quiet
        if ($c -eq 0) { Log '  Ürün anahtarı imaja yazıldı' 'ok' } else { Log "  Ürün anahtarı yazılamadı (bu sürüme ait olmayabilir, kod $c)" 'warn' }
    }
}

# Dil özellikleri (FOD) ve arayüz dil paketi (LXP)
function Invoke-LangFeatures($e, $langs) {
    $src = $a.Fod.Source
    if ($src -like '*.iso') { $src = Mount-Iso $src }
    if (-not $script:FodFiles) {
        $script:FodFiles = @(Get-ChildItem -LiteralPath $src -Recurse -File -Include '*.cab', '*.appx', '*.xml' -ErrorAction SilentlyContinue)
        Log "  Dil özellikleri kaynağı: $($script:FodFiles.Count) dosya"
    }
    $pa = switch ($e.Arch) { 'x86' { 'x86' } 'ARM64' { 'arm64' } default { 'amd64' } }
    foreach ($lg in $langs) {
        foreach ($f in @($a.Fod.Features)) {
            $want = "Microsoft-Windows-LanguageFeatures-$f-$lg-Package~31bf3856ad364e35~$pa~~.cab"
            $cab = $script:FodFiles | Where-Object { $_.Name -eq $want } | Select-Object -First 1
            if (-not $cab) { Log "  Bulunamadı: $want" 'warn'; continue }
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Add-Package /PackagePath:$(Q $cab.FullName)" -AllowFail -Quiet
            if ($c -eq 0 -or $c -eq 3010) { Log "  Dil özelliği eklendi: $f · $lg" 'ok' } else { Log "  Dil özelliği eklenemedi (build uyumsuz olabilir): $f · $lg" 'warn' }
        }
        if ($a.Fod.Lxp) {
            $appx = $script:FodFiles | Where-Object { $_.Name -eq "LanguageExperiencePack.$lg.Neutral.appx" } | Select-Object -First 1
            if (-not $appx) { Log "  Arayüz dil paketi (LXP) bulunamadı: $lg" 'warn'; continue }
            $lic = Join-Path $appx.DirectoryName 'License.xml'
            $licArg = if (Test-Path -LiteralPath $lic) { "/LicensePath:$(Q $lic)" } else { '/SkipLicense' }
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Add-ProvisionedAppxPackage /PackagePath:$(Q $appx.FullName) $licArg" -AllowFail -Quiet
            if ($c -eq 0) { Log "  Arayüz dil paketi eklendi: $lg" 'ok' } else { Log "  Arayüz dil paketi eklenemedi: $lg (kod $c)" 'warn' }
        }
    }
}

function Copy-IntoImage([string]$src, [string]$destInImage) {
    # Hedef: kurulan sistemde C:\... → bağlı imajda $mountDir\...
    $rel = $destInImage -replace '^[A-Za-z]:\\?', ''
    $dst = Join-Path $mountDir $rel
    $robo = Join-Path $env:SystemRoot 'System32\robocopy.exe'
    if (Test-Path -LiteralPath $src -PathType Container) {
        $rc = Invoke-Tool $robo "$(Q $src) $(Q $dst) /E /B /R:1 /W:1 /NP /NFL /NDL /NJH /NJS" -AllowFail -Quiet
    } else {
        $rc = Invoke-Tool $robo "$(Q (Split-Path -Parent $src)) $(Q $dst) $(Q (Split-Path -Leaf $src)) /B /R:1 /W:1 /NP /NFL /NDL /NJH /NJS" -AllowFail -Quiet
    }
    return ($rc -lt 8)
}

function Invoke-ImageCustomize($e, [bool]$doPers) {
    $img = $e.Image
    $fam = $e.Family
    $pa = if ($e.Arch -eq 'x86') { 'x86' } else { 'amd64' }
    $famOk = { param($f) ($f -eq '*') -or (@($f) -contains $fam) }
    if (-not $img.Any) { $img = @{ FeatOff = @(); Caps = @(); Appx = @(); Tweaks = @(); Services = @() } }
    foreach ($f in @($img.FeatOff)) {
        if (-not $f) { continue }
        if (-not (& $famOk $f.Fams)) { continue }
        $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Disable-Feature /FeatureName:$($f.F -replace '\{pa\}', $pa)" -AllowFail -Quiet
        if ($c -eq 0 -or $c -eq 3010) { Log "  Kapatıldı: $($f.L)" 'ok' } else { Log "  Kapatılamadı/yok: $($f.L)" 'warn' }
    }
    # İsteğe bağlı bileşenler (Windows 10/11)
    if (@($img.Caps).Count -and $fam -in 'Windows 10', 'Windows 11') {
        $caps = Read-DismList '/Get-Capabilities' 'Capability Identity'
        foreach ($cp in $caps) {
            if ($cp.State -ne 'Installed') { continue }
            if (-not (@($img.Caps) | Where-Object { $cp.Name -like $_ })) { continue }
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Remove-Capability /CapabilityName:$($cp.Name)" -AllowFail -Quiet
            if ($c -eq 0 -or $c -eq 3010) { Log "  Bileşen kaldırıldı: $($cp.Name)" 'ok' } else { Log "  Bileşen kaldırılamadı: $($cp.Name)" 'warn' }
        }
    }
    # Hazır uygulamalar (Windows 8+)
    if (@($img.Appx).Count -and $fam -in 'Windows 8', 'Windows 8.1', 'Windows 10', 'Windows 11') {
        $apps = Read-DismList '/Get-ProvisionedAppxPackages' 'PackageName'
        $nRem = 0
        foreach ($ap in $apps) {
            $short = ($ap.Name -split '_')[0]
            if (-not (@($img.Appx) | Where-Object { $short -like $_ })) { continue }
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Remove-ProvisionedAppxPackage /PackageName:$($ap.Name)" -AllowFail -Quiet
            if ($c -eq 0) { $nRem++ } else { Log "  Uygulama kaldırılamadı: $short" 'warn' }
        }
        Log "  $nRem hazır uygulama kaldırıldı" 'ok'
    }
    # Kişiselleştirme: dosyalar (kayıt defteri işlemleri aşağıda tek oturumda yapılır)
    $persOps = New-Object System.Collections.ArrayList
    $regFiles = @(); $svcOver = @()
    if ($doPers) {
        $w8 = $fam -in 'Windows 8', 'Windows 8.1', 'Windows 10', 'Windows 11'
        $w10 = $fam -in 'Windows 10', 'Windows 11'
        foreach ($cp in @($Pers.Copy | Where-Object { $_ -and (Match-Target $_ $fam $e.Arch) })) {
            if (Copy-IntoImage $cp.Path $cp.Dest) { Log "  Kopyalandı: $([IO.Path]::GetFileName($cp.Path)) → $($cp.Dest)" 'ok' } else { Log "  Kopyalanamadı: $($cp.Path)" 'warn' }
        }
        $aio = Join-Path $mountDir 'ProgramData\AIO'
        $aioC = 'C:\ProgramData\AIO'
        if ($Pers.Assoc -and $w8) {
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Import-DefaultAppAssociations:$(Q $Pers.Assoc)" -AllowFail -Quiet
            if ($c -eq 0) { Log '  Varsayılan uygulama ilişkilendirmeleri içe aktarıldı' 'ok' } else { Log "  Uygulama ilişkilendirmeleri aktarılamadı (kod $c)" 'warn' }
        }
        $shellDir = Join-Path $mountDir 'Users\Default\AppData\Local\Microsoft\Windows\Shell'
        if (($Pers.LayoutXml -and $w10) -or ($Pers.LayoutJson -and $fam -eq 'Windows 11')) { New-Item -ItemType Directory -Path $shellDir -Force | Out-Null }
        if ($Pers.LayoutXml -and $w10) { Copy-Item -LiteralPath $Pers.LayoutXml -Destination (Join-Path $shellDir 'LayoutModification.xml') -Force; Log '  Başlat / görev çubuğu düzeni (xml) eklendi' 'ok' }
        if ($Pers.LayoutJson -and $fam -eq 'Windows 11') { Copy-Item -LiteralPath $Pers.LayoutJson -Destination (Join-Path $shellDir 'LayoutModification.json') -Force; Log '  Windows 11 Başlat düzeni (json) eklendi' 'ok' }
        if ($Pers.OemAny -or $Pers.Wallpaper -or ($Pers.Lockscreen -and $w10)) { New-Item -ItemType Directory -Path $aio -Force | Out-Null }
        if ($Pers.OemAny) {
            $oemKey = 'Microsoft\Windows\CurrentVersion\OEMInformation'
            foreach ($k in 'Manufacturer', 'Model', 'SupportURL', 'SupportPhone', 'SupportHours') {
                if ($Pers.Oem[$k]) { [void]$persOps.Add(@('SOFT', $oemKey, $k, 'REG_SZ', $Pers.Oem[$k])) }
            }
            if ($Pers.Oem.Logo) {
                Copy-Item -LiteralPath $Pers.Oem.Logo -Destination (Join-Path $aio 'oemlogo.bmp') -Force
                [void]$persOps.Add(@('SOFT', $oemKey, 'Logo', 'REG_SZ', "$aioC\oemlogo.bmp"))
            }
        }
        if ($Pers.Wallpaper) {
            $wpName = 'wallpaper' + [IO.Path]::GetExtension($Pers.Wallpaper).ToLower()
            Copy-Item -LiteralPath $Pers.Wallpaper -Destination (Join-Path $aio $wpName) -Force
            [void]$persOps.Add(@('DEF', 'Control Panel\Desktop', 'Wallpaper', 'REG_SZ', "$aioC\$wpName"))
            [void]$persOps.Add(@('DEF', 'Control Panel\Desktop', 'WallpaperStyle', 'REG_SZ', '10'))
            [void]$persOps.Add(@('DEF', 'Control Panel\Desktop', 'TileWallpaper', 'REG_SZ', '0'))
        }
        if ($Pers.Lockscreen -and $w10) {
            $lsName = 'lockscreen' + [IO.Path]::GetExtension($Pers.Lockscreen).ToLower()
            Copy-Item -LiteralPath $Pers.Lockscreen -Destination (Join-Path $aio $lsName) -Force
            $csp = 'Microsoft\Windows\CurrentVersion\PersonalizationCSP'
            [void]$persOps.Add(@('SOFT', $csp, 'LockScreenImagePath', 'REG_SZ', "$aioC\$lsName"))
            [void]$persOps.Add(@('SOFT', $csp, 'LockScreenImageUrl', 'REG_SZ', "$aioC\$lsName"))
            [void]$persOps.Add(@('SOFT', $csp, 'LockScreenImageStatus', 'REG_DWORD', '1'))
            [void]$persOps.Add(@('SOFT', 'Policies\Microsoft\Windows\Personalization', 'LockScreenImage', 'REG_SZ', "$aioC\$lsName"))
        }
        $regFiles = @($Pers.Reg | Where-Object { $_ -and (Match-Target $_ $fam $e.Arch) })
        $svcOver = @($Pers.Services | Where-Object { $_ })
    }
    # Kayıt defteri: ince ayarlar, hizmetler, kişiselleştirme, .reg dosyaları (tek kovan oturumu)
    $tw = @($img.Tweaks | Where-Object { $_ -and (& $famOk $_.Fams) })
    $svcs = @($img.Services | Where-Object { $_ })
    if ($tw.Count -or $svcs.Count -or $persOps.Count -or $regFiles.Count -or $svcOver.Count) {
        Mount-Hives
        try {
            foreach ($t in $tw) { foreach ($op in @($t.Ops)) { Set-RegOp $op } }
            if ($tw.Count) { Log "  $($tw.Count) ince ayar uygulandı" 'ok' }
            $ns = 0; foreach ($sv in $svcs) { if (Disable-Svc $sv '4') { $ns++ } }
            if ($svcs.Count) { Log "  $ns hizmet devre dışı bırakıldı" 'ok' }
            foreach ($op in $persOps) { Set-RegOp $op }
            if ($persOps.Count) { Log "  Kişiselleştirme ayarları yazıldı ($($persOps.Count) değer)" 'ok' }
            $no = 0
            foreach ($so in $svcOver) {
                $st = switch ($so.Start) { 'Otomatik' { '2' } 'Otomatik (gecikmeli)' { '2' } 'El ile' { '3' } 'Devre dışı' { '4' } default { '' } }
                if (-not $st) { continue }
                if (Disable-Svc $so.Name $st) {
                    $no++
                    $dl = if ($so.Start -eq 'Otomatik (gecikmeli)') { '1' } else { '0' }
                    [void](Invoke-Tool 'reg.exe' "add $(Q "HKLM\AIO_SYS\ControlSet001\Services\$($so.Name)") /v DelayedAutostart /t REG_DWORD /d $dl /f" -AllowFail -Quiet)
                }
            }
            if ($svcOver.Count) { Log "  Hizmet başlangıç türleri: $no / $($svcOver.Count) uygulandı (diğerleri bu sürümde yok)" 'ok' }
            $ri = 0
            foreach ($rf in $regFiles) {
                $ri++
                $raw = [IO.File]::ReadAllText($rf.Path, [Text.Encoding]::Default)
                $cv = Convert-RegForOffline $raw
                if ($cv.Dropped.Count) { Log "  $([IO.Path]::GetFileName($rf.Path)): desteklenmeyen $($cv.Dropped.Count) anahtar atlandı (ör. $($cv.Dropped[0]))" 'warn' }
                if (-not $cv.Kept) { continue }
                $tmpReg = Join-Path $work "aio_reg_$ri.reg"
                $enc = if ($cv.Text -match '^\s*REGEDIT4') { [Text.Encoding]::Default } else { [Text.Encoding]::Unicode }
                [IO.File]::WriteAllText($tmpReg, $cv.Text, $enc)
                $c = Invoke-Tool 'reg.exe' "import $(Q $tmpReg)" -AllowFail -Quiet
                Remove-Item -LiteralPath $tmpReg -Force -ErrorAction SilentlyContinue
                if ($c -eq 0) { Log "  .reg işlendi: $([IO.Path]::GetFileName($rf.Path)) ($($cv.Kept) anahtar)" 'ok' } else { Log "  .reg işlenemedi: $([IO.Path]::GetFileName($rf.Path)) (kod $c)" 'warn' }
            }
        } finally { Dismount-Hives }
    }
    # WinRE
    if ($img.RemoveWinRE) {
        $re = Join-Path $mountDir 'Windows\System32\Recovery\winre.wim'
        if (Test-Path -LiteralPath $re) {
            (Get-Item -LiteralPath $re -Force).Attributes = 'Normal'
            Remove-Item -LiteralPath $re -Force
            Log '  WinRE kaldırıldı' 'ok'
        }
    }
    # Bileşen deposu temizliği (8.1+)
    if ($img.CleanupImage -and $fam -in 'Windows 8.1', 'Windows 10', 'Windows 11') {
        Log '  Bileşen deposu temizleniyor (uzun sürebilir)'
        $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Cleanup-Image /StartComponentCleanup /ResetBase" -AllowFail
        if ($c -ne 0) { Log "  Temizlik tamamlanamadı (kod $c), devam ediliyor" 'warn' }
    }
}
# --- kurulum ortamları (temel boot.wim + her ek kurulum dili için boot_<dil>.wim)
$extras = @($a.SetupLangs)
$multi = $extras.Count -gt 0
# Duvar kâğıdı yanıt dosyasında da belirtilir (ilk oturumdaki tema uygulaması kayıt değerini ezmesin)
$wpTarget = if ($Pers.Wallpaper) { 'C:\ProgramData\AIO\wallpaper' + [IO.Path]::GetExtension($Pers.Wallpaper).ToLower() } else { '' }
$bootPlan = New-Object System.Collections.ArrayList
$allBoots = @(@{ File = (Join-Path $sources 'boot.wim'); Family = $a.BaseFamily; Arch = $a.BaseArch; Lang = $a.BaseLang }) +
            @($extras | ForEach-Object { @{ File = (Join-Path $sources "boot_$($_.Lang).wim"); Family = $_.Family; Arch = $_.Arch; Lang = $_.Lang } })
foreach ($b in $allBoots) {
    $drv = @($a.Drivers | Where-Object { ($a.DriversBoot -or $_.Auto) -and (Match-Target $_ $b.Family $b.Arch) })
    $byp = $a.BypassW11 -and $b.Family -eq 'Windows 11'
    $uaLang = $multi -and $a.SetupUnattend -and $b.Lang
    $una = $uaLang -or [bool]$a.Unattend -or [bool]$wpTarget
    if ($drv.Count -or $byp -or $una) { [void]$bootPlan.Add(@{ B = $b; Drivers = $drv; Bypass = $byp; Unattend = $una; UaLang = $uaLang }) }
}
# Kurulumda dil seçimi: dil paketi eklenen imajlardan lang.ini üretilir, kurulum ortamlarına da kopyalanır
$langChoice = [bool]$a.LangChoice -and @($service | Where-Object { @($_.Langs | Where-Object { -not $_.Fod }).Count }).Count -gt 0
if ($langChoice) {
    foreach ($b in $allBoots) {
        $ex = $bootPlan | Where-Object { $_.B.File -eq $b.File } | Select-Object -First 1
        if ($ex) { $ex.LangIni = $true } else { [void]$bootPlan.Add(@{ B = $b; Drivers = @(); Bypass = $false; Unattend = $false; UaLang = $false; LangIni = $true }) }
    }
}
$doBoot = $bootPlan.Count -gt 0
$script:LangIni = $null   # birleştirilmiş lang.ini (bölüm → dil → değer)
function Read-LangIni([string]$path) {
    $d = New-Object System.Collections.Specialized.OrderedDictionary ([StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-Path -LiteralPath $path)) { return ,$d }
    $sec = $null
    foreach ($ln in [IO.File]::ReadAllLines($path)) {
        $t = $ln.Trim()
        if ($t -match '^\[(.+)\]$') {
            $sec = $matches[1]
            if (-not $d.Contains($sec)) { $d[$sec] = New-Object System.Collections.Specialized.OrderedDictionary ([StringComparer]::OrdinalIgnoreCase) }
            continue
        }
        if ($sec -and $t -match '^([^=;]+?)\s*=\s*(.*)$' -and -not $d[$sec].Contains($matches[1])) { $d[$sec][$matches[1]] = $matches[2] }
    }
    return ,$d
}
function Update-LangIni($e) {
    $ini = Join-Path $sources 'lang.ini'
    if ($null -eq $script:LangIni) { $script:LangIni = Read-LangIni $ini }
    $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Gen-LangINI /Distribution:$(Q $media)" -AllowFail
    if ($c -ne 0) { Log "  lang.ini oluşturulamadı (kod $c); bu imajın dilleri kurulum listesine eklenmedi" 'warn'; return }
    $new = Read-LangIni $ini
    foreach ($sec in $new.Keys) {
        if (-not $script:LangIni.Contains($sec)) { $script:LangIni[$sec] = New-Object System.Collections.Specialized.OrderedDictionary ([StringComparer]::OrdinalIgnoreCase) }
        foreach ($k in $new[$sec].Keys) { if (-not $script:LangIni[$sec].Contains($k)) { $script:LangIni[$sec][$k] = $new[$sec][$k] } }
    }
    # Birleşik dosya yazılır: tüm imajların dilleri "Yüklenecek dil" listesinde görünür
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($sec in $script:LangIni.Keys) {
        $out.Add("[$sec]")
        foreach ($k in $script:LangIni[$sec].Keys) { $out.Add("$k = $($script:LangIni[$sec][$k])") }
        $out.Add('')
    }
    [IO.File]::WriteAllLines($ini, [string[]]$out, [Text.Encoding]::Unicode)
    $avail = $script:LangIni['Available UI Languages']
    Log "  Kurulumda seçilebilecek diller: $(if ($avail) { @($avail.Keys) -join ', ' } else { '?' })" 'ok'
}

$total = 3 + $count + $service.Count + [int]$multi * 2 + [int]$doBoot + [int]($a.Compression -eq 'esd') + [int](-not $a.FolderOnly) + [int]$hasAuto + [int]$doRebuild + [int]($defIdx.Count -gt 0)
function Mount-Wim([string]$file, [int]$index) {
    [void](Invoke-Tool $Dism "/Mount-Image /ImageFile:$(Q $file) /Index:$index /MountDir:$(Q $mountDir)")
    $state.Mounted = $true
}
function Dismount-Wim([switch]$Discard) {
    $mode = if ($Discard) { '/Discard' } else { '/Commit' }
    [void](Invoke-Tool $Dism "/Unmount-Image /MountDir:$(Q $mountDir) $mode" -Force:$Discard -AllowFail:$Discard)
    $state.Mounted = $false
}
function Add-Drivers($list) {
    foreach ($d in $list) {
        $extra = if ($a.ForceUnsigned) { ' /ForceUnsigned' } else { '' }
        $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Add-Driver /Driver:$(Q $d.Path) /Recurse$extra" -AllowFail
        if ($c -ne 0) { Log "  Bazı sürücüler eklenemedi (bu sürüme uygun olmayabilir), devam ediliyor. Kod: $c" 'warn' }
        else { Log "  Sürücüler eklendi: $($d.Path)" 'ok' }
    }
}

try {
    # 1 ---------------------------------------------------------------
    Step 'Çalışma klasörü hazırlanıyor'
    $stale = Get-WindowsImage -Mounted -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $mountDir }
    if ($stale) { Log 'Önceki işlemden kalan bağlı imaj temizleniyor' 'warn'; [void](Invoke-Tool $Dism "/Unmount-Image /MountDir:$(Q $mountDir) /Discard" -AllowFail) }
    foreach ($p in @($media, $mountDir, $tmpWim)) {
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
    }
    New-Item -ItemType Directory -Path $media, $mountDir -Force | Out-Null
    # Not: sürümler hashtable olarak gelir; Measure-Object -Property hashtable anahtarlarını görmez (hata verir)
    $sizeSum = [long]0; foreach ($e in $a.Editions) { $sizeSum += [long]$e.Size }
    $need = [long]($sizeSum * 0.5) + 6GB
    $free = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($work))).AvailableFreeSpace
    Log ("Boş alan: {0:N1} GB · tahmini gereken: ~{1:N1} GB" -f ($free / 1GB), ($need / 1GB))
    if ($free -lt $need) { Log 'Uyarı: Boş alan yetersiz olabilir.' 'warn' }

    # 2 ---------------------------------------------------------------
    Step 'Kurulum dosyaları temel ISO''dan kopyalanıyor'
    $root = Mount-Iso $a.BaseIso
    $src = $root.TrimEnd('\') + '\.'
    $rc = Invoke-Tool (Join-Path $env:SystemRoot 'System32\robocopy.exe') "$(Q $src) $(Q $media) /E /XF install.wim install.esd install*.swm /R:1 /W:1 /NP /NFL /NDL /NJH /NJS" -AllowFail
    if ($rc -ge 8) { throw "Dosya kopyalama başarısız (robocopy kodu $rc)." }
    Get-ChildItem -LiteralPath $media -Recurse -Force -File | Where-Object { $_.IsReadOnly } | ForEach-Object { $_.IsReadOnly = $false }

    if ($multi) {
        Step 'Ek kurulum dillerinin kurulum ortamları kopyalanıyor'
        foreach ($x in $extras) {
            Test-Cancel
            $r = Mount-Iso $x.IsoPath
            $srcBoot = Join-Path $r 'sources\boot.wim'
            if (-not (Test-Path -LiteralPath $srcBoot)) { throw "boot.wim bulunamadı: $($x.IsoPath)" }
            $dst = Join-Path $sources "boot_$($x.Lang).wim"
            Copy-Item -LiteralPath $srcBoot -Destination $dst -Force
            (Get-Item -LiteralPath $dst).IsReadOnly = $false
            Log "  $($x.Title)  →  sources\boot_$($x.Lang).wim" 'ok'
        }
    }

    # 3 ---------------------------------------------------------------
    $n = 0
    foreach ($e in $a.Editions) {
        $n++
        Step "İmaj aktarılıyor ($n/$count): $($e.Name)"
        $r = Mount-Iso $e.IsoPath
        $srcImg = Join-Path $r $e.ImageRel
        $name = ($e.Name -replace '"', '').Trim()
        $swm = ''
        if ($srcImg -like '*.swm') { $swm = ' /SWMFile:' + (Q (Join-Path (Split-Path $srcImg) (([IO.Path]::GetFileNameWithoutExtension($srcImg)) + '*.swm'))) }
        [void](Invoke-Tool $Dism "/Export-Image /SourceImageFile:$(Q $srcImg)$swm /SourceIndex:$($e.Index) /DestinationImageFile:$(Q $tmpWim) /Compress:max /DestinationName:`"$name`"")
    }
    Dismount-AllIsos

    # 4 ---------------------------------------------------------------
    foreach ($s in $service) {
        Step "İmaj düzenleniyor [$($s.Index)/$count]: $($s.E.Name)"
        Mount-Wim $tmpWim $s.Index
        Invoke-EditionChange $s.E
        Invoke-FeatureOn $s.E
        foreach ($pk in $s.Packages) {
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Add-Package /PackagePath:$(Q $pk.Path)" -AllowFail
            if ($c -eq 0 -or $c -eq 3010) { Log "  Güncelleme eklendi: $([IO.Path]::GetFileName($pk.Path))" 'ok' }
            else { Log "  Güncelleme eklenemedi (kod $c): $([IO.Path]::GetFileName($pk.Path))" 'warn' }
        }
        if ($s.Drivers.Count) { Add-Drivers $s.Drivers }
        $langAdded = $false
        foreach ($l in $s.Langs) {
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Add-Package /PackagePath:$(Q $l.Path)" -AllowFail
            if ($c -ne 0 -and $c -ne 3010 -and $l.Path -like '*.esd') {
                # UUP .esd dil paketi: DISM doğrudan alamazsa klasöre açılıp klasörden eklenir
                Log '  .esd paket klasöre açılıp tekrar deneniyor' 'warn'
                $xd = Join-Path $work 'lp_expand'
                if (Test-Path -LiteralPath $xd) { Remove-Item -LiteralPath $xd -Recurse -Force }
                New-Item -ItemType Directory -Path $xd -Force | Out-Null
                $c = Invoke-Tool $Dism "/Apply-Image /ImageFile:$(Q $l.Path) /Index:1 /ApplyDir:$(Q $xd)" -AllowFail -Quiet
                if ($c -eq 0) { $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Add-Package /PackagePath:$(Q $xd)" -AllowFail }
                Remove-Item -LiteralPath $xd -Recurse -Force -ErrorAction SilentlyContinue
            }
            if ($c -eq 0 -or $c -eq 3010) { if (-not $l.Fod) { $langAdded = $true }; Log "  Paket eklendi: $([IO.Path]::GetFileName($l.Path))" 'ok' }
            else { Log "  Paket eklenemedi (build/mimari uyumsuz olabilir): $([IO.Path]::GetFileName($l.Path))" 'warn' }
        }
        if ($s.Fod) {
            $fl = @(@($s.Langs | ForEach-Object { $_.Lang }) + @($a.DefaultLang) | Where-Object { $_ -and $_ -ne '?' } | ForEach-Object { $_.ToLower() } | Select-Object -Unique)
            if ($fl.Count) { Invoke-LangFeatures $s.E $fl }
        }
        if ($langAdded -and $a.DefaultLang) {
            $c = Invoke-Tool $Dism "/Image:$(Q $mountDir) /Set-AllIntl:$($a.DefaultLang)" -AllowFail
            if ($c -eq 0) { Log "  Varsayılan dil: $($a.DefaultLang)" 'ok' } else { Log '  Varsayılan dil ayarlanamadı' 'warn' }
        }
        if ($langAdded -and $langChoice) { Update-LangIni $s.E }
        if ($langAdded -and $s.E.Family -match '10|11') {
            Log '  Not: Windows 10/11''de dil paketinden sonra son toplu güncellemeyi yeniden uygulamak önerilir.' 'warn'
        }
        if ($s.E.Image.Any -or $s.Personal) { Invoke-ImageCustomize $s.E $s.Personal }
        Dismount-Wim
    }
    Dismount-AllIsos

    if ($defIdx.Count) {
        Step 'Microsoft Defender güncellemesi imajlara uygulanıyor'
        $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        foreach ($di in $defIdx) {
            $wd = Join-Path $work "defender_$di"
            if (Test-Path -LiteralPath $wd) { Remove-Item -LiteralPath $wd -Recurse -Force }
            $Sync.Queue.Enqueue(@{ Type = 'subtext'; Text = "İmaj $di / $count" })
            $c = Invoke-Tool $psExe "-NoProfile -ExecutionPolicy Bypass -File $(Q $defKit.Script) -WorkingDirectory $(Q $wd) -Action AddUpdate -ImagePath $(Q $tmpWim) -ImageIndex $di -Package $(Q $defKit.Cab)" -AllowFail
            if ($c -eq 0) { Log "  [$di] Defender güncellendi" 'ok' } else { Log "  [$di] Defender güncellemesi uygulanamadı (kod $c); imaj olduğu gibi bırakıldı" 'warn' }
            Remove-Item -LiteralPath $wd -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if ($doRebuild) {
        Step 'install.wim yeniden oluşturuluyor (boşa çıkan alan geri kazanılıyor)'
        $tmp2 = Join-Path $work 'install_rebuild.wim'
        if (Test-Path -LiteralPath $tmp2) { Remove-Item -LiteralPath $tmp2 -Force }
        for ($i = 1; $i -le $count; $i++) {
            $Sync.Queue.Enqueue(@{ Type = 'subtext'; Text = "İmaj $i / $count" })
            [void](Invoke-Tool $Dism "/Export-Image /SourceImageFile:$(Q $tmpWim) /SourceIndex:$i /DestinationImageFile:$(Q $tmp2) /Compress:max")
        }
        $before = (Get-Item -LiteralPath $tmpWim).Length; $after = (Get-Item -LiteralPath $tmp2).Length
        Remove-Item -LiteralPath $tmpWim -Force
        Move-Item -LiteralPath $tmp2 -Destination $tmpWim
        Log ("  {0:N2} GB → {1:N2} GB" -f ($before / 1GB), ($after / 1GB)) 'ok'
    }

    # 5 ---------------------------------------------------------------
    if ($doBoot) {
        Step 'Kurulum ortamları (boot.wim) düzenleniyor'
        foreach ($p in $bootPlan) {
            $bootWim = $p.B.File
            $bootCount = @(Get-WindowsImage -ImagePath $bootWim).Count
            $targets = if ($p.Drivers.Count) { 1..$bootCount } else { @($bootCount) }
            foreach ($bi in $targets) {
                Log "  $([IO.Path]::GetFileName($bootWim)) [$bi/$bootCount] · $($p.B.Family) · $($p.B.Lang)"
                Mount-Wim $bootWim $bi
                if ($p.Drivers.Count) { Add-Drivers $p.Drivers }
                if ($bi -eq $bootCount -and $p.LangIni -and $null -ne $script:LangIni) {
                    $bs = Join-Path $mountDir 'sources'
                    if (Test-Path -LiteralPath $bs) {
                        Copy-Item -LiteralPath (Join-Path $sources 'lang.ini') -Destination (Join-Path $bs 'lang.ini') -Force
                        Log '  lang.ini kurulum ortamına kopyalandı (kurulumda dil seçimi)' 'ok'
                    }
                }
                if ($bi -eq $bootCount -and ($p.Bypass -or $p.Unattend)) {
                    $hive = Join-Path $mountDir 'Windows\System32\config\SYSTEM'
                    [void](Invoke-Tool 'reg.exe' "load HKLM\AIO_SYS $(Q $hive)"); $state.Hive = $true
                    if ($p.Bypass) {
                        foreach ($v in 'BypassTPMCheck', 'BypassSecureBootCheck', 'BypassRAMCheck', 'BypassCPUCheck', 'BypassStorageCheck') {
                            [void](Invoke-Tool 'reg.exe' "add HKLM\AIO_SYS\Setup\LabConfig /v $v /t REG_DWORD /d 1 /f")
                        }
                        Log '  Windows 11 donanım kontrolü atlama anahtarları eklendi' 'ok'
                    }
                    if ($p.Unattend) {
                        # Kuruluma özel yanıt dosyası (katılımsız ayarlar + seçilen kurulum dili)
                        $xml = New-UnattendXml @{ Lang = $(if ($p.UaLang) { $p.B.Lang } else { '' }); Arch = $p.B.Arch; Win7 = $hasWin7; Opt = $a.Unattend; Wallpaper = $wpTarget }
                        $dir = Join-Path $mountDir 'AIO'
                        New-Item -ItemType Directory -Path $dir -Force | Out-Null
                        [IO.File]::WriteAllText((Join-Path $dir 'unattend.xml'), $xml, (New-Object Text.UTF8Encoding $false))
                        [void](Invoke-Tool 'reg.exe' 'add HKLM\AIO_SYS\Setup /v UnattendFile /t REG_SZ /d X:\AIO\unattend.xml /f')
                        Log "  Yanıt dosyası eklendi$(if ($p.UaLang) { ' · dil: ' + $p.B.Lang })$(if ($a.Unattend) { ' · katılımsız ayarlar' })" 'ok'
                    }
                    [GC]::Collect(); Start-Sleep -Seconds 1
                    [void](Invoke-Tool 'reg.exe' 'unload HKLM\AIO_SYS'); $state.Hive = $false
                }
                Dismount-Wim
            }
        }
    }

    if ($multi) {
        Step 'Önyükleme dil menüsü oluşturuluyor (BCD)'
        $ramOpt = '{7619dcc8-fafe-11d9-b411-000476eba25f}'
        $bcdedit = Join-Path $env:SystemRoot 'System32\bcdedit.exe'
        $stores = @((Join-Path $media 'boot\bcd'), (Join-Path $media 'efi\microsoft\boot\bcd')) | Where-Object { Test-Path -LiteralPath $_ }
        if (-not $stores) { throw 'Kurulum ortamında BCD dosyası bulunamadı; dil menüsü oluşturulamıyor.' }
        foreach ($st in $stores) {
            $isEfi = $st -like '*\efi\*'
            Log "  $(if ($isEfi) { 'UEFI' } else { 'BIOS' }) menüsü: $($st.Substring($media.Length))"
            [void](Invoke-Tool $bcdedit "/store $(Q $st) /set {default} description `"$($a.BaseTitle)`"")
            foreach ($x in $extras) {
                [void](Invoke-Tool $bcdedit "/store $(Q $st) /copy {default} /d `"$($x.Title)`"")
                $m = [regex]::Match($script:ToolOut.ToString(), '\{[0-9a-fA-F\-]{36}\}')
                if (-not $m.Success) { throw 'bcdedit yeni girdi kimliği döndürmedi.' }
                $g = $m.Value
                $dev = "ramdisk=[boot]\sources\boot_$($x.Lang).wim,$ramOpt"
                [void](Invoke-Tool $bcdedit "/store $(Q $st) /set $g device $dev")
                [void](Invoke-Tool $bcdedit "/store $(Q $st) /set $g osdevice $dev")
                [void](Invoke-Tool $bcdedit "/store $(Q $st) /displayorder $g /addlast")
            }
            [void](Invoke-Tool $bcdedit "/store $(Q $st) /timeout 30")
            [void](Invoke-Tool $bcdedit "/store $(Q $st) /set {bootmgr} displaybootmenu yes" -AllowFail)
        }
        Log "  Menü: $($a.BaseTitle) + $($extras.Count) dil daha (30 sn bekleme)" 'ok'
    }

    # 6 ---------------------------------------------------------------
    if ($a.Compression -eq 'esd') {
        Step 'ESD formatına sıkıştırılıyor (uzun sürebilir)'
        $esd = Join-Path $sources 'install.esd'
        for ($i = 1; $i -le $count; $i++) {
            $Sync.Queue.Enqueue(@{ Type = 'subtext'; Text = "İmaj $i / $count sıkıştırılıyor" })
            [void](Invoke-Tool $Dism "/Export-Image /SourceImageFile:$(Q $tmpWim) /SourceIndex:$i /DestinationImageFile:$(Q $esd) /Compress:recovery")
        }
        Remove-Item -LiteralPath $tmpWim -Force
    }

    Step 'Kurulum ortamı tamamlanıyor'
    if ($a.Compression -ne 'esd') {
        $wim = Join-Path $sources 'install.wim'
        Move-Item -LiteralPath $tmpWim -Destination $wim -Force
        $size = (Get-Item -LiteralPath $wim).Length
        Log ("install.wim boyutu: {0:N2} GB" -f ($size / 1GB))
        if ($size -ge 4GB) {
            if ($a.Split) {
                [void](Invoke-Tool $Dism "/Split-Image /ImageFile:$(Q $wim) /SWMFile:$(Q (Join-Path $sources 'install.swm')) /FileSize:3800")
                Remove-Item -LiteralPath $wim -Force
                Log 'install.wim, install*.swm parçalarına bölündü' 'ok'
            } else {
                Log 'install.wim 4 GB''tan büyük: FAT32 USB''ye yazmak için Rufus kullan veya bölme seçeneğini aç.' 'warn'
            }
        }
    }
    if ($a.RemoveEi) {
        foreach ($f in 'ei.cfg', 'pid.txt') {
            $fp = Join-Path $sources $f
            if (Test-Path -LiteralPath $fp) { Remove-Item -LiteralPath $fp -Force; Log "  $f kaldırıldı" 'ok' }
        }
    }
    # Kurulum sonrası çalıştırılacaklar: $OEM$\$1\AIOSetup → C:\AIOSetup, SetupComplete.cmd
    $postFiles = New-PostSetupFiles $a
    if ($postFiles) {
        $oem = Join-Path $sources '$OEM$'
        $pdst = Join-Path $oem '$1\AIOSetup'
        $pscr = Join-Path $oem '$$\Setup\Scripts'
        New-Item -ItemType Directory -Path $pdst, $pscr -Force | Out-Null
        foreach ($cp in $postFiles.Copy) { Copy-Item -LiteralPath $cp.From -Destination (Join-Path $pdst $cp.Name) -Force }
        if ($postFiles.Wifi) { [IO.File]::WriteAllText((Join-Path $pdst 'wifi.xml'), $postFiles.Wifi, (New-Object Text.UTF8Encoding $false)) }
        if ($postFiles.FirstLogon) { [IO.File]::WriteAllLines((Join-Path $pdst 'FirstLogon.cmd'), [string[]]$postFiles.FirstLogon, [Text.Encoding]::ASCII) }
        $sc = Join-Path $pscr 'SetupComplete.cmd'
        if (Test-Path -LiteralPath $sc) { Log '  Mevcut SetupComplete.cmd değiştirildi' 'warn' }
        [IO.File]::WriteAllLines($sc, [string[]]$postFiles.Setup, [Text.Encoding]::ASCII)
        Log "  Kurulum sonrası: $($postFiles.Copy.Count) dosya$(if ($postFiles.Wifi) { ' · Wi-Fi profili' })$(if ($postFiles.FirstLogon) { ' · ilk oturum betiği' }) · SetupComplete.cmd hazır" 'ok'
    }

    # 7 ---------------------------------------------------------------
    if (-not $a.FolderOnly) {
        Step 'ISO dosyası oluşturuluyor'
        $etfs = Join-Path $media 'boot\etfsboot.com'
        $efi = Join-Path $media 'efi\microsoft\boot\efisys.bin'
        # Kurulum ortamında yoksa programın yanındaki tools\ klasöründen (ADK) al
        if (-not (Test-Path -LiteralPath $etfs) -and (Test-Path -LiteralPath (Join-Path $a.ToolsDir 'etfsboot.com'))) {
            $etfs = Join-Path $a.ToolsDir 'etfsboot.com'; Log '  etfsboot.com tools klasöründen kullanıldı' 'warn'
        }
        if (-not (Test-Path -LiteralPath $efi) -and (Test-Path -LiteralPath (Join-Path $media 'efi')) -and
            (Test-Path -LiteralPath (Join-Path $a.ToolsDir 'efisys.bin'))) {
            $efi = Join-Path $a.ToolsDir 'efisys.bin'; Log '  efisys.bin tools klasöründen kullanıldı (UEFI önyükleme)' 'warn'
        }
        if ((Test-Path -LiteralPath $etfs) -and (Test-Path -LiteralPath $efi)) {
            $boot = "-bootdata:2#p0,e,b$(Q $etfs)#pEF,e,b$(Q $efi)"
        } elseif (Test-Path -LiteralPath $etfs) {
            $boot = "-b$(Q $etfs)"
            Log 'UEFI önyükleme dosyası (efisys.bin) yok: ISO yalnızca BIOS/Legacy modda açılır.' 'warn'
        } else {
            $boot = ''
            Log 'Önyükleme dosyası bulunamadı: ISO önyüklenebilir olmayacak.' 'warn'
        }
        $outDir = Split-Path -Parent $a.OutIso
        if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
        if (Test-Path -LiteralPath $a.OutIso) { Remove-Item -LiteralPath $a.OutIso -Force }
        [void](Invoke-Tool $a.Oscdimg "-m -o -u2 -udfver102 -h -l$($a.Label) $boot $(Q $media) $(Q $a.OutIso)")
        $isoSize = (Get-Item -LiteralPath $a.OutIso).Length
        Log ("✔ ISO hazır: {0}  ({1:N2} GB)" -f $a.OutIso, ($isoSize / 1GB)) 'ok'
        $Sync.Result = @{ Output = $a.OutIso }
    } else {
        Log "✔ Kurulum klasörü hazır: $media" 'ok'
        $Sync.Result = @{ Output = $media }
    }
    $state.Ok = $true
}
finally {
    if (@($state.Hives).Count) { Dismount-Hives }
    if ($state.Hive) { [void](Invoke-Tool 'reg.exe' 'unload HKLM\AIO_SYS' -AllowFail -Force) }
    $tmp2 = Join-Path $work 'install_rebuild.wim'
    if (Test-Path -LiteralPath $tmp2) { Remove-Item -LiteralPath $tmp2 -Force -ErrorAction SilentlyContinue }
    if ($state.Mounted) { Log 'Bağlı imaj atılıyor (discard)' 'warn'; Dismount-Wim -Discard }
    Dismount-AllIsos
    if ($a.Cleanup -or -not $state.Ok) {
        foreach ($p in @($tmpWim, $mountDir)) {
            if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
    if ($a.Cleanup -and $state.Ok -and -not $a.FolderOnly -and (Test-Path -LiteralPath $media)) {
        Log 'Geçici dosyalar temizleniyor'
        Remove-Item -LiteralPath $media -Recurse -Force -ErrorAction SilentlyContinue
    }
}
'@

function Start-Worker([string]$body, [hashtable]$jobArgs, [scriptblock]$onDone) {
    $script:Sync.Cancel = $false
    $script:Sync.Result = $null
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'MTA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $script:Sync)
    $rs.SessionStateProxy.SetVariable('JobArgs', $jobArgs)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $code = $WorkerCommon + "`n`$__err = `$null`ntry {`n& {`n" + $body + "`n}`n} catch { `$__err = `$_.Exception.Message }`n" +
            "`$Sync.Queue.Enqueue(@{ Type = 'done'; Error = `$__err })"
    [void]$ps.AddScript($code)
    $script:Job = @{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); OnDone = $onDone }
}

function Update-Progress([double]$sub) {
    $t = [math]::Max(1, $script:StepTotal)
    $v = (([math]::Max(0, $script:StepNo - 1)) + ($sub / 100)) / $t * 100
    $v = [math]::Min(100, [math]::Max(0, $v))
    $ui.PbMain.Value = $v
    if ($script:IsoMode) { $ui["Pb$($script:IsoMode)"].Value = $v }
    $ui.TxtPercent.Text = ('{0:N0}%' -f $v)
}

# İndirme / yükleme çubukları. Value: 0-100 yüzde, -1 belirsiz, -2 yeni işlem (sıfırla)
function Set-SideBar([string]$k, [double]$v, $text) {
    $pb = $ui["Pb$k"]; $pt = $ui["Txt${k}Pct"]
    if ($v -eq -1) { $pb.IsIndeterminate = $true; $pt.Text = '…' }
    elseif ($v -eq -2) { $pb.IsIndeterminate = $false; $pb.Value = 0; $pt.Text = '0%' }
    else { $pb.IsIndeterminate = $false; $pb.Value = [math]::Min(100, [math]::Max(0, $v)); $pt.Text = ('{0:N0}%' -f $pb.Value) }
    if ($null -ne $text) { $ui["Txt$k"].Text = $text }
}
function Reset-SideBars {
    foreach ($k in 'Dl', 'Inst') { $ui["Pb$k"].IsIndeterminate = $false; $ui["Pb$k"].Value = 0; $ui["Txt${k}Pct"].Text = '—'; $ui["Txt$k"].Text = 'Bekleniyor' }
}

function Invoke-Queue {
    $msg = $null
    while ($script:Sync.Queue.TryDequeue([ref]$msg)) {
        switch ($msg.Type) {
            'log'     { Add-Log $msg.Text $msg.Level }
            'step'    { $script:StepNo = $msg.No; $script:StepTotal = $msg.Total
                        $ui.TxtStep.Text = "Adım $($msg.No) / $($msg.Total)  ·  $($msg.Text)"; $ui.TxtSub.Text = ''; Update-Progress 0 }
            'sub'     { Update-Progress $msg.Value; $ui.TxtSub.Text = ('Geçerli işlem: %{0:N1}' -f $msg.Value)
                        if (-not $msg.Dl) { Set-SideBar 'Inst' $msg.Value $null } }
            'dl'      { Set-SideBar 'Dl' $msg.Value $msg.Text }
            'inst'    { Set-SideBar 'Inst' $msg.Value $msg.Text }
            'subtext' { $ui.TxtSub.Text = $msg.Text }
            default { }
            'done'    {
                $job = $script:Job; $script:Job = $null
                try { $job.PS.EndInvoke($job.Handle) } catch { }
                try { $job.PS.Dispose(); $job.RS.Dispose() } catch { }
                try { & $job.OnDone $msg.Error }
                catch {
                    $script:BuildRunning = $false
                    try { Set-Busy $false } catch { }
                    Add-Log "Arayüz hatası: $($_.Exception.Message) (satır $($_.InvocationInfo.ScriptLineNumber))" 'err'
                    Show-Msg "Beklenmeyen bir hata oluştu:`n`n$($_.Exception.Message)" 'Error' | Out-Null
                }
            }
        }
    }
    if ($script:IsoMode) { $ui["Txt$($script:IsoMode)Status"].Text = $ui.TxtStep.Text + $(if ($ui.TxtSub.Text) { '   ·   ' + $ui.TxtSub.Text } else { '' }) }
    if ($script:BuildRunning -and $script:StartTime) {
        $el = (Get-Date) - $script:StartTime
        $ui.TxtElapsed.Text = 'Geçen süre ' + $el.ToString('hh\:mm\:ss')
    }
}

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(150)
$timer.Add_Tick({ Invoke-Queue })
$timer.Start()

# ============================================================ ISO ekleme
function Add-IsoPaths([string[]]$paths) {
    $known = @($script:Editions | ForEach-Object IsoPath | Select-Object -Unique)
    $new = @($paths | Where-Object { $_ -and ($_ -like '*.iso') -and ($known -notcontains $_) } | Select-Object -Unique)
    if (-not $new.Count) { return }
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    Set-Busy $true
    $ui.TxtSourceSummary.Text = "Taranıyor: $($new.Count) ISO…"
    # Not: GetNewClosure KULLANILMAZ; kapanış içinde $script: kapsamı kaybolur ve sonuçlar listeye düşmez.
    $script:ScanPaths = $new
    Start-Worker $ScanBody @{ Paths = $new } {
        param($err)
        $new = $script:ScanPaths
        Set-Busy $false
        if ($err) { Add-Log "Tarama hatası: $err" 'err' }
        $added = @()
        foreach ($r in @($script:Sync.Result)) {
            if (-not $r) { continue }
            $e = New-Object AIO.EditionItem
            $e.IsoPath = $r.IsoPath; $e.IsoName = [IO.Path]::GetFileName($r.IsoPath); $e.ImageRel = $r.ImageRel
            $e.Index = $r.Index; $e.Arch = $r.Arch; $e.Build = $r.Version; $e.Size = $r.Size
            $e.SizeText = Format-Size $r.Size; $e.EditionId = $r.EditionId; $e.Lang = $r.Lang
            $e.Family = Get-Family $r.Version
            $e.DisplayName = $r.Name
            $e.add_PropertyChanged({ Update-Empty })
            $script:Editions.Add($e)
            $added += $e
        }
        Update-IsoSources
        # Temel ISO'dan farklı mimarideki yeni sürümler işaretsiz başlar (aynı AIO'da karışamaz)
        $base = $ui.CmbBase.SelectedItem
        if ($base) {
            $off = @($added | Where-Object { $_.Arch -ne $base.Arch })
            foreach ($e in $off) { $e.Selected = $false }
            if ($off.Count) { Add-Log "$($off.Count) sürüm $($base.Arch) dışı olduğu için işaretsiz bırakıldı (temel ISO $($base.Arch))." 'warn' }
        }
        $failed = @($new | Where-Object { $p = $_; -not ($script:Editions | Where-Object { $_.IsoPath -eq $p }) })
        if ($failed.Count) {
            Show-Msg ("Şu ISO'lardan sürüm okunamadı (ayrıntılar Oluştur → Günlük):`n`n" + ($failed -join "`n")) 'Warning' | Out-Null
        }
    }
}

# ============================================================ Olay işleyicileri
$pageInfo = @(
    @{ T = "Kaynak ISO'lar"; S = 'Windows 7 · 8 · 8.1 · 10 · 11' },
    @{ T = 'Sürüm Ayarları'; S = 'Sürüme özel profil, yükseltme ve ürün anahtarı' },
    @{ T = 'Sürücüler';      S = 'install.wim ve boot.wim entegrasyonu' },
    @{ T = 'Diller';         S = 'Kurulum dilleri ve dil paketleri' },
    @{ T = 'Güncellemeler';  S = 'Toplu güncelleme ve paket entegrasyonu' },
    @{ T = 'Bileşenler';     S = 'Uygulamalar, Windows özellikleri, imaj temizliği' },
    @{ T = 'İnce Ayarlar';   S = 'Kayıt defteri ayarları, grup ilkeleri ve hizmetler' },
    @{ T = 'Kişiselleştirme'; S = 'Dosyalar, .reg, varsayılan uygulamalar, Başlat düzeni, OEM, duvar kâğıdı' },
    @{ T = 'Katılımsız Kurulum'; S = 'Yanıt dosyası ve kurulum sonrası komutlar' },
    @{ T = 'Ayarlar';        S = 'Kurulum ortamı, çıktı ve seçenekler' },
    @{ T = 'İndirmeler';     S = 'Resmi disk imajları, araçlar ve sürücüler' },
    @{ T = 'Oluştur';        S = 'Özet, ilerleme ve günlük' })
$navs = 'NavSources', 'NavEditions', 'NavDrivers', 'NavLangs', 'NavUpdates', 'NavComponents', 'NavTweaks', 'NavPersonal', 'NavUnattend', 'NavSettings', 'NavDownloads', 'NavBuild'
foreach ($n in $navs) {
    $ui[$n].Add_Checked({
        param($s, $e)
        $idx = [array]::IndexOf($navs, $s.Name)
        $ui.Pages.SelectedIndex = $idx
        $ui.PageTitle.Text = $pageInfo[$idx].T
        $ui.PageSub.Text = $pageInfo[$idx].S
        $ui.PageStep.Text = ('ADIM {0:D2} / {1:D2}' -f ($idx + 1), $navs.Count)
        if ($s.Name -eq 'NavBuild') { Update-Summary }
        if ($s.Name -eq 'NavEditions') { $script:EdView.Refresh(); Update-Empty }
        if ($s.Name -eq 'NavDownloads' -and -not $script:IsoCat -and -not $script:Job -and -not $Snapshot) { Start-IsoCatalog }
        if ($s.Name -eq 'NavUpdates') { Update-CatUpdEmpty; if (-not $Snapshot) { Start-CatUpdList -Auto } }
    })
}

$ui.BtnMin.Add_Click({ $window.WindowState = 'Minimized' })
$ui.CmbTheme.SelectedIndex = $(if ($Theme -eq 'Warm') { 1 } else { 0 })
$ui.CmbUiLang.SelectedIndex = $(if ($UiLang -eq 'tr') { 1 } else { 0 })
function Update-RestartBtn {
    $t = [string]$ui.CmbTheme.SelectedItem.Tag; $l = [string]$ui.CmbUiLang.SelectedItem.Tag
    $ui.BtnThemeRestart.Visibility = $(if ($t -ne $Theme -or $l -ne $UiLang) { 'Visible' } else { 'Collapsed' })
}
$ui.CmbTheme.Add_SelectionChanged({ Update-RestartBtn })
$ui.CmbUiLang.Add_SelectionChanged({ Update-RestartBtn })
$ui.BtnThemeRestart.Add_Click({
    $sel = [string]$ui.CmbTheme.SelectedItem.Tag; $lsel = [string]$ui.CmbUiLang.SelectedItem.Tag
    if ($script:Job -or $script:BuildRunning) { Show-Msg 'Bir işlem sürerken yeniden başlatılamaz. Tema bir sonraki açılışta uygulanır.' 'Information' | Out-Null }
    try { New-Item -Path $ThemeKey -Force | Out-Null; Set-ItemProperty -Path $ThemeKey -Name Theme -Value $sel; Set-ItemProperty -Path $ThemeKey -Name Lang -Value $lsel } catch { }
    if ($script:Job -or $script:BuildRunning) { return }
    $self = $ScriptPath
    $exe = if ($AppIcon -like '*.exe') { $AppIcon } else { $null }
    try {
        if ($exe -and (Test-Path -LiteralPath $exe)) { Start-Process -FilePath $exe }
        else { Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$self`"" }
        $window.Close()
    } catch { Show-Msg "Yeniden başlatılamadı. Tema bir sonraki açılışta uygulanır." 'Information' | Out-Null }
})
$ui.BtnMax.Add_Click({ $window.WindowState = $(if ($window.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }) })
$ui.BtnClose.Add_Click({ $window.Close() })
$window.Add_StateChanged({
    if ($window.WindowState -eq 'Maximized') { $ui.Root.Margin = 7; $ui.BtnMax.Content = [string][char]0xE923 }
    else { $ui.Root.Margin = 0; $ui.BtnMax.Content = [string][char]0xE922 }
})

# Tag'inde URL olan tüm düğmeler bağlantı açar
$window.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
    param($s, $e)
    $src = $e.OriginalSource
    if ($src -is [System.Windows.Controls.Button] -and (([string]$src.Tag) -like 'http*' -or ([string]$src.Tag) -like 'mailto:*')) {
        Start-Process ([string]$src.Tag)
    }
})

$ui.BtnAddIso.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'Windows ISO (*.iso)|*.iso'
    $dlg.Multiselect = $true
    $dlg.Title = 'Windows ISO dosyalarını seç'
    if ($dlg.ShowDialog($window)) { Add-IsoPaths $dlg.FileNames }
})

$ui.BtnRemoveIso.Add_Click({
    $paths = @($ui.GridEditions.SelectedItems | ForEach-Object IsoPath | Select-Object -Unique)
    if (-not $paths.Count) { Show-Msg 'Önce listeden kaldırmak istediğin ISO''ya ait bir satır seç.' | Out-Null; return }
    foreach ($e in @($script:Editions | Where-Object { $paths -contains $_.IsoPath })) { [void]$script:Editions.Remove($e) }
    Update-IsoSources
})
$ui.BtnSelAll.Add_Click({ foreach ($e in $script:Editions) { $e.Selected = $true } })
$ui.BtnSelNone.Add_Click({ foreach ($e in $script:Editions) { $e.Selected = $false } })
$ui.BtnUp.Add_Click({
    $it = $ui.GridEditions.SelectedItem; if (-not $it) { return }
    $i = $script:Editions.IndexOf($it); if ($i -gt 0) { $script:Editions.Move($i, $i - 1); $ui.GridEditions.SelectedItem = $it }
})
$ui.BtnDown.Add_Click({
    $it = $ui.GridEditions.SelectedItem; if (-not $it) { return }
    $i = $script:Editions.IndexOf($it); if ($i -lt $script:Editions.Count - 1) { $script:Editions.Move($i, $i + 1); $ui.GridEditions.SelectedItem = $it }
})

$ui.BtnAddDriver.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Sürücü klasörünü seç (.inf dosyaları içeren)'
    if ($dlg.ShowDialog() -eq 'OK') { Add-DriverFolder $dlg.SelectedPath }
})
$ui.BtnRemoveDriver.Add_Click({
    foreach ($d in @($ui.GridDrivers.SelectedItems)) { [void]$script:Drivers.Remove($d) }; Update-Empty
})
$ui.BtnAddLang.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'Dil / özellik paketi (*.cab)|*.cab'
    $dlg.Multiselect = $true
    $dlg.Title = 'Dil paketlerini seç'
    if ($dlg.ShowDialog($window)) { foreach ($f in $dlg.FileNames) { Add-LangPack $f } }
})
$ui.BtnAddUpdate.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'Windows güncellemesi (*.msu;*.cab)|*.msu;*.cab'
    $dlg.Multiselect = $true
    if ($dlg.ShowDialog($window)) { foreach ($f in $dlg.FileNames) { Add-UpdateFile $f } }
})
$ui.BtnRemoveUpdate.Add_Click({ foreach ($d in @($ui.GridUpdates.SelectedItems)) { [void]$script:Updates.Remove($d) }; Update-Empty })
$ui.BtnAddPost.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'Program veya betik (*.exe;*.msi;*.cmd;*.bat;*.ps1;*.reg)|*.exe;*.msi;*.cmd;*.bat;*.ps1;*.reg'
    $dlg.Multiselect = $true
    if ($dlg.ShowDialog($window)) { foreach ($f in $dlg.FileNames) { Add-PostFile $f } }
})
$ui.BtnRemovePost.Add_Click({ foreach ($d in @($ui.GridPost.SelectedItems)) { [void]$script:PostItems.Remove($d) }; Update-Empty })
$ui.BtnAppxRecommended.Add_Click({ foreach ($x in $AppxCatalog) { $ui["Opt_Appx_$($x.Id)"].IsChecked = [bool]$x.Rec } })
$ui.BtnAppxNone.Add_Click({ foreach ($x in $AppxCatalog) { $ui["Opt_Appx_$($x.Id)"].IsChecked = $false } })
$ui.BtnTweaksRecommended.Add_Click({
    foreach ($x in $TweakCatalog) { $ui["Opt_Tw_$($x.Id)"].IsChecked = [bool]$x.Rec }
    foreach ($x in $ServiceCatalog) { $ui["Opt_Svc_$($x.Id)"].IsChecked = [bool]$x.Rec }
})
$ui.BtnTweaksNone.Add_Click({
    foreach ($x in $TweakCatalog) { $ui["Opt_Tw_$($x.Id)"].IsChecked = $false }
    foreach ($x in $ServiceCatalog) { $ui["Opt_Svc_$($x.Id)"].IsChecked = $false }
})

# ---- Dosya seçme yardımcıları
function Select-File([string]$filter, [switch]$Multi) {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = $filter; $dlg.Multiselect = [bool]$Multi
    if ($dlg.ShowDialog($window)) { if ($Multi) { return $dlg.FileNames } else { return $dlg.FileName } }
    return $null
}
function Select-Folder([string]$desc) {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = $desc
    if ($dlg.ShowDialog() -eq 'OK') { return $dlg.SelectedPath }
    return $null
}
$browseMap = @{
    BtnBrowseAssoc = @('TxtAssoc', 'Uygulama ilişkilendirmeleri (*.xml)|*.xml')
    BtnBrowseLayoutXml = @('TxtLayoutXml', 'LayoutModification.xml (*.xml)|*.xml')
    BtnBrowseLayoutJson = @('TxtLayoutJson', 'LayoutModification.json (*.json)|*.json')
    BtnBrowseOemLogo = @('TxtOemLogo', 'Bitmap (*.bmp)|*.bmp')
    BtnBrowseWallpaper = @('TxtWallpaper', 'Resim (*.jpg;*.jpeg;*.png;*.bmp)|*.jpg;*.jpeg;*.png;*.bmp')
    BtnBrowseLock = @('TxtLockscreen', 'Resim (*.jpg;*.jpeg;*.png)|*.jpg;*.jpeg;*.png')
    BtnFodIso = @('TxtFodSrc', 'Languages and Optional Features ISO (*.iso)|*.iso')
}
foreach ($bn in $browseMap.Keys) {
    $ui[$bn].Add_Click({
        param($s, $e)
        $m = $browseMap[$s.Name]
        $f = Select-File $m[1]
        if ($f) { $ui[$m[0]].Text = $f }
    })
}
$ui.BtnFodDir.Add_Click({ $d = Select-Folder 'Dil özellikleri (FOD) klasörünü seç'; if ($d) { $ui.TxtFodSrc.Text = $d } })

# ---- Kişiselleştirme listeleri
function Add-CopyItem([string]$path, [string]$dest) {
    if ($script:CopyItems | Where-Object { $_.Path -eq $path }) { return }
    $it = New-Object AIO.PathItem; $it.Path = $path
    if (-not $dest) {
        $dest = if (Test-Path -LiteralPath $path -PathType Container) { 'C:\' + (Split-Path -Leaf $path) } else { 'C:\Users\Public\Desktop' }
    }
    $it.Info = $dest
    $script:CopyItems.Add($it); Update-Empty
}
function Add-RegItem([string]$path) {
    if ($script:RegItems | Where-Object { $_.Path -eq $path }) { return }
    $it = New-Object AIO.PathItem; $it.Path = $path
    $script:RegItems.Add($it); Update-Empty
}
$ui.BtnAddCopyFile.Add_Click({ foreach ($f in @(Select-File 'Tüm dosyalar (*.*)|*.*' -Multi)) { if ($f) { Add-CopyItem $f } } })
$ui.BtnAddCopyFolder.Add_Click({ $d = Select-Folder 'İmaja kopyalanacak klasörü seç'; if ($d) { Add-CopyItem $d } })
$ui.BtnRemoveCopy.Add_Click({ foreach ($d in @($ui.GridCopy.SelectedItems)) { [void]$script:CopyItems.Remove($d) }; Update-Empty })
$ui.BtnAddReg.Add_Click({ foreach ($f in @(Select-File 'Kayıt defteri dosyası (*.reg)|*.reg' -Multi)) { if ($f) { Add-RegItem $f } } })
$ui.BtnRemoveReg.Add_Click({ foreach ($d in @($ui.GridReg.SelectedItems)) { [void]$script:RegItems.Remove($d) }; Update-Empty })
$ui.BtnAddUser.Add_Click({
    $u = New-Object AIO.UserItem; $u.Name = 'Kullanici' + ($script:Users.Count + 1); $u.Group = 'Users'
    $script:Users.Add($u); Update-Empty
})
$ui.BtnRemoveUser.Add_Click({ foreach ($d in @($ui.GridUsers.SelectedItems)) { if ($d -is [AIO.UserItem]) { [void]$script:Users.Remove($d) } }; Update-Empty })

# ---- Bu bilgisayardan dışa aktarma (uygulama ilişkilendirmeleri, Başlat düzeni)
$ExportDir = Join-Path $env:ProgramData 'WindowsAIOBuilder\Exports'
$ui.BtnExportAssoc.Add_Click({
    try {
        New-Item -ItemType Directory -Path $ExportDir -Force | Out-Null
        $f = Join-Path $ExportDir ('AppAssociations_' + (Get-Date -Format 'yyyyMMdd_HHmm') + '.xml')
        $p = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\dism.exe') -ArgumentList '/Online', "/Export-DefaultAppAssociations:`"$f`"" -WindowStyle Hidden -Wait -PassThru
        if ($p.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $f)) { throw "DISM çıkış kodu $($p.ExitCode) (yönetici yetkisi gerekir)" }
        $ui.TxtAssoc.Text = $f
        Show-Msg "Bu bilgisayarın varsayılan uygulamaları dışa aktarıldı:`n$f" | Out-Null
    } catch { Show-Msg "Dışa aktarılamadı: $($_.Exception.Message)" 'Error' | Out-Null }
})
$ui.BtnExportLayout.Add_Click({
    try {
        New-Item -ItemType Directory -Path $ExportDir -Force | Out-Null
        $isW11 = [Environment]::OSVersion.Version.Build -ge 22000
        $f = Join-Path $ExportDir ('StartLayout_' + (Get-Date -Format 'yyyyMMdd_HHmm') + $(if ($isW11) { '.json' } else { '.xml' }))
        Export-StartLayout -Path $f -ErrorAction Stop
        if ($isW11) { $ui.TxtLayoutJson.Text = $f } else { $ui.TxtLayoutXml.Text = $f }
        Show-Msg "Başlat düzeni dışa aktarıldı:`n$f" | Out-Null
    } catch { Show-Msg "Dışa aktarılamadı: $($_.Exception.Message)" 'Error' | Out-Null }
})

# ---- Ayar profilleri
$ui.BtnProfileSave.Add_Click({
    $n = $ui.TxtProfileName.Text.Trim()
    if (-not $n -or $n.StartsWith('(')) { Show-Msg 'Profile bir ad ver (parantezle başlayamaz).' 'Warning' | Out-Null; return }
    $script:Profiles[$n] = Get-OptState
    if (-not $script:ProfileNames.Contains($n)) { $script:ProfileNames.Add($n) }
    $ui.CmbProfiles.SelectedItem = $n
    Show-Msg "'$n' profili kaydedildi. Sürüm Ayarları listesinden sürümlere atayabilirsin." | Out-Null
})
$ui.BtnProfileLoad.Add_Click({
    $n = [string]$ui.CmbProfiles.SelectedItem
    if (-not $script:Profiles.ContainsKey($n)) { Show-Msg 'Listeden kaydedilmiş bir profil seç.' | Out-Null; return }
    Set-OptState $script:Profiles[$n]; $ui.TxtProfileName.Text = $n
    Show-Msg "'$n' profili Bileşenler ve İnce Ayarlar sayfalarına yüklendi." | Out-Null
})
$ui.BtnProfileDelete.Add_Click({
    $n = [string]$ui.CmbProfiles.SelectedItem
    if (-not $script:Profiles.ContainsKey($n)) { return }
    $script:Profiles.Remove($n); [void]$script:ProfileNames.Remove($n)
    foreach ($e in $script:Editions) { if ($e.Profile -eq $n) { $e.Profile = $ProfCurrent } }
})

# ---- Tüm hizmetler listesi
$ServicesBody = @'
if (-not ('AIOSvc.Native' -as [type])) {
    Add-Type -Namespace AIOSvc -Name Native -MemberDefinition '[DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] public static extern int SHLoadIndirectString(string src, System.Text.StringBuilder outBuf, int cch, IntPtr reserved);'
}
function Resolve-SvcName([string]$s) {
    if ($s -notlike '@*') { return $s }
    $sb = New-Object System.Text.StringBuilder 512
    if ([AIOSvc.Native]::SHLoadIndirectString([Environment]::ExpandEnvironmentVariables($s), $sb, 512, [IntPtr]::Zero) -eq 0) { return $sb.ToString() }
    return ''
}
function Read-Services([string]$root) {
    $list = New-Object System.Collections.ArrayList
    foreach ($k in @(Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue)) {
        $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
        if (-not $p -or $null -eq $p.Type -or $null -eq $p.Start) { continue }
        if (-not ([int]$p.Type -band 0x30)) { continue }   # yalnızca Win32 hizmetleri, çekirdek sürücüleri hariç
        $disp = Resolve-SvcName ([string]$p.DisplayName); if (-not $disp) { $disp = $k.PSChildName }
        [void]$list.Add(@{ Name = $k.PSChildName; Display = $disp; Start = [int]$p.Start; Delayed = ([int]$p.DelayedAutostart -eq 1) })
    }
    return ,@($list | Sort-Object { $_.Display })
}
$Sync.Queue.Enqueue(@{ Type = 'step'; No = 1; Total = 1; Text = 'Hizmet listesi okunuyor' })
if ($JobArgs.Local) {
    $Sync.Result = Read-Services 'Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services'
} else {
    $e = $JobArgs.Edition
    $work = $JobArgs.WorkDir
    $mnt = Join-Path (Get-MountRoot $work) 'svc_mount'; $hive = Join-Path $work 'svc_SYSTEM'; $tmpW = Join-Path $work 'svc_tmp.wim'
    $mounted = $false
    try {
        foreach ($x in $hive, $tmpW) { if (Test-Path -LiteralPath $x) { Remove-Item -LiteralPath $x -Force } }
        New-Item -ItemType Directory -Path $mnt -Force | Out-Null
        $r = Mount-Iso $e.IsoPath
        $src = Join-Path $r $e.ImageRel; $idx = $e.Index
        if ($src -notlike '*.wim') {
            # ESD/SWM doğrudan bağlanamaz: tek imaj geçici WIM'e aktarılır
            $swm = ''
            if ($src -like '*.swm') { $swm = ' /SWMFile:' + (Q (Join-Path (Split-Path $src) (([IO.Path]::GetFileNameWithoutExtension($src)) + '*.swm'))) }
            Log 'İmaj ESD/SWM: geçici WIM''e aktarılıyor (birkaç dakika)'
            [void](Invoke-Tool $Dism "/Export-Image /SourceImageFile:$(Q $src)$swm /SourceIndex:$idx /DestinationImageFile:$(Q $tmpW) /Compress:fast")
            $src = $tmpW; $idx = 1
        }
        [void](Invoke-Tool $Dism "/Mount-Image /ImageFile:$(Q $src) /Index:$idx /MountDir:$(Q $mnt) /ReadOnly")
        $mounted = $true
        Copy-Item -LiteralPath (Join-Path $mnt 'Windows\System32\config\SYSTEM') -Destination $hive -Force
    } finally {
        if ($mounted) { [void](Invoke-Tool $Dism "/Unmount-Image /MountDir:$(Q $mnt) /Discard" -AllowFail -Force) }
        Dismount-AllIsos
        if (Test-Path -LiteralPath $tmpW) { Remove-Item -LiteralPath $tmpW -Force -ErrorAction SilentlyContinue }
    }
    [void](Invoke-Tool 'reg.exe' "load HKLM\AIO_SVCREAD $(Q $hive)")
    try { $Sync.Result = Read-Services 'Registry::HKEY_LOCAL_MACHINE\AIO_SVCREAD\ControlSet001\Services' }
    finally {
        [GC]::Collect(); [GC]::WaitForPendingFinalizers(); Start-Sleep -Milliseconds 500
        [void](Invoke-Tool 'reg.exe' 'unload HKLM\AIO_SVCREAD' -AllowFail -Force)
        Remove-Item -LiteralPath $hive -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath $work -Filter 'svc_SYSTEM*' -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    }
}
Log "✔ $(@($Sync.Result).Count) hizmet okundu" 'ok'
'@
$StartNames = @{ 0 = 'Önyükleme'; 1 = 'Sistem'; 2 = 'Otomatik'; 3 = 'El ile'; 4 = 'Devre dışı' }
function Set-ServiceList($rows, [string]$source) {
    $prev = @{}; foreach ($s in $script:ServiceItems) { if ($s.NewStart -ne 'Değiştirme') { $prev[$s.Name] = $s.NewStart } }
    $script:ServiceItems.Clear()
    foreach ($r in @($rows)) {
        if (-not $r) { continue }
        $it = New-Object AIO.ServiceItem
        $it.Name = $r.Name; $it.Display = $r.Display
        $it.Original = $StartNames[[int]$r.Start]; if ($r.Start -eq 2 -and $r.Delayed) { $it.Original = 'Otomatik (gecikmeli)' }
        if ($prev.ContainsKey($r.Name)) { $it.NewStart = $prev[$r.Name]; $prev.Remove($r.Name) }
        $it.add_PropertyChanged({ Update-Empty })
        $script:ServiceItems.Add($it)
    }
    # Listede olmayan önceki değişiklikler korunur (ör. ön ayardan gelenler)
    foreach ($k in $prev.Keys) {
        $it = New-Object AIO.ServiceItem; $it.Name = $k; $it.Display = $k; $it.Original = '?'; $it.NewStart = $prev[$k]
        $it.add_PropertyChanged({ Update-Empty }); $script:ServiceItems.Add($it)
    }
    Update-Empty
    Add-Log "Hizmet listesi: $($script:ServiceItems.Count) hizmet ($source)" 'ok'
}
function Start-ServiceRead([hashtable]$jobArgs, [string]$source) {
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    $script:SvcSource = $source
    $script:StartTime = Get-Date; $script:BuildRunning = $true; $script:StepNo = 0; $script:StepTotal = 1
    Set-Busy $true; $ui.BtnCancel.IsEnabled = $false
    $ui.TxtSvcCount.Text = 'Okunuyor…'
    Start-Worker $ServicesBody $jobArgs {
        param($err)
        $script:BuildRunning = $false; Set-Busy $false
        if ($err) { Add-Log "✖ $err" 'err'; Update-Empty; Show-Msg "Hizmet listesi okunamadı:`n`n$err" 'Error' | Out-Null; return }
        Set-ServiceList $script:Sync.Result $script:SvcSource
    }
}
$ui.BtnSvcLocal.Add_Click({ Start-ServiceRead @{ Local = $true } 'bu bilgisayar' })
$ui.BtnSvcFromImage.Add_Click({
    $e = Get-Selected | Select-Object -First 1
    if (-not $e) { Show-Msg 'Önce Kaynak ISO''lar sayfasından bir sürüm seç.' | Out-Null; return }
    if (-not $isAdmin) { Show-Msg 'İmajı bağlamak için yönetici yetkisi gerekir.' 'Warning' | Out-Null; return }
    if ((Show-Msg "Hizmetler şu sürümden okunacak:`n$($e.DisplayName) ($($e.Family) $($e.Arch))`n`nİmaj salt okunur bağlanır, birkaç dakika sürebilir. Devam edilsin mi?" 'Question' 'YesNo') -ne 'Yes') { return }
    $wd = [IO.Path]::GetFullPath($ui.TxtWorkDir.Text)
    Start-ServiceRead @{ Local = $false; WorkDir = $wd; Edition = @{ IsoPath = $e.IsoPath; ImageRel = $e.ImageRel; Index = $e.Index } } $e.DisplayName
})
$ui.BtnSvcReset.Add_Click({ foreach ($s in $script:ServiceItems) { $s.NewStart = 'Değiştirme' }; Update-Empty })
$ui.TxtSvcFilter.Add_TextChanged({
    $q = $ui.TxtSvcFilter.Text.Trim()
    if ($q) { $script:SvcFilterText = $q; $script:SvcView.Filter = [Predicate[object]]{ param($o) $o.Name -like "*$($script:SvcFilterText)*" -or $o.Display -like "*$($script:SvcFilterText)*" } }
    else { $script:SvcView.Filter = $null }
})

# ---- Bu bilgisayarın sürücüleri (DISM /Online /Export-Driver)
$HostDriversBody = @'
$dest = $JobArgs.Dest
New-Item -ItemType Directory -Path $dest -Force | Out-Null
$Sync.Queue.Enqueue(@{ Type = 'step'; No = 1; Total = 1; Text = 'Bu bilgisayarın sürücüleri dışa aktarılıyor' })
[void](Invoke-Tool $Dism "/Online /Export-Driver /Destination:$(Q $dest)")
$n = @(Get-ChildItem -LiteralPath $dest -Filter *.inf -Recurse).Count
Log "✔ $n sürücü dışa aktarıldı: $dest" 'ok'
$Sync.Result = @{ Path = $dest; Count = $n }
'@
$ui.BtnHostDrivers.Add_Click({
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    $dest = Join-Path $env:ProgramData ('WindowsAIOBuilder\HostDrivers\' + $env:COMPUTERNAME + '_' + (Get-Date -Format 'yyyyMMdd_HHmm'))
    $script:StartTime = Get-Date; $script:BuildRunning = $true; $script:StepNo = 0; $script:StepTotal = 1
    Set-Busy $true; $ui.BtnCancel.IsEnabled = $false
    Add-Log 'Bu bilgisayarın üçüncü taraf sürücüleri dışa aktarılıyor' 'step'
    Start-Worker $HostDriversBody @{ Dest = $dest } {
        param($err)
        $script:BuildRunning = $false; Set-Busy $false
        if ($err) { Add-Log "✖ $err" 'err'; Show-Msg "Sürücüler dışa aktarılamadı:`n`n$err" 'Error' | Out-Null; return }
        $r = $script:Sync.Result
        if (-not $r.Count) { Show-Msg 'Bu bilgisayarda dışa aktarılacak üçüncü taraf sürücü bulunamadı.' | Out-Null; return }
        Add-DriverFolder $r.Path
        $it = $script:Drivers | Where-Object { $_.Path -eq $r.Path } | Select-Object -First 1
        if ($it) {
            $it.Target = if ([Environment]::OSVersion.Version.Build -ge 22000) { 'Windows 11' } else { 'Windows 10' }
            $it.ArchTarget = if ([Environment]::Is64BitOperatingSystem) { 'x64' } else { 'x86' }
        }
        $ui.PbMain.Value = 100; $ui.TxtStep.Text = 'Sürücüler eklendi'
        Show-Msg "$($r.Count) sürücü listeye eklendi (hedef: $($it.Target) $($it.ArchTarget))." | Out-Null
    }
})

# ---- Windows ISO indirme (Microsoft Medya Oluşturma Aracı kataloğu)
$IsoCatBody = @'
$Sync.Queue.Enqueue(@{ Type = 'step'; No = 1; Total = 1; Text = 'Microsoft indirme kataloğu alınıyor' })
Log 'Microsoft Medya Oluşturma Aracı kataloğu alınıyor (download.microsoft.com)'
$Sync.Result = Get-MctCatalog $JobArgs.CacheDir
'@
$IsoDlBody = @'
$e = $JobArgs.Entry
$total = 5
function St([int]$n, [string]$t) { $Sync.Queue.Enqueue(@{ Type = 'step'; No = $n; Total = $total; Text = $t }); Log "■ $t" 'step' }
$dlDir = Join-Path $JobArgs.CacheDir 'ESD'
New-Item -ItemType Directory -Path $dlDir, $JobArgs.OutDir -Force | Out-Null
$esd = Join-Path $dlDir $e.FileName
$media = Join-Path $JobArgs.WorkDir 'iso_media'
$ok = $false
try {
    St 1 ("İndiriliyor: {0} · {1:N2} GB (Microsoft sunucusu)" -f $e.FileName, ($e.Size / 1GB))
    $u = [uri]$e.Url
    if ($u.Host -notlike '*.microsoft.com') { throw "Microsoft dışı indirme adresi reddedildi: $($u.Host)" }
    if ((Test-Path -LiteralPath $esd) -and (Get-Item -LiteralPath $esd).Length -eq $e.Size) { Log '  Önbellekte: daha önce indirilmiş' }
    else { Save-UrlProgress $e.Url $esd $e.Size }

    St 2 'SHA-1 doğrulanıyor'
    $h = (Get-FileHash -LiteralPath $esd -Algorithm SHA1).Hash
    if ($h -ne $e.Sha1) { Remove-Item -LiteralPath $esd -Force; throw "SHA-1 eşleşmedi (beklenen $($e.Sha1), gelen $h). Dosya silindi; tekrar dene." }
    Log '  SHA-1 Microsoft kataloğundaki değerle aynı' 'ok'

    St 3 'Kurulum dosyaları ve kurulum ortamı (boot.wim) hazırlanıyor'
    $info = Read-WimInfo $esd
    $cnt = @($info).Count
    if ($cnt -lt 4) { throw "Beklenmeyen ESD yapısı ($cnt imaj)." }
    if (Test-Path -LiteralPath $media) { Remove-Item -LiteralPath $media -Recurse -Force }
    New-Item -ItemType Directory -Path $media -Force | Out-Null
    [void](Invoke-Tool $Dism "/Apply-Image /ImageFile:$(Q $esd) /Index:1 /ApplyDir:$(Q $media)")
    $boot = Join-Path $media 'sources\boot.wim'
    [void](Invoke-Tool $Dism "/Export-Image /SourceImageFile:$(Q $esd) /SourceIndex:2 /DestinationImageFile:$(Q $boot) /Compress:max")
    [void](Invoke-Tool $Dism "/Export-Image /SourceImageFile:$(Q $esd) /SourceIndex:3 /DestinationImageFile:$(Q $boot) /Compress:max /Bootable")

    St 4 "Sürümler install.wim'e aktarılıyor ($($cnt - 3) sürüm)"
    $inst = Join-Path $media 'sources\install.wim'
    for ($i = 4; $i -le $cnt; $i++) {
        $nm = ($info | Where-Object { $_.Index -eq $i } | Select-Object -First 1).Name
        $Sync.Queue.Enqueue(@{ Type = 'subtext'; Text = "$($i - 3) / $($cnt - 3): $nm" })
        Log "  $nm"
        [void](Invoke-Tool $Dism "/Export-Image /SourceImageFile:$(Q $esd) /SourceIndex:$i /DestinationImageFile:$(Q $inst) /Compress:max" -Quiet)
    }

    St 5 'ISO dosyası oluşturuluyor'
    $etfs = Join-Path $media 'boot\etfsboot.com'
    $efi = Join-Path $media 'efi\microsoft\boot\efisys.bin'
    if (-not (Test-Path -LiteralPath $etfs)) { $etfs = Join-Path $JobArgs.ToolsDir 'etfsboot.com' }
    if (-not (Test-Path -LiteralPath $efi)) { $efi = Join-Path $JobArgs.ToolsDir 'efisys.bin' }
    $bootArg = if ((Test-Path -LiteralPath $etfs) -and (Test-Path -LiteralPath $efi)) { "-bootdata:2#p0,e,b$(Q $etfs)#pEF,e,b$(Q $efi)" } else { '' }
    $out = Join-Path $JobArgs.OutDir $JobArgs.IsoName
    if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
    [void](Invoke-Tool $JobArgs.Oscdimg "-m -o -u2 -udfver102 -h -l$($JobArgs.Label) $bootArg $(Q $media) $(Q $out)")
    Log ("✔ ISO hazır: {0} ({1:N2} GB)" -f $out, ((Get-Item -LiteralPath $out).Length / 1GB)) 'ok'
    $Sync.Result = @{ Iso = $out }
    $ok = $true
} finally {
    if (Test-Path -LiteralPath $media) { Remove-Item -LiteralPath $media -Recurse -Force -ErrorAction SilentlyContinue }
    if ($ok -and -not $JobArgs.KeepEsd -and (Test-Path -LiteralPath $esd)) { Remove-Item -LiteralPath $esd -Force -ErrorAction SilentlyContinue }
}
'@
$script:IsoCat = $null
function Update-IsoCombos {
    $cat = @($script:IsoCat)
    $prev = @{ P = $ui.CmbIsoProduct.SelectedValue; L = $ui.CmbIsoLang.SelectedValue; A = $ui.CmbIsoArch.SelectedItem; T = $ui.CmbIsoType.SelectedValue }
    $prods = New-Object System.Collections.ArrayList
    foreach ($g in ($cat | Group-Object { $_.Key })) {
        $it = New-Object AIO.NamedItem; $it.Id = $g.Name; $it.Name = "$($g.Group[0].Product)  ·  $($g.Group[0].Build)"; [void]$prods.Add($it)
    }
    $ui.CmbIsoProduct.ItemsSource = $prods
    $ui.CmbIsoProduct.SelectedValue = $(if ($prev.P) { $prev.P } else { 'W11' })
    if ($ui.CmbIsoProduct.SelectedIndex -lt 0 -and $prods.Count) { $ui.CmbIsoProduct.SelectedIndex = 0 }
    Update-IsoSubCombos
}
function Update-IsoSubCombos {
    $sel = $ui.CmbIsoProduct.SelectedItem   # SelectionChanged sırasında SelectedValue henüz güncellenmemiş olabilir
    $key = if ($sel) { $sel.Id } else { $null }
    $cat = @($script:IsoCat | Where-Object { $_.Key -eq $key })
    $prevL = $ui.CmbIsoLang.SelectedValue; $prevA = [string]$ui.CmbIsoArch.SelectedItem; $prevT = $ui.CmbIsoType.SelectedValue
    $langs = New-Object System.Collections.ArrayList
    foreach ($g in ($cat | Group-Object { $_.Lang } | Sort-Object { $_.Group[0].LangName })) {
        $it = New-Object AIO.NamedItem; $it.Id = $g.Name; $it.Name = "$($g.Group[0].LangName)  ($($g.Name))"; [void]$langs.Add($it)
    }
    $ui.CmbIsoLang.ItemsSource = $langs
    $want = if ($prevL) { $prevL } else { 'en-us' }
    $ui.CmbIsoLang.SelectedValue = $want
    if ($ui.CmbIsoLang.SelectedIndex -lt 0) { $ui.CmbIsoLang.SelectedValue = 'en-us' }
    if ($ui.CmbIsoLang.SelectedIndex -lt 0 -and $langs.Count) { $ui.CmbIsoLang.SelectedIndex = 0 }
    $ui.CmbIsoArch.ItemsSource = @($cat | ForEach-Object { $_.Arch } | Select-Object -Unique | Sort-Object)
    $ui.CmbIsoArch.SelectedItem = $(if ($prevA) { $prevA } else { 'x64' })
    if ($ui.CmbIsoArch.SelectedIndex -lt 0) { $ui.CmbIsoArch.SelectedIndex = 0 }
    if ($ui.CmbIsoType.SelectedIndex -lt 0) { $ui.CmbIsoType.SelectedIndex = 0 }
    Update-IsoInfo
}
function Get-IsoEntry {
    $type = if ($ui.CmbIsoType.SelectedIndex -eq 1) { 'business' } else { 'consumer' }
    return (@($script:IsoCat) | Where-Object { $_.Key -eq $ui.CmbIsoProduct.SelectedItem.Id -and $_.Lang -eq $ui.CmbIsoLang.SelectedItem.Id -and
                                              $_.Arch -eq [string]$ui.CmbIsoArch.SelectedItem -and $_.Type -eq $type } | Select-Object -First 1)
}
function Update-IsoInfo {
    if (-not $script:IsoCat) { $ui.TxtIsoInfo.Text = 'Seçenekleri görmek için “Listeyi getir”e bas.'; return }
    $e = Get-IsoEntry
    if (-not $e) { $ui.TxtIsoInfo.Text = 'Bu dil / mimari / tür birleşimi katalogda yok.'; return }
    $ui.TxtIsoInfo.Text = ("Build {0} · indirme {1:N2} GB · oluşacak ISO yaklaşık {2:N1} GB · {3}" -f $e.Build, ($e.Size / 1GB), ($e.Size * 1.35 / 1GB),
        $(if ($e.Type -eq 'business') { 'Enterprise / Education kurumsal sürümler (toplu lisans anahtarı gerekir)' } else { 'Home, Pro, Education ve diğer bireysel sürümler' }))
}
function Start-IsoCatalog {
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    $ui.TxtIsoInfo.Text = 'Katalog alınıyor…'
    $script:StartTime = Get-Date; $script:BuildRunning = $true; $script:StepNo = 0; $script:StepTotal = 1
    Set-Busy $true; $ui.BtnCancel.IsEnabled = $false
    Start-Worker $IsoCatBody @{ CacheDir = $DriverCache } {
        param($err)
        $script:BuildRunning = $false; Set-Busy $false
        if ($err) { Add-Log "✖ $err" 'err'; $ui.TxtIsoInfo.Text = "Katalog alınamadı: $err"; return }
        $script:IsoCat = @($script:Sync.Result)
        Add-Log "ISO kataloğu: $($script:IsoCat.Count) seçenek" 'ok'
        Update-IsoCombos
    }
}
$ui.BtnIsoCatalog.Add_Click({ Start-IsoCatalog })
$ui.CmbIsoProduct.Add_SelectionChanged({ if ($script:IsoCat) { Update-IsoSubCombos } })
foreach ($cn in 'CmbIsoLang', 'CmbIsoArch', 'CmbIsoType') { $ui[$cn].Add_SelectionChanged({ if ($script:IsoCat) { Update-IsoInfo } }) }
$ui.BtnIsoDir.Add_Click({ $d = Select-Folder 'ISO dosyasının kaydedileceği klasörü seç'; if ($d) { $ui.TxtIsoDir.Text = $d } })
$ui.BtnIsoCancel.Add_Click({
    if ($script:IsoMode -ne 'Iso') { return }
    if ((Show-Msg 'ISO indirme / oluşturma iptal edilsin mi? İndirilen kısım saklanır, sonra kaldığı yerden devam edilir.' 'Question' 'YesNo') -ne 'Yes') { return }
    $script:Sync.Cancel = $true
    $p = $script:Sync.Proc
    if ($p) { try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch { } }
})
$ui.BtnIsoDl.Add_Click({
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    if (-not $script:IsoCat) { Start-IsoCatalog; return }
    $e = Get-IsoEntry
    if (-not $e) { Show-Msg 'Bu seçim katalogda yok.' 'Warning' | Out-Null; return }
    if (-not $isAdmin) { Show-Msg 'ISO oluşturmak için yönetici yetkisi gerekir (DISM).' 'Warning' | Out-Null; return }
    $osc = $ui.TxtOscdimg.Text
    if (-not $osc -or -not (Test-Path -LiteralPath $osc)) { Show-Msg 'oscdimg.exe bulunamadı (Ayarlar → Araçlar).' 'Warning' | Out-Null; return }
    $outDir = $ui.TxtIsoDir.Text.Trim()
    if (-not $outDir) { Show-Msg 'ISO''nun kaydedileceği klasörü seç.' 'Warning' | Out-Null; return }
    $work = [IO.Path]::GetFullPath($ui.TxtWorkDir.Text)
    $need = $e.Size * 2.6
    try { $free = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($work))).AvailableFreeSpace } catch { $free = 0 }
    $q = ("{0} · {1} · {2}`nBuild {3}`n`nİndirilecek: {4:N2} GB (Microsoft sunucusu, SHA-1 doğrulamalı)`nISO: {5}`nGeçici alan: ~{6:N0} GB ({7} üzerinde {8:N0} GB boş)`n`nİndirme kesilirse kaldığı yerden devam eder. Başlatılsın mı?" -f
          $e.Product, $ui.CmbIsoLang.Text, $e.Arch, $e.Build, ($e.Size / 1GB), $outDir, ($need / 1GB), [IO.Path]::GetPathRoot($work), ($free / 1GB))
    if ((Show-Msg $q 'Question' 'YesNo') -ne 'Yes') { return }
    $ed = if ($e.Type -eq 'business') { 'Kurumsal' } else { 'Bireysel' }
    $isoName = ('{0}_{1}_{2}_{3}_{4}.iso' -f ($e.Product -replace '\s', '_'), $e.Build, $ed, $e.Lang, $e.Arch)
    $label = (('{0}_{1}_{2}' -f $(if ($e.Key -eq 'W11') { 'W11' } else { 'W10' }), $e.Lang.Substring(0, 2), $e.Arch).ToUpper() -replace '[^A-Z0-9_]', '_')
    $script:IsoMode = 'Iso'; $script:StartTime = Get-Date; $script:BuildRunning = $true; $script:StepNo = 0; $script:StepTotal = 5
    $ui.PbIso.Value = 0; $ui.PbIso.Visibility = 'Visible'
    Set-Busy $true
    Add-Log "Windows ISO indiriliyor: $($e.FileName)" 'step'
    Start-Worker $IsoDlBody @{ Entry = $e; CacheDir = $DriverCache; OutDir = $outDir; WorkDir = $work; Oscdimg = $osc; ToolsDir = $ToolsDir
                                IsoName = $isoName; Label = $label; KeepEsd = Test-Opt 'ChkIsoKeepEsd' } {
        param($err)
        $script:IsoMode = $null; $script:BuildRunning = $false; Set-Busy $false
        if ($err) {
            Add-Log "✖ $err" 'err'; $ui.TxtIsoStatus.Text = "Başarısız: $err"
            Show-Msg "ISO oluşturulamadı:`n`n$err" 'Error' | Out-Null; return
        }
        $iso = $script:Sync.Result.Iso
        $ui.PbIso.Value = 100; $ui.TxtIsoStatus.Text = "Hazır: $iso"
        $script:LastOutput = $iso
        Add-IsoPaths @($iso)
        Show-Msg "ISO hazır ve Kaynak ISO'lar listesine eklendi:`n`n$iso" | Out-Null
    }
})

# ---- Seçilebilir güncelleme listesi (Microsoft Update Catalog)
$CatUpdBody = @'
$Sync.Queue.Enqueue(@{ Type = 'step'; No = 1; Total = 1; Text = 'Güncelleme listesi alınıyor (Microsoft Update Catalog)' })
$Sync.Result = Get-UpdateCandidates $JobArgs.Groups
'@
function Get-CatUpdGroups {
    $seen = @{}
    foreach ($e in (Get-Selected)) {
        $b = ([string]$e.Build).Split('.'); $bn = if ($b.Count -ge 3) { $b[2] } else { '' }
        $k = "$($e.Family)|$bn|$($e.Arch)"
        if ($seen[$k]) { continue }
        $seen[$k] = @{ Family = $e.Family; Build = $bn; Arch = $e.Arch; Label = "$($e.Family) · $bn · $($e.Arch)" }
    }
    return @($seen.Values | Sort-Object { $_.Family }, { $_.Build }, { $_.Arch })
}
$script:CatUpdKey = $null; $script:CatUpdState = ''
function Get-CatUpdKey { (@(Get-CatUpdGroups) | ForEach-Object { "$($_.Family)|$($_.Build)|$($_.Arch)" }) -join ';' }
function Update-CatUpdEmpty {
    $ui.EmptyCatUpd.Visibility = $(if ($script:CatUpd.Count) { 'Collapsed' } else { 'Visible' })
    $groups = @(Get-CatUpdGroups)
    $stale = $script:CatUpdState -eq 'done' -and $script:CatUpdKey -ne (Get-CatUpdKey)
    $ui.EmptyCatUpd.Text = $(
        if ($script:CatUpdState -eq 'loading') { 'Microsoft Update Catalog sorgulanıyor…' }
        elseif (-not $groups.Count) { 'Kaynak ISO''lar sayfasında hiç sürüm seçili değil. ISO ekleyip sürümleri işaretle; liste bu sayfayı açınca kendiliğinden gelir.' }
        elseif ($script:CatUpdState -eq 'error') { 'Liste alınamadı (internet bağlantısını kontrol et). “Güncellemeleri listele” ile tekrar dene.' }
        elseif ($script:CatUpdState -eq 'done' -and -not $stale) { "Seçili sürümler için katalogda güncelleme bulunamadı: $(($groups | ForEach-Object { $_.Label }) -join ', '). Desteklenen: Windows 10 22H2 (19041–19045), Windows 11 22H2 / 23H2 / 24H2 / 25H2 / 26H1 / 26H2, Windows 7 SP1, Windows 8.1." }
        else { "Seçili sürümler: $(($groups | ForEach-Object { $_.Label }) -join ', '). 'Güncellemeleri listele' düğmesine bas." })
    $sel = @($script:CatUpd | Where-Object Selected)
    $mb = 0; foreach ($s in $sel) { $mb += $s.Size / 1MB }
    if ($script:CatUpd.Count) {
        $ui.TxtCatUpdInfo.Text = ("{0} güncelleme listelendi · {1} seçili · toplam ~{2:N1} GB indirilecek (önbellekteki dosyalar tekrar inmez){3}" -f $script:CatUpd.Count, $sel.Count, ($mb / 1024),
            $(if ($stale) { '  ·  Sürüm seçimin değişti, listeyi yenile.' } else { '' }))
    }
}
function Start-CatUpdList([switch]$Auto) {
    $groups = @(Get-CatUpdGroups)
    if (-not $groups.Count) { Update-CatUpdEmpty; if (-not $Auto) { Show-Msg 'Önce Kaynak ISO''lar sayfasında en az bir sürüm seç.' 'Warning' | Out-Null }; return }
    $key = Get-CatUpdKey
    if ($Auto -and ($script:Job -or ($script:CatUpdState -in 'done', 'loading' -and $script:CatUpdKey -eq $key))) { return }
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    # Önceki işaretler korunur (aynı güncelleme yeniden listelenirse)
    $prevSel = @{}; foreach ($i in $script:CatUpd) { $prevSel["$($i.Id)|$($i.Family)|$($i.Build)|$($i.Arch)"] = $i.Selected }
    $script:CatUpdState = 'loading'; $script:CatUpdKey = $key
    $script:StartTime = Get-Date; $script:BuildRunning = $true; $script:StepNo = 0; $script:StepTotal = 1
    Set-Busy $true; $ui.BtnCancel.IsEnabled = $false
    $script:CatUpd.Clear(); Update-CatUpdEmpty
    $ui.TxtCatUpdInfo.Text = "Katalog sorgulanıyor: $(($groups | ForEach-Object { $_.Label }) -join ', ')…"
    $script:CatUpdPrev = $prevSel
    Start-Worker $CatUpdBody @{ Groups = $groups } {
        param($err)
        $script:BuildRunning = $false; Set-Busy $false
        if ($err) { $script:CatUpdState = 'error'; Add-Log "✖ $err" 'err'; $ui.TxtCatUpdInfo.Text = "Liste alınamadı: $err"; Update-CatUpdEmpty; return }
        $script:CatUpdState = 'done'
        foreach ($r in @($script:Sync.Result)) {
            $it = New-Object AIO.CatUpdateItem
            $it.Product = $r.Product; $it.Kind = $r.Kind; $it.Title = $r.Title; $it.Kb = $r.Kb; $it.Id = $r.Id
            $it.Family = $r.Family; $it.Build = $r.Build; $it.Arch = $r.Arch; $it.Order = $r.Order
            $pk = "$($r.Id)|$($r.Family)|$($r.Build)|$($r.Arch)"
            $it.Selected = $(if ($script:CatUpdPrev.ContainsKey($pk)) { [bool]$script:CatUpdPrev[$pk] } else { [bool]$r.Selected })
            $it.DateText = $(if ($r.Date -and $r.Date -gt [datetime]'2000-01-01') { $r.Date.ToString('yyyy-MM-dd') } else { '' })
            $it.Sort = $it.DateText + '|' + $r.Kb; $it.Size = [long]$r.Size
            $it.SizeText = $(if ($r.Size -ge 1GB) { '{0:N1} GB' -f ($r.Size / 1GB) } else { '{0:N0} MB' -f ($r.Size / 1MB) })
            $it.Add_PropertyChanged({ Update-CatUpdEmpty })
            $script:CatUpd.Add($it)
        }
        Add-Log "Güncelleme listesi: $($script:CatUpd.Count) aday" 'ok'
        if (-not $script:CatUpd.Count) { $ui.TxtCatUpdInfo.Text = 'Katalogda uygun güncelleme bulunamadı; ayrıntılar Oluştur sayfasındaki günlükte.' }
        Update-CatUpdEmpty
    }
}
$ui.BtnCatUpdList.Add_Click({ Start-CatUpdList })
$ui.BtnCatUpdNone.Add_Click({ foreach ($i in $script:CatUpd) { $i.Selected = $false }; Update-CatUpdEmpty })
function Get-CatUpdSelection {
    @($script:CatUpd | Where-Object { $_.Selected } | ForEach-Object {
        $u = $_   # switch içinde $_ değişir
        $dir = switch -Wildcard ($u.Kind) { '.NET*' { 'NetFxUpdates' } 'Son*' { "Legacy_$($u.Family -replace ' ', '')_$(if ($u.Arch -eq 'x86') { 'x86' } else { 'x64' })" } default { 'CumulativeUpdates' } }
        @{ Id = $u.Id; Family = $u.Family; Build = $u.Build; Arch = $u.Arch; Kind = $u.Kind; Kb = $u.Kb; Product = $u.Product; Order = $u.Order; Sort = $u.Sort; Size = [long]$u.Size; Dir = $dir }
    })
}

# ---- UUP dump: Windows 11 build'lerinden ISO
$UupListBody = @'
$Sync.Queue.Enqueue(@{ Type = 'step'; No = 1; Total = 1; Text = 'UUP dump listesi alınıyor' })
if ($JobArgs.Mode -eq 'builds') { $Sync.Result = @{ Builds = (Get-UupBuildList) } }
else { $Sync.Result = Get-UupLangsEditions $JobArgs.Id $JobArgs.Lang }
'@
$UupIsoBody = @'
$A = $JobArgs
$total = 4
function St([int]$n, [string]$t) { $Sync.Queue.Enqueue(@{ Type = 'step'; No = $n; Total = $total; Text = $t }); Log "■ $t" 'step' }
$w = $A.WorkRoot
$uups = Join-Path $w 'UUPs'
New-Item -ItemType Directory -Path $w, $uups, $A.OutDir -Force | Out-Null
$ok = $false
try {
    St 1 'UUP dump dönüştürücüsü hazırlanıyor'
    $eds = ($A.Editions -join ';')
    $pkg = Join-Path $w 'uupdump_package.zip'
    $q = "id=$($A.Id)&pack=$($A.Lang)&edition=$eds"
    Invoke-WebRequest -UseBasicParsing -Method Post -Uri "https://uupdump.net/get.php?$q" -Body @{ autodl = '2'; updates = '1'; cleanup = '1' } -UserAgent 'WindowsAIOBuilder/1.4' -OutFile $pkg -TimeoutSec 120
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($pkg)
    $read = { param($n) $en = $zip.GetEntry($n); if (-not $en) { return $null }; $sr = New-Object IO.StreamReader($en.Open()); try { $sr.ReadToEnd() } finally { $sr.Close() } }
    try { $convList = & $read 'files/converter_windows'; $cfg = & $read 'ConvertConfig.ini'; $apps = & $read 'CustomAppsList.txt' } finally { $zip.Dispose() }
    Remove-Item -LiteralPath $pkg -Force -ErrorAction SilentlyContinue
    if (-not $convList -or -not $cfg) { throw 'UUP dump paketi beklenen dosyaları içermiyor.' }
    # Dönüştürücü dosyaları: yalnızca https://uupdump.net, SHA-256 paketteki değerle aynı olmalı
    $conv = @(); $cur = $null
    foreach ($ln in ($convList -split "`r?`n")) {
        if ($ln -match '^(https://\S+)$') { $cur = @{ Url = $matches[1] }; $conv += $cur }
        elseif ($cur -and $ln -match '^\s+out=(.+)$') { $cur.Out = $matches[1].Trim() }
        elseif ($cur -and $ln -match '^\s+checksum=sha-256=([0-9a-fA-F]{64})') { $cur.Sha = $matches[1].ToUpper() }
    }
    $cdir = Join-Path $A.CacheDir 'UUPConverter'
    New-Item -ItemType Directory -Path $cdir -Force | Out-Null
    $files = @{}
    foreach ($c in $conv) {
        $u = [uri]$c.Url
        if ($u.Scheme -ne 'https' -or $u.Host -ne 'uupdump.net' -or -not $c.Sha -or $c.Out -notmatch '^[\w\.\-]+$') { throw "Dönüştürücü listesinde beklenmeyen giriş: $($c.Url)" }
        $dst = Join-Path $cdir ([IO.Path]::GetFileName($u.AbsolutePath))
        if (-not (Test-Path -LiteralPath $dst) -or (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -ne $c.Sha) {
            Save-Url $c.Url $dst
        }
        if ((Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -ne $c.Sha) { Remove-Item -LiteralPath $dst -Force; throw "SHA-256 eşleşmedi: $($c.Out). Dosya silindi." }
        $files[$c.Out] = $dst
        Log "  Doğrulandı (SHA-256): $($c.Out)" 'ok'
    }
    $c7 = $files['uup-converter-wimlib.7z']
    if (-not $c7) { throw 'Dönüştürücü arşivi listede yok.' }
    # Arşivi aç: önce Windows'un tar.exe'si, olmazsa UUP dump'ın 7zr.exe'si
    $tar = Join-Path $env:SystemRoot 'System32\tar.exe'
    $xc = -1
    if (Test-Path -LiteralPath $tar) { $xc = Invoke-Tool $tar "-xf $(Q $c7) -C $(Q $w)" -AllowFail -Quiet }
    if ($xc -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $w 'convert-UUP.cmd'))) {
        if (-not $files['7zr.exe']) { throw 'Dönüştürücü arşivi açılamadı.' }
        [void](Invoke-Tool $files['7zr.exe'] "-y x $(Q $c7) $(Q ('-o' + $w))" -Quiet)
    }
    if (-not (Test-Path -LiteralPath (Join-Path $w 'convert-UUP.cmd'))) { throw 'convert-UUP.cmd bulunamadı.' }
    # Ayarlar: otomatik ISO (install.wim), sessiz bitiş
    $set = @{ AutoStart = '1'; AddUpdates = $(if ($A.Updates) { '1' } else { '0' }); Cleanup = $(if ($A.Updates) { '1' } else { '0' }); NetFx3 = $(if ($A.NetFx) { '1' } else { '0' })
              StartVirtual = $(if (@($A.Virtual).Count) { '1' } else { '0' }); AutoExit = '1'; SkipISO = '0'; SkipApps = $(if ($A.Apps) { '0' } else { '1' })
              vAutoStart = '1'; vAutoEditions = (@($A.Virtual) -join ','); vDeleteSource = '0'; vPreserve = '0'; vSkipISO = '0'; vUseDism = '1' }
    foreach ($k in $set.Keys) { $cfg = [regex]::Replace($cfg, "(?m)^($([regex]::Escape($k))\s*)=.*$", { param($m) $m.Groups[1].Value + '=' + $set[$k] }) }
    [IO.File]::WriteAllText((Join-Path $w 'ConvertConfig.ini'), $cfg, [Text.Encoding]::ASCII)
    if ($apps) { [IO.File]::WriteAllText((Join-Path $w 'CustomAppsList.txt'), $apps, [Text.Encoding]::ASCII) }

    St 2 'Windows dosyaları Microsoft sunucularından indiriliyor'
    $queries = @($q); if ($A.Apps) { $queries += "id=$($A.Id)&pack=neutral&edition=app" }
    $list = @(); foreach ($qq in $queries) { $list += @(Get-UupAria2List $qq | ForEach-Object { $_ }) }   # işlev listeyi tek nesne döndürür: aç
    if (-not $list.Count) { throw 'UUP dump dosya listesi boş döndü.' }
    $sizes = @{}
    try {
        $jr = Invoke-UupApi "get.php?id=$($A.Id)&lang=$($A.Lang)"   # API birden çok sürümü birlikte kabul etmiyor; dilin tüm dosyaları
        foreach ($p in @($jr.response.files.PSObject.Properties)) { $sizes[$p.Name] = [long]$p.Value.size }
    } catch { Log '  Dosya boyutları alınamadı; ilerleme dosya bazında gösterilecek' 'warn' }
    $grand = [long]0; foreach ($it in $list) { $grand += [long]$sizes[[IO.Path]::GetFileName($it.Out)] }
    Log ("  {0} dosya{1}" -f $list.Count, $(if ($grand) { (" · {0:N2} GB" -f ($grand / 1GB)) } else { '' }))
    $base = [long]0; $i = 0
    foreach ($it in $list) {
        $i++; Test-Cancel
        $u = [uri]$it.Url
        if ($u.Host -notlike '*.microsoft.com') { throw "Microsoft dışı adres reddedildi: $($u.Host)" }
        if (-not $it.Sha1 -or -not $it.Out -or $it.Out -match '\.\.|^[\\/]|:') { throw "Dosya listesinde geçersiz giriş: $($it.Out)" }
        $dst = Join-Path $uups ($it.Out -replace '/', '\')
        New-Item -ItemType Directory -Path (Split-Path $dst) -Force | Out-Null
        $sz = [long]$sizes[[IO.Path]::GetFileName($it.Out)]
        $have = (Test-Path -LiteralPath $dst) -and (Get-FileHash -LiteralPath $dst -Algorithm SHA1).Hash -eq $it.Sha1
        if (-not $have) {
            if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force }
            $Sync.Queue.Enqueue(@{ Type = 'subtext'; Text = "$i / $($list.Count): $($it.Out)" })
            if ($grand -le 0) { $Sync.Queue.Enqueue(@{ Type = 'sub'; Value = ($i - 1) * 100.0 / $list.Count }) }
            for ($r = 1; ; $r++) {
                try { Save-UrlProgress $it.Url $dst $sz $base $grand; break }
                catch {
                    if ($_.Exception.Message -notlike 'HTTP_EXPIRED*' -or $r -ge 3) { throw }
                    # Microsoft indirme adresleri imzalı ve sürelidir; uzun indirmede kalan adreslerin süresi dolar
                    Log "  İndirme adresinin süresi dolmuş ($($_.Exception.Message -replace 'HTTP_EXPIRED ', 'HTTP ')); UUP dump'tan yeni adresler alınıyor" 'warn'
                    $fresh = @{}
                    foreach ($qq in $queries) { foreach ($x in @(Get-UupAria2List $qq | ForEach-Object { $_ })) { $fresh[$x.Out] = $x } }
                    foreach ($x in $list) { if ($fresh[$x.Out]) { $x.Url = $fresh[$x.Out].Url } }
                    if (-not $fresh[$it.Out]) { throw "Dosya artık UUP dump listesinde yok: $($it.Out)" }
                    if (([uri]$it.Url).Host -notlike '*.microsoft.com') { throw "Microsoft dışı adres reddedildi: $(([uri]$it.Url).Host)" }
                    if ($fresh[$it.Out].Sha1 -ne $it.Sha1) { throw "Yeni listede SHA-1 farklı: $($it.Out)" }
                }
            }
            if ((Get-FileHash -LiteralPath $dst -Algorithm SHA1).Hash -ne $it.Sha1) { Remove-Item -LiteralPath $dst -Force; throw "SHA-1 eşleşmedi: $($it.Out). Dosya silindi; tekrar dene (indirilenler korunur)." }
        }
        $base += $(if ($sz) { $sz } else { (Get-Item -LiteralPath $dst).Length })
    }
    Log "  $($list.Count) dosya indirildi ve SHA-1 ile doğrulandı" 'ok'

    St 3 "ISO'ya dönüştürülüyor (UUP dump dönüştürücüsü · uzun sürer)"
    Get-ChildItem -LiteralPath $w -Filter '*.iso' -File -ErrorAction SilentlyContinue | Remove-Item -Force
    $c = Invoke-Tool (Join-Path $w 'convert-UUP.cmd') '<NUL' -AllowFail
    $iso = Get-ChildItem -LiteralPath $w -Filter '*.iso' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $iso) { throw "Dönüştürücü ISO üretmedi (çıkış kodu $c). Ayrıntılar günlükte; indirilen dosyalar korunuyor, tekrar denenebilir." }

    St 4 'ISO kaydediliyor'
    $out = Join-Path $A.OutDir $iso.Name
    if (Test-Path -LiteralPath $out) { Remove-Item -LiteralPath $out -Force }
    Move-Item -LiteralPath $iso.FullName -Destination $out
    Log ("✔ ISO hazır: {0} ({1:N2} GB)" -f $out, ((Get-Item -LiteralPath $out).Length / 1GB)) 'ok'
    $Sync.Result = @{ Iso = $out }
    $ok = $true
} finally {
    if ($ok -and -not $A.Keep) { Remove-Item -LiteralPath $w -Recurse -Force -ErrorAction SilentlyContinue }
}
'@
$script:UupBuilds = $null; $script:UupPending = $null
function Update-UupBuildCombo {
    $prev = $ui.CmbUupBuild.SelectedValue
    $items = New-Object System.Collections.ArrayList
    foreach ($b in @($script:UupBuilds)) {
        if ($b.Insider -and -not $ui.ChkUupInsider.IsChecked) { continue }
        $it = New-Object AIO.NamedItem; $it.Id = $b.Id
        $it.Name = $(if ($b.Insider) { "Windows 11 Insider $($b.Build)  ·  $($b.Version -replace '^Insider · ', '')  ·  $($b.Arch)" } else { "Windows 11 $($b.Version)  ·  $($b.Build)  ·  $($b.Arch)" })
        [void]$items.Add($it)
    }
    $ui.CmbUupBuild.ItemsSource = $items
    if ($prev) { $ui.CmbUupBuild.SelectedValue = $prev }
    # Varsayılan: en yeni genel sürüm (xxH2, x64); 26H1 gibi yalnızca yeni cihazlara gelen sürümler ikinci planda
    if ($ui.CmbUupBuild.SelectedIndex -lt 0) {
        $def = @($script:UupBuilds) | Where-Object { -not $_.Insider -and $_.Version -match 'H2$' -and $_.Arch -eq 'x64' } | Select-Object -First 1
        if ($def) { $ui.CmbUupBuild.SelectedValue = $def.Id }
    }
    if ($ui.CmbUupBuild.SelectedIndex -lt 0 -and $items.Count) { $ui.CmbUupBuild.SelectedIndex = 0 }
}
function Get-UupBuild { $id = $ui.CmbUupBuild.SelectedItem.Id; @($script:UupBuilds) | Where-Object { $_.Id -eq $id } | Select-Object -First 1 }
function Start-UupList([hashtable]$req) {
    if ($script:Job) { $script:UupPending = $req; return }
    $script:StartTime = Get-Date; $script:BuildRunning = $true; $script:StepNo = 0; $script:StepTotal = 1
    Set-Busy $true; $ui.BtnCancel.IsEnabled = $false
    $ui.TxtUupInfo.Text = $(if ($req.Mode -eq 'builds') { 'Build listesi alınıyor…' } else { 'Diller ve sürümler alınıyor…' })
    Start-Worker $UupListBody $req {
        param($err)
        $script:BuildRunning = $false; Set-Busy $false
        if ($err) { Add-Log "✖ $err" 'err'; $ui.TxtUupInfo.Text = "UUP dump: $err" }
        else {
            $r = $script:Sync.Result
            if ($r.Builds) {
                $script:UupBuilds = @($r.Builds)
                Add-Log "UUP dump: $($script:UupBuilds.Count) Windows 11 build'i" 'ok'
                Update-UupBuildCombo
            } else {
                if ($r.Langs.Count) {
                    $li = New-Object System.Collections.ArrayList
                    foreach ($l in $r.Langs) { $it = New-Object AIO.NamedItem; $it.Id = $l.Id; $it.Name = $l.Name; [void]$li.Add($it) }
                    $script:UupLangLock = $true
                    $ui.CmbUupLang.ItemsSource = $li; $ui.CmbUupLang.SelectedValue = $r.Lang
                    $script:UupLangLock = $false
                }
                $ui.PnlUupEditions.Children.Clear()
                foreach ($e in $r.Editions) {
                    $cb = New-Object System.Windows.Controls.CheckBox
                    $cb.Content = "$($e.Name)  ($($e.Id))"; $cb.Tag = $e.Id; $cb.Margin = '0,0,16,6'
                    $cb.IsChecked = $e.Id -in 'professional', 'core'
                    $cb.Add_Click({ Update-UupInfo })
                    [void]$ui.PnlUupEditions.Children.Add($cb)
                }
                Update-UupInfo
            }
        }
        if ($script:UupPending) { $p = $script:UupPending; $script:UupPending = $null; Start-UupList $p }
    }
}
function Get-UupChoice {
    $eds = @($ui.PnlUupEditions.Children | Where-Object { $_.IsChecked } | ForEach-Object { [string]$_.Tag })
    $vir = @($ui.PnlUupVirtual.Children | Where-Object { $_.IsChecked -and $_.IsEnabled } | ForEach-Object { [string]$_.Tag })
    return @{ Build = (Get-UupBuild); Lang = [string]$ui.CmbUupLang.SelectedValue; Editions = $eds; Virtual = $vir }
}
function Update-UupInfo {
    $c = Get-UupChoice
    $hasPro = $c.Editions -contains 'professional'
    foreach ($v in $ui.PnlUupVirtual.Children) { $v.IsEnabled = $hasPro }
    if (-not $c.Build) { $ui.TxtUupInfo.Text = 'Build''leri görmek için “Build listesini getir”e bas. ISO, yukarıdaki kayıt klasörüne yazılır.'; return }
    $ui.TxtUupInfo.Text = ("{0} · build {1} · {2} · {3} sürüm{4}. İndirme yaklaşık 5–9 GB; dönüştürme için ~25 GB boş alan gerekir. Ek sürümler yalnızca Pro seçiliyken türetilebilir." -f
        $c.Build.Version, $c.Build.Build, $c.Lang, $c.Editions.Count, $(if ($c.Virtual.Count) { " + $($c.Virtual.Count) ek sürüm" } else { '' }))
}
$ui.BtnUupList.Add_Click({ Start-UupList @{ Mode = 'builds' } })
$ui.ChkUupInsider.Add_Click({ if ($script:UupBuilds) { Update-UupBuildCombo } })
$ui.CmbUupBuild.Add_SelectionChanged({
    $b = $ui.CmbUupBuild.SelectedItem
    # Liste yenilense de aynı build seçili kaldıysa dilleri tekrar çekme
    if ($b -and $b.Id -ne $script:UupLoadedId) {
        $script:UupLoadedId = $b.Id
        $ui.PnlUupEditions.Children.Clear(); Start-UupList @{ Mode = 'langs'; Id = $b.Id; Lang = '' }
    }
})
$ui.CmbUupLang.Add_SelectionChanged({
    if ($script:UupLangLock) { return }
    $b = $ui.CmbUupBuild.SelectedItem; $l = $ui.CmbUupLang.SelectedItem
    if ($b -and $l) { Start-UupList @{ Mode = 'langs'; Id = $b.Id; Lang = $l.Id } }
})
foreach ($v in $ui.PnlUupVirtual.Children) { $v.Add_Click({ Update-UupInfo }) }
$ui.BtnUupCancel.Add_Click({
    if ($script:IsoMode -ne 'Uup') { return }
    if ((Show-Msg 'UUP indirme / dönüştürme iptal edilsin mi? İndirilen dosyalar saklanır, sonra kaldığı yerden devam edilir.' 'Question' 'YesNo') -ne 'Yes') { return }
    $script:Sync.Cancel = $true
    $p = $script:Sync.Proc
    if ($p) { try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch { } }
})
$ui.BtnUupIsoDl.Add_Click({
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    if (-not $script:UupBuilds) { Start-UupList @{ Mode = 'builds' }; return }
    $c = Get-UupChoice
    if (-not $c.Build -or -not $c.Lang) { Show-Msg 'Build ve dil seç.' 'Warning' | Out-Null; return }
    if (-not $c.Editions.Count) { Show-Msg 'En az bir sürüm seç.' 'Warning' | Out-Null; return }
    if (-not $isAdmin) { Show-Msg 'ISO oluşturmak için yönetici yetkisi gerekir.' 'Warning' | Out-Null; return }
    $outDir = $ui.TxtIsoDir.Text.Trim()
    if (-not $outDir) { Show-Msg 'ISO''nun kaydedileceği klasörü seç (yukarıdaki kart).' 'Warning' | Out-Null; return }
    $outDir = [IO.Path]::GetFullPath($outDir)
    # Dönüştürücü boşluk içeren yollarda çalışmaz: çalışma klasörü sürücü kökünde
    $key = ('{0}_{1}_{2}' -f $c.Build.Build, $c.Build.Arch, $c.Lang) -replace '[^\w\.\-]', '_'
    # Dönüştürücü DISM ile imaj bağlar: çalışma klasörü her zaman sistem sürücüsünde (NTFS)
    $wr = Join-Path ($env:SystemDrive + '\') "AIO_UUP\$key"
    try { $free = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($wr))).AvailableFreeSpace } catch { $free = 0 }
    $q = ("Windows 11 {0} · build {1} · {2} · {3}`nSürümler: {4}{5}`n`n• Windows dosyaları (~5–9 GB) Microsoft'un Windows Update sunucularından iner, SHA-1 doğrulanır.`n• ISO'ya birleştirmek için UUP dump'ın dönüştürücüsü (convert-UUP.cmd · wimlib · 7-Zip; açık kaynak, üçüncü taraf) uupdump.net'ten indirilip SHA-256 ile doğrulanır ve yönetici olarak çalıştırılır.`n`nÇalışma klasörü: {6} ({7:N0} GB boş, ~25 GB gerekir)`nISO: {8}`n`nBaşlatılsın mı?" -f
          $c.Build.Version, $c.Build.Build, $c.Build.Arch, $c.Lang, ($c.Editions -join ', '), $(if ($c.Virtual.Count) { ' + ' + ($c.Virtual -join ', ') } else { '' }), $wr, ($free / 1GB), $outDir)
    if ((Show-Msg $q 'Question' 'YesNo') -ne 'Yes') { return }
    $script:IsoMode = 'Uup'; $script:StartTime = Get-Date; $script:BuildRunning = $true; $script:StepNo = 0; $script:StepTotal = 4
    $ui.PbUup.Value = 0; $ui.PbUup.Visibility = 'Visible'
    Set-Busy $true
    Add-Log "UUP dump: Windows 11 $($c.Build.Build) $($c.Build.Arch) $($c.Lang) indiriliyor" 'step'
    Start-Worker $UupIsoBody @{ Id = $c.Build.Id; Lang = $c.Lang; Editions = $c.Editions; Virtual = $c.Virtual; Updates = Test-Opt 'ChkUupUpdates'; Apps = Test-Opt 'ChkUupApps'
                                NetFx = Test-Opt 'ChkUupNetFx'; Keep = Test-Opt 'ChkUupKeep'; OutDir = $outDir; WorkRoot = $wr; CacheDir = $DriverCache } {
        param($err)
        $script:IsoMode = $null; $script:BuildRunning = $false; Set-Busy $false
        if ($err) {
            Add-Log "✖ $err" 'err'; $ui.TxtUupStatus.Text = "Başarısız: $err"
            Show-Msg "UUP'den ISO oluşturulamadı:`n`n$err" 'Error' | Out-Null; return
        }
        $iso = $script:Sync.Result.Iso
        $ui.PbUup.Value = 100; $ui.TxtUupStatus.Text = "Hazır: $iso"
        $script:LastOutput = $iso
        Add-IsoPaths @($iso)
        Show-Msg "ISO hazır ve Kaynak ISO'lar listesine eklendi:`n`n$iso" | Out-Null
    }
})

# ---- Ön ayarlar
$PresetSkip = @('TxtUaPass', 'TxtWifiPass', 'TxtJoinPass', 'TxtOutIso', 'TxtWorkDir', 'TxtOscdimg', 'CmbBase', 'CmbLangIso', 'CmbUaTz',
                'TxtProfileName', 'TxtSvcFilter', 'CmbProfiles', 'CmbIsoProduct', 'CmbIsoLang', 'CmbIsoArch', 'CmbIsoType')
function Save-Preset([string]$file) {
    $ctl = [ordered]@{}
    foreach ($k in ($ui.Keys | Sort-Object)) {
        if ($PresetSkip -contains $k) { continue }
        $c = $ui[$k]
        if ($c -is [System.Windows.Controls.CheckBox]) { $ctl[$k] = [bool]$c.IsChecked }
        elseif ($c -is [System.Windows.Controls.TextBox] -and -not $c.IsReadOnly) { $ctl[$k] = $c.Text }
        elseif ($c -is [System.Windows.Controls.ComboBox]) { $ctl[$k] = $c.SelectedIndex }
    }
    $list = { param($col) @($col | ForEach-Object { [ordered]@{ Path = $_.Path; Target = $_.Target; ArchTarget = $_.ArchTarget; Info = $_.Info; When = $_.When } }) }
    $data = [ordered]@{
        App = 'WindowsAIOBuilder'; Version = $AppVersion; Controls = $ctl
        TimeZone = $(if ($ui.CmbUaTz.SelectedItem) { $ui.CmbUaTz.SelectedItem.Id } else { '' })
        Drivers = (& $list $script:Drivers); Langs = (& $list $script:Langs); Updates = (& $list $script:Updates); Post = (& $list $script:PostItems)
        Copy = (& $list $script:CopyItems); Reg = (& $list $script:RegItems)
        Users = @($script:Users | ForEach-Object { [ordered]@{ Name = $_.Name; Group = $_.Group } })   # parolalar kaydedilmez
        Services = @($script:ServiceItems | Where-Object { $_.NewStart -ne 'Değiştirme' } | ForEach-Object { [ordered]@{ Name = $_.Name; Start = $_.NewStart } })
        Profiles = $script:Profiles
    }
    [IO.File]::WriteAllText($file, ($data | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
}
function Import-Preset([string]$file) {
    $d = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    if ($d.App -ne 'WindowsAIOBuilder') { throw 'Bu dosya bir Windows AIO Builder ön ayarı değil.' }
    foreach ($p in $d.Controls.PSObject.Properties) {
        $c = $ui[$p.Name]; if (-not $c) { continue }
        if ($c -is [System.Windows.Controls.CheckBox]) { $c.IsChecked = [bool]$p.Value }
        elseif ($c -is [System.Windows.Controls.TextBox]) { $c.Text = [string]$p.Value }
        elseif ($c -is [System.Windows.Controls.ComboBox] -and [int]$p.Value -lt $c.Items.Count) { $c.SelectedIndex = [int]$p.Value }
    }
    if ($d.TimeZone) { $ui.CmbUaTz.SelectedItem = ($tzList | Where-Object { $_.Id -eq $d.TimeZone } | Select-Object -First 1) }
    $missing = @()
    $apply = {
        param($items, $col, $adder)
        foreach ($x in @($items)) {
            if (-not $x -or -not $x.Path) { continue }
            if (-not (Test-Path -LiteralPath $x.Path)) { $script:missingPaths += $x.Path; continue }
            & $adder $x.Path
            $it = $col | Where-Object { $_.Path -eq $x.Path } | Select-Object -First 1
            if ($it) {
                if ($x.Target) { $it.Target = $x.Target }; if ($x.ArchTarget) { $it.ArchTarget = $x.ArchTarget }
                if ($null -ne $x.Info -and ([object]::ReferenceEquals($col, $script:PostItems) -or [object]::ReferenceEquals($col, $script:CopyItems))) { $it.Info = $x.Info }
                if ($x.When) { $it.When = $x.When }
            }
        }
    }
    $script:missingPaths = @()
    & $apply $d.Drivers $script:Drivers ${function:Add-DriverFolder}
    & $apply $d.Langs $script:Langs ${function:Add-LangPack}
    & $apply $d.Updates $script:Updates ${function:Add-UpdateFile}
    & $apply $d.Post $script:PostItems ${function:Add-PostFile}
    & $apply $d.Copy $script:CopyItems ${function:Add-CopyItem}
    & $apply $d.Reg $script:RegItems ${function:Add-RegItem}
    foreach ($u in @($d.Users)) {
        if (-not $u -or -not $u.Name -or ($script:Users | Where-Object { $_.Name -eq $u.Name })) { continue }
        $ni = New-Object AIO.UserItem; $ni.Name = $u.Name; if ($u.Group) { $ni.Group = $u.Group }; $script:Users.Add($ni)
    }
    if ($d.Services) {
        foreach ($sv in @($d.Services)) {
            if (-not $sv.Name) { continue }
            $ex = $script:ServiceItems | Where-Object { $_.Name -eq $sv.Name } | Select-Object -First 1
            if ($ex) { $ex.NewStart = $sv.Start }
            else {
                $it = New-Object AIO.ServiceItem; $it.Name = $sv.Name; $it.Display = $sv.Name; $it.Original = '?'; $it.NewStart = $sv.Start
                $it.add_PropertyChanged({ Update-Empty }); $script:ServiceItems.Add($it)
            }
        }
    }
    if ($d.Profiles) {
        foreach ($pp in $d.Profiles.PSObject.Properties) {
            $st = @{}; foreach ($q in $pp.Value.PSObject.Properties) { $st[$q.Name] = [bool]$q.Value }
            $script:Profiles[$pp.Name] = $st
            if (-not $script:ProfileNames.Contains($pp.Name)) { $script:ProfileNames.Add($pp.Name) }
        }
    }
    $ui.GridPost.Items.Refresh()
    Update-Empty
    return $script:missingPaths
}
$ui.BtnSavePreset.Add_Click({
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = 'AIO Builder ön ayarı (*.json)|*.json'; $dlg.FileName = 'AIO_onayar.json'
    if ($dlg.ShowDialog($window)) {
        try { Save-Preset $dlg.FileName; Show-Msg "Ön ayar kaydedildi:`n$($dlg.FileName)" | Out-Null }
        catch { Show-Msg "Kaydedilemedi: $($_.Exception.Message)" 'Error' | Out-Null }
    }
})
$ui.BtnLoadPreset.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'AIO Builder ön ayarı (*.json)|*.json'
    if ($dlg.ShowDialog($window)) {
        try {
            $miss = @(Import-Preset $dlg.FileName)
            $msg = 'Ön ayar yüklendi.'
            if ($miss.Count) { $msg += "`n`nBulunamayan dosya/klasörler atlandı:`n" + ($miss -join "`n") }
            Show-Msg $msg | Out-Null
        } catch { Show-Msg "Yüklenemedi: $($_.Exception.Message)" 'Error' | Out-Null }
    }
})

$ui.BtnAddSetupLang.Add_Click({
    $src = $ui.CmbLangIso.SelectedItem
    if (-not $src) { Show-Msg 'Önce açılır listeden bir ISO seç. (ISO''yu Kaynak ISO''lar sayfasından ekleyebilirsin.)' | Out-Null; return }
    $base = $ui.CmbBase.SelectedItem
    if ($base -and $src.Path -eq $base.Path) { Show-Msg 'Bu ISO zaten temel ISO; dili varsayılan olarak menüde.' | Out-Null; return }
    if (-not $src.Lang) { Show-Msg 'Bu ISO''nun dili algılanamadı.' 'Warning' | Out-Null; return }
    $taken = @($script:SetupLangs | ForEach-Object { $_.Lang.ToLower() })
    if ($base) { $taken += $base.Lang.ToLower() }
    if ($taken -contains $src.Lang.ToLower()) { Show-Msg "$(Get-LangName $src.Lang) dili zaten menüde var." 'Warning' | Out-Null; return }
    $sl = New-Object AIO.SetupLang
    $sl.IsoPath = $src.Path; $sl.IsoName = [IO.Path]::GetFileName($src.Path); $sl.Lang = $src.Lang
    $sl.Family = $src.Family; $sl.Arch = $src.Arch
    $sl.Title = "Windows Setup - $(Get-LangName $src.Lang)"
    $script:SetupLangs.Add($sl); Update-Empty
})
$ui.BtnRemoveSetupLang.Add_Click({
    foreach ($d in @($ui.GridSetupLangs.SelectedItems)) { [void]$script:SetupLangs.Remove($d) }; Update-Empty
})
$ui.CmbBase.Add_SelectionChanged({
    $b = $ui.CmbBase.SelectedItem
    if ($b) { foreach ($sl in @($script:SetupLangs | Where-Object { $_.IsoPath -eq $b.Path -or $_.Lang -eq $b.Lang })) { [void]$script:SetupLangs.Remove($sl) } }
    Update-Empty
})
$ui.BtnRemoveLang.Add_Click({
    foreach ($d in @($ui.GridLangs.SelectedItems)) { [void]$script:Langs.Remove($d) }; Update-Empty
})

$window.Add_Drop({
    param($s, $e)
    $files = $e.Data.GetData([System.Windows.DataFormats]::FileDrop)
    if (-not $files) { return }
    $isos = @($files | Where-Object { $_ -like '*.iso' })
    foreach ($f in $files) {
        if (Test-Path -LiteralPath $f -PathType Container) { Add-DriverFolder $f }
        elseif ($f -like '*.msu') { Add-UpdateFile $f }
        elseif ($f -like '*.reg') { Add-RegItem $f }
        elseif ($f -like '*.cab') {
            if ([IO.Path]::GetFileName($f) -match '(?i)language-pack|^lp\.cab$|languagefeatures') { Add-LangPack $f } else { Add-UpdateFile $f }
        }
    }
    if ($isos.Count) { Add-IsoPaths $isos }
})

$ui.BtnBrowseOut.Add_Click({
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = 'ISO dosyası (*.iso)|*.iso'
    $dlg.FileName = [IO.Path]::GetFileName($ui.TxtOutIso.Text)
    if ($dlg.ShowDialog($window)) { $ui.TxtOutIso.Text = $dlg.FileName }
})
$ui.BtnBrowseWork.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Çalışma klasörünü seç (bol boş alanı olan bir disk)'
    if ($dlg.ShowDialog() -eq 'OK') { $ui.TxtWorkDir.Text = Join-Path $dlg.SelectedPath 'AIO_Work' }
})
$ui.BtnBrowseOsc.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'oscdimg.exe|oscdimg.exe'
    if ($dlg.ShowDialog($window)) { $ui.TxtOscdimg.Text = $dlg.FileName }
})
function Start-AdkInstall {
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor, lütfen bekle.' 'Warning' | Out-Null; return }
    $q = "Windows ADK kurulum programı Microsoft'tan indirilecek (go.microsoft.com, ~2 MB) ve yalnızca 'Deployment Tools' bileşeni sessizce kurulacak (internetten yaklaşık 100 MB indirir).`n`nDevam edilsin mi?"
    if ((Show-Msg $q 'Question' 'YesNo') -ne 'Yes') { return }
    $ui.TxtOscStatus.Text = 'Windows ADK indiriliyor ve kuruluyor… (ilerleme: Oluştur → Günlük)'
    $script:StartTime = Get-Date; $script:BuildRunning = $true
    $script:StepNo = 0; $script:StepTotal = 2; $ui.PbMain.Value = 0
    Set-Busy $true; $ui.BtnInstallAdk.IsEnabled = $false; $ui.BtnCancel.IsEnabled = $false
    Add-Log 'Windows ADK otomatik kurulumu başlıyor' 'step'
    Start-Worker $AdkBody @{} {
        param($err)
        $script:BuildRunning = $false
        Set-Busy $false; $ui.BtnInstallAdk.IsEnabled = $true
        if ($err) {
            Add-Log "✖ $err" 'err'; $ui.TxtStep.Text = 'ADK kurulamadı'
            Update-OscStatus
            Show-Msg "Windows ADK kurulamadı:`n`n$err" 'Error' | Out-Null
        } else {
            $ui.TxtOscdimg.Text = $script:Sync.Result.Oscdimg
            $ui.PbMain.Value = 100; $ui.TxtPercent.Text = '100%'; $ui.TxtStep.Text = 'Windows ADK kuruldu'
            Show-Msg 'Windows ADK (Deployment Tools) kuruldu, oscdimg hazır.' | Out-Null
        }
    }
}
$ui.BtnInstallAdk.Add_Click({ Start-AdkInstall })

$ui.TxtWorkDir.Add_TextChanged({ Update-Free })
$ui.TxtOscdimg.Add_TextChanged({ Update-OscStatus })

$ui.BtnSaveLog.Add_Click({
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = 'Metin dosyası (*.txt)|*.txt'
    $dlg.FileName = 'AIO_Builder_' + (Get-Date -Format 'yyyyMMdd_HHmm') + '.txt'
    if ($dlg.ShowDialog($window)) { [IO.File]::WriteAllText($dlg.FileName, $script:LogText.ToString(), [Text.Encoding]::UTF8) }
})
$ui.BtnOpenOut.Add_Click({
    $p = $script:LastOutput
    if ($p -and (Test-Path -LiteralPath $p)) {
        if (Test-Path -LiteralPath $p -PathType Leaf) { Start-Process explorer.exe "/select,`"$p`"" } else { Start-Process explorer.exe "`"$p`"" }
    } else {
        $d = Split-Path -Parent $ui.TxtOutIso.Text
        if ($d -and (Test-Path -LiteralPath $d)) { Start-Process explorer.exe "`"$d`"" }
    }
})

# ============================================================ Özet ve oluşturma
function Get-Selected { @($script:Editions | Where-Object Selected) }

$DriverCache = Join-Path $env:ProgramData 'WindowsAIOBuilder\DriverCache'
function Get-AutoPackKeys {
    $k = @()
    if ($ui.ChkAutoIntelVMD.IsChecked) { $k += 'IntelVMD' }
    if ($ui.ChkAutoIntelRST.IsChecked) { $k += 'IntelRST' }
    if ($ui.ChkAutoAMD.IsChecked)      { $k += 'AMDRAID' }
    $hasWin7 = [bool](Get-Selected | Where-Object Family -eq 'Windows 7')
    if ($ui.ChkAutoWin7.IsChecked -and $hasWin7)   { $k += 'Win7NVMe' }
    if ($ui.ChkAutoIntelUsb3.IsChecked -and $hasWin7) { $k += 'Win7IntelUSB3' }
    if ($ui.ChkAutoFresco.IsChecked -and $hasWin7) { $k += 'Win7Fresco' }
    return $k
}

function Update-Summary {
    $sel = Get-Selected
    $base = $ui.CmbBase.SelectedItem
    $groups = ($sel | Group-Object Family | ForEach-Object { "$($_.Name) ×$($_.Count)" }) -join ', '
    $comp = if ($ui.CmbCompress.SelectedIndex -eq 1) { 'ESD (recovery)' } else { 'WIM (maksimum)' }
    $out = if ($ui.ChkFolderOnly.IsChecked) { "Klasör: $(Join-Path $ui.TxtWorkDir.Text 'media')" } else { $ui.TxtOutIso.Text }
    $lines = @(
        "Seçili imaj:   $($sel.Count)   $(if ($groups) { "($groups)" })",
        "Temel ISO:     $(if ($base) { $base.Label } else { '—' })",
        "Kurulum dili:  $(if ($base) { Get-LangName $base.Lang } else { '—' })$(($script:SetupLangs | ForEach-Object { ', ' + (Get-LangName $_.Lang) }) -join '')$(if ($script:SetupLangs.Count) { '   (önyüklemede menü)' })",
        "Sürücüler:     $($script:Drivers.Count) klasör   ·   Dil paketleri: $($script:Langs.Count)$(if (Test-Opt 'ChkUupLang') { ' + indirilecek: ' + ((Get-UupLangList) -join ', ') })",
        "Otomatik:      $(if (@(Get-AutoPackKeys).Count) { ((Get-AutoPackKeys) -replace 'IntelVMD','Intel VMD' -replace 'IntelRST','Intel RST' -replace 'AMDRAID','AMD RAID' -replace 'Win7NVMe','Win7 NVMe' -replace 'Win7IntelUSB3','Win7 Intel USB3' -replace 'Win7Fresco','Win7 Fresco USB3') -join ', ' } else { 'yok' })$(if (Test-Opt 'ChkAutoCU') { ' + en son toplu güncelleme' })",
        "Güncellemeler: $($script:Updates.Count) dosya$(if (@($script:CatUpd | Where-Object Selected).Count) { ' + listeden ' + @($script:CatUpd | Where-Object Selected).Count })$(if (Test-Opt 'ChkAutoNetCU') { ' + .NET' })$(if (Test-Opt 'ChkAutoLegacy') { ' + Win7/8.1 son güncellemeler' })$(if (Test-Opt 'ChkAutoDefender') { ' + Defender' })   ·   Kurulum sonrası: $($script:PostItems.Count) dosya",
        "Bileşenler:    $(Get-ImageSummary)$(if (@($sel | Where-Object { $_.Profile -ne $ProfCurrent }).Count) { '   · profiller: ' + (@($sel | Group-Object Profile | ForEach-Object { "$($_.Name) ×$($_.Count)" }) -join ', ') })",
        "Sürüm:         $(@($sel | Where-Object TargetEdition).Count) yükseltme · $(@($sel | Where-Object ProductKey).Count) ürün anahtarı",
        "Kişisel:       $(Get-PersonalSummary)",
        "Katılımsız:    $(if (Test-Opt 'ChkUnattend') { 'açık' + $(if ($ui.TxtUaUser.Text.Trim()) { ' · kullanıcı: ' + $ui.TxtUaUser.Text.Trim() } else { '' }) + $(if ($script:Users.Count) { " · +$($script:Users.Count) kullanıcı" }) + $(if ($ui.CmbJoin.SelectedIndex -gt 0) { ' · ' + $ui.CmbJoin.Text + ': ' + $ui.TxtJoinName.Text.Trim() }) } else { 'kapalı' })$(if ($ui.TxtWifiSsid.Text.Trim()) { ' · Wi-Fi: ' + $ui.TxtWifiSsid.Text.Trim() })",
        "Sıkıştırma:    $comp",
        "Çıktı:         $out")
    $ui.TxtSummary.Text = $lines -join "`n"
}

function Test-BuildInput {
    $sel = Get-Selected
    if (-not $sel.Count) { return 'Hiç sürüm seçilmedi. Kaynak ISO''lar sayfasından ISO ekleyip sürüm seç.' }
    $base = $ui.CmbBase.SelectedItem
    if (-not $base) { return 'Ayarlar sayfasından temel ISO''yu seç.' }
    $badArch = @($sel | Where-Object { $_.Arch -ne $base.Arch })
    if ($badArch.Count) {
        return "Seçili imajlar temel ISO ile aynı mimaride olmalı ($($base.Arch)). Uyumsuz:`n`n" +
               (($badArch | ForEach-Object { "• $($_.DisplayName) ($($_.Arch))" }) -join "`n")
    }
    if ($ui.CmbCompress.SelectedIndex -eq 1 -and $base.Family -in 'Windows 7', 'Windows 8') {
        return 'Windows 7/8 kurulum programı install.esd okuyamaz. WIM seç ya da temel ISO olarak Windows 8.1/10/11 kullan.'
    }
    $badLang = @($script:SetupLangs | Where-Object { $_.Arch -ne $base.Arch })
    if ($badLang.Count) { return "Kurulum dili ISO'ları temel ISO ile aynı mimaride olmalı ($($base.Arch)): " + (($badLang | ForEach-Object Lang) -join ', ') }
    if (@($script:SetupLangs | Where-Object { -not $_.Title.Trim() -or $_.Title -match '"' }).Count) { return 'Kurulum dili menü adları boş olamaz ve tırnak (") içeremez.' }
    if ($script:SetupLangs.Count -and $ui.ChkSetupUnattend.IsChecked) {
        $langs = @($base.Lang) + @($script:SetupLangs | ForEach-Object Lang)
        $have = @($sel | ForEach-Object Lang) + @($script:Langs | ForEach-Object Lang) + @(if (Test-Opt 'ChkUupLang') { Get-UupLangList })
        $missing = @($langs | Where-Object { $have -notcontains $_.ToLower() -and $have -notcontains $_ })
        if ($missing.Count) {
            $q = "Şu kurulum dilleri hiçbir seçili imajda ve dil paketinde yok:`n$($missing -join ', ')`n`n" +
                 "Bu dillerle kurulum o dilde yapılır, ancak kurulan Windows imajın kendi dilinde açılır (bölge ve klavye yine ayarlanır). Devam edilsin mi?"
            if ((Show-Msg $q 'Question' 'YesNo') -ne 'Yes') { return 'İptal edildi.' }
        }
    }
    if (Test-Opt 'ChkUnattend') {
        $u = $ui.TxtUaUser.Text.Trim()
        if ($u -and ($u -match '["/\\\[\]:;|=,+*?<>@]' -or $u.Length -gt 20)) { return 'Kullanıcı adı en fazla 20 karakter olmalı ve " / \ [ ] : ; | = , + * ? < > @ içeremez.' }
        $c = $ui.TxtUaComputer.Text.Trim()
        if ($c -and ($c -notmatch '^[A-Za-z0-9-]{1,15}$' -or $c -match '^\d+$')) { return 'Bilgisayar adı 1–15 karakter, yalnızca harf/rakam/tire olmalı (sadece rakam olamaz).' }
        if ((Test-Opt 'ChkUaAutoLogon') -and -not $u) { return 'Otomatik oturum açma için kullanıcı adı gerekli.' }
    }
    $userRx = '["/\\\[\]:;|=,+*?<>@]'
    foreach ($u in $script:Users) {
        $n = $u.Name.Trim()
        if (-not $n) { continue }
        if ($n -match $userRx -or $n.Length -gt 20) { return "Ek kullanıcı adı geçersiz: $n (en fazla 20 karakter, özel karakter yok)" }
    }
    $allU = @(@($ui.TxtUaUser.Text.Trim()) + @($script:Users | ForEach-Object { $_.Name.Trim() }) | Where-Object { $_ })
    if (@($allU | Select-Object -Unique).Count -ne $allU.Count) { return 'Aynı kullanıcı adı birden fazla kez kullanılmış.' }
    if ($script:Users.Count -and -not (Test-Opt 'ChkUnattend')) { return 'Ek kullanıcılar için Katılımsız Kurulum → "yanıt dosyası oluştur" seçeneğini aç.' }
    if ((Test-Opt 'ChkUnattend') -and $ui.CmbJoin.SelectedIndex -gt 0) {
        $jn = $ui.TxtJoinName.Text.Trim()
        if (-not $jn) { return 'Çalışma grubu / etki alanı adını yaz.' }
        if ($ui.CmbJoin.SelectedIndex -eq 1 -and ($jn.Length -gt 15 -or $jn -match '[\s\\/:*?"<>|]')) { return 'Çalışma grubu adı en fazla 15 karakter olmalı, boşluk ve özel karakter içermemeli.' }
        if ($ui.CmbJoin.SelectedIndex -eq 2 -and (-not $ui.TxtJoinUser.Text.Trim() -or -not $ui.TxtJoinPass.Text)) { return 'Etki alanına katılmak için yetkili kullanıcı adı ve parolası gerekli.' }
    }
    $ssid = $ui.TxtWifiSsid.Text.Trim()
    if ($ssid) {
        if ([Text.Encoding]::UTF8.GetByteCount($ssid) -gt 32) { return 'Wi-Fi ağ adı (SSID) en fazla 32 bayt olabilir.' }
        $wp = $ui.TxtWifiPass.Text
        if ($ui.CmbWifiAuth.SelectedIndex -ne 2 -and ($wp.Length -lt 8 -or $wp.Length -gt 63)) { return 'Wi-Fi parolası 8–63 karakter olmalı.' }
    }
    foreach ($e in $sel) {
        $k = ([string]$e.ProductKey).Trim()
        if ($k -and $k -notmatch '^([A-Za-z0-9]{5}-){4}[A-Za-z0-9]{5}$') { return "Ürün anahtarı biçimi geçersiz ($($e.DisplayName)). Örnek: XXXXX-XXXXX-XXXXX-XXXXX-XXXXX" }
        if ($e.Profile -ne $ProfCurrent -and $e.Profile -ne $ProfNone -and -not $script:Profiles.ContainsKey($e.Profile)) { $e.Profile = $ProfCurrent }
    }
    foreach ($c in $script:CopyItems) {
        $d = ([string]$c.Info).Trim()
        if ($d -notmatch '^[Cc]:\\' -or $d -match '\.\.' -or $d -match '[*?"<>|]') { return "Kopyalama hedefi C:\ ile başlamalı ve geçerli bir yol olmalı: $d" }
        if (-not (Test-Path -LiteralPath $c.Path)) { return "Kopyalanacak kaynak bulunamadı: $($c.Path)" }
    }
    foreach ($r in $script:RegItems) { if (-not (Test-Path -LiteralPath $r.Path)) { return ".reg dosyası bulunamadı: $($r.Path)" } }
    foreach ($n in 'TxtAssoc', 'TxtLayoutXml', 'TxtLayoutJson', 'TxtOemLogo', 'TxtWallpaper', 'TxtLockscreen', 'TxtFodSrc') {
        $v = $ui[$n].Text.Trim()
        if ($v -and -not (Test-Path -LiteralPath $v)) { return "Dosya bulunamadı: $v" }
    }
    if (Test-Opt 'ChkUupLang') {
        $ul = @(Get-UupLangList)
        if (-not $ul.Count) { return 'İndirilecek dil kodlarını yaz (ör. tr-tr, de-de).' }
        $badL = @($ul | Where-Object { $_ -notmatch '^[a-z]{2,3}-[a-z]{2,4}(-[a-z]{2,4})?$' })
        if ($badL.Count) { return "Geçersiz dil kodu: $($badL -join ', ') (örnek: tr-tr)" }
        if (-not @($sel | Where-Object { $_.Family -in 'Windows 10', 'Windows 11' }).Count) { return 'Dil paketi indirme yalnızca Windows 10 / 11 sürümleri için çalışır; seçili Windows 10/11 sürümü yok.' }
    }
    if (($ui.TxtFodSrc.Text.Trim() -or (Test-Opt 'ChkUupLang')) -and -not $ui.ChkSetLang.IsChecked -and -not $script:Langs.Count -and -not (Test-Opt 'ChkUupLang')) {
        return 'Dil özellikleri için önce bir dil paketi ekle veya "Varsayılan dil ve bölge yap" seçeneğini aç (hangi dillerin ekleneceği buradan anlaşılır).'
    }
    $empty = @($sel | Where-Object { -not $_.DisplayName.Trim() })
    if ($empty.Count) { return 'Boş isimli imaj var; her sürüme bir ad ver.' }
    if (-not $ui.TxtWorkDir.Text) { return 'Çalışma klasörünü belirt.' }
    if (-not $ui.ChkFolderOnly.IsChecked) {
        if (-not $ui.TxtOutIso.Text -or $ui.TxtOutIso.Text -notlike '*.iso') { return 'Geçerli bir çıktı ISO yolu belirt.' }
        if (-not $ui.TxtOscdimg.Text -or -not (Test-Path -LiteralPath $ui.TxtOscdimg.Text)) {
            if ((Show-Msg "ISO oluşturmak için gereken oscdimg.exe bulunamadı.`n`nWindows ADK otomatik indirilip kurulsun mu?" 'Question' 'YesNo') -eq 'Yes') {
                Start-AdkInstall
                return 'Windows ADK kuruluyor. Kurulum bitince “AIO Oluştur” düğmesine tekrar bas.'
            }
            return "oscdimg.exe yok. Ayarlar → Araçlar'dan yolunu göster ya da 'sadece klasör hazırla' seçeneğini aç."
        }
    }
    if ($ui.ChkSetLang.IsChecked -and $ui.TxtDefLang.Text -notmatch '^[a-zA-Z]{2,3}-[a-zA-Z]{2,4}$') { return 'Varsayılan dil kodu geçersiz (örnek: tr-TR).' }
    $workRoot = [IO.Path]::GetFullPath($ui.TxtWorkDir.Text)
    if ($workRoot.TrimEnd('\').Length -le 3) { return 'Çalışma klasörü bir sürücünün kökü olamaz (ör. D:\AIO_Work kullan).' }
    return $null
}

$ui.BtnStart.Add_Click({
    Update-Summary
    $err = Test-BuildInput
    if ($err) { Show-Msg $err 'Warning' | Out-Null; return }
    if ($script:Job) { Show-Msg 'Başka bir işlem sürüyor.' 'Warning' | Out-Null; return }
    $workDir = [IO.Path]::GetFullPath($ui.TxtWorkDir.Text)
    if ((Test-Path -LiteralPath (Join-Path $workDir 'media'))) {
        if ((Show-Msg "Çalışma klasöründeki önceki 'media' klasörü silinecek:`n$workDir\media`n`nDevam edilsin mi?" 'Question' 'YesNo') -ne 'Yes') { return }
    }
    $base = $ui.CmbBase.SelectedItem
    $label = ($ui.TxtLabel.Text -replace '[^A-Za-z0-9_]', '_'); if (-not $label) { $label = 'WIN_AIO' }
    if ($label.Length -gt 32) { $label = $label.Substring(0, 32) }

    $jobArgs = @{
        Editions = @(Get-Selected | ForEach-Object { @{ IsoPath = $_.IsoPath; ImageRel = $_.ImageRel; Index = $_.Index; Name = $_.DisplayName; Family = $_.Family; Arch = $_.Arch; Size = $_.Size; Build = $_.Build
                                                        Image = (Get-EditionImage $_.Profile); TargetEdition = [string]$_.TargetEdition; ProductKey = ([string]$_.ProductKey).Trim().ToUpper() } })
        Drivers  = @($script:Drivers | ForEach-Object { @{ Path = $_.Path; Target = $_.Target; ArchTarget = $_.ArchTarget } })
        Langs    = @($script:Langs | ForEach-Object { @{ Path = $_.Path; Target = $_.Target; ArchTarget = $_.ArchTarget; Lang = $_.Lang } })
        SetupLangs = @($script:SetupLangs | ForEach-Object { @{ IsoPath = $_.IsoPath; Lang = $_.Lang; Title = $_.Title.Trim(); Family = $_.Family; Arch = $_.Arch } })
        SetupUnattend = [bool]$ui.ChkSetupUnattend.IsChecked
        LangChoice = [bool]$ui.ChkLangChoice.IsChecked
        BaseLang = $base.Lang; BaseTitle = "Windows Setup - $(Get-LangName $base.Lang)"
        BaseIso = $base.Path; BaseFamily = $base.Family; BaseArch = $base.Arch
        WorkDir = $workDir; OutIso = $ui.TxtOutIso.Text; Label = $label
        Compression = $(if ($ui.CmbCompress.SelectedIndex -eq 1) { 'esd' } else { 'wim' })
        DriversInstall = [bool]$ui.ChkDrvInstall.IsChecked; DriversBoot = [bool]$ui.ChkDrvBoot.IsChecked; ForceUnsigned = [bool]$ui.ChkDrvUnsigned.IsChecked
        DefaultLang = $(if ($ui.ChkSetLang.IsChecked) { $ui.TxtDefLang.Text } else { '' })
        RemoveEi = [bool]$ui.ChkRemoveEi.IsChecked; BypassW11 = [bool]$ui.ChkBypass.IsChecked
        Split = [bool]$ui.ChkSplit.IsChecked; Cleanup = [bool]$ui.ChkCleanup.IsChecked
        FolderOnly = [bool]$ui.ChkFolderOnly.IsChecked; Oscdimg = $ui.TxtOscdimg.Text; ToolsDir = $ToolsDir
        AutoPacks = @(Get-AutoPackKeys); CacheDir = $DriverCache
        AutoCU = Test-Opt 'ChkAutoCU'; RebuildWim = Test-Opt 'ChkRebuildWim'
        Updates = @($script:Updates | ForEach-Object { @{ Path = $_.Path; Target = $_.Target; ArchTarget = $_.ArchTarget } })
        Unattend = (Get-UnattendOptions); Personal = (Get-PersonalOptions)
        Post = @($script:PostItems | ForEach-Object { @{ Path = $_.Path; Command = (Get-PostCommand $_.Path ([string]$_.Info)); When = $_.When } })
        PostCleanup = Test-Opt 'ChkPostCleanup'
        CatUpdates = @(Get-CatUpdSelection)
        AutoNetCU = Test-Opt 'ChkAutoNetCU'; AutoLegacy = Test-Opt 'ChkAutoLegacy'; AutoDefender = Test-Opt 'ChkAutoDefender'
        Uup = $(if (Test-Opt 'ChkUupLang') {
            $ff = @(); foreach ($p in @(@('ChkFodBasic', 'Basic'), @('ChkFodHand', 'Handwriting'), @('ChkFodOcr', 'OCR'), @('ChkFodSpeech', 'Speech'), @('ChkFodTts', 'TextToSpeech'))) { if (Test-Opt $p[0]) { $ff += $p[1] } }
            @{ Langs = @(Get-UupLangList); Features = $ff }
        } else { $null })
        Wifi = $(if ($ui.TxtWifiSsid.Text.Trim()) { @{ Ssid = $ui.TxtWifiSsid.Text.Trim(); Pass = $ui.TxtWifiPass.Text; Auth = @('WPA2PSK', 'WPA3SAE', 'open')[[math]::Max(0, $ui.CmbWifiAuth.SelectedIndex)] } } else { $null })
        Fod = $(if ($ui.TxtFodSrc.Text.Trim()) {
            $ff = @(); foreach ($p in @(@('ChkFodBasic', 'Basic'), @('ChkFodHand', 'Handwriting'), @('ChkFodOcr', 'OCR'), @('ChkFodSpeech', 'Speech'), @('ChkFodTts', 'TextToSpeech'))) { if (Test-Opt $p[0]) { $ff += $p[1] } }
            if ($ff.Count -or (Test-Opt 'ChkFodLxp')) { @{ Source = $ui.TxtFodSrc.Text.Trim(); Features = $ff; Lxp = Test-Opt 'ChkFodLxp' } } else { $null }
        } else { $null })
    }

    $ui.LogPara.Inlines.Clear(); [void]$script:LogText.Clear()
    Add-Log "Windows AIO Builder $AppVersion · $($jobArgs.Editions.Count) imaj · temel: $($base.Label)" 'step'
    $script:BuildRunning = $true
    $script:StartTime = Get-Date
    $script:StepNo = 0; $script:StepTotal = 1
    $ui.PbMain.Value = 0; $ui.TxtPercent.Text = '0%'; $ui.TxtStep.Text = 'Başlatılıyor…'; Reset-SideBars
    Set-Busy $true
    Start-Worker $BuildBody $jobArgs {
        param($err)
        $script:BuildRunning = $false
        Set-Busy $false
        if ($err) {
            $ui.TxtStep.Text = 'Başarısız'; $ui.TxtSub.Text = $err
            Add-Log "✖ $err" 'err'
            Show-Msg "İşlem tamamlanamadı:`n`n$err" 'Error' | Out-Null
        } else {
            $script:LastOutput = $script:Sync.Result.Output
            $ui.PbMain.Value = 100; $ui.TxtPercent.Text = '100%'
            $ui.TxtStep.Text = 'Tamamlandı'; $ui.TxtSub.Text = $script:LastOutput
            Show-Msg "AIO başarıyla oluşturuldu:`n`n$($script:LastOutput)" | Out-Null
        }
    }
})

$ui.BtnCancel.Add_Click({
    if ((Show-Msg 'Çalışan işlem iptal edilsin mi? Bağlı imajlar atılacak.' 'Question' 'YesNo') -ne 'Yes') { return }
    $script:Sync.Cancel = $true
    $ui.TxtStep.Text = 'İptal ediliyor, temizlik yapılıyor…'
    $p = $script:Sync.Proc
    if ($p) { try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch { } }
})

$window.Add_Closing({
    param($s, $e)
    if ($script:Job) {
        $e.Cancel = $true
        Show-Msg 'Bir işlem sürüyor. Önce Oluştur sayfasından iptal et ve temizliğin bitmesini bekle.' 'Warning' | Out-Null
    }
})

# Çıkışta temizlik: yarım kalan işlemlerden kalanlar kaldırılır.
# Dokunulmayanlar: indirme önbelleği (ProgramData), UUP indirmeleri (devam için), oluşturulan ISO / kurulum klasörü.
function Invoke-ExitCleanup {
    $log = New-Object System.Collections.Generic.List[string]
    $run = { param($exe, $arg) try { $p = Start-Process -FilePath $exe -ArgumentList $arg -WindowStyle Hidden -PassThru -Wait; $p.ExitCode } catch { -1 } }
    if ($isAdmin) {
        # 1) Yüklü kalmış kayıt defteri kovanları
        foreach ($h in 'AIO_SOFT', 'AIO_SYS', 'AIO_DEF', 'AIO_UDEF', 'AIO_SVCREAD') {
            if (Test-Path -LiteralPath "Registry::HKEY_LOCAL_MACHINE\$h") {
                [GC]::Collect(); [GC]::WaitForPendingFinalizers()
                if ((& $run 'reg.exe' "unload HKLM\$h") -eq 0) { $log.Add("kovan $h") }
            }
        }
        # 2) Çalışma klasöründe bağlı kalmış imajlar (değişiklikler atılır)
        $wd = $null; try { $wd = [IO.Path]::GetFullPath($ui.TxtWorkDir.Text).TrimEnd('\') } catch { }
        if ($wd) {
            try {
                foreach ($m in @(Get-WindowsImage -Mounted -ErrorAction Stop)) {
                    if ($m.Path -like "$wd\*" -or $m.Path -like "$env:SystemDrive\AIO_Mount\*") {
                        if ((& $run "$env:SystemRoot\System32\dism.exe" "/Unmount-Image /MountDir:`"$($m.Path)`" /Discard") -eq 0) { $log.Add("imaj $($m.Path)") }
                    }
                }
            } catch { }
            [void](& $run "$env:SystemRoot\System32\dism.exe" '/Cleanup-Wim')
        }
        # 3) Programın kaynak listesindeki ISO'lardan bağlı kalanlar
        $isos = @(@($script:Editions | ForEach-Object IsoPath) + @($script:SetupLangs | ForEach-Object IsoPath) | Where-Object { $_ } | Select-Object -Unique)
        foreach ($i in $isos) {
            try {
                $di = Get-DiskImage -ImagePath $i -ErrorAction Stop
                if ($di.Attached) { Dismount-DiskImage -ImagePath $i -ErrorAction Stop | Out-Null; $log.Add("ISO $([IO.Path]::GetFileName($i))") }
            } catch { }
        }
        # 4) Geçici dosya ve klasörler
        if ($wd -and (Test-Path -LiteralPath $wd)) {
            $junk = @('mount', 'svc_mount', 'iso_media', 'lp_expand', 'install_tmp.wim', 'install_rebuild.wim', 'svc_tmp.wim', 'svc_SYSTEM') |
                ForEach-Object { Join-Path $wd $_ }
            $junk += @(Get-ChildItem -LiteralPath $wd -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like 'defender_*' -or $_.Name -like 'aio_reg_*.reg' -or $_.Name -like 'svc_SYSTEM*' } | ForEach-Object FullName)
            foreach ($j in $junk) {
                if (Test-Path -LiteralPath $j) {
                    try { Remove-Item -LiteralPath $j -Recurse -Force -ErrorAction Stop; $log.Add("silindi $([IO.Path]::GetFileName($j))") } catch { }
                }
            }
            # Boş kaldıysa çalışma klasörünü de kaldır
            if (-not @(Get-ChildItem -LiteralPath $wd -Force -ErrorAction SilentlyContinue).Count) { Remove-Item -LiteralPath $wd -Force -ErrorAction SilentlyContinue }
        }
        $mr = Join-Path $env:SystemDrive 'AIO_Mount'
        if (Test-Path -LiteralPath $mr) {
            foreach ($j in 'mount', 'svc_mount') {
                $p = Join-Path $mr $j
                if (Test-Path -LiteralPath $p) { try { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop; $log.Add("silindi AIO_Mount\$j") } catch { } }
            }
            if (-not @(Get-ChildItem -LiteralPath $mr -Force -ErrorAction SilentlyContinue).Count) { Remove-Item -LiteralPath $mr -Force -ErrorAction SilentlyContinue }
        }
        # 5) UUP dönüştürücüsünün yarım kalan geçici klasörleri (indirilen UUPs korunur)
        $uupRoot = Join-Path ($env:SystemDrive + '\') 'AIO_UUP'
        if ($uupRoot -and (Test-Path -LiteralPath $uupRoot)) {
            foreach ($d in @(Get-ChildItem -LiteralPath $uupRoot -Directory -ErrorAction SilentlyContinue)) {
                foreach ($t in 'temp', 'ISOFOLDER', 'uupdump_package.zip') {
                    $tp = Join-Path $d.FullName $t
                    if (Test-Path -LiteralPath $tp) { try { Remove-Item -LiteralPath $tp -Recurse -Force -ErrorAction Stop; $log.Add("UUP geçici $($d.Name)\$t") } catch { } }
                }
            }
        }
    }
    # 6) Programın kendi %TEMP% kalıntıları (önceki çökmüş oturumlar; açık olanlar atlanır)
    foreach ($d in @(Get-ChildItem -LiteralPath ([IO.Path]::GetTempPath()) -Directory -Filter 'WindowsAIOBuilder_*' -ErrorAction SilentlyContinue)) {
        if ($AppDir -and $d.FullName.TrimEnd('\') -eq ([string]$AppDir).TrimEnd('\')) { continue }
        if ($d.LastWriteTime -lt (Get-Date).AddHours(-1)) { try { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop; $log.Add("temp $($d.Name)") } catch { } }
    }
    return $log
}
$window.Add_Closed({ if (-not $Snapshot) { try { [void](Invoke-ExitCleanup) } catch { } } })

# ============================================================ Başlangıç değerleri
$ui.TxtVersion.Text = "Sürüm $AppVersion"
$ui.TxtAboutVer.Text = "Windows AIO Builder $AppVersion"
if ($AppIcon -and (Test-Path -LiteralPath $AppIcon)) {
    try {
        Add-Type -AssemblyName System.Drawing
        $ic = [System.Drawing.Icon]::ExtractAssociatedIcon($AppIcon)
        $window.Icon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($ic.Handle,
            [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
    } catch { }
}
if ($isAdmin) { $ui.TxtAdmin.Text = '● Yönetici olarak çalışıyor'; $ui.TxtAdmin.Foreground = '#3DD68C' }
else { $ui.TxtAdmin.Text = '● Yönetici değil (DISM çalışmaz)'; $ui.TxtAdmin.Foreground = '#FF6B6B' }
$ui.TxtOutIso.Text = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Windows_AIO.iso'
$bestDrive = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue |
    Where-Object { $_.Free -and $_.Root -match '^[A-Z]:\\$' -and (New-Object IO.DriveInfo $_.Root).DriveType -eq 'Fixed' } |
    Sort-Object Free -Descending | Select-Object -First 1
$ui.TxtWorkDir.Text = "$env:SystemDrive\AIO_Work"   # varsayılan: tüm işlemler sistem sürücüsünde
$ui.TxtOscdimg.Text = Find-Oscdimg
$ui.TxtIsoDir.Text = "$env:SystemDrive\Windows_ISO"
$ui.BtnIsoCancel.IsEnabled = $false
$ui.PageSub.Text = $pageInfo[0].S
Update-OscStatus
Update-Free
Update-Empty
Add-Log "Windows AIO Builder $AppVersion hazır." 'ok'

$window.Dispatcher.Add_UnhandledException({
    param($s, $e)
    $e.Handled = $true
    try { Add-Log "Beklenmeyen hata: $($e.Exception.Message)" 'err' } catch { }
})

# ============================================================ Test görüntüsü modu
function Save-Snapshots {
    $i = 0
    foreach ($n in (@($navs | Select-Object -Skip 1) + $navs[0])) {
        $ui[$n].IsChecked = $true
        $window.UpdateLayout()
        $window.Dispatcher.Invoke([action]{ }, 'Background')
        $w = [int]$ui.Root.ActualWidth; $h = [int]$ui.Root.ActualHeight
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($ui.Root)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $fs = [IO.File]::Create((Join-Path $Snapshot ("page{0}_{1}.png" -f $i, $n)))
        $enc.Save($fs); $fs.Close()
        $i++
    }
    [IO.File]::WriteAllText((Join-Path $Snapshot 'log.txt'), $script:LogText.ToString(), [Text.Encoding]::UTF8)
}

if ($Snapshot -and $TestIsos) {
    # Gerçek akış: ISO'ları "ISO Ekle" ile aynı yoldan tara, bitince görüntü al
    New-Item -ItemType Directory -Path $Snapshot -Force | Out-Null
    if ($TestIsos.Count -eq 1 -and $TestIsos[0] -match '\|') { $TestIsos = $TestIsos[0] -split '\|' }
    $window.Add_ContentRendered({
        Add-IsoPaths $TestIsos
        $script:TestStart = Get-Date
        $script:TestTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:TestTimer.Interval = [TimeSpan]::FromMilliseconds(500)
        $script:TestTimer.Add_Tick({
            if ((-not $script:Job -and ((Get-Date) - $script:TestStart).TotalSeconds -gt 2) -or ((Get-Date) - $script:TestStart).TotalSeconds -gt 300) {
                if ($env:AIO_SVC_TEST -and -not $script:SvcTestStarted) {
                    # Hizmet listesi okuma akışı (yalnızca test modunda)
                    $script:SvcTestStarted = $true
                    Start-ServiceRead @{ Local = $true } 'bu bilgisayar'
                    return
                }
                if ($env:AIO_ISOCAT_TEST -and -not $script:IsoTestStarted) {
                    $script:IsoTestStarted = $true
                    Start-IsoCatalog
                    return
                }
                if ($env:AIO_ISOCAT_TEST) {
                    $e1 = Get-IsoEntry
                    Add-Log "TEST: ürünler=$($ui.CmbIsoProduct.Items.Count) seçili=$($ui.CmbIsoProduct.SelectedValue) diller=$($ui.CmbIsoLang.Items.Count) dil=$($ui.CmbIsoLang.SelectedValue) mimari=$($ui.CmbIsoArch.SelectedItem) → $($e1.FileName)"
                    $ui.CmbIsoProduct.SelectedValue = 'W10'; $ui.CmbIsoArch.SelectedItem = 'x86'; $ui.CmbIsoType.SelectedIndex = 1
                    $e2 = Get-IsoEntry
                    Add-Log "TEST: W10 x86 kurumsal → $($e2.FileName) · mimariler=$(@($ui.CmbIsoArch.Items) -join '/')"
                    Add-Log "TEST: bilgi='$($ui.TxtIsoInfo.Text)'"
                    $ui.CmbIsoType.SelectedIndex = 0; $ui.CmbIsoArch.SelectedItem = 'x64'
                }
                if ($env:AIO_SVC_TEST) {
                    $ui.TxtSvcFilter.Text = 'update'
                    Add-Log "TEST: hizmet=$($script:ServiceItems.Count) filtre('update')=$(@($script:SvcView).Count) sayaç='$($ui.TxtSvcCount.Text)'"
                }
                $script:TestTimer.Stop()
                if ($env:AIO_PRESET_TEST) {
                    # Ön ayar gidiş-dönüş testi (yalnızca test modunda)
                    $pf = Join-Path $Snapshot 'preset.json'
                    $ui.Opt_Tw_Telemetry.IsChecked = $true; $ui.Opt_Appx_Bing.IsChecked = $true; $ui.ChkUnattend.IsChecked = $true
                    $ui.TxtUaUser.Text = 'Test'; $ui.CmbCompress.SelectedIndex = 1
                    Add-UpdateFile 'C:\Windows\notepad.exe'
                    Save-Preset $pf
                    $ui.Opt_Tw_Telemetry.IsChecked = $false; $ui.Opt_Appx_Bing.IsChecked = $false; $ui.ChkUnattend.IsChecked = $false
                    $ui.TxtUaUser.Text = ''; $ui.CmbCompress.SelectedIndex = 0; $script:Updates.Clear()
                    $miss = Import-Preset $pf
                    $r = "PRESET: tw=$($ui.Opt_Tw_Telemetry.IsChecked) appx=$($ui.Opt_Appx_Bing.IsChecked) ua=$($ui.ChkUnattend.IsChecked) user=$($ui.TxtUaUser.Text) comp=$($ui.CmbCompress.SelectedIndex) upd=$($script:Updates.Count) miss=$(@($miss).Count)"
                    Add-Log $r
                }
                Save-Snapshots
                $timer.Stop(); $window.Close()
            }
        })
        $script:TestTimer.Start()
    })
}
elseif ($Snapshot) {
    New-Item -ItemType Directory -Path $Snapshot -Force | Out-Null
    $demo = @(
        @('Windows 7', 'Windows 7 ULTIMATE', 'x64', '6.1.7601.24214', 'win7_sp1_x64.iso', 'en-US'),
        @('Windows 8.1', 'Windows 8.1 Pro', 'x64', '6.3.9600.17031', 'win81_x64.iso', 'en-US'),
        @('Windows 10', 'Windows 10 Pro', 'x64', '10.0.19045.3803', 'Win10_22H2_Turkish_x64.iso', 'tr-TR'),
        @('Windows 10', 'Windows 10 Pro', 'x64', '10.0.19045.3803', 'Win10_22H2_English_x64.iso', 'en-US'),
        @('Windows 11', 'Windows 11 Pro', 'x64', '10.0.26100.1742', 'Win11_24H2_Turkish_x64.iso', 'tr-TR'))
    $k = 1
    foreach ($d in $demo) {
        $e = New-Object AIO.EditionItem
        $e.Family = $d[0]; $e.DisplayName = $d[1]; $e.Arch = $d[2]; $e.Build = $d[3]; $e.IsoName = $d[4]; $e.IsoPath = "C:\ISO\$($d[4])"
        $e.Lang = $d[5]; $e.Index = $k++; $e.SizeText = '14,2 GB'; $script:Editions.Add($e)
    }
    $script:Editions[1].Selected = $false
    Add-DriverFolder 'C:\Drivers\Win7_x64_USB3'
    Add-DriverFolder 'C:\Drivers\Intel_RST_VMD'
    Add-LangPack 'C:\LP\Microsoft-Windows-Client-Language-Pack_x64_tr-tr.cab'
    Update-IsoSources
    $ui.CmbLangIso.SelectedItem = ($script:IsoSources | Where-Object { $_.Lang -eq 'en-US' } | Select-Object -Last 1)
    $sl = New-Object AIO.SetupLang
    $sl.IsoPath = 'C:\ISO\Win10_22H2_English_x64.iso'; $sl.IsoName = 'Win10_22H2_English_x64.iso'; $sl.Lang = 'en-US'
    $sl.Family = 'Windows 10'; $sl.Arch = 'x64'; $sl.Title = "Windows Setup - $(Get-LangName 'en-US')"
    $script:SetupLangs.Add($sl); Update-Empty
    if ($env:AIO_NEWFEAT_TEST) {
        # Yeni özellikler için arayüz testi (yalnızca test modunda)
        $r = @()
        $tmp = Join-Path $Snapshot 'files'; New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $regF = Join-Path $tmp 'ayar.reg'; [IO.File]::WriteAllText($regF, "Windows Registry Editor Version 5.00`r`n", [Text.Encoding]::Unicode)
        $wpF = Join-Path $tmp 'duvar.jpg'; [IO.File]::WriteAllBytes($wpF, [byte[]](1, 2, 3))
        $ui.Opt_Appx_Bing.IsChecked = $true; $ui.Opt_Tw_Telemetry.IsChecked = $true
        $ui.TxtProfileName.Text = 'Sade'; $script:Profiles['Sade'] = Get-OptState; $script:ProfileNames.Add('Sade')
        $ui.Opt_Appx_Bing.IsChecked = $false; $ui.Opt_Tw_Telemetry.IsChecked = $false; $ui.Opt_Tw_FileExt.IsChecked = $true
        $script:Editions[2].Profile = 'Sade'; $script:Editions[0].Profile = $ProfNone
        $script:Editions[3].TargetEdition = 'Education'; $script:Editions[3].ProductKey = 'nw6c2-qmpvw-d7kkk-3gkt6-vcfb2'
        $imgSade = Get-EditionImage 'Sade'; $imgCur = Get-EditionImage $ProfCurrent; $imgNone = Get-EditionImage $ProfNone
        $r += "profil Sade: appx=$($imgSade.Appx.Count) tw=$($imgSade.Tweaks.Count) | geçerli: appx=$($imgCur.Appx.Count) tw=$($imgCur.Tweaks.Count) | yok: any=$($imgNone.Any) none=$($imgNone.None)"
        $r += "profil sonrası ekran korundu: FileExt=$($ui.Opt_Tw_FileExt.IsChecked) Bing=$($ui.Opt_Appx_Bing.IsChecked)"
        Add-CopyItem $tmp; Add-CopyItem $regF; Add-RegItem $regF
        $script:PostItems.Clear(); Add-PostFile $regF; $script:PostItems[0].When = 'İlk oturum (kullanıcı)'
        $u = New-Object AIO.UserItem; $u.Name = 'Misafir'; $u.Password = 'gizli'; $u.Group = 'Users'; $script:Users.Add($u)
        $ui.TxtWallpaper.Text = $wpF; $ui.TxtOemMfr.Text = 'Can PC'; $ui.TxtWifiSsid.Text = 'EvAgi'; $ui.TxtWifiPass.Text = 'kisa'
        $ui.ChkUnattend.IsChecked = $true; $ui.CmbJoin.SelectedIndex = 1; $ui.TxtJoinName.Text = 'EVGRUBU'
        $ui.ChkAutoNetCU.IsChecked = $true; $ui.ChkAutoDefender.IsChecked = $true
        $it = New-Object AIO.ServiceItem; $it.Name = 'WSearch'; $it.Display = 'Windows Search'; $it.Original = 'Otomatik'; $it.NewStart = 'Devre dışı'; $script:ServiceItems.Add($it)
        Update-Empty
        $pers = Get-PersonalOptions
        $r += "kişisel: copy=$($pers.Copy.Count) reg=$($pers.Reg.Count) oem=$($pers.OemAny) wp=$([bool]$pers.Wallpaper) svc=$($pers.Services.Count) any=$($pers.Any)"
        $r += "özet: $(Get-PersonalSummary)"
        $ua = Get-UnattendOptions; $r += "katılımsız: users=$($ua.Users.Count) join=$($ua.Join.Mode):$($ua.Join.Name)"
        $ui.TxtOutIso.Text = 'C:\out\x.iso'; $ui.TxtOscdimg.Text = 'C:\Windows\notepad.exe'
        $r += "doğrulama (kısa Wi-Fi parolası): $(Test-BuildInput)"
        $ui.TxtWifiPass.Text = 'uzunparola1'
        $r += "doğrulama (anahtar küçük harf ama geçerli biçim): $(Test-BuildInput)"
        $script:Editions[3].ProductKey = 'ABC'
        $r += "doğrulama (bozuk anahtar): $(Test-BuildInput)"
        $script:Editions[3].ProductKey = 'NW6C2-QMPVW-D7KKK-3GKT6-VCFB2'
        $script:CopyItems[0].Info = 'D:\x'
        $r += "doğrulama (C:\ dışı hedef): $(Test-BuildInput)"
        $script:CopyItems[0].Info = 'C:\Araclar'
        # Ön ayar gidiş-dönüş
        $pf = Join-Path $Snapshot 'preset_new.json'
        Save-Preset $pf
        $json = [IO.File]::ReadAllText($pf)
        $r += "ön ayarda parola yok: $(-not ($json -match 'gizli|uzunparola1'))"
        $script:CopyItems.Clear(); $script:RegItems.Clear(); $script:Users.Clear(); $script:ServiceItems.Clear()
        $script:Profiles.Clear(); [void]$script:ProfileNames.Remove('Sade'); $ui.TxtWallpaper.Text = ''; $ui.CmbJoin.SelectedIndex = 0; $ui.ChkAutoNetCU.IsChecked = $false
        $script:PostItems[0].When = 'Kurulum sonu (SİSTEM)'
        $miss = Import-Preset $pf
        $r += "geri yükleme: copy=$($script:CopyItems.Count) dest0=$($script:CopyItems[0].Info) reg=$($script:RegItems.Count) users=$($script:Users.Count)/$($script:Users[0].Group) svc=$($script:ServiceItems.Count):$($script:ServiceItems[0].NewStart) profil=$($script:Profiles.ContainsKey('Sade')):$($script:ProfileNames -contains 'Sade') appxInProfile=$($script:Profiles['Sade']['Opt_Appx_Bing']) wp=$([bool]$ui.TxtWallpaper.Text) join=$($ui.CmbJoin.SelectedIndex) netcu=$($ui.ChkAutoNetCU.IsChecked) when=$($script:PostItems[0].When) eksik=$(@($miss).Count)"
        foreach ($x in $r) { Add-Log "TEST: $x" }
        Update-Summary
    }
    if ($env:AIO_V14_TEST) {
        # UUP dump listeleri + güncelleme listesi (yalnızca test modunda, gerçek servislerle)
        $window.Add_ContentRendered({
            $script:T14 = 0; $script:T14Start = Get-Date
            Start-UupList @{ Mode = 'builds' }
            $script:T14Timer = New-Object System.Windows.Threading.DispatcherTimer
            $script:T14Timer.Interval = [TimeSpan]::FromMilliseconds(500)
            $script:T14Timer.Add_Tick({
                if ($script:Job -or $script:UupPending) { if (((Get-Date) - $script:T14Start).TotalSeconds -lt 600) { return } }
                if ($script:T14 -eq 0) {
                    $script:T14 = 1
                    Add-Log "TEST: build=$($ui.CmbUupBuild.Items.Count) seçili='$($ui.CmbUupBuild.Text)' dil=$($ui.CmbUupLang.Items.Count)/$($ui.CmbUupLang.SelectedValue) sürüm=$($ui.PnlUupEditions.Children.Count) ekSürümAçık=$($ui.PnlUupVirtual.Children[0].IsEnabled)"
                    $ui.ChkUupInsider.IsChecked = $true; Update-UupBuildCombo
                    Add-Log "TEST: insider ile build=$($ui.CmbUupBuild.Items.Count)"
                    $ui.ChkUupInsider.IsChecked = $false; Update-UupBuildCombo
                    $ui.PnlUupVirtual.Children[0].IsChecked = $true; Update-UupInfo
                    Add-Log "TEST: bilgi='$($ui.TxtUupInfo.Text)' seçim=$((Get-UupChoice).Virtual -join ',') iş=$([bool]$script:Job)"
                    return
                }
                if ($script:T14 -eq 1) {
                    $script:T14 = 2
                    $ui.BtnCatUpdList.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent)))
                    return
                }
                $script:T14Timer.Stop()
                $sel = @(Get-CatUpdSelection)
                Add-Log "TEST: güncelleme adayı=$($script:CatUpd.Count) seçili=$($sel.Count) ($(($sel | ForEach-Object { "$($_.Family)/$($_.Kb)/$($_.Dir)" }) -join ', ')) bilgi='$($ui.TxtCatUpdInfo.Text)'"
                Update-Summary
                Save-Snapshots
                $timer.Stop(); $window.Close()
            })
            $script:T14Timer.Start()
        })
    } else {
        $window.Add_ContentRendered({
            Save-Snapshots
            $timer.Stop()
            $window.Close()
        })
    }
}

# İlk açılış: XAML'deki IsChecked olayı işleyiciler bağlanmadan önce tetiklendiği için
# ilk sayfa ve başlık burada ayarlanır; pencere ilk çizim bitene kadar saydam kalır (beyaz ekran yok).
$ui.Pages.SelectedIndex = 0
$ui.PageTitle.Text = $pageInfo[0].T; $ui.PageSub.Text = $pageInfo[0].S
$ui.PageStep.Text = ('ADIM {0:D2} / {1:D2}' -f 1, $navs.Count)
try {
    if (-not ('AIONative.Dwm' -as [type])) {
        Add-Type -Name Dwm -Namespace AIONative -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);'
    }
    # DWMWA_CLOAK (13): pencere oluşturulur ama ilk çizim bitene kadar ekranda gösterilmez
    $window.Add_SourceInitialized({
        $h = (New-Object System.Windows.Interop.WindowInteropHelper $window).Handle; $v = 1
        [void][AIONative.Dwm]::DwmSetWindowAttribute($h, 13, [ref]$v, 4)
    })
    $window.Add_ContentRendered({
        $h = (New-Object System.Windows.Interop.WindowInteropHelper $window).Handle; $v = 0
        [void][AIONative.Dwm]::DwmSetWindowAttribute($h, 13, [ref]$v, 4)
    })
} catch { }
[void]$window.ShowDialog()
$timer.Stop()

# ============================================================ Çeviri tablosu (Türkçe kaynak → dil)
# Biçim: satır başına <kaynaktaki tam metin><TAB><çeviri>. Yeni dil: <#I18N:xx ... I18N#> bloğu ekle.
<#I18N:en
"  $($CUTitles[$g.Build]) $($g.Arch): son 6 ayda toplu güncelleme bulunamadı"	"  $($CUTitles[$g.Build]) $($g.Arch): no cumulative update found in the last 6 months"
"  $($cu.Kb) indirilemedi: $($_.Exception.Message)"	"  $($cu.Kb) could not be downloaded: $($_.Exception.Message)"
"  $($def.Name) indirilemedi: $($_.Exception.Message)"	"  $($def.Name) could not be downloaded: $($_.Exception.Message)"
"  $($def.Name): $arch için yok, atlandı"	"  $($def.Name): not available for $arch, skipped"
"  $($e.TargetEdition) sürümüne yükseltilemez (olası hedefler: $(if ($targets) { $targets -join ', ' } else { 'yok' }))"	"  Can't upgrade to $($e.TargetEdition) (possible targets: $(if ($targets) { $targets -join ', ' } else { 'none' }))"
"  $($g.Family) $archTok · $kb katalogda bulunamadı"	"  $($g.Family) $archTok · $kb not found in the catalog"
"  $($g.Label) · $kb katalogda bulunamadı"	"  $($g.Label) · $kb not found in the catalog"
"  $($g.Label): bu build için katalog eşlemesi yok (desteklenen: 19045, 22621, 22631, 26100, 26200, 26300, 28000)"	"  $($g.Label): no catalog mapping for this build (supported: 19045, 22621, 22631, 26100, 26200, 26300, 28000)"
"  $($g.Label): bu sistem için katalog listesi yok"	"  $($g.Label): no catalog list for this system"
"  $($it.Query): katalogda bulunamadı"	"  $($it.Query): not found in the catalog"
"  $($list.Count) dosya indirildi ve SHA-1 ile doğrulandı"	"  $($list.Count) files downloaded and verified with SHA-1"
"  $($s.Name): $n indirme seçeneği"	"  $($s.Name): $n download options"
"  $($tw.Count) ince ayar uygulandı"	"  $($tw.Count) tweaks applied"
"  $([IO.Path]::GetFileName($rf.Path)): desteklenmeyen $($cv.Dropped.Count) anahtar atlandı (ör. $($cv.Dropped[0]))"	"  $([IO.Path]::GetFileName($rf.Path)): $($cv.Dropped.Count) unsupported keys skipped (e.g. $($cv.Dropped[0]))"
"  $(if ($isEfi) { 'UEFI' } else { 'BIOS' }) menüsü: $($st.Substring($media.Length))"	"  $(if ($isEfi) { 'UEFI' } else { 'BIOS' }) menu: $($st.Substring($media.Length))"
"  $(if ($top -ne [version]'0.0') { "Sürüm: $top" } else { $pick[0].Title }) · $($pick.Count) paket · $([math]::Round(($pick | Measure-Object Size -Sum).Sum / 1MB, 1)) MB"	"  $(if ($top -ne [version]'0.0') { "Version: $top" } else { $pick[0].Title }) · $($pick.Count) packages · $([math]::Round(($pick | Measure-Object Size -Sum).Sum / 1MB, 1)) MB"
"  $f kaldırıldı"	"  $f removed"
"  $kb indirilemedi: $($_.Exception.Message)"	"  $kb could not be downloaded: $($_.Exception.Message)"
"  $lg bu build için yok (UUP dump: $($r.response.error))"	"  $lg is not available for this build (UUP dump: $($r.response.error))"
"  $lg dil paketi bu build için bulunamadı"	"  $lg language pack not found for this build"
"  $lg indirilemedi: $($_.Exception.Message)"	"  $lg could not be downloaded: $($_.Exception.Message)"
"  $n sürüm bulundu ($([IO.Path]::GetFileName($img)))"	"  $n editions found ($([IO.Path]::GetFileName($img)))"
"  $nRem hazır uygulama kaldırıldı"	"  $nRem preinstalled apps removed"
"  $ns hizmet devre dışı bırakıldı"	"  $ns services disabled"
"  .NET güncellemesi indirilemedi: $($_.Exception.Message)"	"  .NET update could not be downloaded: $($_.Exception.Message)"
"  .NET: build $($g.Build) $($g.Arch) için güncelleme bulunamadı"	"  .NET: no update found for build $($g.Build) $($g.Arch)"
"  .reg işlendi: $([IO.Path]::GetFileName($rf.Path)) ($($cv.Kept) anahtar)"	"  .reg applied: $([IO.Path]::GetFileName($rf.Path)) ($($cv.Kept) keys)"
"  .reg işlenemedi: $([IO.Path]::GetFileName($rf.Path)) (kod $c)"	"  Couldn't apply .reg: $([IO.Path]::GetFileName($rf.Path)) (code $c)"
"  Arayüz dil paketi (LXP) bulunamadı: $lg"	"  Interface language pack (LXP) not found: $lg"
"  Arayüz dil paketi eklendi: $lg"	"  Interface language pack added: $lg"
"  Arayüz dil paketi eklenemedi: $lg (kod $c)"	"  Couldn't add interface language pack: $lg (code $c)"
"  Açılamadı: $($f.L) (bu sürümde yok olabilir, kod $c)"	"  Couldn't enable: $($f.L) (may not exist in this edition, code $c)"
"  Açıldı: $($f.L)"	"  Enabled: $($f.L)"
"  Bazı sürücüler eklenemedi (bu sürüme uygun olmayabilir), devam ediliyor. Kod: $c"	"  Some drivers couldn't be added (they may not suit this edition), continuing. Code: $c"
"  Bağlantı koptu ($($_.Exception.Message)); 10 sn sonra kaldığı yerden devam edilecek ($try/5)"	"  Connection lost ($($_.Exception.Message)); resuming in 10 s ($try/5)"
"  Bileşen kaldırılamadı: $($cp.Name)"	"  Couldn't remove component: $($cp.Name)"
"  Bileşen kaldırıldı: $($cp.Name)"	"  Component removed: $($cp.Name)"
"  Build $($g.Build) ($($g.Family)) için otomatik güncelleme desteklenmiyor"	"  Automatic updates are not supported for build $($g.Build) ($($g.Family))"
"  Bulunamadı: $want"	"  Not found: $want"
"  Defender paketi kullanılamadı: $($_.Exception.Message)"	"  The Defender package could not be used: $($_.Exception.Message)"
"  Dil paketleri indirilemedi ($($g.Build) $($g.Arch)): $($_.Exception.Message)"	"  Language packs could not be downloaded ($($g.Build) $($g.Arch)): $($_.Exception.Message)"
"  Dil özellikleri kaynağı: $($script:FodFiles.Count) dosya"	"  Language features source: $($script:FodFiles.Count) files"
"  Dil özelliği eklendi: $f · $lg"	"  Language feature added: $f · $lg"
"  Dil özelliği eklenemedi (build uyumsuz olabilir): $f · $lg"	"  Couldn't add language feature (build may not match): $f · $lg"
"  Doğrulanamadı, kullanılmadı: $($fp.Name) ($(if (-not $okHash) { 'SHA-1' } else { 'imza' }))"	"  Could not be verified, not used: $($fp.Name) ($(if (-not $okHash) { 'SHA-1' } else { 'signature' }))"
"  Doğrulandı (SHA-256): $($c.Out)"	"  Verified (SHA-256): $($c.Out)"
"  Güncelleme eklendi: $([IO.Path]::GetFileName($pk.Path))"	"  Update added: $([IO.Path]::GetFileName($pk.Path))"
"  Güncelleme eklenemedi (kod $c): $([IO.Path]::GetFileName($pk.Path))"	"  Couldn't add update (code $c): $([IO.Path]::GetFileName($pk.Path))"
"  Hata: $($_.Exception.Message)"	"  Error: $($_.Exception.Message)"
"  Hazır (imzalar geçerli): $($sub -replace '\{arch\}', $a2)"	"  Ready (signatures valid): $($sub -replace '\{arch\}', $a2)"
"  Hazır: $($cab.Name)"	"  Ready: $($cab.Name)"
"  Hazır: $(@($sorted).Count) dosya"	"  Ready: $(@($sorted).Count) files"
"  Hazır: $(@(Get-ChildItem -LiteralPath $out -Filter *.inf -Recurse).Count) .inf · $([IO.Path]::GetFileName($out))"	"  Ready: $(@(Get-ChildItem -LiteralPath $out -Filter *.inf -Recurse).Count) .inf · $([IO.Path]::GetFileName($out))"
"  Hazır: $lg · $nOk dosya (SHA-1 + Microsoft imzası geçerli)"	"  Ready: $lg · $nOk files (SHA-1 + Microsoft signature valid)"
"  Hizmet başlangıç türleri: $no / $($svcOver.Count) uygulandı (diğerleri bu sürümde yok)"	"  Service startup types: $no / $($svcOver.Count) applied (the others don't exist in this edition)"
"  Kaldığı yerden devam: {0:N2} GB"	"  Resuming: {0:N2} GB"
"  Kapatılamadı/yok: $($f.L)"	"  Couldn't turn off / not present: $($f.L)"
"  Kapatıldı: $($f.L)"	"  Turned off: $($f.L)"
"  Kayıt yazılamadı: $key \ $name"	"  Couldn't write registry value: $key \ $name"
"  Kişiselleştirme ayarları yazıldı ($($persOps.Count) değer)"	"  Personalization settings written ($($persOps.Count) values)"
"  Klasör bulunamadı: $sub"	"  Folder not found: $sub"
"  Kopyalanamadı: $($cp.Path)"	"  Couldn't copy: $($cp.Path)"
"  Kopyalandı: $([IO.Path]::GetFileName($cp.Path)) → $($cp.Dest)"	"  Copied: $([IO.Path]::GetFileName($cp.Path)) → $($cp.Dest)"
"  Kovan yüklenemedi: $k"	"  Couldn't load hive: $k"
"  Kurulum sonrası: $($postFiles.Copy.Count) dosya$(if ($postFiles.Wifi) { ' · Wi-Fi profili' })$(if ($postFiles.FirstLogon) { ' · ilk oturum betiği' }) · SetupComplete.cmd hazır"	"  After setup: $($postFiles.Copy.Count) files$(if ($postFiles.Wifi) { ' · Wi-Fi profile' })$(if ($postFiles.FirstLogon) { ' · first sign-in script' }) · SetupComplete.cmd ready"
"  Kurulumda seçilebilecek diller: $(if ($avail) { @($avail.Keys) -join ', ' } else { '?' })"	"  Languages selectable during setup: $(if ($avail) { @($avail.Keys) -join ', ' } else { '?' })"
"  Menü: $($a.BaseTitle) + $($extras.Count) dil daha (30 sn bekleme)"	"  Menu: $($a.BaseTitle) + $($extras.Count) more languages (30 s timeout)"
"  Microsoft dışı adres reddedildi: $(([uri]$v.url).Host)"	"  Non-Microsoft address rejected: $(([uri]$v.url).Host)"
"  Paket eklendi: $([IO.Path]::GetFileName($l.Path))"	"  Package added: $([IO.Path]::GetFileName($l.Path))"
"  Paket eklenemedi (build/mimari uyumsuz olabilir): $([IO.Path]::GetFileName($l.Path))"	"  Couldn't add package (build/architecture may not match): $([IO.Path]::GetFileName($l.Path))"
"  Sunucu meşgul (HTTP $code), $wait sn sonra tekrar denenecek ($try/4)"	"  Server busy (HTTP $code), retrying in $wait s ($try/4)"
"  Sürücüler eklendi: $($d.Path)"	"  Drivers added: $($d.Path)"
"  Sürüm yükseltildi: $($e.TargetEdition) (AIO'daki adını da buna göre düzenlemeyi unutma)"	"  Edition upgraded: $($e.TargetEdition) (remember to adjust its name in the AIO too)"
"  Sürüm yükseltilemedi (kod $c)"	"  Couldn't upgrade the edition (code $c)"
"  Temizlik tamamlanamadı (kod $c), devam ediliyor"	"  Cleanup could not be completed (code $c), continuing"
"  Toplu güncelleme indirilemedi: $($_.Exception.Message)"	"  Cumulative update could not be downloaded: $($_.Exception.Message)"
"  UUP dump yanıt vermedi, 10 sn sonra tekrar denenecek ($try/2)"	"  UUP dump did not respond, retrying in 10 s ($try/2)"
"  UUP dump yanıt vermedi, 15 sn sonra tekrar ($try/3)"	"  UUP dump did not respond, retrying in 15 s ($try/3)"
"  UUP: build $($g.Build) $($g.Arch) için kayıt bulunamadı"	"  UUP: no entry found for build $($g.Build) $($g.Arch)"
"  Uygulama ilişkilendirmeleri aktarılamadı (kod $c)"	"  Couldn't import app associations (code $c)"
"  Uygulama kaldırılamadı: $short"	"  Couldn't remove app: $short"
"  Varsayılan dil: $($a.DefaultLang)"	"  Default language: $($a.DefaultLang)"
"  WIM başlığı okunamadı ($($_.Exception.Message)), DISM ile deneniyor"	"  Couldn't read the WIM header ($($_.Exception.Message)), trying with DISM"
"  Yanıt dosyası eklendi$(if ($p.UaLang) { ' · dil: ' + $p.B.Lang })$(if ($a.Unattend) { ' · katılımsız ayarlar' })"	"  Answer file added$(if ($p.UaLang) { ' · language: ' + $p.B.Lang })$(if ($a.Unattend) { ' · unattended settings' })"
"  [$($d.Index)] $($d.Name): Windows imajı değil, atlandı"	"  [$($d.Index)] $($d.Name): not a Windows image, skipped"
"  [$di] Defender güncellemesi uygulanamadı (kod $c); imaj olduğu gibi bırakıldı"	"  [$di] Couldn't apply the Defender update (code $c); image left as is"
"  [$di] Defender güncellendi"	"  [$di] Defender updated"
"  lang.ini oluşturulamadı (kod $c); bu imajın dilleri kurulum listesine eklenmedi"	"  Couldn't create lang.ini (code $c); this image's languages were not added to the setup list"
"  {0} dosya{1}"	"  {0} files{1}"
"  ·  Dosya sistemi $($d.DriveFormat): imajlar $env:SystemDrive\AIO_Mount klasörüne bağlanacak"	"  ·  File system $($d.DriveFormat): images will be mounted in $env:SystemDrive\AIO_Mount"
"  Önbellekte: $([IO.Path]::GetFileName($dest))"	"  Cached: $([IO.Path]::GetFileName($dest))"
"  Ürün anahtarı yazılamadı (bu sürüme ait olmayabilir, kod $c)"	"  Couldn't write the product key (it may not belong to this edition, code $c)"
"  İmza doğrulanamadı, kullanılmadı: $([IO.Path]::GetFileName($file))"	"  Signature could not be verified, not used: $([IO.Path]::GetFileName($file))"
"  İmza doğrulanamadı, kullanılmadı: $bad"	"  Signature could not be verified, not used: $bad"
"  İmza doğrulanamadı: $([IO.Path]::GetFileName($file))"	"  Signature could not be verified: $([IO.Path]::GetFileName($file))"
"  İndiriliyor: $url"	"  Downloading: $url"
"  İndirme adresinin süresi dolmuş ($($_.Exception.Message -replace 'HTTP_EXPIRED ', 'HTTP ')); UUP dump'tan yeni adresler alınıyor"	"  The download address has expired ($($_.Exception.Message -replace 'HTTP_EXPIRED ', 'HTTP ')); getting new addresses from UUP dump"
" + $($c.Virtual.Count) ek sürüm"	" + $($c.Virtual.Count) additional editions"
" başarısız oldu (çıkış kodu $code). Ayrıntılar günlükte."	" failed (exit code $code). Details in the log."
"$($def.Name) aranıyor…"	"Searching for $($def.Name)…"
"$($o.Caps.Count) bileşen"	"$($o.Caps.Count) components"
"$($o.FeatOff.Count) özellik kapanacak"	"$($o.FeatOff.Count) features off"
"$($o.FeatOn.Count) özellik açılacak"	"$($o.FeatOn.Count) features on"
"$($o.Tweaks.Count) ince ayar"	"$($o.Tweaks.Count) tweaks"
"$($off.Count) sürüm $($base.Arch) dışı olduğu için işaretsiz bırakıldı (temel ISO $($base.Arch))."	"$($off.Count) editions were left unticked because they are not $($base.Arch) (base ISO $($base.Arch))."
"$($p.Copy.Count) dosya/klasör"	"$($p.Copy.Count) files/folders"
"$($p.Services.Count) hizmet başlangıç türü"	"$($p.Services.Count) service startup types"
"$($r.Count) sürücü listeye eklendi (hedef: $($it.Target) $($it.ArchTarget))."	"$($r.Count) drivers added to the list (target: $($it.Target) $($it.ArchTarget))."
"$($s.Name) kataloğu açılamadı."	"Couldn't open the $($s.Name) catalog."
"$($script:IsoSources.Count) ISO · $($script:Editions.Count) sürüm bulundu · $($sel.Count) seçili"	"$($script:IsoSources.Count) ISO · $($script:Editions.Count) editions found · $($sel.Count) selected"
"$($script:ServiceItems.Count) hizmet · $nChanged değişiklik"	"$($script:ServiceItems.Count) services · $nChanged changes"
"$(Get-LangName $src.Lang) dili zaten menüde var."	"The $(Get-LangName $src.Lang) language is already in the menu."
"$name · başlatılıyor"	"$name · starting"
"$ns hizmet"	"$ns services"
"$root sürücüsünde boş alan: $(Format-Size $d.AvailableFreeSpace)"	"Free space on drive $root : $(Format-Size $d.AvailableFreeSpace)"
"'$n' profili Bileşenler ve İnce Ayarlar sayfalarına yüklendi."	"Profile '$n' was loaded into the Components and Tweaks pages."
"'$n' profili kaydedildi. Sürüm Ayarları listesinden sürümlere atayabilirsin."	"Profile '$n' saved. You can assign it to editions in the Edition Settings list."
".reg dosyası bulunamadı: $($r.Path)"	".reg file not found: $($r.Path)"
"ADK kurulumu başarısız (çıkış kodu $c). Günlük: %TEMP%\adk\"	"ADK installation failed (exit code $c). Log: %TEMP%\adk\"
"AIO başarıyla oluşturuldu:`n`n$($script:LastOutput)"	"The AIO was created successfully:`n`n$($script:LastOutput)"
"Adım $($msg.No) / $($msg.Total)  ·  $($msg.Text)"	"Step $($msg.No) / $($msg.Total)  ·  $($msg.Text)"
"Arayüz hatası: $($_.Exception.Message) (satır $($_.InvocationInfo.ScriptLineNumber))"	"Interface error: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"
"Başarısız: $err"	"Failed: $err"
"Başlat düzeni dışa aktarıldı:`n$f"	"Start layout exported:`n$f"
"Beklenmeyen ESD yapısı ($cnt imaj)."	"Unexpected ESD structure ($cnt images)."
"Beklenmeyen bir hata oluştu:`n`n$($_.Exception.Message)"	"An unexpected error occurred:`n`n$($_.Exception.Message)"
"Beklenmeyen hata: $($e.Exception.Message)"	"Unexpected error: $($e.Exception.Message)"
"Bileşenler:    $(Get-ImageSummary)$(if (@($sel | Where-Object { $_.Profile -ne $ProfCurrent }).Count) { '   · profiller: ' + (@($sel | Group-Object Profile | ForEach-Object { "$($_.Name) ×$($_.Count)" }) -join ', ') })"	"Components:      $(Get-ImageSummary)$(if (@($sel | Where-Object { $_.Profile -ne $ProfCurrent }).Count) { '   · profiles: ' + (@($sel | Group-Object Profile | ForEach-Object { "$($_.Name) ×$($_.Count)" }) -join ', ') })"
"Boş alan: {0:N1} GB · tahmini gereken: ~{1:N1} GB"	"Free space: {0:N1} GB · estimated need: ~{1:N1} GB"
"Bu bilgisayarın varsayılan uygulamaları dışa aktarıldı:`n$f"	"This computer's default apps were exported:`n$f"
"Bu dillerle kurulum o dilde yapılır, ancak kurulan Windows imajın kendi dilinde açılır (bölge ve klavye yine ayarlanır). Devam edilsin mi?"	"With these languages setup runs in that language, but the installed Windows starts in the image's own language (region and keyboard are still set). Continue?"
"Build {0} · indirme {1:N2} GB · oluşacak ISO yaklaşık {2:N1} GB · {3}"	"Build {0} · download {1:N2} GB · resulting ISO about {2:N1} GB · {3}"
"DISM çıkış kodu $($p.ExitCode) (yönetici yetkisi gerekir)"	"DISM exit code $($p.ExitCode) (administrator rights required)"
"Dil paketleri indiriliyor (UUP dump → Microsoft sunucuları): $($a.Uup.Langs -join ', ')"	"Downloading language packs (UUP dump → Microsoft servers): $($a.Uup.Langs -join ', ')"
"Dosya artık UUP dump listesinde yok: $($it.Out)"	"File is no longer in the UUP dump list: $($it.Out)"
"Dosya bulunamadı: $v"	"File not found: $v"
"Dosya kopyalama başarısız (robocopy kodu $rc)."	"File copy failed (robocopy code $rc)."
"Dosya listesinde geçersiz giriş: $($it.Out)"	"Invalid entry in the file list: $($it.Out)"
"Dönüştürücü ISO üretmedi (çıkış kodu $c). Ayrıntılar günlükte; indirilen dosyalar korunuyor, tekrar denenebilir."	"The converter didn't produce an ISO (exit code $c). Details in the log; downloaded files are kept, you can try again."
"Dönüştürücü listesinde beklenmeyen giriş: $($c.Url)"	"Unexpected entry in the converter list: $($c.Url)"
"Dışa aktarılamadı: $($_.Exception.Message)"	"Couldn't export: $($_.Exception.Message)"
"Ek kullanıcı adı geçersiz: $n (en fazla 20 karakter, özel karakter yok)"	"Invalid additional user name: $n (at most 20 characters, no special characters)"
"Geçersiz dil kodu: $($badL -join ', ') (örnek: tr-tr)"	"Invalid language code: $($badL -join ', ') (example: en-us)"
"Güncelleme listesi: $($script:CatUpd.Count) aday"	"Update list: $($script:CatUpd.Count) candidates"
"Güncellemeler: $($script:Updates.Count) dosya$(if (@($script:CatUpd | Where-Object Selected).Count) { ' + listeden ' + @($script:CatUpd | Where-Object Selected).Count })$(if (Test-Opt 'ChkAutoNetCU') { ' + .NET' })$(if (Test-Opt 'ChkAutoLegacy') { ' + Win7/8.1 son güncellemeler' })$(if (Test-Opt 'ChkAutoDefender') { ' + Defender' })   ·   Kurulum sonrası: $($script:PostItems.Count) dosya"	"Updates:         $($script:Updates.Count) files$(if (@($script:CatUpd | Where-Object Selected).Count) { ' + from list ' + @($script:CatUpd | Where-Object Selected).Count })$(if (Test-Opt 'ChkAutoNetCU') { ' + .NET' })$(if (Test-Opt 'ChkAutoLegacy') { ' + Win7/8.1 final updates' })$(if (Test-Opt 'ChkAutoDefender') { ' + Defender' })   ·   After setup: $($script:PostItems.Count) files"
"Hazır: $iso"	"Ready: $iso"
"Hizmet listesi okunamadı:`n`n$err"	"Couldn't read the service list:`n`n$err"
"Hizmet listesi: $($script:ServiceItems.Count) hizmet ($source)"	"Service list: $($script:ServiceItems.Count) services ($source)"
"Hizmetler şu sürümden okunacak:`n$($e.DisplayName) ($($e.Family) $($e.Arch))`n`nİmaj salt okunur bağlanır, birkaç dakika sürebilir. Devam edilsin mi?"	"Services will be read from this edition:`n$($e.DisplayName) ($($e.Family) $($e.Arch))`n`nThe image is mounted read-only; this can take a few minutes. Continue?"
"ISO bağlanamadı veya sürücü harfi atanamadı: $path"	"Couldn't mount the ISO or assign a drive letter: $path"
"ISO hazır ve Kaynak ISO'lar listesine eklendi:`n`n$iso"	"The ISO is ready and was added to the Source ISOs list:`n`n$iso"
"ISO kataloğu: $($script:IsoCat.Count) seçenek"	"ISO catalog: $($script:IsoCat.Count) options"
"ISO oluşturmak için gereken oscdimg.exe bulunamadı.`n`nWindows ADK otomatik indirilip kurulsun mu?"	"oscdimg.exe, needed to create the ISO, was not found.`n`nDownload and install Windows ADK automatically?"
"ISO oluşturulamadı:`n`n$err"	"Couldn't create the ISO:`n`n$err"
"ISO taranıyor: $iso"	"Scanning ISO: $iso"
"ISO'ya dönüştürülüyor (UUP dump dönüştürücüsü · uzun sürer)"	"Converting to ISO (UUP dump converter · takes long)"
"Katalog alınamadı: $err"	"Couldn't get catalog: $err"
"Katalog beklenmeyen bir adresten geldi: $final"	"The catalog came from an unexpected address: $final"
"Katalog sorgulanıyor: $(($groups | ForEach-Object { $_.Label }) -join ', ')…"	"Querying catalog: $(($groups | ForEach-Object { $_.Label }) -join ', ')…"
"Katılımsız:    $(if (Test-Opt 'ChkUnattend') { 'açık' + $(if ($ui.TxtUaUser.Text.Trim()) { ' · kullanıcı: ' + $ui.TxtUaUser.Text.Trim() } else { '' }) + $(if ($script:Users.Count) { " · +$($script:Users.Count) kullanıcı" }) + $(if ($ui.CmbJoin.SelectedIndex -gt 0) { ' · ' + $ui.CmbJoin.Text + ': ' + $ui.TxtJoinName.Text.Trim() }) } else { 'kapalı' })$(if ($ui.TxtWifiSsid.Text.Trim()) { ' · Wi-Fi: ' + $ui.TxtWifiSsid.Text.Trim() })"	"Unattended:      $(if (Test-Opt 'ChkUnattend') { 'on' + $(if ($ui.TxtUaUser.Text.Trim()) { ' · user: ' + $ui.TxtUaUser.Text.Trim() } else { '' }) + $(if ($script:Users.Count) { " · +$($script:Users.Count) users" }) + $(if ($ui.CmbJoin.SelectedIndex -gt 0) { ' · ' + $ui.CmbJoin.Text + ': ' + $ui.TxtJoinName.Text.Trim() }) } else { 'off' })$(if ($ui.TxtWifiSsid.Text.Trim()) { ' · Wi-Fi: ' + $ui.TxtWifiSsid.Text.Trim() })"
"Kaydedilemedi: $($_.Exception.Message)"	"Couldn't save: $($_.Exception.Message)"
"Kaynak ISO'lar"	"Source ISOs"
"Kişisel:       $(Get-PersonalSummary)"	"Personal:        $(Get-PersonalSummary)"
"Klasör: $(Join-Path $ui.TxtWorkDir.Text 'media')"	"Folder: $(Join-Path $ui.TxtWorkDir.Text 'media')"
"Kopyalama hedefi C:\ ile başlamalı ve geçerli bir yol olmalı: $d"	"The copy target must start with C:\ and be a valid path: $d"
"Kopyalanacak kaynak bulunamadı: $($c.Path)"	"Source to copy not found: $($c.Path)"
"Kurulum dili ISO'ları temel ISO ile aynı mimaride olmalı ($($base.Arch)): "	"Setup language ISOs must have the same architecture as the base ISO ($($base.Arch)): "
"Kurulum dili:  $(if ($base) { Get-LangName $base.Lang } else { '—' })$(($script:SetupLangs | ForEach-Object { ', ' + (Get-LangName $_.Lang) }) -join '')$(if ($script:SetupLangs.Count) { '   (önyüklemede menü)' })"	"Setup language:  $(if ($base) { Get-LangName $base.Lang } else { '—' })$(($script:SetupLangs | ForEach-Object { ', ' + (Get-LangName $_.Lang) }) -join '')$(if ($script:SetupLangs.Count) { '   (boot menu)' })"
"Liste alınamadı: $err"	"Couldn't get the list: $err"
"Listeden seçilen güncellemeler indiriliyor: $(@($a.CatUpdates).Count) adet"	"Downloading updates selected from the list: $(@($a.CatUpdates).Count)"
"Microsoft dışı adres reddedildi: $($u.Host)"	"Non-Microsoft address rejected: $($u.Host)"
"Microsoft dışı adres reddedildi: $(([uri]$it.Url).Host)"	"Non-Microsoft address rejected: $(([uri]$it.Url).Host)"
"Microsoft dışı indirme adresi reddedildi: $($u.Host)"	"Non-Microsoft download address rejected: $($u.Host)"
"Microsoft imzası doğrulanamadı: $([IO.Path]::GetFileName($f))"	"Microsoft signature could not be verified: $([IO.Path]::GetFileName($f))"
"Otomatik:      $(if (@(Get-AutoPackKeys).Count) { ((Get-AutoPackKeys) -replace 'IntelVMD','Intel VMD' -replace 'IntelRST','Intel RST' -replace 'AMDRAID','AMD RAID' -replace 'Win7NVMe','Win7 NVMe' -replace 'Win7IntelUSB3','Win7 Intel USB3' -replace 'Win7Fresco','Win7 Fresco USB3') -join ', ' } else { 'yok' })$(if (Test-Opt 'ChkAutoCU') { ' + en son toplu güncelleme' })"	"Automatic:       $(if (@(Get-AutoPackKeys).Count) { ((Get-AutoPackKeys) -replace 'IntelVMD','Intel VMD' -replace 'IntelRST','Intel RST' -replace 'AMDRAID','AMD RAID' -replace 'Win7NVMe','Win7 NVMe' -replace 'Win7IntelUSB3','Win7 Intel USB3' -replace 'Win7Fresco','Win7 Fresco USB3') -join ', ' } else { 'none' })$(if (Test-Opt 'ChkAutoCU') { ' + latest cumulative update' })"
"SHA-1 eşleşmedi (beklenen $($e.Sha1), gelen $h). Dosya silindi; tekrar dene."	"SHA-1 mismatch (expected $($e.Sha1), got $h). File deleted; try again."
"SHA-1 eşleşmedi: $($it.Out). Dosya silindi; tekrar dene (indirilenler korunur)."	"SHA-1 mismatch: $($it.Out). File deleted; try again (downloaded files are kept)."
"SHA-256 eşleşmedi (beklenen $($def.Sha256), gelen $h); dosya kullanılmadı."	"SHA-256 mismatch (expected $($def.Sha256), got $h); file not used."
"SHA-256 eşleşmedi: $($c.Out). Dosya silindi."	"SHA-256 mismatch: $($c.Out). File deleted."
"Seçili imaj:   $($sel.Count)   $(if ($groups) { "($groups)" })"	"Selected images: $($sel.Count)   $(if ($groups) { "($groups)" })"
"Seçili imajlar temel ISO ile aynı mimaride olmalı ($($base.Arch)). Uyumsuz:`n`n"	"Selected images must have the same architecture as the base ISO ($($base.Arch)). Incompatible:`n`n"
"Seçili sürümler için katalogda güncelleme bulunamadı: $(($groups | ForEach-Object { $_.Label }) -join ', '). Desteklenen: Windows 10 22H2 (19041–19045), Windows 11 22H2 / 23H2 / 24H2 / 25H2 / 26H1 / 26H2, Windows 7 SP1, Windows 8.1."	"No updates found in the catalog for the selected editions: $(($groups | ForEach-Object { $_.Label }) -join ', '). Supported: Windows 10 22H2 (19041–19045), Windows 11 22H2 / 23H2 / 24H2 / 25H2 / 26H1 / 26H2, Windows 7 SP1, Windows 8.1."
"Seçili sürümler: $(($groups | ForEach-Object { $_.Label }) -join ', '). 'Güncellemeleri listele' düğmesine bas."	"Selected editions: $(($groups | ForEach-Object { $_.Label }) -join ', '). Press the 'List updates' button."
"Sürücüler dışa aktarılamadı:`n`n$err"	"Couldn't export drivers:`n`n$err"
"Sürücüler:     $($script:Drivers.Count) klasör   ·   Dil paketleri: $($script:Langs.Count)$(if (Test-Opt 'ChkUupLang') { ' + indirilecek: ' + ((Get-UupLangList) -join ', ') })"	"Drivers:         $($script:Drivers.Count) folders   ·   Language packs: $($script:Langs.Count)$(if (Test-Opt 'ChkUupLang') { ' + to download: ' + ((Get-UupLangList) -join ', ') })"
"Sürüm $AppVersion"	"Version $AppVersion"
"Sürüm:         $(@($sel | Where-Object TargetEdition).Count) yükseltme · $(@($sel | Where-Object ProductKey).Count) ürün anahtarı"	"Edition:         $(@($sel | Where-Object TargetEdition).Count) upgrades · $(@($sel | Where-Object ProductKey).Count) product keys"
"Sürümler install.wim'e aktarılıyor ($($cnt - 3) sürüm)"	"Exporting editions to install.wim ($($cnt - 3) editions)"
"Sıkıştırma:    $comp"	"Compression:     $comp"
"Tarama hatası: $err"	"Scan error: $err"
"Taranıyor: $($new.Count) ISO…"	"Scanning: $($new.Count) ISO…"
"Temel ISO:     $(if ($base) { $base.Label } else { '—' })"	"Base ISO:        $(if ($base) { $base.Label } else { '—' })"
"UUP dump API yanıt vermedi: $($_.Exception.Message)"	"UUP dump API did not respond: $($_.Exception.Message)"
"UUP dump dosya listesi alınamadı: $($_.Exception.Message)"	"Couldn't get the UUP dump file list: $($_.Exception.Message)"
"UUP dump isteği reddetti (HTTP $code): dil kodu bu build için yok olabilir ya da site yoğun"	"UUP dump rejected the request (HTTP $code): the language code may not exist for this build or the site is busy"
"UUP dump: $($matches[1]) (bu set Windows Update sunucularından kaldırılmış olabilir)"	"UUP dump: $($matches[1]) (this set may have been removed from the Windows Update servers)"
"UUP dump: $($script:UupBuilds.Count) Windows 11 build'i"	"UUP dump: $($script:UupBuilds.Count) Windows 11 builds"
"UUP dump: Windows 11 $($c.Build.Build) $($c.Build.Arch) $($c.Lang) indiriliyor"	"UUP dump: downloading Windows 11 $($c.Build.Build) $($c.Build.Arch) $($c.Lang)"
"UUP geçici $($d.Name)\$t"	"UUP temp $($d.Name)\$t"
"UUP'den ISO oluşturulamadı:`n`n$err"	"Couldn't create the ISO from UUP:`n`n$err"
"Varsayılan (menüde ilk sırada): $(Get-LangName $b.Lang) · temel ISO: $($b.Family) $($b.Arch)"	"Default (first in menu): $(Get-LangName $b.Lang) · base ISO: $($b.Family) $($b.Arch)"
"Windows 11 {0} · build {1} · {2} · {3}`nSürümler: {4}{5}`n`n• Windows dosyaları (~5–9 GB) Microsoft'un Windows Update sunucularından iner, SHA-1 doğrulanır.`n• ISO'ya birleştirmek için UUP dump'ın dönüştürücüsü (convert-UUP.cmd · wimlib · 7-Zip; açık kaynak, üçüncü taraf) uupdump.net'ten indirilip SHA-256 ile doğrulanır ve yönetici olarak çalıştırılır.`n`nÇalışma klasörü: {6} ({7:N0} GB boş, ~25 GB gerekir)`nISO: {8}`n`nBaşlatılsın mı?"	"Windows 11 {0} · build {1} · {2} · {3}`nEditions: {4}{5}`n`n• Windows files (~5–9 GB) are downloaded from Microsoft's Windows Update servers and SHA-1 verified.`n• To merge them into an ISO, UUP dump's converter (convert-UUP.cmd · wimlib · 7-Zip; open source, third party) is downloaded from uupdump.net, verified with SHA-256 and run as administrator.`n`nWork folder: {6} ({7:N0} GB free, ~25 GB needed)`nISO: {8}`n`nStart?"
"Windows ADK kurulamadı:`n`n$err"	"Windows ADK could not be installed:`n`n$err"
"Windows ADK kurulum programı Microsoft'tan indirilecek (go.microsoft.com, ~2 MB) ve yalnızca 'Deployment Tools' bileşeni sessizce kurulacak (internetten yaklaşık 100 MB indirir).`n`nDevam edilsin mi?"	"The Windows ADK installer will be downloaded from Microsoft (go.microsoft.com, ~2 MB) and only the 'Deployment Tools' component will be installed silently (downloads about 100 MB from the internet).`n`nContinue?"
"Windows AIO Builder $AppVersion hazır."	"Windows AIO Builder $AppVersion ready."
"Windows AIO Builder $AppVersion · $($jobArgs.Editions.Count) imaj · temel: $($base.Label)"	"Windows AIO Builder $AppVersion · $($jobArgs.Editions.Count) images · base: $($base.Label)"
"Windows ISO indiriliyor: $($e.FileName)"	"Downloading Windows ISO: $($e.FileName)"
"Yeni listede SHA-1 farklı: $($it.Out)"	"SHA-1 differs in the new list: $($it.Out)"
"Yeniden başlatılamadı. Tema bir sonraki açılışta uygulanır."	"Couldn't restart. The setting is applied on the next start."
"Yüklenemedi: $($_.Exception.Message)"	"Couldn't load: $($_.Exception.Message)"
"`n`nBulunamayan dosya/klasörler atlandı:`n"	"`n`nFiles/folders not found were skipped:`n"
"boot.wim bulunamadı: $($x.IsoPath)"	"boot.wim not found: $($x.IsoPath)"
"imaj $($m.Path)"	"image $($m.Path)"
"install.wim boyutu: {0:N2} GB"	"install.wim size: {0:N2} GB"
"oscdimg.exe yok. Ayarlar → Araçlar'dan yolunu göster ya da 'sadece klasör hazırla' seçeneğini aç."	"oscdimg.exe is missing. Point to it in Settings → Tools or enable the 'only prepare the folder' option."
"silindi $([IO.Path]::GetFileName($j))"	"deleted $([IO.Path]::GetFileName($j))"
"silindi AIO_Mount\$j"	"deleted AIO_Mount\$j"
"{0} güncelleme listelendi · {1} seçili · toplam ~{2:N1} GB indirilecek (önbellekteki dosyalar tekrar inmez){3}"	"{0} updates listed · {1} selected · ~{2:N1} GB to download in total (cached files aren't downloaded again){3}"
"{0} · build {1} · {2} · {3} sürüm{4}. İndirme yaklaşık 5–9 GB; dönüştürme için ~25 GB boş alan gerekir. Ek sürümler yalnızca Pro seçiliyken türetilebilir."	"{0} · build {1} · {2} · {3} editions{4}. Download about 5–9 GB; ~25 GB free space needed for conversion. Additional editions can only be derived while Pro is selected."
"{0} · {1:N1} MB indirildi"	"{0} · {1:N1} MB downloaded"
"{0} · {1} · {2}`nBuild {3}`n`nİndirilecek: {4:N2} GB (Microsoft sunucusu, SHA-1 doğrulamalı)`nISO: {5}`nGeçici alan: ~{6:N0} GB ({7} üzerinde {8:N0} GB boş)`n`nİndirme kesilirse kaldığı yerden devam eder. Başlatılsın mı?"	"{0} · {1} · {2}`nBuild {3}`n`nTo download: {4:N2} GB (Microsoft server, SHA-1 verified)`nISO: {5}`nTemporary space: ~{6:N0} GB ({8:N0} GB free on {7})`n`nIf the download is interrupted it resumes where it left off. Start?"
"Çalışma klasöründeki önceki 'media' klasörü silinecek:`n$workDir\media`n`nDevam edilsin mi?"	"The previous 'media' folder in the work folder will be deleted:`n$workDir\media`n`nContinue?"
"Çalışma klasörünün sürücüsü ($fs) imaj bağlamayı desteklemiyor; bağlama için $fb kullanılacak"	"The work folder's drive ($fs) doesn't support mounting images; $fb will be used for mounting"
"Çıktı:         $out"	"Output:          $out"
"Ön ayar kaydedildi:`n$($dlg.FileName)"	"Preset saved:`n$($dlg.FileName)"
"Ürün anahtarı biçimi geçersiz ($($e.DisplayName)). Örnek: XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"	"Invalid product key format ($($e.DisplayName)). Example: XXXXX-XXXXX-XXXXX-XXXXX-XXXXX"
"İmaj $di / $count"	"Image $di / $count"
"İmaj $i / $count sıkıştırılıyor"	"Compressing image $i / $count"
"İmaj $i / $count"	"Image $i / $count"
"İmaj aktarılıyor ($n/$count): $($e.Name)"	"Exporting image ($n/$count): $($e.Name)"
"İmaj düzenleniyor [$($s.Index)/$count]: $($s.E.Name)"	"Editing image [$($s.Index)/$count]: $($s.E.Name)"
"İndiriliyor: {0} · {1:N2} GB (Microsoft sunucusu)"	"Downloading: {0} · {1:N2} GB (Microsoft server)"
"İndirme başarısız: $($_.Exception.Message)"	"Download failed: $($_.Exception.Message)"
"İndirme eksik kaldı ($done / $expected bayt)."	"Download incomplete ($done / $expected bytes)."
"İşlem tamamlanamadı:`n`n$err"	"The operation could not be completed:`n`n$err"
"Şu ISO'lardan sürüm okunamadı (ayrıntılar Oluştur → Günlük):`n`n"	"Editions could not be read from these ISOs (details in Build → Log):`n`n"
"Şu kurulum dilleri hiçbir seçili imajda ve dil paketinde yok:`n$($missing -join ', ')`n`n"	"These setup languages are not in any selected image or language pack:`n$($missing -join ', ')`n`n"
"✔ $(@($Sync.Result).Count) hizmet okundu"	"✔ $(@($Sync.Result).Count) services read"
"✔ $n sürücü dışa aktarıldı: $dest"	"✔ $n drivers exported: $dest"
"✔ ISO hazır: {0}  ({1:N2} GB)"	"✔ ISO ready: {0}  ({1:N2} GB)"
"✔ ISO hazır: {0} ({1:N2} GB)"	"✔ ISO ready: {0} ({1:N2} GB)"
"✔ Kurulum klasörü hazır: $media"	"✔ Setup folder ready: $media"
"✔ Windows ADK kuruldu: $osc"	"✔ Windows ADK installed: $osc"
'  .esd paket klasöre açılıp tekrar deneniyor'	'  Extracting the .esd package to a folder and retrying'
'  Başlat / görev çubuğu düzeni (xml) eklendi'	'  Start / taskbar layout (xml) added'
'  Bileşen deposu temizleniyor (uzun sürebilir)'	'  Cleaning up the component store (may take long)'
'  Defender güncellemesi: seçili Windows 10/11 imajı yok, atlandı'	'  Defender update: no Windows 10/11 image selected, skipped'
'  Defender paketi hazır (Microsoft imzaları geçerli)'	'  Defender package ready (Microsoft signatures valid)'
'  Dil paketi indirme: seçili Windows 10/11 imajı yok'	'  Language pack download: no Windows 10/11 image selected'
'  Dosya boyutları alınamadı; ilerleme dosya bazında gösterilecek'	'  Couldn''t get file sizes; progress will be shown per file'
'  Mevcut SetupComplete.cmd değiştirildi'	'  Existing SetupComplete.cmd replaced'
'  Not: Windows 10/11''de dil paketinden sonra son toplu güncellemeyi yeniden uygulamak önerilir.'	'  Note: on Windows 10/11 it is recommended to re-apply the latest cumulative update after adding a language pack.'
'  SHA-1 Microsoft kataloğundaki değerle aynı'	'  SHA-1 matches the value in the Microsoft catalog'
'  SHA-256 doğrulandı: üreticinin orijinal dosyası'	'  SHA-256 verified: the manufacturer''s original file'
'  Varsayılan dil ayarlanamadı'	'  Couldn''t set the default language'
'  Varsayılan uygulama ilişkilendirmeleri içe aktarıldı'	'  Default app associations imported'
'  WinRE kaldırıldı'	'  WinRE removed'
'  Windows 11 Başlat düzeni (json) eklendi'	'  Windows 11 Start layout (json) added'
'  Windows 11 donanım kontrolü atlama anahtarları eklendi'	'  Windows 11 hardware check bypass keys added'
'  efisys.bin tools klasöründen kullanıldı (UEFI önyükleme)'	'  efisys.bin taken from the tools folder (UEFI boot)'
'  etfsboot.com tools klasöründen kullanıldı'	'  etfsboot.com taken from the tools folder'
'  lang.ini kurulum ortamına kopyalandı (kurulumda dil seçimi)'	'  lang.ini copied to the setup environment (language choice during setup)'
'  ·  Sürüm seçimin değişti, listeyi yenile.'	'  ·  Your edition selection changed, refresh the list.'
'  Önbellekte: daha önce indirilmiş'	'  Cached: downloaded earlier'
'  Ürün anahtarı imaja yazıldı'	'  Product key written to the image'
'(Geçerli seçimler)'	'(Current choices)'
'(Özelleştirme yok)'	'(No customization)'
'*iptal*'	'*cancelled*'
'.NET (önizleme)'	'.NET (preview)'
'.NET Framework 3.5 (2.0 ve 3.0 dahil)'	'.NET Framework 3.5 (includes 2.0 and 3.0)'
'.NET Framework toplu güncellemeleri aranıyor…'	'Searching for .NET Framework cumulative updates…'
'5 kez Shift ile Yapışkan Tuşlar uyarısını kapat'	'Turn off the Sticky Keys prompt (Shift 5 times)'
'ADIM {0:D2} / {1:D2}'	'STEP {0:D2} / {1:D2}'
'ADK kurulamadı'	'ADK installation failed'
'AIO Builder ön ayarı (*.json)|*.json'	'AIO Builder preset (*.json)|*.json'
'AIO_onayar.json'	'AIO_preset.json'
'Adım Kaydedici'	'Steps Recorder'
'Ayarlar sayfasından temel ISO''yu seç.'	'Select the base ISO on the Settings page.'
'Aynı kullanıcı adı birden fazla kez kullanılmış.'	'The same user name is used more than once.'
'Ayrılmış depolamayı (~7 GB) kapat'	'Turn off reserved storage (~7 GB)'
'Açılış / kapanışta ayrıntılı durum mesajları'	'Verbose status messages at startup / shutdown'
'Açılışta NumLock açık olsun'	'NumLock on at startup'
'Bağlı imaj atılıyor (discard)'	'Discarding the mounted image'
'Başarısız'	'Failed'
'Başka bir işlem sürüyor, lütfen bekle.'	'Another operation is running, please wait.'
'Başka bir işlem sürüyor.'	'Another operation is running.'
'Başlat düzeni'	'Start layout'
'Başlat menüsünde Bing / web aramasını kapat'	'Turn off Bing / web search in the Start menu'
'Başlatılıyor…'	'Starting…'
'Bekleniyor'	'Waiting'
'Bileşenler'	'Components'
'Bilgisayar adı 1–15 karakter, yalnızca harf/rakam/tire olmalı (sadece rakam olamaz).'	'The computer name must be 1–15 characters, letters/digits/hyphens only (not digits only).'
'Bing Haberler, Hava Durumu, Finans, Spor'	'Bing News, Weather, Finance, Sports'
'Bir işlem sürerken yeniden başlatılamaz. Tema bir sonraki açılışta uygulanır.'	'Can''t restart while an operation is running. The setting is applied on the next start.'
'Bir işlem sürüyor. Önce Oluştur sayfasından iptal et ve temizliğin bitmesini bekle.'	'An operation is running. Cancel it on the Build page first and wait for the cleanup to finish.'
'Bireysel'	'Consumer'
'Boş isimli imaj var; her sürüme bir ad ver.'	'An image has an empty name; give every edition a name.'
'Bu ISO zaten temel ISO; dili varsayılan olarak menüde.'	'This ISO is already the base ISO; its language is in the menu by default.'
'Bu ISO''nun dili algılanamadı.'	'This ISO''s language couldn''t be detected.'
'Bu bilgisayarda dışa aktarılacak üçüncü taraf sürücü bulunamadı.'	'No third-party drivers to export were found on this computer.'
'Bu bilgisayarın sürücüleri dışa aktarılıyor'	'Exporting this computer''s drivers'
'Bu bilgisayarın üçüncü taraf sürücüleri dışa aktarılıyor'	'Exporting this computer''s third-party drivers'
'Bu dil / mimari / tür birleşimi katalogda yok.'	'This language / architecture / type combination is not in the catalog.'
'Bu dosya bir Windows AIO Builder ön ayarı değil.'	'This file is not a Windows AIO Builder preset.'
'Bu program yönetici yetkisi gerektirir (DISM kullanır).'	'This program requires administrator rights (it uses DISM).'
'Bu seçim katalogda yok.'	'This selection is not in the catalog.'
'Build listesi alınıyor…'	'Getting build list…'
'Build ve dil seç.'	'Select a build and language.'
'Build''leri görmek için “Build listesini getir”e bas. ISO, yukarıdaki kayıt klasörüne yazılır.'	'Press “Get build list” to see the builds. The ISO is written to the save folder above.'
'Clipchamp video düzenleyici'	'Clipchamp video editor'
'Copilot uygulaması'	'Copilot app'
'Copilot ve Recall''ı kapat'	'Turn off Copilot and Recall'
'Cortana''yı kapat'	'Turn off Cortana'
'Defender paketinde beklenen dosyalar yok.'	'The Defender package doesn''t contain the expected files.'
'Defender: örnek dosyaları Microsoft''a gönderme'	'Defender: don''t send sample files to Microsoft'
'Deployment Tools kuruluyor (internetten indirir, birkaç dakika sürebilir)'	'Installing Deployment Tools (downloads from the internet, may take a few minutes)'
'Devre dışı'	'Disabled'
'Değiştirme'	'Don''t change'
'Dil / özellik paketi (*.cab)|*.cab'	'Language / feature pack (*.cab)|*.cab'
'Dil paketi indirme yalnızca Windows 10 / 11 sürümleri için çalışır; seçili Windows 10/11 sürümü yok.'	'Language pack download only works for Windows 10 / 11 editions; no Windows 10/11 edition is selected.'
'Dil paketlerini seç'	'Select language packs'
'Dil özellikleri (FOD) klasörünü seç'	'Select the language features (FOD) folder'
'Dil özellikleri için önce bir dil paketi ekle veya "Varsayılan dil ve bölge yap" seçeneğini aç (hangi dillerin ekleneceği buradan anlaşılır).'	'For language features, first add a language pack or enable "Set as default language and region" (this determines which languages are added).'
'Diller ve sürümler alınıyor…'	'Getting languages and editions…'
'Diller'	'Languages'
'DirectPlay (eski oyunlar için)'	'DirectPlay (for old games)'
'Dosya Gezgini "Bu bilgisayar" ile açılsın'	'Open File Explorer to "This PC"'
'Dosya Gezgini başlığında tam yolu göster'	'Show the full path in the File Explorer title bar'
'Dosya uzantılarını göster'	'Show file extensions'
'Dosyalar, .reg, varsayılan uygulamalar, Başlat düzeni, OEM, duvar kâğıdı'	'Files, .reg, default apps, Start layout, OEM, wallpaper'
'Dönüştürücü arşivi açılamadı.'	'Couldn''t extract the converter archive.'
'Dönüştürücü arşivi listede yok.'	'The converter archive is not in the list.'
'ESD formatına sıkıştırılıyor (uzun sürebilir)'	'Compressing to ESD format (may take long)'
'Edge ilk çalıştırma ekranını gizle'	'Hide the Edge first-run screen'
'Edge: başlangıç hızlandırmayı ve arka planda çalışmayı kapat'	'Edge: turn off startup boost and running in the background'
'Ek kullanıcılar için Katılımsız Kurulum → "yanıt dosyası oluştur" seçeneğini aç.'	'For additional users, enable Unattended Setup → "Create unattended answer file".'
'Ek kurulum dillerinin kurulum ortamları kopyalanıyor'	'Copying the setup environments of additional setup languages'
'El ile'	'Manual'
'En az bir sürüm seç.'	'Select at least one edition.'
'En son toplu güncellemeler aranıyor…'	'Searching for the latest cumulative updates…'
'Enterprise / Education kurumsal sürümler (toplu lisans anahtarı gerekir)'	'Enterprise / Education business editions (require a volume license key)'
'Etki alanına katılmak için yetkili kullanıcı adı ve parolası gerekli.'	'An authorized user name and password are required to join a domain.'
'Etkinlik geçmişini kapat'	'Turn off activity history'
'Faks ve Tarama'	'Fax and Scan'
'Fare ivmesini (işaretçi hassasiyetini artır) kapat'	'Turn off mouse acceleration (enhance pointer precision)'
'Geri bildirim isteklerini kapat'	'Turn off feedback requests'
'Geçen süre '	'Elapsed '
'Geçerli bir WIM/ESD başlığı değil.'	'Not a valid WIM/ESD header.'
'Geçerli bir klasör yolu gir.'	'Enter a valid folder path.'
'Geçerli bir çıktı ISO yolu belirt.'	'Specify a valid output ISO path.'
'Geçerli işlem: %{0:N1}'	'Current operation: {0:N1}%'
'Geçici dosyalar temizleniyor'	'Cleaning up temporary files'
'Gizli dosyaları göster'	'Show hidden files'
'Groove Müzik, Filmler ve TV'	'Groove Music, Movies & TV'
'Görev çubuğunda arama kutusu yerine yalnızca simge'	'Taskbar search: icon only instead of the search box'
'Görev çubuğundan Görev Görünümü düğmesini kaldır'	'Remove the Task View button from the taskbar'
'Görev çubuğundan Sohbet / Teams simgesini kaldır'	'Remove the Chat / Teams icon from the taskbar'
'Güncelleme listesi alınıyor (Microsoft Update Catalog)'	'Getting the update list (Microsoft Update Catalog)'
'Güncellemeler'	'Updates'
'Haritalar'	'Maps'
'Hazırda bekletmeyi kapat (hiberfil.sys oluşmaz)'	'Turn off hibernation (no hiberfil.sys)'
'Hizmet listesi okunuyor'	'Reading the service list'
'Hiç sürüm seçilmedi. Kaynak ISO''lar sayfasından ISO ekleyip sürüm seç.'	'No editions selected. Add ISOs and select editions on the Source ISOs page.'
'Home, Pro, Education ve diğer bireysel sürümler'	'Home, Pro, Education and other consumer editions'
'Hyper-V (Pro ve üstü)'	'Hyper-V (Pro and higher)'
'Hızlı Yardım (eski)'	'Quick Assist (legacy)'
'Hızlı başlatmayı kapat'	'Turn off fast startup'
'ISO dosyası (*.iso)|*.iso'	'ISO file (*.iso)|*.iso'
'ISO dosyası oluşturuluyor'	'Creating the ISO file'
'ISO dosyasının kaydedileceği klasörü seç'	'Select the folder to save the ISO file in'
'ISO indirme / oluşturma iptal edilsin mi? İndirilen kısım saklanır, sonra kaldığı yerden devam edilir.'	'Cancel the ISO download / creation? The downloaded part is kept and resumes later.'
'ISO kaydediliyor'	'Saving the ISO'
'ISO oluşturmak için yönetici yetkisi gerekir (DISM).'	'Administrator rights (DISM) are required to create the ISO.'
'ISO oluşturmak için yönetici yetkisi gerekir.'	'Administrator rights are required to create the ISO.'
'ISO''nun kaydedileceği klasörü seç (yukarıdaki kart).'	'Select the folder to save the ISO in (card above).'
'ISO''nun kaydedileceği klasörü seç.'	'Select the folder to save the ISO in.'
'Intel RST RAID (eski nesil)'	'Intel RST RAID (older generations)'
'Karma Gerçeklik, 3D Görüntüleyici, Paint 3D'	'Mixed Reality, 3D Viewer, Paint 3D'
'Katalog alınıyor…'	'Getting catalog…'
'Katalogda uygun güncelleme bulunamadı; ayrıntılar Oluştur sayfasındaki günlükte.'	'No matching updates found in the catalog; details in the log on the Build page.'
'Katılımsız Kurulum'	'Unattended Setup'
'Kaynak ISO''lar sayfasında hiç sürüm seçili değil. ISO ekleyip sürümleri işaretle; liste bu sayfayı açınca kendiliğinden gelir.'	'No editions are selected on the Source ISOs page. Add ISOs and tick editions; the list loads automatically when you open this page.'
'Kayıt defteri ayarları, grup ilkeleri ve hizmetler'	'Registry settings, group policies and services'
'Kayıt defteri dosyası (*.reg)|*.reg'	'Registry file (*.reg)|*.reg'
'Kilit ekranını atla (yalnızca Enterprise / Education)'	'Skip the lock screen (Enterprise / Education only)'
'Kişiselleştirme'	'Personalization'
'Konum hizmeti'	'Location service'
'Konum hizmetlerini ilkeyle kapat'	'Turn off location services by policy'
'Kullanici' + (	'User' + (
'Kullanıcı Hesabı Denetimini (UAC) kapat (önerilmez)'	'Turn off User Account Control (UAC) (not recommended)'
'Kullanıcı adı en fazla 20 karakter olmalı ve " / \ [ ] : ; | = , + * ? < > @ içeremez.'	'The user name must be at most 20 characters and can''t contain " / \ [ ] : ; | = , + * ? < > @.'
'Kurulum bitti ama oscdimg.exe bulunamadı.'	'Setup finished but oscdimg.exe was not found.'
'Kurulum dili menü adları boş olamaz ve tırnak (") içeremez.'	'Setup language menu names can''t be empty or contain quotes (").'
'Kurulum dilleri ve dil paketleri'	'Setup languages and language packs'
'Kurulum dosyaları temel ISO''dan kopyalanıyor'	'Copying setup files from the base ISO'
'Kurulum dosyaları ve kurulum ortamı (boot.wim) hazırlanıyor'	'Preparing setup files and the setup environment (boot.wim)'
'Kurulum ortamları (boot.wim) düzenleniyor'	'Editing setup environments (boot.wim)'
'Kurulum ortamı tamamlanıyor'	'Finishing the setup environment'
'Kurulum ortamı, çıktı ve seçenekler'	'Setup environment, output and options'
'Kurulum ortamında BCD dosyası bulunamadı; dil menüsü oluşturulamıyor.'	'No BCD file found in the setup environment; can''t create the language menu.'
'Kurulum sonu (SİSTEM)'	'End of setup (SYSTEM)'
'Kurulum*'	'End of setup*'
'Kısayol oluştururken "- Kısayol" eki eklenmesin'	'Don''t add the "- Shortcut" suffix when creating shortcuts'
'Linux için Windows Alt Sistemi (WSL)'	'Windows Subsystem for Linux (WSL)'
'Liste alınamadı (internet bağlantısını kontrol et). “Güncellemeleri listele” ile tekrar dene.'	'Couldn''t get the list (check your internet connection). Try again with “List updates”.'
'Listeden kaydedilmiş bir profil seç.'	'Select a saved profile from the list.'
'Matematik Tanıyıcı'	'Math Recognizer'
'Mağaza uygulamalarının otomatik güncellenmesini kapat'	'Turn off automatic Store app updates'
'Metin dosyası (*.txt)|*.txt'	'Text file (*.txt)|*.txt'
'Microsoft Defender güncellemesi imajlara uygulanıyor'	'Applying the Microsoft Defender update to the images'
'Microsoft Defender imaj güncellemesi indiriliyor…'	'Downloading the Microsoft Defender image update…'
'Microsoft Family, Hızlı Yardım'	'Microsoft Family, Quick Assist'
'Microsoft Medya Oluşturma Aracı kataloğu alınıyor (download.microsoft.com)'	'Getting the Microsoft Media Creation Tool catalog (download.microsoft.com)'
'Microsoft Store (önerilmez)'	'Microsoft Store (not recommended)'
'Microsoft Update Catalog sorgulanıyor…'	'Querying Microsoft Update Catalog…'
'Microsoft indirme kataloğu alınıyor'	'Getting the Microsoft download catalog'
'Mobil Etkin Nokta'	'Mobile Hotspot'
'Müşteri Deneyimini Geliştirme Programı''nı (CEIP) kapat'	'Turn off the Customer Experience Improvement Program (CEIP)'
'OEM bilgisi'	'OEM info'
'Office tanıtımı, OneNote, Sway'	'Office promo, OneNote, Sway'
'Oluştur'	'Build'
'OneDrive''ın yeni kullanıcılara otomatik kurulmasını engelle'	'Prevent OneDrive from installing automatically for new users'
'Otomatik (gecikmeli)'	'Automatic (delayed)'
'Otomatik cihaz şifrelemesini (BitLocker) kapat'	'Turn off automatic device encryption (BitLocker)'
'Otomatik oturum açma için kullanıcı adı gerekli.'	'A user name is required for automatic sign-in.'
'Otomatik'	'Automatic'
'Oturum açıkken güncelleme sonrası otomatik yeniden başlatmayı engelle'	'Prevent automatic restart after updates while users are signed in'
'Oyun DVR / arka plan kaydını kapat'	'Turn off Game DVR / background recording'
'Paint (klasik)'	'Paint (classic)'
'Pencere öğeleri / Haberler ve İlgi Alanları''nı kapat'	'Turn off Widgets / News and Interests'
'Perakende Tanıtım'	'Retail Demo'
'Posta, Takvim, Kişiler, Outlook (yeni)'	'Mail, Calendar, People, Outlook (new)'
'PowerShell betiklerine izin ver (RemoteSigned)'	'Allow PowerShell scripts (RemoteSigned)'
'Profile bir ad ver (parantezle başlayamaz).'	'Give the profile a name (it can''t start with a parenthesis).'
'Program veya betik (*.exe;*.msi;*.cmd;*.bat;*.ps1;*.reg)|*.exe;*.msi;*.cmd;*.bat;*.ps1;*.reg'	'Program or script (*.exe;*.msi;*.cmd;*.bat;*.ps1;*.reg)|*.exe;*.msi;*.cmd;*.bat;*.ps1;*.reg'
'Reklam kimliğini ilkeyle kapat'	'Turn off the advertising ID by policy'
'Reklamları, önerilen uygulamaları ve otomatik uygulama kurulumunu kapat'	'Turn off ads, suggested apps and automatic app installs'
'Resim (*.jpg;*.jpeg;*.png)|*.jpg;*.jpeg;*.png'	'Image (*.jpg;*.jpeg;*.png)|*.jpg;*.jpeg;*.png'
'Resim (*.jpg;*.jpeg;*.png;*.bmp)|*.jpg;*.jpeg;*.png;*.bmp'	'Image (*.jpg;*.jpeg;*.png;*.bmp)|*.jpg;*.jpeg;*.png;*.bmp'
'Resmi disk imajları, araçlar ve sürücüler'	'Official disk images, tools and drivers'
'SHA-1 doğrulanıyor'	'Verifying SHA-1'
'SMB 1.0 (eski, güvensiz dosya paylaşımı)'	'SMB 1.0 (legacy, insecure file sharing)'
'Sanal Makine Platformu (WSL 2 için)'	'Virtual Machine Platform (for WSL 2)'
'Servis yığını'	'Servicing stack'
'Ses Kaydedici, Alarmlar ve Saat'	'Sound Recorder, Alarms & Clock'
'Sessiz kurulum: yalnızca Deployment Tools (oscdimg, DISM araçları)'	'Silent install: Deployment Tools only (oscdimg, DISM tools)'
'Seçenekleri görmek için “Listeyi getir”e bas.'	'Press “Get list” to see the options.'
'Sistem'	'System'
'SmartScreen''i kapat (önerilmez)'	'Turn off SmartScreen (not recommended)'
'Solitaire, Candy Crush ve reklam oyunları'	'Solitaire, Candy Crush and ad games'
'Son güncelleme zinciri'	'Final update chain'
'Sürücü klasörünü seç (.inf dosyaları içeren)'	'Select a driver folder (containing .inf files)'
'Sürücü, güncelleme ve dil paketleri indiriliyor'	'Downloading drivers, updates and language packs'
'Sürücüler eklendi'	'Drivers added'
'Sürücüler'	'Drivers'
'Sürüm Ayarları'	'Edition Settings'
'Sürüme özel profil, yükseltme ve ürün anahtarı'	'Per-edition profile, upgrade and product key'
'Tamamlandı'	'Completed'
'Tanı verilerine göre "kişiselleştirilmiş deneyimleri" kapat'	'Turn off "tailored experiences" based on diagnostic data'
'Teams (kişisel) ve Skype'	'Teams (personal) and Skype'
'Telefon Bağlantısı'	'Phone Link'
'Telefon hizmeti'	'Phone service'
'Telemetri (DiagTrack, dmwappushservice)'	'Telemetry (DiagTrack, dmwappushservice)'
'Telemetriyi en aza indir (DiagTrack kapalı)'	'Minimize telemetry (DiagTrack off)'
'Telnet istemcisi'	'Telnet client'
'Teslim İyileştirme: diğer bilgisayarlarla eşler arası paylaşımı kapat'	'Delivery Optimization: turn off peer-to-peer sharing with other PCs'
'Toplu (önizleme)'	'Cumulative (preview)'
'Toplu güncelleme ve paket entegrasyonu'	'Cumulative update and package integration'
'Toplu güncelleme'	'Cumulative update'
'Tüm dosyalar (*.*)|*.*'	'All files (*.*)|*.*'
'Tüm sürücülerde Otomatik Kullan''ı (AutoRun) kapat'	'Turn off AutoPlay (AutoRun) on all drives'
'Tümü'	'All'
'UEFI önyükleme dosyası (efisys.bin) yok: ISO yalnızca BIOS/Legacy modda açılır.'	'No UEFI boot file (efisys.bin): the ISO boots only in BIOS/Legacy mode.'
'UUP dump dosya listesi boş döndü.'	'The UUP dump file list came back empty.'
'UUP dump dönüştürücüsü hazırlanıyor'	'Preparing the UUP dump converter'
'UUP dump listesi alınıyor'	'Getting the UUP dump list'
'UUP dump paketi beklenen dosyaları içermiyor.'	'The UUP dump package doesn''t contain the expected files.'
'UUP indirme / dönüştürme iptal edilsin mi? İndirilen dosyalar saklanır, sonra kaldığı yerden devam edilir.'	'Cancel the UUP download / conversion? Downloaded files are kept and it resumes later.'
'Uyarı: Boş alan yetersiz olabilir.'	'Warning: free space may be insufficient.'
'Uygulama ilişkilendirmeleri (*.xml)|*.xml'	'App associations (*.xml)|*.xml'
'Uygulama uyumluluk telemetrisini ve envanterini kapat'	'Turn off application compatibility telemetry and inventory'
'Uygulamalar, Windows özellikleri, imaj temizliği'	'Apps, Windows features, image cleanup'
'Uzak Kayıt Defteri'	'Remote Registry'
'Uzaktan Yardım''ı kapat'	'Turn off Remote Assistance'
'Uzun dosya yollarına izin ver (260+ karakter)'	'Allow long file paths (260+ characters)'
'Varsayılan dil kodu geçersiz (örnek: tr-TR).'	'Invalid default language code (example: en-US).'
'WIM (maksimum)'	'WIM (maximum)'
'WIM içindeki XML bilgisi okunamadı.'	'Couldn''t read the XML information in the WIM.'
'Wi-Fi ağ adı (SSID) en fazla 32 bayt olabilir.'	'The Wi-Fi network name (SSID) can be at most 32 bytes.'
'Wi-Fi parolası 8–63 karakter olmalı.'	'The Wi-Fi password must be 8–63 characters.'
'WinRE yok'	'no WinRE'
'Windows 10: görev çubuğundan "Şimdi Toplantı Yap"ı kaldır'	'Windows 10: remove "Meet Now" from the taskbar'
'Windows 11: Başlat''taki "Önerilenler"i azalt'	'Windows 11: reduce "Recommended" in Start'
'Windows 11: Dosya Gezgini''nde sıkışık görünüm'	'Windows 11: compact view in File Explorer'
'Windows 11: desteklenmeyen donanımda yükseltmeye izin ver'	'Windows 11: allow upgrades on unsupported hardware'
'Windows 11: görev çubuğu sağ tık menüsüne "Görevi sonlandır" ekle'	'Windows 11: add "End task" to the taskbar right-click menu'
'Windows 11: görev çubuğunu sola hizala'	'Windows 11: align taskbar to the left'
'Windows 11: internetsiz kurulum ve yerel hesaba izin ver (BypassNRO)'	'Windows 11: allow setup without internet and local account (BypassNRO)'
'Windows 11: klasik sağ tık menüsü'	'Windows 11: classic right-click menu'
'Windows 11: saatte saniyeyi göster'	'Windows 11: show seconds in the clock'
'Windows 7 / 8.1 son güncellemeleri aranıyor…'	'Searching for the final Windows 7 / 8.1 updates…'
'Windows 7 USB 3 · Intel 8/9/100/200 serisi (5.0.4.43v2)'	'Windows 7 USB 3 · Intel 8/9/100/200 series (5.0.4.43v2)'
'Windows 7/8 kurulum programı install.esd okuyamaz. WIM seç ya da temel ISO olarak Windows 8.1/10/11 kullan.'	'The Windows 7/8 setup program can''t read install.esd. Choose WIM or use Windows 8.1/10/11 as the base ISO.'
'Windows ADK (Deployment Tools) kuruldu, oscdimg hazır.'	'Windows ADK (Deployment Tools) installed, oscdimg ready.'
'Windows ADK indiriliyor ve kuruluyor… (ilerleme: Oluştur → Günlük)'	'Downloading and installing Windows ADK… (progress: Build → Log)'
'Windows ADK kuruldu'	'Windows ADK installed'
'Windows ADK kurulum programı indiriliyor (Microsoft)'	'Downloading the Windows ADK installer (Microsoft)'
'Windows ADK kuruluyor. Kurulum bitince “AIO Oluştur” düğmesine tekrar bas.'	'Windows ADK is being installed. When it finishes, press “Build AIO” again.'
'Windows ADK otomatik kurulumu başlıyor'	'Starting automatic Windows ADK installation'
'Windows Arama dizinleme'	'Windows Search indexing'
'Windows Faks ve Tarama'	'Windows Fax and Scan'
'Windows Hata Bildirimi'	'Windows Error Reporting'
'Windows Hata Bildirimi''ni ilkeyle kapat'	'Turn off Windows Error Reporting by policy'
'Windows Hello Yüz Tanıma'	'Windows Hello Face'
'Windows ISO dosyalarını seç'	'Select Windows ISO files'
'Windows Media Player (eski)'	'Windows Media Player (legacy)'
'Windows Media Player Ağ Paylaşımı'	'Windows Media Player Network Sharing'
'Windows Sandbox (Pro ve üstü)'	'Windows Sandbox (Pro and higher)'
'Windows Update otomatik güncellemelerini kapat (önerilmez)'	'Turn off Windows Update automatic updates (not recommended)'
'Windows Update''in sürücü güncellemelerini kapat'	'Turn off driver updates from Windows Update'
'Windows Update: indirmeden önce bildir (otomatik indirme yok)'	'Windows Update: notify before download (no automatic download)'
'Windows dosyaları Microsoft sunucularından indiriliyor'	'Downloading Windows files from Microsoft servers'
'Windows güncellemesi (*.msu;*.cab)|*.msu;*.cab'	'Windows update (*.msu;*.cab)|*.msu;*.cab'
'XPS Görüntüleyici'	'XPS Viewer'
'XPS hizmetleri'	'XPS services'
'Xbox hizmetleri'	'Xbox services'
'Xbox uygulamaları ve Game Bar'	'Xbox apps and Game Bar'
'Yanıt dosyası ve kurulum sonrası komutlar'	'Answer file and post-setup commands'
'Yazdırma Biriktiricisi (yazıcı yoksa)'	'Print Spooler (if no printer)'
'Yazma ve mürekkep verisi toplamayı kapat'	'Turn off typing and inking data collection'
'adksetup.exe Microsoft imzası doğrulandı'	'adksetup.exe Microsoft signature verified'
'bcdedit yeni girdi kimliği döndürmedi.'	'bcdedit didn''t return a new entry ID.'
'bu bilgisayar'	'this computer'
'convert-UUP.cmd bulunamadı.'	'convert-UUP.cmd not found.'
'değişiklik yok'	'no changes'
'duvar kâğıdı'	'wallpaper'
'install.wim 4 GB''tan büyük: FAT32 USB''ye yazmak için Rufus kullan veya bölme seçeneğini aç.'	'install.wim is larger than 4 GB: use Rufus to write it to a FAT32 USB drive or enable the split option.'
'install.wim ve boot.wim entegrasyonu'	'install.wim and boot.wim integration'
'install.wim yeniden oluşturuluyor (boşa çıkan alan geri kazanılıyor)'	'Rebuilding install.wim (reclaiming freed space)'
'install.wim, install*.swm parçalarına bölündü'	'install.wim was split into install*.swm parts'
'kilit ekranı'	'lock screen'
'oscdimg.exe bulunamadı (Ayarlar → Araçlar).'	'oscdimg.exe not found (Settings → Tools).'
'oscdimg.exe bulunamadı. Windows ADK''yı (Deployment Tools) kur ya da oscdimg.exe''yi programın yanındaki tools klasörüne koy.'	'oscdimg.exe not found. Install Windows ADK (Deployment Tools) or put oscdimg.exe in the tools folder next to the program.'
'sources klasörü yok: bu bir Windows kurulum ISO''su değil.'	'No sources folder: this is not a Windows setup ISO.'
'sources klasöründe install.wim / install.esd / install.swm bulunamadı.'	'install.wim / install.esd / install.swm not found in the sources folder.'
'temizlik'	'cleanup'
'varsayılan uygulamalar'	'default apps'
'yok'	'none'
'Çalışan işlem iptal edilsin mi? Bağlı imajlar atılacak.'	'Cancel the running operation? Mounted images will be discarded.'
'Çalışma Klasörleri istemcisi'	'Work Folders client'
'Çalışma grubu / etki alanı adını yaz.'	'Enter the workgroup / domain name.'
'Çalışma grubu adı en fazla 15 karakter olmalı, boşluk ve özel karakter içermemeli.'	'The workgroup name must be at most 15 characters, without spaces or special characters.'
'Çalışma klasörü bir sürücünün kökü olamaz (ör. D:\AIO_Work kullan).'	'The work folder can''t be the root of a drive (use e.g. C:\AIO_Work).'
'Çalışma klasörü hazırlanıyor'	'Preparing the work folder'
'Çalışma klasörünü belirt.'	'Specify the work folder.'
'Çalışma klasörünü seç (bol boş alanı olan bir disk)'	'Select the work folder (a disk with plenty of free space)'
'Ön ayar yüklendi.'	'Preset loaded.'
'Önce ISO ekle.'	'Add an ISO first.'
'Önce Kaynak ISO''lar sayfasında en az bir sürüm seç.'	'Select at least one edition on the Source ISOs page first.'
'Önce Kaynak ISO''lar sayfasından bir sürüm seç.'	'Select an edition on the Source ISOs page first.'
'Önce açılır listeden bir ISO seç. (ISO''yu Kaynak ISO''lar sayfasından ekleyebilirsin.)'	'First select an ISO from the drop-down list. (You can add the ISO on the Source ISOs page.)'
'Önce listeden kaldırmak istediğin ISO''ya ait bir satır seç.'	'First select a row belonging to the ISO you want to remove.'
'Önceki işlemden kalan bağlı imaj temizleniyor'	'Cleaning up a mounted image left from a previous run'
'Önyükleme dil menüsü oluşturuluyor (BCD)'	'Creating the boot language menu (BCD)'
'Önyükleme dosyası bulunamadı: ISO önyüklenebilir olmayacak.'	'Boot file not found: the ISO will not be bootable.'
'Önyükleme'	'Boot'
'Özet, ilerleme ve günlük'	'Summary, progress and log'
'İlk oturum (kullanıcı)'	'First sign-in (user)'
'İlk oturum animasyonunu ("Merhaba", "Hazırlanıyor") kapat'	'Turn off the first sign-in animation ("Hi", "Getting ready")'
'İmaj ESD/SWM: geçici WIM''e aktarılıyor (birkaç dakika)'	'Image is ESD/SWM: exporting to a temporary WIM (a few minutes)'
'İmaja kopyalanacak klasörü seç'	'Select the folder to copy into the image'
'İmajı bağlamak için yönetici yetkisi gerekir.'	'Administrator rights are required to mount the image.'
'İnce Ayarlar'	'Tweaks'
'İndirilecek dil kodlarını yaz (ör. tr-tr, de-de).'	'Enter the language codes to download (e.g. tr-tr, de-de).'
'İndirilen Haritalar Yöneticisi'	'Downloaded Maps Manager'
'İndirilen adksetup.exe geçerli bir Microsoft imzası taşımıyor; kurulmadı.'	'The downloaded adksetup.exe doesn''t carry a valid Microsoft signature; not installed.'
'İndirmeler'	'Downloads'
'İptal edildi.'	'Cancelled.'
'İptal ediliyor, temizlik yapılıyor…'	'Cancelling, cleaning up…'
'İpuçları, Yardım Al, Geri Bildirim Merkezi'	'Tips, Get Help, Feedback Hub'
'İşlem kullanıcı tarafından iptal edildi.'	'Operation cancelled by the user.'
'● Yönetici değil (DISM çalışmaz)'	'● Not admin (DISM unavailable)'
'● Yönetici olarak çalışıyor'	'● Running as administrator'
'● oscdimg hazır'	'● oscdimg ready'
'● oscdimg yok (ADK gerekli)'	'● no oscdimg (ADK required)'
'✓ oscdimg.exe bulundu.'	'✓ oscdimg.exe found.'
<TextBlock Text="Tema" VerticalAlignment	<TextBlock Text="Theme" VerticalAlignment
<sys:String>Devre dışı</sys:String>	<sys:String>Disabled</sys:String>
<sys:String>Değiştirme</sys:String>	<sys:String>Don't change</sys:String>
<sys:String>El ile</sys:String>	<sys:String>Manual</sys:String>
<sys:String>Kurulum sonu (SİSTEM)</sys:String>	<sys:String>End of setup (SYSTEM)</sys:String>
<sys:String>Otomatik (gecikmeli)</sys:String>	<sys:String>Automatic (delayed)</sys:String>
<sys:String>Otomatik</sys:String>	<sys:String>Automatic</sys:String>
<sys:String>Tümü</sys:String>	<sys:String>All</sys:String>
<sys:String>İlk oturum (kullanıcı)</sys:String>	<sys:String>First sign-in (user)</sys:String>
Content="+  .reg Ekle"	Content="+  Add .reg"
Content="+  Dil Paketi Ekle (.cab)"	Content="+  Add Language Pack (.cab)"
Content="+  Dosya Ekle"	Content="+  Add File"
Content="+  Dosya"	Content="+  File"
Content="+  Güncelleme Ekle (.msu/.cab)"	Content="+  Add Update (.msu/.cab)"
Content="+  ISO Ekle"	Content="+  Add ISO"
Content="+  Klasör"	Content="+  Folder"
Content="+  Kullanıcı"	Content="+  User"
Content="+  Kurulum Dili Ekle"	Content="+  Add Setup Language"
Content="+  Sürücü Klasörü Ekle"	Content="+  Add Driver Folder"
Content=".NET Framework 3.5'i aç"	Content="Enable .NET Framework 3.5"
Content=".NET Framework toplu güncellemesi: Windows 10 22H2 ve Windows 11 (3.5 için de geçerli)"	Content=".NET Framework cumulative update: Windows 10 22H2 and Windows 11 (covers 3.5 too)"
Content="ADK'yı İndir  ↗"	Content="Download ADK  ↗"
Content="Arayüz dil paketi (LXP · yalnızca yerel kaynak)"	Content="Interface language pack (LXP · local source only)"
Content="Ayarlar"	Content="Settings"
Content="Açık (parolasız)"	Content="Open (no password)"
Content="Bileşen deposunu temizle (/StartComponentCleanup /ResetBase) · Win 8.1/10/11; güncellemeler sonradan kaldırılamaz"	Content="Clean up the component store (/StartComponentCleanup /ResetBase) · Win 8.1/10/11; updates can't be uninstalled afterwards"
Content="Bileşenler"	Content="Components"
Content="Bireysel (Home/Pro/Education)"	Content="Consumer (Home/Pro/Education)"
Content="Bitince C:\AIOSetup klasörünü sil"	Content="Delete the C:\AIOSetup folder when done"
Content="Bu bilgisayardan dışa aktar"	Content="Export from this computer"
Content="Bu bilgisayardan oku"	Content="Read from this computer"
Content="Build listesini getir"	Content="Get build list"
Content="Build'in güncellemelerini ISO'ya işle"	Content="Integrate the build's updates into the ISO"
Content="Değişiklikleri sıfırla"	Content="Reset changes"
Content="Değiştirme"	Content="Don't change"
Content="Diller"	Content="Languages"
Content="Diller:"	Content="Languages:"
Content="Düzenlemeden sonra install.wim'i yeniden oluştur (boşa çıkan alanı geri kazanır)"	Content="Rebuild install.wim after editing (reclaims freed space)"
Content="ESD · recovery (en küçük boyut, çok yavaş)"	Content="ESD · recovery (smallest size, very slow)"
Content="Eklenen diller kurulumda seçilebilsin: ilk ekrandaki &quot;Yüklenecek dil&quot; listesine eklenir (lang.ini, kurulum ortamına da)"	Content="Make added languages selectable during setup: they are added to the &quot;Language to install&quot; list on the first screen (lang.ini, also in the setup environment)"
Content="El yazısı"	Content="Handwriting"
Content="En son toplu güncellemeyi (LCU) indir ve ekle: Windows 10 22H2 ve Windows 11 (22H2 → 26H2)"	Content="Download and add the latest cumulative update (LCU): Windows 10 22H2 and Windows 11 (22H2 → 26H2)"
Content="Etki alanına katıl"	Content="Join a domain"
Content="Geri bildirim / hata bildir  ↗"	Content="Feedback / report a bug  ↗"
Content="Geçerli seçimleri profil olarak kaydet"	Content="Save current choices as profile"
Content="GitHub sayfası  ↗"	Content="GitHub page  ↗"
Content="GitHub'da aç  ↗"	Content="Open on GitHub  ↗"
Content="Gri"	Content="Gray"
Content="Gözat"	Content="Browse"
Content="Güncellemeler"	Content="Updates"
Content="Güncellemeleri listele"	Content="List updates"
Content="Günlüğü kaydet"	Content="Save log"
Content="Hiçbiri"	Content="None"
Content="ISO oluşturma, sadece kurulum klasörünü hazırla (Rufus/Ventoy vb. ile kullanmak için)"	Content="Don't create an ISO, only prepare the setup folder (for use with Rufus/Ventoy etc.)"
Content="Insider build'lerini de göster"	Content="Also show Insider builds"
Content="Intel RST / VMD · NVMe RAID (11. nesil ve sonrası) · Win 10/11"	Content="Intel RST / VMD · NVMe RAID (11th gen and later) · Win 10/11"
Content="Intel RST RAID (eski, 6.–10. nesil) · Win 10/11"	Content="Intel RST RAID (older, 6th–10th gen) · Win 10/11"
Content="Kaldır"	Content="Remove"
Content="Karşılama (OOBE) ekranlarını geç: gizlilik, Microsoft hesabı, kablosuz ağ, OEM kaydı"	Content="Skip the welcome (OOBE) screens: privacy, Microsoft account, wireless network, OEM registration"
Content="Kataloğu aç  ↗"	Content="Open catalog  ↗"
Content="Katılımsız Kurulum"	Content="Unattended Setup"
Content="Katılımsız kurulum yanıt dosyası oluştur"	Content="Create unattended answer file"
Content="Kaynak ISO'lar"	Content="Source ISOs"
Content="Kişiselleştirme"	Content="Personalization"
Content="Klasör"	Content="Folder"
Content="Konuşma tanıma"	Content="Speech recognition"
Content="Kurtarma ortamını (WinRE) kaldır · imaj başına ~500 MB küçülür, sistem kurtarma menüsü olmaz"	Content="Remove the recovery environment (WinRE) · ~500 MB smaller per image, no system recovery menu"
Content="Kurulan sisteme ekle (install.wim)"	Content="Add to installed system (install.wim)"
Content="Kurulum ortamına da ekle (boot.wim)"	Content="Also add to setup environment (boot.wim)"
Content="Kurumsal (Enterprise)"	Content="Business (Enterprise)"
Content="Lisans sözleşmesi sayfasını geç"	Content="Skip the license agreement page"
Content="Listeyi getir"	Content="Get list"
Content="Mağaza uygulamalarını ekle"	Content="Add Store apps"
Content="Menüde seçilen dil kurulan Windows'ta da kullanılsın (karşılama ekranı, bölge, klavye, arayüz)"	Content="Use the language chosen in the menu in the installed Windows too (welcome screen, region, keyboard, interface)"
Content="Metin okuma"	Content="Text-to-speech"
Content="Microsoft Defender güncellemesi (platform, motor, virüs tanımları) · Windows 10 / 11 · ~250 MB"	Content="Microsoft Defender update (platform, engine, virus definitions) · Windows 10 / 11 · ~250 MB"
Content="Oluştur"	Content="Build"
Content="Sayfayı aç  ↗"	Content="Open page  ↗"
Content="Seçili ISO'yu Kaldır"	Content="Remove Selected ISO"
Content="Seçili ilk sürümden oku"	Content="Read from first selected edition"
Content="Seçiliyi Kaldır"	Content="Remove Selected"
Content="Seçimi temizle"	Content="Clear selection"
Content="Seçimlere yükle"	Content="Load into choices"
Content="Sil"	Content="Delete"
Content="Siteyi aç  ↗"	Content="Open site  ↗"
Content="Sürücüler  ↗"	Content="Drivers  ↗"
Content="Sürücüler"	Content="Drivers"
Content="Sürüm Ayarları"	Content="Edition Settings"
Content="Sıcak (krem)"	Content="Warm (cream)"
Content="Temel (yazım denetimi)"	Content="Basic (spell checking)"
Content="Temizle"	Content="Clear"
Content="Tümünü Seç"	Content="Select All"
Content="Uygula ve yeniden başlat"	Content="Apply and restart"
Content="Varsayılan dil ve bölge yap:"	Content="Set as default language and region:"
Content="Visual Studio Abonelikleri  ↗"	Content="Visual Studio Subscriptions  ↗"
Content="WIM · maksimum (hızlı, her kurulumla uyumlu)"	Content="WIM · maximum (fast, compatible with every setup)"
Content="WPA2-Kişisel (AES)"	Content="WPA2-Personal (AES)"
Content="WPA3-Kişisel (SAE)"	Content="WPA3-Personal (SAE)"
Content="Windows 11 donanım kontrollerini atla (TPM, Secure Boot, RAM, CPU): Windows 11 kurulum ortamlarına uygulanır"	Content="Skip Windows 11 hardware checks (TPM, Secure Boot, RAM, CPU): applied to Windows 11 setup environments"
Content="Windows 7 NVMe · KB3020369 + KB3125574 (~490 MB, bir kez)"	Content="Windows 7 NVMe · KB3020369 + KB3125574 (~490 MB, once)"
Content="Windows 7 USB 3 · Fresco Logic (eklenti USB 3 kartları)"	Content="Windows 7 USB 3 · Fresco Logic (add-in USB 3 cards)"
Content="Windows 7 USB 3 · Intel 8/9/100/200 serisi (arşiv kopyası, imza kontrollü)"	Content="Windows 7 USB 3 · Intel 8/9/100/200 series (archived copy, signature checked)"
Content="Windows 7 ve 8.1 son güncellemeleri (Win 7: 2020-01 toplu + SHA-2 + servis yığını · Win 8.1: 2023-01 toplu + servis yığını)"	Content="Final Windows 7 and 8.1 updates (Win 7: 2020-01 rollup + SHA-2 + servicing stack · Win 8.1: 2023-01 rollup + servicing stack)"
Content="ei.cfg ve PID.txt dosyalarını kaldır (kurulumda tüm sürümler listelensin)"	Content="Remove ei.cfg and PID.txt (list all editions during setup)"
Content="install.wim 4 GB'tan büyükse böl (FAT32 USB bellek için .swm)"	Content="Split install.wim if larger than 4 GB (.swm for FAT32 USB drives)"
Content="Çalışma grubuna katıl"	Content="Join a workgroup"
Content="Çıktı klasörünü aç"	Content="Open output folder"
Content="Ön ayar yükle"	Content="Load preset"
Content="Ön ayarı kaydet"	Content="Save preset"
Content="Önerilenleri seç"	Content="Select recommended"
Content="İlk açılışta bu kullanıcıyla otomatik oturum aç (1 kez)"	Content="Sign in automatically with this user on first boot (once)"
Content="İmzasız sürücüleri de ekle (/ForceUnsigned)"	Content="Also add unsigned drivers (/ForceUnsigned)"
Content="İnce Ayarlar"	Content="Tweaks"
Content="İndirilen .esd'yi sakla"	Content="Keep the downloaded .esd"
Content="İndirilen UUP dosyalarını sakla"	Content="Keep the downloaded UUP files"
Content="İndirme merkezi  ↗"	Content="Download center  ↗"
Content="İndirme sayfasını aç  ↗"	Content="Open download page  ↗"
Content="İndirmeler"	Content="Downloads"
Content="İptal"	Content="Cancel"
Content="İşlem bitince geçici dosyaları temizle"	Content="Clean up temporary files when finished"
Content="▲  Yukarı"	Content="▲  Up"
Content="▶   AIO Oluştur"	Content="▶   Build AIO"
Content="▼  Aşağı"	Content="▼  Down"
Content="☕  Bana bir kahve ısmarla  ↗"	Content="☕  Buy me a coffee  ↗"
Content="⤓  Bu bilgisayarın sürücülerini ekle"	Content="⤓  Add this computer's drivers"
Content="⤓  UUP'den ISO yap ve ekle"	Content="⤓  Make ISO from UUP and add"
Content="⤓  Windows ADK'yı otomatik indir ve kur"	Content="⤓  Download and install Windows ADK automatically"
Content="⤓  İndir, ISO yap ve ekle"	Content="⤓  Download, make ISO and add"
Header="AIO'DAKİ ADI  (çift tıkla: düzenle)"	Header="NAME IN AIO  (double-click to edit)"
Header="AIO'DAKİ ADI"	Header="NAME IN AIO"
Header="AYAR PROFİLİ"	Header="SETTINGS PROFILE"
Header="BAŞLIK"	Header="TITLE"
Header="BOYUT"	Header="SIZE"
Header="DOSYA"	Header="FILE"
Header="DİL"	Header="LANG"
Header="GRUP"	Header="GROUP"
Header="GÖRÜNEN AD"	Header="DISPLAY NAME"
Header="HEDEF (kurulan sistemde, çift tıkla)"	Header="TARGET (on installed system, double-click)"
Header="HEDEF SÜRÜM"	Header="TARGET VERSION"
Header="HİZMET"	Header="SERVICE"
Header="KAYNAK ISO"	Header="SOURCE ISO"
Header="KAYNAK"	Header="SOURCE"
Header="KLASÖR"	Header="FOLDER"
Header="KULLANICI ADI"	Header="USER NAME"
Header="KURULUM ORTAMI"	Header="SETUP ENVIRONMENT"
Header="MENÜDE GÖRÜNECEK AD  (düzenlenebilir)"	Header="NAME IN MENU  (editable)"
Header="MİMARİ"	Header="ARCH"
Header="NE ZAMAN"	Header="WHEN"
Header="PAKET"	Header="PACKAGE"
Header="PARAMETRELER  (düzenlenebilir)"	Header="PARAMETERS  (editable)"
Header="PAROLA"	Header="PASSWORD"
Header="SÜRÜM"	Header="EDITION"
Header="SÜRÜMÜ YÜKSELT"	Header="UPGRADE EDITION"
Header="SİSTEM"	Header="SYSTEM"
Header="TARİH"	Header="DATE"
Header="TÜR"	Header="TYPE"
Header="YENİ"	Header="NEW"
Header="ÜRÜN ANAHTARI"	Header="PRODUCT KEY"
Header="ŞU AN"	Header="CURRENT"
T = 'Ayarlar';	T = 'Settings';
Text="'Languages and Optional Features' ISO'su (imajla aynı build). Arayüz dil paketi (LXP) yalnızca buradan eklenebilir."	Text="'Languages and Optional Features' ISO (same build as the image). The interface language pack (LXP) can only be added from here."
Text=".NET 3.5 kaynak ISO'nun sources\sxs klasöründen kurulur."	Text=".NET 3.5 is installed from the sources\sxs folder of the source ISO."
Text=".cab dosyalarını ekle ya da pencereye sürükle."	Text="Add .cab files or drag them onto the window."
Text=".msu / .cab dosyalarını ekle ya da pencereye sürükle."	Text="Add .msu / .cab files or drag them onto the window."
Text=".reg dosyası yok."	Text="No .reg files."
Text="ADIM 01 / 12"	Text="STEP 01 / 12"
Text="ARAÇLAR"	Text="TOOLS"
Text="Ara:"	Text="Search:"
Text="Araçlar"	Text="Tools"
Text="Ayar profilleri"	Text="Settings profiles"
Text="Ayarlar → İsteğe bağlı özellikler'den sonradan yeniden eklenebilir."	Text="Can be added back later from Settings → Optional features."
Text="Ayrıca: abbodi1406 (uup-converter-wimlib), wimlib, 7-Zip ve Microsoft (Update Catalog, Windows ADK, Medya Oluşturma Aracı kataloğu)."	Text="Also: abbodi1406 (uup-converter-wimlib), wimlib, 7-Zip and Microsoft (Update Catalog, Windows ADK, Media Creation Tool catalog)."
Text="Açık kaynak"	Text="Open source"
Text="Ağ adı (SSID)"	Text="Network name (SSID)"
Text="Başlat ve görev çubuğu düzeni (LayoutModification.xml) · Windows 10 Başlat + görev çubuğu, Windows 11 görev çubuğu"	Text="Start and taskbar layout (LayoutModification.xml) · Windows 10 Start + taskbar, Windows 11 taskbar"
Text="Bekleniyor"	Text="Waiting"
Text="Bileşenler ve İnce Ayarlar sayfalarında seçim yap, sonra burada profil olarak kaydet. Profil, sürümlere yukarıdaki listeden atanır. Profili yükleyip değiştirdikten sonra aynı adla yeniden kaydedebilirsin."	Text="Make your choices on the Components and Tweaks pages, then save them here as a profile. Profiles are assigned to editions in the list above. After loading and changing a profile you can save it again under the same name."
Text="Bilgisayar adı (boşsa otomatik)"	Text="Computer name (automatic if empty)"
Text="Birim etiketi"	Text="Volume label"
Text="Birleştirmek istediğin Windows ISO dosyalarını ekle (sürükle-bırak da olur). Her ISO'daki sürümler listelenir; AIO'ya girecekleri işaretle, sırasını ve adını düzenle."	Text="Add the Windows ISO files you want to merge (drag and drop works too). The editions in each ISO are listed; tick the ones to include in the AIO and adjust their order and names."
Text="Build'leri görmek için “Build listesini getir”e bas. ISO, yukarıdaki kayıt klasörüne yazılır."	Text="Press “Get build list” to see the builds. The ISO is written to the save folder above."
Text="Chipset, RAID/NVMe ve Radeon grafik sürücüleri."	Text="Chipset, RAID/NVMe and Radeon graphics drivers."
Text="Chipset, Rapid Storage (RST/VMD), ağ ve grafik sürücüleri."	Text="Chipset, Rapid Storage (RST/VMD), network and graphics drivers."
Text="Defender paketi Microsoft'un resmi imaj güncelleme aracıyla (DefenderUpdateWinImage.ps1) uygulanır; böylece kurulan sistem ilk açılışta güncel tanımlarla korunur."	Text="The Defender package is applied with Microsoft's official image update tool (DefenderUpdateWinImage.ps1), so the installed system is protected with current definitions from the first boot."
Text="Destek saatleri"	Text="Support hours"
Text="Destek telefonu"	Text="Support phone"
Text="Destek web sitesi"	Text="Support website"
Text="Desteğin bitmesiyle Microsoft genel indirmeyi kaldırdı. Abonelik/lisans portalından ya da kendi orijinal arşivinden kullan."	Text="Microsoft removed the public download when support ended. Use the subscription/licensing portal or your own original archive."
Text="Dil / Language"	Text="Language"
Text="Dil Paketi Yükleme"	Text="Language Pack Installation"
Text="Dil Paketleri"	Text="Language Packs"
Text="Dil paketi eklenen imajlarda arayüz, bölge, klavye ve saat dilimi bu dile ayarlanır (DISM /Set-AllIntl)."	Text="In images with added language packs, the interface, region, keyboard and time zone are set to this language (DISM /Set-AllIntl)."
Text="Dil paketi eklenmedi (isteğe bağlı)"	Text="No language packs added (optional)"
Text="Dil"	Text="Language"
Text="Duvar kâğıdı ve kilit ekranı"	Text="Wallpaper and lock screen"
Text="Düzenler yalnızca yeni kullanıcı hesaplarına uygulanır (varsayılan kullanıcı profili)."	Text="Layouts apply only to new user accounts (default user profile)."
Text="Ek kullanıcı hesapları"	Text="Additional user accounts"
Text="Ek kullanıcı yok."	Text="No additional users."
Text="Ek kurulum dili yok: kurulum yalnızca temel ISO'nun dilinde açılır."	Text="No additional setup language: setup opens only in the base ISO's language."
Text="Ek sürümler (Pro'dan türetilir · DISM)"	Text="Additional editions (derived from Pro · DISM)"
Text="Eklenecek dil özellikleri"	Text="Language features to add"
Text="Elle eklenen güncelleme yok (isteğe bağlı)"	Text="No manually added updates (optional)"
Text="Elle eklenen güncellemeler"	Text="Manually added updates"
Text="Elle eklenen sürücüler"	Text="Manually added drivers"
Text="Etki alanı / çalışma grubu"	Text="Domain / workgroup"
Text="Etki alanı kullanıcısı (katılma yetkili) · parola"	Text="Domain user (allowed to join) · password"
Text="GeForce / Quadro grafik sürücüleri."	Text="GeForce / Quadro graphics drivers."
Text="Geliştiren: Can Abanoz"	Text="Developed by Can Abanoz"
Content="✉  E-posta gönder  ↗"	Content="✉  Send an email  ↗"
Text="Genel indirme kapalı"	Text="Public download closed"
Text="Gerekli"	Text="Required"
Text="Günlük"	Text="Log"
Text="Güvenlik"	Text="Security"
Text="Hakkında"	Text="About"
Text="Hazır uygulamaları kaldır (Appx)"	Text="Remove preinstalled apps (Appx)"
Text="Hazır"	Text="Ready"
Text="Hedef, kurulan sistemdeki yoldur ve C:\ ile başlamalı (ör. C:\Users\Public\Desktop = herkesin masaüstü, C:\Araçlar). Dosyalar imajın içine gömülür."	Text="The target is the path on the installed system and must start with C:\ (e.g. C:\Users\Public\Desktop = everyone's desktop, C:\Tools). Files are embedded in the image."
Text="Henüz ISO eklenmedi"	Text="No ISO added yet"
Text="Her imajın build ve mimarisine uygun güncelleme bulunur; Windows 11 24H2+ için gereken ara (checkpoint) güncellemeler de indirilir. Boyut 1–5 GB olabilir; dosyalar önbellekte saklanır. Microsoft imzası doğrulanır."	Text="The matching update is found for each image's build and architecture; the intermediate (checkpoint) updates needed for Windows 11 24H2+ are downloaded too. Size can be 1–5 GB; files are kept in a cache. Microsoft signatures are verified."
Text="Her kurulum dili için o dildeki bir Windows ISO'sunun kurulum ortamı eklenir. Bilgisayar açılırken dil menüsü çıkar; seçilen dil kurulumun ilk ekranından sonuna kadar kullanılır. ISO'yu önce Kaynak ISO'lar sayfasından ekle (sürümlerini seçmek zorunda değilsin)."	Text="For each setup language, the setup environment of a Windows ISO in that language is added. A language menu appears when the computer boots; the chosen language is used from the first setup screen to the end. Add the ISO on the Source ISOs page first (you don't have to select its editions)."
Text="Hizmet listesi henüz okunmadı."	Text="Service list not read yet."
Text="Hizmet listesini bir imajdan (birkaç dakika, imaj salt okunur bağlanır) veya bu bilgisayardan oku; istediklerinin başlangıç türünü değiştir. Değişiklik, hizmetin bulunduğu tüm sürümlere uygulanır."	Text="Read the service list from an image (a few minutes, the image is mounted read-only) or from this computer, and change the startup type of the ones you want. The change applies to every edition that has the service."
Text="Hizmet o sürümde yoksa atlanır. Kurulumdan sonra services.msc'den yeniden açılabilir."	Text="Skipped if the service doesn't exist in that edition. Can be re-enabled after setup from services.msc."
Text="Hizmetleri devre dışı bırak"	Text="Disable services"
Text="ISO oluşturmak için oscdimg.exe gerekir. Kurulumda yalnızca “Deployment Tools” bileşenini seçmen yeterli."	Text="oscdimg.exe is needed to create the ISO. Selecting only the “Deployment Tools” component during setup is enough."
Text="ISO'nun kaydedileceği klasör"	Text="Folder to save the ISO in"
Text="Kablosuz ağ (Wi-Fi) profili"	Text="Wireless network (Wi-Fi) profile"
Text="Katılım"	Text="Join"
Text="Kaynak ISO'lar"	Text="Source ISOs"
Text="Kaynak ISO'lara uygun güncelleme listesi"	Text="Updates matching the source ISOs"
Text="Kayıt defteri dosyalarını imaja işle (.reg)"	Text="Apply registry files to the image (.reg)"
Text="Kilit ekranı resmi (.jpg / .png) · Windows 10 / 11"	Text="Lock screen image (.jpg / .png) · Windows 10 / 11"
Text="Klasör ekle ya da klasörleri pencereye sürükle."	Text="Add a folder or drag folders onto the window."
Text="Kopyalanacak dosya yok."	Text="No files to copy."
Text="Kurulum Dilleri  ·  önyükleme menüsü"	Text="Setup Languages  ·  boot menu"
Text="Kurulum Ortamı"	Text="Setup Environment"
Text="Kurulum bitince eklenir; ağ menzildeyse otomatik bağlanır. Parola kurulum sonrası betikte bulunur ve kullanıldıktan sonra silinir."	Text="Added when setup finishes; connects automatically when the network is in range. The password is in the post-setup script and deleted after use."
Text="Kurulum ortamına gömülür. Sürüm seçimi ve disk bölümlendirme yine kurulumda sorulur; aşağıdaki adımlar otomatik geçilir. Windows 7 de AIO'daysa yalnızca Windows 7 ile uyumlu ayarlar kullanılır."	Text="Embedded in the setup environment. Edition selection and disk partitioning are still asked during setup; the steps below are skipped automatically. If Windows 7 is also in the AIO, only settings compatible with Windows 7 are used."
Text="Kurulum sonrası çalışacak dosya yok."	Text="No files to run after setup."
Text="Kurulumdan sonra çalıştır"	Text="Run after setup"
Text="Kurulumdan önce imajın kayıt defterine yazılır. HKEY_LOCAL_MACHINE\SOFTWARE / SYSTEM, HKEY_CLASSES_ROOT ve HKEY_CURRENT_USER (tüm yeni kullanıcılar) desteklenir; diğer anahtarlar atlanır."	Text="Written to the image's registry before setup. HKEY_LOCAL_MACHINE\SOFTWARE / SYSTEM, HKEY_CLASSES_ROOT and HKEY_CURRENT_USER (all new users) are supported; other keys are skipped."
Text="Liste boş: Kaynak ISO'lardan sürüm seç, sonra “Güncellemeleri listele”ye bas."	Text="List is empty: select editions on Source ISOs, then press “List updates”."
Text="Listedeki sırayla eklenir (önce servis yığını, sonra toplu güncelleme). Uygun olmayan paketler o imajda atlanır."	Text="Added in list order (servicing stack first, then the cumulative update). Packages that don't apply are skipped for that image."
Text="Logo (.bmp, 120×120 önerilir)"	Text="Logo (.bmp, 120×120 recommended)"
Text="Medya Oluşturma Aracı'nı indir, “Başka bir bilgisayar için yükleme medyası oluştur → ISO dosyası” seç. x64 ve x86 desteklenir."	Text="Download the Media Creation Tool and choose “Create installation media for another PC → ISO file”. x64 and x86 are supported."
Text="Medya Oluşturma Aracı'nın resmi kataloğundaki tam kurulum imajı indirilir, doğrulanır, ISO'ya çevrilir ve Kaynak ISO'lar listesine eklenir. Ek program gerekmez. Windows 7 / 8.1 bu yolla indirilemez."	Text="The full installation image from the Media Creation Tool's official catalog is downloaded, verified, converted to an ISO and added to the Source ISOs list. No extra program needed. Windows 7 / 8.1 can't be downloaded this way."
Text="Microsoft sunucuları · SHA-1"	Text="Microsoft servers · SHA-1"
Text="Microsoft'tan indirir, imzayı doğrular, yalnızca Deployment Tools'u sessizce kurar."	Text="Downloads from Microsoft, verifies the signature and silently installs only the Deployment Tools."
Text="Mimari"	Text="Architecture"
Text="OEM bilgileri (Sistem bilgisi sayfası)"	Text="OEM information (System info page)"
Text="OU (isteğe bağlı, ör. OU=PC,DC=sirket,DC=local)"	Text="OU (optional, e.g. OU=PC,DC=company,DC=local)"
Text="Oluşan AIO ISO'yu önyüklenebilir USB belleğe yazmak için."	Text="For writing the finished AIO ISO to a bootable USB drive."
Text="Oluştururken en güncel sürüm indirilir, Microsoft imzası doğrulanır; hem kurulum ortamına hem kurulan sisteme eklenir."	Text="The latest version is downloaded while building and its Microsoft signature is verified; it is added to both the setup environment and the installed system."
Text="Otomatik depolama sürücüleri"	Text="Automatic storage drivers"
Text="Otomatik toplu güncelleme"	Text="Automatic cumulative update"
Text="Parola (boş bırakılabilir; yanıt dosyasında açık metin saklanır)"	Text="Password (can be empty; stored as plain text in the answer file)"
Text="Parola"	Text="Password"
Text="Program (.exe/.msi), betik (.cmd/.bat/.ps1) veya .reg dosyaları sırayla çalışır. 'Kurulum sonu': oturum açılmadan önce SİSTEM hesabıyla (SetupComplete.cmd). 'İlk oturum': ilk yönetici oturumu açıldığında, o kullanıcı olarak (HKCU ayarları ve kullanıcı gerektiren kurulumlar için). .exe için sessiz kurulum parametresini yaz (ör. /S, /quiet). Not: OEM ürün anahtarıyla etkinleşen sistemlerde Windows SetupComplete.cmd'yi çalıştırmaz."	Text="Programs (.exe/.msi), scripts (.cmd/.bat/.ps1) or .reg files run in order. 'End of setup': before sign-in, as the SYSTEM account (SetupComplete.cmd). 'First sign-in': when the first administrator signs in, as that user (for HKCU settings and installers that need a user). For .exe files enter the silent install parameter (e.g. /S, /quiet). Note: Windows doesn't run SetupComplete.cmd on systems activated with an OEM product key."
Text="Program Windows 10 22H2 / 11 dil paketlerini kendisi indirebilir (Diller → İnternetten indir). Elle: “Languages and Optional Features” ISO'su."	Text="The program can download Windows 10 22H2 / 11 language packs itself (Languages → Download from the internet). Manually: the “Languages and Optional Features” ISO."
Text="Resmi"	Text="Official"
Text="Rufus geliştiricisinin PowerShell betiği; Microsoft sunucularından doğrudan ISO bağlantısı alır."	Text="A PowerShell script by the Rufus developer; gets direct ISO links from Microsoft servers."
Text="SP1 içeren orijinal ISO kullan. Yeni donanımda kurulum için Sürücüler sayfasından USB 3 / NVMe sürücüsü ekle."	Text="Use an original ISO that includes SP1. To install on new hardware, add a USB 3 / NVMe driver on the Drivers page."
Text="Saat dilimi"	Text="Time zone"
Text="Seçenekler"	Text="Options"
Text="Seçenekleri görmek için “Listeyi getir”e bas."	Text="Press “Get list” to see the options."
Text="Seçili her sürüm için ayrı ayar profili, sürüm yükseltme (DISM /Set-Edition) ve ürün anahtarı belirleyebilirsin. Profil, Bileşenler ve İnce Ayarlar sayfalarındaki seçimleri kapsar; '(Özelleştirme yok)' seçilen sürüme bileşen, ince ayar ve kişiselleştirme uygulanmaz (sürücü, güncelleme ve diller yine eklenir)."	Text="For each selected edition you can set its own settings profile, an edition upgrade (DISM /Set-Edition) and a product key. A profile covers the choices on the Components and Tweaks pages; editions set to '(No customization)' get no components, tweaks or personalization (drivers, updates and languages are still added)."
Text="Seçili sürüm yok. Önce Kaynak ISO'lar sayfasından sürüm seç."	Text="No edition selected. Select editions on the Source ISOs page first."
Text="Seçili sürümlerin build ve mimarisine göre Microsoft Update Catalog'daki toplu güncellemeler (son aylar, önizlemeler dahil), .NET güncellemeleri, servis yığını ve Windows 7 / 8.1 son güncellemeleri listelenir. İşaretlediklerin oluşturma sırasında indirilir, Microsoft imzası doğrulanır ve yalnızca uygun imajlara eklenir."	Text="Lists the cumulative updates in the Microsoft Update Catalog for the build and architecture of the selected editions (recent months, previews included), .NET updates, servicing stack and the final Windows 7 / 8.1 updates. The ones you tick are downloaded while building, their Microsoft signature is verified and they are added only to matching images."
Text="Sistem Dil Paketleri  ·  kurulan Windows'a"	Text="System Language Packs  ·  for the installed Windows"
Text="Sistem ayarları (kayıt defteri)"	Text="System settings (registry)"
Text="SÜRÜCÜ KAYNAKLARI"	Text="DRIVER SOURCES"
Text="Sürücü eklenmedi (isteğe bağlı)"	Text="No drivers added (optional)"
Text="Sürücü ve güncellemeler. Windows 7 NVMe desteği için KB2990941 ve KB3087873 aranabilir."	Text="Drivers and updates. For Windows 7 NVMe support, search for KB2990941 and KB3087873."
Text="Sürüm"	Text="Edition"
Text="Sürümler (UUP'deki asıl sürümler)"	Text="Editions (native editions in UUP)"
Text="Sıkıştırma"	Text="Compression"
Text="Temel ISO (kurulum programı ve önyükleme dosyaları bu ISO'dan alınır)"	Text="Base ISO (the setup program and boot files are taken from this ISO)"
Text="Teşekkürler"	Text="Thanks"
Text="Topluluk"	Text="Community"
Text="Tüm hizmetler · başlangıç türü"	Text="All services · startup type"
Text="Tüm seçimleri (sürücüler, diller, güncellemeler, bileşenler, ince ayarlar, katılımsız kurulum) bir .json dosyasına kaydet, sonra tek tıkla geri yükle. ISO listesi ve parola kaydedilmez."	Text="Save all choices (drivers, languages, updates, components, tweaks, unattended setup) to a .json file and restore them with one click. The ISO list and passwords are not saved."
Text="Tür"	Text="Type"
Text="UUP dump ekibine çok teşekkürler! Windows 11 build listeleri, dil paketi dosya listeleri ve UUP'den ISO dönüştürme paketi uupdump.net sayesinde mümkün. Lütfen projelerini destekleyin."	Text="Huge thanks to the UUP dump team! Windows 11 build lists, language pack file lists and the UUP-to-ISO conversion package are possible thanks to uupdump.net. Please support their project."
Text="Varsayılan masaüstü arka planı (.jpg / .png / .bmp) · yeni kullanıcılar değiştirebilir"	Text="Default desktop background (.jpg / .png / .bmp) · new users can change it"
Text="Varsayılan uygulama ilişkilendirmeleri (.xml) · Windows 8 / 10 / 11"	Text="Default app associations (.xml) · Windows 8 / 10 / 11"
Text="Varsayılan uygulamalar ve Başlat düzeni"	Text="Default apps and Start layout"
Text="WINDOWS DİSK İMAJLARI"	Text="WINDOWS DISK IMAGES"
Text="Windows 10 22H2 ve Windows 11 için; virgülle ayır (ör. tr-tr, de-de, en-gb). Seçili sürümlerin build'ine uygun paket ve aşağıda işaretli dil özellikleri Microsoft sunucularından iner; SHA-1 ve imza doğrulanır."	Text="For Windows 10 22H2 and Windows 11; separate with commas (e.g. tr-tr, de-de, en-gb). The pack matching the build of the selected editions and the language features ticked below are downloaded from Microsoft servers; SHA-1 and signatures are verified."
Text="Windows 11 Başlat sabitlemeleri (LayoutModification.json)"	Text="Windows 11 Start pins (LayoutModification.json)"
Text="Windows 11'in tüm sürümleri (21H2 → en yenisi, istersen Insider), tüm diller ve sürümler. Windows dosyaları Microsoft'un Windows Update sunucularından iner, her birinin SHA-1 değeri doğrulanır. Parçaları ISO'ya birleştirmek için UUP dump'ın açık kaynak dönüştürücüsü (abbodi1406 · wimlib) uupdump.net'ten indirilip SHA-256 ile doğrulanır ve çalıştırılır."	Text="All Windows 11 versions (21H2 → newest, Insider if you want), all languages and editions. Windows files are downloaded from Microsoft's Windows Update servers and each file's SHA-1 is verified. To merge the parts into an ISO, UUP dump's open-source converter (abbodi1406 · wimlib) is downloaded from uupdump.net, verified with SHA-256 and run."
Text="Windows 7 NVMe: KB2990941 artık katalogda yok; yerine aynı sürücünün yeni sürümünü içeren KB3125574 kolaylık paketi kullanılır (SP1 gerekir). Windows 7 kurulumunu NVMe'ye yapmak için temel ISO Windows 10 olmalı."	Text="Windows 7 NVMe: KB2990941 is no longer in the catalog; the KB3125574 convenience rollup, which contains a newer version of the same driver, is used instead (requires SP1). To install Windows 7 on NVMe the base ISO must be Windows 10."
Text="Windows 7 → 11 birleştirici"	Text="Windows 7 → 11 merger"
Text="Windows 7/8/8.1: lp.cab · Windows 10/11: Microsoft-Windows-Client-Language-Pack_x64_xx-xx.cab. Paket, imajın build ve mimarisiyle aynı olmalı; uyumsuzlar atlanır."	Text="Windows 7/8/8.1: lp.cab · Windows 10/11: Microsoft-Windows-Client-Language-Pack_x64_xx-xx.cab. The pack must match the image's build and architecture; mismatches are skipped."
Text="Windows 8 / 8.1 / 10 / 11 imajlarından kaldırılır; yeni kullanıcılara yüklenmez. Mağazadan sonra yeniden kurulabilir."	Text="Removed from Windows 8 / 8.1 / 10 / 11 images; not installed for new users. They can be reinstalled later from the Store."
Text="Windows ISO'sunu indir ve ekle"	Text="Download and add a Windows ISO"
Text="Windows Update dosyalarını listeler; dosyalar Microsoft sunucularından iner. Her sürüm ve dil için ISO da oluşturabilir."	Text="Lists Windows Update files; files are downloaded from Microsoft servers. It can also build an ISO for every version and language."
Text="Windows özelliklerini aç"	Text="Turn Windows features on"
Text="Windows özelliklerini kapat"	Text="Turn Windows features off"
Text="Ya da yerel kaynak (ISO / klasör)"	Text="Or a local source (ISO / folder)"
Text="Yanıt dosyası açıkken uygulanır. Etki alanına katılma Pro ve üstü sürümlerde çalışır; kurulum sırasında etki alanı denetleyicisine erişim gerekir."	Text="Applied while the answer file is enabled. Joining a domain works on Pro and higher editions; the domain controller must be reachable during setup."
Text="Yanıt dosyası açıkken yukarıdaki kullanıcıya ek olarak oluşturulur. Hücrelere çift tıklayarak düzenle. Parolalar yanıt dosyasında açık metin saklanır ve ön ayara kaydedilmez."	Text="Created in addition to the user above while the answer file is enabled. Double-click cells to edit. Passwords are stored as plain text in the answer file and are not saved in presets."
Text="Yerel kullanıcı adı (boşsa kurulumda sorulur)"	Text="Local user name (asked during setup if empty)"
Text="tüm build'ler · SHA-1"	Text="all builds · SHA-1"
Text="Çalışma grubu / etki alanı adı"	Text="Workgroup / domain name"
Text="Çalışma klasörü (geçici dosyalar, birkaç on GB boş alan gerekebilir)"	Text="Work folder (temporary files, may need several tens of GB free)"
Text="Çıktı ISO dosyası"	Text="Output ISO file"
Text="Çıktı"	Text="Output"
Text="Ön ayarlar"	Text="Presets"
Text="Öneri: Windows 10 ISO'su. Windows 10 kurulum programı 7, 8, 8.1, 10 ve 11 imajlarını kurabilir ve Windows 11 donanım kontrollerini uygulamaz. Tüm seçili imajlar temel ISO ile aynı mimaride (x64 veya x86) olmalıdır."	Text="Recommended: a Windows 10 ISO. The Windows 10 setup program can install Windows 7, 8, 8.1, 10 and 11 images and doesn't apply the Windows 11 hardware checks. All selected images must have the same architecture as the base ISO (x64 or x86)."
Text="Özellik o sürümde yoksa atlanır."	Text="Skipped if the feature doesn't exist in that edition."
Text="Özet"	Text="Summary"
Text="Ücretsiz ve açık kaynak (MIT lisansı). Bir hata bulduysan, bir fikrin varsa ya da program işine yaradıysa GitHub'da ya da e-postayla yazman beni çok sevindirir."	Text="Free and open source (MIT license). Found a bug, have an idea, or did the program help you? I'd love to hear from you on GitHub or by email."
Text="Üretici"	Text="Manufacturer"
Text="Ürün anahtarı (isteğe bağlı; girilirse sürümü belirler)"	Text="Product key (optional; determines the edition if entered)"
Text="İmaj temizliği ve boyut"	Text="Image cleanup and size"
Text="İmaja dosya ve klasör kopyala"	Text="Copy files and folders into the image"
Text="İmajın kayıt defterine çevrimdışı yazılır; kurulan sistemde ve tüm yeni kullanıcılarda geçerli olur. Bir ayar o Windows sürümünde yoksa etkisizdir."	Text="Written offline to the image's registry; applies to the installed system and all new users. A setting has no effect if it doesn't exist in that Windows version."
Text="İnternetten indir"	Text="Download from the internet"
Text="İsteğe bağlı bileşenleri kaldır (Windows 10 / 11)"	Text="Remove optional components (Windows 10 / 11)"
Text="İçinde .inf dosyaları olan sürücü klasörlerini ekle (alt klasörler de taranır). Her klasör için hangi Windows sürümüne ve mimariye ekleneceğini seç. Windows 7'yi yeni donanıma kuracaksan USB 3.x ve NVMe sürücüleri neredeyse zorunludur."	Text="Add driver folders containing .inf files (subfolders are scanned too). For each folder choose which Windows version and architecture it is added to. If you install Windows 7 on new hardware, USB 3.x and NVMe drivers are practically required."
Text="İŞ AKIŞI"	Text="WORKFLOW"
Text="“ISO Ekle” düğmesini kullan ya da .iso dosyalarını pencereye sürükle."	Text="Use the “Add ISO” button or drag .iso files onto the window."
Text="“Windows 11 Disk Görüntüsü (ISO) İndir” bölümünden sürümü ve dili seçip x64 ISO'yu indir."	Text="In the “Download Windows 11 Disk Image (ISO)” section, choose the edition and language and download the x64 ISO."
Text="⚙  Yükleme / işleme"	Text="⚙  Install / processing"
Text="⚠  ISO'ları yalnızca resmi ya da güvenilir kaynaklardan indir. Üçüncü taraf sitelerdeki değiştirilmiş ISO'lar zararlı yazılım içerebilir. Microsoft, Windows 7 / 8 / 8.1 için genel indirmeyi kaldırdı; bunları geçerli lisansınla Visual Studio Abonelikleri üzerinden veya kendi arşivinden temin et."	Text="⚠  Only download ISOs from official or trusted sources. Modified ISOs on third-party sites can contain malware. Microsoft has removed public downloads for Windows 7 / 8 / 8.1; get them with your valid license through Visual Studio Subscriptions or from your own archive."
Text="⤓  İndirme"	Text="⤓  Download"
string _n = "Değiştirme";	string _n = "Don't change";
string _prof = "(Geçerli seçimler)";	string _prof = "(Current choices)";
string _t = "Tümü"; string _a = "Tümü"; string _w = "Kurulum sonu (SİSTEM)";	string _t = "All"; string _a = "All"; string _w = "End of setup (SYSTEM)";
I18N#>
