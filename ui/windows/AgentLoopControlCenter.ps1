# =====================================================================
#  Agent Loop Control Center — native Windows UI (WPF, PowerShell 5.1+)
#
#  Start:
#    powershell -NoProfile -ExecutionPolicy Bypass -File .\AgentLoopControlCenter.ps1
#
#  Self-test ohne Fenster:
#    powershell -NoProfile -ExecutionPolicy Bypass -File .\AgentLoopControlCenter.ps1 -SelfTest
# =====================================================================
param(
    [string]$ProjectDir = "",
    [string]$Theme = "",
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

function Read-Utf8File([string]$Path) {
    if (-not [System.IO.File]::Exists($Path)) { return "" }
    return [System.IO.File]::ReadAllText($Path, $Utf8NoBom)
}

function Write-Utf8File([string]$Path, [string]$Text) {
    $parent = [System.IO.Path]::GetDirectoryName($Path)
    if ($parent -and -not [System.IO.Directory]::Exists($parent)) { [System.IO.Directory]::CreateDirectory($parent) | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

function Resolve-ProjectPath([string]$Path, [string]$BasePath) {
    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = $BasePath }
    if ($Path -match '^~([\\/]|$)') { $Path = $HOME + $Path.Substring(1) }
    if (-not [System.IO.Path]::IsPathRooted($Path)) { $Path = Join-Path $BasePath $Path }
    $resolved = [System.IO.Path]::GetFullPath($Path)
    if ($resolved.Length -gt 3) { $resolved = $resolved.TrimEnd('\') }
    return $resolved
}

function Get-LoopTasks([string]$TodoPath) {
    $tasks = @()
    if (-not [System.IO.File]::Exists($TodoPath)) { return $tasks }
    $pattern = '(?m)^##\s+(T-[0-9]+):\s*(\S[^\r\n]*?)\s*\[status:\s*([A-Za-z-]+)\]\s*(?:\[critical:([^\]]*)\])?\s*$'
    foreach ($match in [regex]::Matches((Read-Utf8File $TodoPath), $pattern)) {
        $tasks += [pscustomobject]@{
            Id = $match.Groups[1].Value
            Title = $match.Groups[2].Value.Trim()
            Status = $match.Groups[3].Value
            Critical = ($match.Groups[4].Value -match '^(?i)(yes|ja|true)$')
        }
    }
    return $tasks
}

function Get-DoneCount([string]$DonePath) {
    if (-not [System.IO.File]::Exists($DonePath)) { return 0 }
    return @([regex]::Matches((Read-Utf8File $DonePath), '(?m)^-\s+T-[0-9]+\s*\|')).Count
}

function Get-EscalationEntries([string]$EscalationsPath) {
    $entries = @()
    if (-not [System.IO.File]::Exists($EscalationsPath)) { return $entries }
    $text = Read-Utf8File $EscalationsPath
    foreach ($match in [regex]::Matches($text, 'Eskaliert am ([^\r\n(]*?)\s*\(Quelle:\s*([^)\r\n]*)\):[\s\S]*?##\s+(T-[0-9]+):')) {
        $entries += [pscustomobject]@{ Date = $match.Groups[1].Value; Source = $match.Groups[2].Value; Id = $match.Groups[3].Value }
    }
    return $entries
}

function Get-LoopSnapshot([string]$ProjectPath) {
    $loopDir = Join-Path $ProjectPath "loop"
    $stateDir = Join-Path $loopDir "state"
    $todoPath = Join-Path $loopDir "tasks\todo.md"
    $donePath = Join-Path $loopDir "tasks\done.md"
    $escalationsPath = Join-Path $stateDir "escalations.md"
    $configPath = Join-Path $loopDir "loop.config.json"
    $snapshot = [ordered]@{
        ProjectPath = $ProjectPath
        LoopDir = $loopDir
        StateDir = $stateDir
        Installed = [System.IO.Directory]::Exists($loopDir)
        Enabled = [System.IO.File]::Exists((Join-Path $stateDir "loop.enabled"))
        ConfigValid = $false
        Agent = "—"
        Verifier = "—"
        Tasks = @()
        OpenCount = 0
        InProgressCount = 0
        DoneCount = 0
        Escalations = @()
        GatesPlaceholder = $false
        GitAvailable = $false
        GitDirtyForeign = @()
        CurrentTask = "—"
        ReportPath = Join-Path $loopDir "report.html"
    }

    if ($snapshot.Installed) {
        $snapshot.Tasks = @(Get-LoopTasks $todoPath)
        $snapshot.OpenCount = @($snapshot.Tasks | Where-Object { $_.Status -eq "open" }).Count
        $snapshot.InProgressCount = @($snapshot.Tasks | Where-Object { $_.Status -eq "in-progress" }).Count
        $snapshot.DoneCount = Get-DoneCount $donePath
        $snapshot.Escalations = @(Get-EscalationEntries $escalationsPath)
        $current = @($snapshot.Tasks | Where-Object { $_.Status -eq "in-progress" } | Select-Object -First 1)
        if ($current.Count -gt 0) { $snapshot.CurrentTask = "$($current[0].Id) — $($current[0].Title)" }
        $gates = Read-Utf8File (Join-Path $loopDir "gates.ps1")
        $snapshot.GatesPlaceholder = ($gates -match 'Platzhalter-Gates aktiv')

        try {
            $config = (Read-Utf8File $configPath) | ConvertFrom-Json
            $snapshot.ConfigValid = ($null -ne $config.agent -and $null -ne $config.agents)
            if ($snapshot.ConfigValid) {
                $snapshot.Agent = [string]$config.agent
                $snapshot.Verifier = if ([string]::IsNullOrWhiteSpace([string]$config.verifierAgent)) { [string]$config.agent } else { [string]$config.verifierAgent }
            }
        } catch { $snapshot.ConfigValid = $false }
    }

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo("git", "status --porcelain -z")
        $psi.WorkingDirectory = $ProjectPath
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::Start($psi)
        $out = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        $snapshot.GitAvailable = ($process.ExitCode -eq 0)
        if ($snapshot.GitAvailable) {
            $foreign = @()
            foreach ($field in ($out -split "`0")) {
                if ($field.Length -ge 4) {
                    $path = $field.Substring(3)
                    if (-not $path.StartsWith("loop/tasks/")) { $foreign += $path }
                }
            }
            $snapshot.GitDirtyForeign = $foreign
        }
    } catch { $snapshot.GitAvailable = $false }

    return [pscustomobject]$snapshot
}

function Get-Recommendations($Snapshot) {
    $items = @()
    if (-not $Snapshot.Installed) {
        $items += [pscustomobject]@{ Severity = 3; Key = "not-installed"; Text = "Agent Loop ist in diesem Projekt noch nicht installiert. Installation über install.ps1 ausführen." }
        return $items
    }
    if (-not $Snapshot.ConfigValid) {
        $items += [pscustomobject]@{ Severity = 3; Key = "config-invalid"; Text = "loop.config.json ist ungültig oder unvollständig — Runner würde fail-closed abbrechen." }
    }
    if ($Snapshot.GatesPlaceholder) {
        $items += [pscustomobject]@{ Severity = 3; Key = "placeholder-gates"; Text = "Gates sind noch Platzhalter. Tests, Lint, Typprüfung und Build eintragen — sonst prüft nur der Verifier." }
    }
    if (@($Snapshot.GitDirtyForeign).Count -gt 0) {
        $items += [pscustomobject]@{ Severity = 2; Key = "dirty-worktree"; Text = "Uncommittete Änderungen außerhalb von loop/tasks/ blockieren den Runner: $(@($Snapshot.GitDirtyForeign) -join ', ')" }
    }
    if (@($Snapshot.Escalations).Count -gt 0) {
        $items += [pscustomobject]@{ Severity = 3; Key = "escalations"; Text = "$(@($Snapshot.Escalations).Count) Eskalation(en) warten auf menschliche Entscheidung." }
    }
    if (($Snapshot.OpenCount + $Snapshot.InProgressCount) -eq 0) {
        $items += [pscustomobject]@{ Severity = 1; Key = "empty-backlog"; Text = "Kein offener Task im Backlog. Neue präzise Tasks in loop/tasks/todo.md einplanen." }
    }
    if (-not [System.IO.File]::Exists((Join-Path $Snapshot.LoopDir "tasks\lessons.md"))) {
        $items += [pscustomobject]@{ Severity = 1; Key = "missing-lessons"; Text = "lessons.md fehlt — wiederkehrende Agentenfehler können nicht als organisiertes Wissen gesammelt werden." }
    }
    if ($items.Count -eq 0) {
        $items += [pscustomobject]@{ Severity = 0; Key = "healthy"; Text = "Kein Handlungsbedarf erkannt. Der Loop ist sauber konfiguriert." }
    }
    return $items
}

function Get-HealthMemoryPath($Snapshot) { return Join-Path $Snapshot.StateDir "control-center-health.json" }

function Update-HealthMemory($Snapshot, $Recommendations) {
    if (-not $Snapshot.Installed) { return @{} }
    $path = Get-HealthMemoryPath $Snapshot
    $history = @()
    if ([System.IO.File]::Exists($path)) {
        try { $history = @((Read-Utf8File $path | ConvertFrom-Json).entries) } catch { $history = @() }
    }
    $entry = [pscustomobject]@{
        at = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        keys = @($Recommendations | ForEach-Object { $_.Key })
        open = $Snapshot.OpenCount
        done = $Snapshot.DoneCount
        escalated = @($Snapshot.Escalations).Count
    }
    $signature = ((@($entry.keys) | Sort-Object) -join "|") + "#$($entry.open)/$($entry.done)/$($entry.escalated)"
    $shouldAppend = $true
    $historyCount = @($history).Count
    if ($historyCount -gt 0) {
        $last = @($history)[$historyCount - 1]
        $lastSignature = ((@($last.keys) | Sort-Object) -join "|") + "#$($last.open)/$($last.done)/$($last.escalated)"
        $lastAt = [datetime]::MinValue
        [void][datetime]::TryParse([string]$last.at, [ref]$lastAt)
        # Gleicher Zustand gilt als fortlaufender Befund, nicht als neue Lernprobe.
        # Sonst würde der 4-Sekunden-Timer bloß Quantität mit Relevanz verwechseln.
        if ($lastSignature -eq $signature -and ((Get-Date) - $lastAt).TotalMinutes -lt 15) { $shouldAppend = $false }
    }
    if ($shouldAppend) {
        $history += $entry
        $historyCount = @($history).Count
        if ($historyCount -gt 80) { $history = @($history | Select-Object -Skip ($historyCount - 80)) }
        Write-Utf8File $path (ConvertTo-Json ([pscustomobject]@{ entries = $history }) -Depth 6)
    }
    $frequency = @{}
    foreach ($h in @($history)) { foreach ($key in @($h.keys)) { if (-not $frequency.ContainsKey($key)) { $frequency[$key] = 0 }; $frequency[$key]++ } }
    return $frequency
}

function Repair-SafeLoopState($Snapshot) {
    $repaired = @()
    if (-not $Snapshot.Installed) { return $repaired }
    foreach ($dir in @($Snapshot.StateDir, (Join-Path $Snapshot.LoopDir "tasks"))) {
        if (-not [System.IO.Directory]::Exists($dir)) { [System.IO.Directory]::CreateDirectory($dir) | Out-Null; $repaired += "Verzeichnis angelegt: $dir" }
    }
    $lessons = Join-Path $Snapshot.LoopDir "tasks\lessons.md"
    if (-not [System.IO.File]::Exists($lessons)) {
        Write-Utf8File $lessons "# Lessons`n`nHier sammelt der Loop wiederkehrende Fehlerbilder und wirksame Korrekturen.`n"
        $repaired += "lessons.md angelegt"
    }
    $escalations = Join-Path $Snapshot.StateDir "escalations.md"
    if (-not [System.IO.File]::Exists($escalations)) {
        Write-Utf8File $escalations "# Eskalationen`n"
        $repaired += "escalations.md angelegt"
    }
    return $repaired
}

$ControlCenterXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Agent Loop Control Center" Width="1320" Height="850" MinWidth="1120" MinHeight="740"
        WindowStartupLocation="CenterScreen" Background="#FFFFFF" Foreground="#1C1C1C" FontFamily="Segoe UI" FontSize="14">
  <Window.Resources>
    <SolidColorBrush x:Key="InkBrush" Color="#1C1C1C"/><SolidColorBrush x:Key="MutedBrush" Color="#737373"/><SolidColorBrush x:Key="CardBrush" Color="#FFFFFF"/><SolidColorBrush x:Key="StrokeBrush" Color="#D0D0D0"/><SolidColorBrush x:Key="BlueBrush" Color="#000000"/><SolidColorBrush x:Key="GreenBrush" Color="#000000"/><SolidColorBrush x:Key="OrangeBrush" Color="#666666"/><SolidColorBrush x:Key="RedBrush" Color="#000000"/><SolidColorBrush x:Key="PurpleBrush" Color="#000000"/>
    <!-- Eigenes Markenzeichen: zwei verschlungene Loop-Knoten, bewusst kein Standard-Icon. -->
    <StreamGeometry x:Key="IconBrandLoop">M12 2.8l8 4.6v9.2l-8 4.6-8-4.6V7.4l8-4.6Zm0 4.7-4.2 2.4v4.8l4.2 2.4 4.2-2.4V9.9L12 7.5Z</StreamGeometry>
    <StreamGeometry x:Key="IconPower">M12 4v7M7.5 7a6 6 0 1 0 9 0</StreamGeometry>
    <StreamGeometry x:Key="IconPlay">M9 6l8 6-8 6Z</StreamGeometry>
    <StreamGeometry x:Key="IconStop">M8 8h8v8H8Z</StreamGeometry>
    <StreamGeometry x:Key="IconShield">M12 3l7 3v5c0 5-3 8-7 10-4-2-7-5-7-10V6Z M9 12l2 2 4-5</StreamGeometry>
    <StreamGeometry x:Key="IconReport">M4 19h16M6 16v-4M10 16V8M14 16v-6M18 16V5</StreamGeometry>
    <StreamGeometry x:Key="IconFolder">M4 7h6l2 2h8v9H4Z</StreamGeometry>
    <StreamGeometry x:Key="IconTune">M4 8h16M8 5v6M4 16h16M16 13v6</StreamGeometry>
    <StreamGeometry x:Key="IconTerminal">M5 5h14v14H5Z M8 9l3 3-3 3M13 15h4</StreamGeometry>
    <StreamGeometry x:Key="IconInstall">M12 4v10M8 10l4 4 4-4M5 18h14</StreamGeometry>
    <StreamGeometry x:Key="IconTheme">M12 4a8 8 0 1 0 0 16 8 8 0 0 0 0-16Zm0 2v12a6 6 0 0 1 0-12Z</StreamGeometry>
    <StreamGeometry x:Key="IconSpark">M12 3l2 6 6 2-6 2-2 6-2-6-6-2 6-2Z</StreamGeometry>
    <Style x:Key="CardStyle" TargetType="Border"><Setter Property="Background" Value="{StaticResource CardBrush}"/><Setter Property="BorderBrush" Value="{StaticResource StrokeBrush}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="16"/><Setter Property="Padding" Value="20"/><Setter Property="Margin" Value="8"/><Setter Property="Effect"><Setter.Value><DropShadowEffect Color="#7A7A7A" Opacity="0.07" BlurRadius="14" ShadowDepth="1"/></Setter.Value></Setter></Style>
    <Style x:Key="IconTileStyle" TargetType="Border"><Setter Property="Width" Value="28"/><Setter Property="Height" Value="28"/><Setter Property="CornerRadius" Value="8"/><Setter Property="Margin" Value="0 0 11 0"/></Style>
    <Style x:Key="NavButtonStyle" TargetType="Button"><Setter Property="Height" Value="58"/><Setter Property="Margin" Value="0 3"/><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border x:Name="border" Background="Transparent" CornerRadius="10" Padding="4 0"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Background" Value="#262626"/></Trigger><Trigger Property="IsPressed" Value="True"><Setter TargetName="border" Property="Background" Value="#333333"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="PrimaryNavButtonStyle" TargetType="Button" BasedOn="{StaticResource NavButtonStyle}"><Setter Property="Foreground" Value="#FFFFFF"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border x:Name="border" CornerRadius="10" Padding="11 0"><Border.Background><LinearGradientBrush StartPoint="0 0" EndPoint="1 1"><GradientStop Color="#000000" Offset="0"/><GradientStop Color="#222222" Offset="1"/></LinearGradientBrush></Border.Background><ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/></Border><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Opacity" Value="0.88"/></Trigger><Trigger Property="IsPressed" Value="True"><Setter TargetName="border" Property="Opacity" Value="0.74"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="PillButtonStyle" TargetType="Button"><Setter Property="Height" Value="42"/><Setter Property="MinWidth" Value="106"/><Setter Property="Margin" Value="8 0 0 0"/><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border x:Name="border" Background="#FFFFFF" BorderBrush="#D0D0D0" BorderThickness="1" CornerRadius="10" Padding="13 0"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Background" Value="#262626"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="InputTextBoxStyle" TargetType="TextBox"><Setter Property="Height" Value="44"/><Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="CaretBrush" Value="{StaticResource BlueBrush}"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox"><Border x:Name="border" Background="#FFFFFF" BorderBrush="#D0D0D0" BorderThickness="1" CornerRadius="10" Padding="14 0"><ScrollViewer x:Name="PART_ContentHost"/></Border><ControlTemplate.Triggers><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="border" Property="BorderBrush" Value="{StaticResource BlueBrush}"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="SwitchCheckBoxStyle" TargetType="CheckBox"><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox"><StackPanel Orientation="Horizontal"><Border x:Name="track" Width="46" Height="28" CornerRadius="14" Background="#D1D1D1"><Ellipse x:Name="thumb" Width="24" Height="24" Fill="#FFFFFF" HorizontalAlignment="Left" Margin="2 0" VerticalAlignment="Center"><Ellipse.Effect><DropShadowEffect Color="#000000" Opacity="0.18" BlurRadius="5" ShadowDepth="1"/></Ellipse.Effect></Ellipse></Border><ContentPresenter Margin="10 0 0 0" VerticalAlignment="Center"/></StackPanel><ControlTemplate.Triggers><Trigger Property="IsChecked" Value="True"><Setter TargetName="track" Property="Background" Value="{StaticResource GreenBrush}"/><Setter TargetName="thumb" Property="HorizontalAlignment" Value="Right"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
  </Window.Resources>
  <Grid Margin="14"><Grid.ColumnDefinitions><ColumnDefinition Width="126"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
    <Border Grid.Column="0" Background="#171717" BorderBrush="#2B2B2B" BorderThickness="1" CornerRadius="22" Margin="0 0 10 0"><Border.Effect><DropShadowEffect Color="#7A7A7A" Opacity="0.16" BlurRadius="20" ShadowDepth="2"/></Border.Effect><Grid Margin="12"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <StackPanel Grid.Row="0" Margin="0 2 0 24"><Border Width="48" Height="48" CornerRadius="15" HorizontalAlignment="Center"><Border.Background><LinearGradientBrush StartPoint="0 0" EndPoint="1 1"><GradientStop Color="#000000" Offset="0"/><GradientStop Color="#222222" Offset="1"/></LinearGradientBrush></Border.Background><Path Data="{StaticResource IconBrandLoop}" Stroke="#FFFFFF" StrokeThickness="2.7" Width="30" Height="30" Stretch="Uniform" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Agent Loop" FontSize="13" FontWeight="Bold" Foreground="#F5F5F5" HorizontalAlignment="Center" Margin="0 8 0 0"/><TextBlock Text="STUDIO" FontSize="8" FontWeight="SemiBold" Foreground="{StaticResource BlueBrush}" HorizontalAlignment="Center"/></StackPanel>
      <StackPanel Grid.Row="1"><TextBlock Text="STEUERUNG" FontSize="8" FontWeight="SemiBold" Foreground="#8E8E8E" HorizontalAlignment="Center" Margin="0 0 0 8"/>
        <Button x:Name="ToggleLoopButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconPower}" Stroke="#D9D9D9" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock x:Name="ToggleLoopText" Text="Loop" HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#E8E8E8"/></StackPanel></Button>
        <Button x:Name="RunButton" Style="{StaticResource PrimaryNavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconPlay}" Stroke="#FFFFFF" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Start" HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#FFFFFF"/></StackPanel></Button>
        <Button x:Name="StopButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconStop}" Stroke="#D9D9D9" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Stop" HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#E8E8E8"/></StackPanel></Button>
        <Button x:Name="GatesButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconShield}" Stroke="#D9D9D9" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Gates" HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#E8E8E8"/></StackPanel></Button>
        <Button x:Name="ReportButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconReport}" Stroke="#D9D9D9" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Report" HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#E8E8E8"/></StackPanel></Button>
        <Button x:Name="OptimizeButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconSpark}" Stroke="#D9D9D9" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Optim." HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#E8E8E8"/></StackPanel></Button>
        <Button x:Name="InstallButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconInstall}" Stroke="#D9D9D9" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Install" HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#E8E8E8"/></StackPanel></Button>
        <Button x:Name="ThemeButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Vertical" HorizontalAlignment="Center"><Border Style="{StaticResource IconTileStyle}" Background="#202020" Margin="0 0 5 0"><Path Data="{StaticResource IconTheme}" Stroke="#D9D9D9" StrokeThickness="1.8" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock x:Name="ThemeText" Text="Dunkel" HorizontalAlignment="Center" FontSize="10" FontWeight="SemiBold" Foreground="#E8E8E8"/></StackPanel></Button>
      </StackPanel><StackPanel Grid.Row="2"/>
      <Border Grid.Row="3" Background="#222222" CornerRadius="14" Padding="8"><StackPanel><CheckBox x:Name="AutoOptimizeCheckBox" Content="" IsChecked="True" Style="{StaticResource SwitchCheckBoxStyle}" FontWeight="SemiBold" Foreground="#E8E8E8" HorizontalAlignment="Center"/><TextBlock Text="Autopilot · sichere Reparaturen" TextWrapping="Wrap" TextAlignment="Center" Foreground="#A7A7A7" FontSize="9" Margin="0 5 0 0"/></StackPanel></Border>
    </Grid></Border>
    <ScrollViewer Grid.Column="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"><Grid Margin="0 0 4 0"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
      <Border Grid.Row="0" Style="{StaticResource CardStyle}" Padding="24"><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><Path Data="{StaticResource IconBrandLoop}" Stroke="{StaticResource BlueBrush}" StrokeThickness="7" Opacity="0.055" Width="190" Height="130" Stretch="Uniform" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0 0 95 0"/><StackPanel><TextBlock Text="AGENT LOOP CONTROL STUDIO" FontSize="11" FontWeight="Bold" Foreground="{StaticResource BlueBrush}"/><TextBlock Text="Loop Operations" FontSize="27" FontWeight="Bold" Margin="0 4 0 5"/><TextBlock Text="Datei-Protokoll, Gates und Verifier in einer reduzierten Operations-Ansicht." Foreground="{StaticResource MutedBrush}" FontSize="15" TextWrapping="Wrap"/></StackPanel><Border Grid.Column="1" VerticalAlignment="Center" Background="#FFFFFF" CornerRadius="14" Padding="14 10" BorderBrush="{StaticResource StrokeBrush}" BorderThickness="1" Margin="20 0 0 0"><StackPanel Orientation="Horizontal"><Ellipse x:Name="StatusDot" Width="13" Height="13" Fill="#8E8E8E" VerticalAlignment="Center"/><TextBlock Text="live" Foreground="{StaticResource MutedBrush}" FontSize="12" Margin="8 0 0 0" VerticalAlignment="Center"/></StackPanel></Border></Grid></Border>
      <Border Grid.Row="1" Style="{StaticResource CardStyle}" Padding="14"><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBox x:Name="ProjectPathTextBox" Style="{StaticResource InputTextBoxStyle}"/><Button x:Name="BrowseButton" Grid.Column="1" Style="{StaticResource PillButtonStyle}"><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconFolder}" Stroke="#000000" StrokeThickness="1.8" Width="16" Height="17" Margin="0 0 8 0"/><TextBlock Text="Projekt"/></StackPanel></Button><Button x:Name="OpenConfigButton" Grid.Column="2" Style="{StaticResource PillButtonStyle}"><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconTune}" Stroke="#6E6E6E" StrokeThickness="1.8" Width="17" Height="17" Margin="0 0 8 0"/><TextBlock Text="Config"/></StackPanel></Button><Button x:Name="OpenReportButton" Grid.Column="3" Style="{StaticResource PillButtonStyle}"><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconReport}" Stroke="#000000" StrokeThickness="1.8" Width="17" Height="17" Margin="0 0 8 0"/><TextBlock Text="Report"/></StackPanel></Button></Grid></Border>
      <Grid Grid.Row="2" Margin="-8 0"><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions><Border Grid.Column="0" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Status" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="StatusText" Text="Unbekannt" FontSize="24" FontWeight="Bold" Margin="0 5 0 0"/><TextBlock x:Name="RunnerStateText" Text="kein Lauf aktiv" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border><Border Grid.Column="1" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Backlog" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="OpenCountText" Text="0" FontSize="24" FontWeight="Bold" Foreground="{StaticResource BlueBrush}" Margin="0 5 0 0"/><TextBlock Text="offene Tasks" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border><Border Grid.Column="2" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Verifiziert" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="DoneCountText" Text="0" FontSize="24" FontWeight="Bold" Foreground="#000000" Margin="0 5 0 0"/><TextBlock Text="nach Gates + Verifier" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border><Border Grid.Column="3" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Eskalationen" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="EscalationCountText" Text="0" FontSize="24" FontWeight="Bold" Foreground="{StaticResource RedBrush}" Margin="0 5 0 0"/><TextBlock Text="menschliche Entscheidung" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border></Grid>
      <Grid Grid.Row="3" Margin="-8 0"><Grid.ColumnDefinitions><ColumnDefinition Width="1.25*"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions><Border Grid.Column="0" Style="{StaticResource CardStyle}" MinHeight="258"><StackPanel><Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBlock Text="Task-Orchestrierung" FontSize="19" FontWeight="Bold"/><TextBlock x:Name="AgentText" Text="Agent: —" Foreground="{StaticResource MutedBrush}" HorizontalAlignment="Right"/></Grid><TextBlock x:Name="CurrentTaskText" Text="Aktuell: —" Foreground="{StaticResource BlueBrush}" Margin="0 8 0 11" TextWrapping="Wrap" FontWeight="SemiBold"/><StackPanel x:Name="TasksPanel"/></StackPanel></Border><Border Grid.Column="1" Style="{StaticResource CardStyle}" MinHeight="258"><StackPanel><TextBlock Text="Autonome Optimierung" FontSize="19" FontWeight="Bold"/><TextBlock Text="Heuristiken aus Gates, Verifier, Git-Zustand und Lessons" Foreground="{StaticResource MutedBrush}" Margin="0 4 0 11"/><StackPanel x:Name="RecommendationsPanel"/><Separator Background="#D0D0D0" Margin="0 13"/><TextBlock Text="Eskalationen" FontSize="16" FontWeight="Bold"/><StackPanel x:Name="EscalationsPanel" Margin="0 7 0 0"/></StackPanel></Border></Grid>
      <Border Grid.Row="4" Style="{StaticResource CardStyle}" MinHeight="218" Background="#171717" BorderThickness="0"><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconTerminal}" Stroke="#FFFFFF" StrokeThickness="1.8" Width="20" Height="20" Margin="0 0 9 0"/><TextBlock Text="Live Operations" FontSize="18" FontWeight="Bold" Foreground="#F5F5F5" VerticalAlignment="Center"/></StackPanel><TextBlock x:Name="LastRefreshText" Text="" Foreground="#8E8E8E" HorizontalAlignment="Right"/></Grid><TextBox x:Name="LogTextBox" Grid.Row="1" Margin="0 13 0 0" Background="#101010" BorderBrush="#333333" Foreground="#FFFFFF" FontFamily="Consolas" FontSize="12" IsReadOnly="True" VerticalScrollBarVisibility="Auto" TextWrapping="Wrap" AcceptsReturn="True" Padding="10"/></Grid></Border>
    </Grid></ScrollViewer>
  </Grid>
</Window>
'@

$script:ThemePath = Join-Path $env:TEMP "agent-loop-control-center-theme.txt"
if ([string]::IsNullOrWhiteSpace($Theme) -and [System.IO.File]::Exists($script:ThemePath)) { $Theme = (Read-Utf8File $script:ThemePath).Trim() }
$script:Theme = if ($Theme -eq "dark") { "dark" } else { "light" }

function Get-ControlCenterThemeXaml([string]$BaseXaml, [string]$Mode) {
    if ($Mode -ne "dark") { return $BaseXaml }
    # Die Basis-CI ist absichtlich rein grau/stumpf schwarz-weiss. Der Dunkelmodus
    # invertiert daher jeden Grauwert exakt, statt neue Akzentfarben einzufuehren.
    $tagged = [regex]::Replace($BaseXaml, '#[0-9A-Fa-f]{6}\b', { param($m) "@@" + $m.Value.TrimStart('#') + "@@" })
    foreach ($m in [regex]::Matches($BaseXaml, '#([0-9A-Fa-f]{6})\b') | Select-Object -Unique) {
        $hex = $m.Groups[1].Value
        $r = 255 - [Convert]::ToInt32($hex.Substring(0,2),16)
        $g = 255 - [Convert]::ToInt32($hex.Substring(2,2),16)
        $b = 255 - [Convert]::ToInt32($hex.Substring(4,2),16)
        $tagged = $tagged.Replace("@@" + $hex + "@@", "#" + $r.ToString("X2") + $g.ToString("X2") + $b.ToString("X2"))
    }
    return $tagged
}
$script:ThemedControlCenterXaml = Get-ControlCenterThemeXaml $ControlCenterXaml $script:Theme

function Test-ControlCenterXaml {
    try {
        $null = [System.Windows.Markup.XamlReader]::Parse($script:ThemedControlCenterXaml)
        return @{ Ok = $true; Error = "" }
    } catch {
        return @{ Ok = $false; Error = $_.Exception.Message }
    }
}

function ConvertTo-QuotedProcessArgument([string]$Value) {
    $trailingBackslashes = [regex]::Match($Value, '\\+$')
    if ($trailingBackslashes.Success) { $Value += $trailingBackslashes.Value }
    return '"' + $Value + '"'
}

if ($SelfTest) {
    $xamlResult = Test-ControlCenterXaml
    if (-not $xamlResult.Ok) { Write-Output "FAIL XAML: $($xamlResult.Error)"; exit 1 }
    $probeWindow = [System.Windows.Markup.XamlReader]::Parse($script:ThemedControlCenterXaml)
    foreach ($required in @("ToggleLoopButton", "RunButton", "StopButton", "GatesButton", "ReportButton", "OptimizeButton", "InstallButton", "ThemeButton", "ProjectPathTextBox", "TasksPanel", "RecommendationsPanel", "LogTextBox")) {
        if ($null -eq $probeWindow.FindName($required)) { Write-Output "FAIL Control fehlt: $required"; exit 1 }
    }
    $sample = Join-Path $env:TEMP "agent-loop-ui-selftest.md"
    Write-Utf8File $sample "## T-001: Beispiel [status: open] [critical: no]`n`n**Ziel:** Test`n"
    $parsed = @(Get-LoopTasks $sample)
    Remove-Item -LiteralPath $sample -Force -ErrorAction SilentlyContinue
    if ($parsed.Count -ne 1 -or $parsed[0].Id -ne "T-001" -or $parsed[0].Status -ne "open") { Write-Output "FAIL Parser"; exit 1 }
    foreach ($themedProbe in @($script:ThemedControlCenterXaml, (Get-ControlCenterThemeXaml $ControlCenterXaml "dark"))) {
        if ($themedProbe -match '(Stroke|Fill|Foreground|Value)="(White|Black)"') { Write-Output "FAIL nicht invertierbare Farbnamen"; exit 1 }
    }
    if ((ConvertTo-QuotedProcessArgument 'D:\') -ne '"D:\\"') { Write-Output "FAIL Argumentquoting Laufwerksstamm"; exit 1 }
    if ((ConvertTo-QuotedProcessArgument 'C:\foo bar') -ne '"C:\foo bar"') { Write-Output "FAIL Argumentquoting Leerzeichen"; exit 1 }
    Write-Output "OK: Control Center XAML, Parser und Argumentquoting"
    exit 0
}

$script:Window = [System.Windows.Markup.XamlReader]::Parse($script:ThemedControlCenterXaml)
$script:Controls = @{}
foreach ($name in @(
    "ToggleLoopButton", "ToggleLoopText", "RunButton", "StopButton", "GatesButton", "ReportButton", "OptimizeButton", "InstallButton", "ThemeButton", "ThemeText",
    "AutoOptimizeCheckBox", "StatusDot", "ProjectPathTextBox", "BrowseButton", "OpenConfigButton", "OpenReportButton",
    "StatusText", "RunnerStateText", "OpenCountText", "DoneCountText", "EscalationCountText", "AgentText",
    "CurrentTaskText", "TasksPanel", "RecommendationsPanel", "EscalationsPanel", "LogTextBox", "LastRefreshText"
)) { $script:Controls[$name] = $script:Window.FindName($name) }

$script:RunnerProcess = $null
$script:GateProcess = $null
$script:RunnerPidPath = $null
$script:GatePidPath = $null
$script:LastSnapshot = $null
$script:LogOffsets = @{}
$script:ToolkitRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "..\.."))

function Append-UiLog([string]$Message) {
    $line = "[" + (Get-Date).ToString("HH:mm:ss") + "] " + $Message
    $script:Controls.LogTextBox.AppendText($line + [Environment]::NewLine)
    $script:Controls.LogTextBox.ScrollToEnd()
}

function Write-UiError([string]$Context, $ErrorRecord) {
    try {
        $path = Join-Path $env:TEMP "agent-loop-control-center-errors.log"
        $text = "[" + (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") + "] " + $Context + ": " + $ErrorRecord.Exception.GetType().FullName + ": " + $ErrorRecord.Exception.Message + "`r
" + $ErrorRecord.ScriptStackTrace + "`r
"
        [System.IO.File]::AppendAllText($path, $text, $Utf8NoBom)
    } catch { }
}

function Get-ThemeColor([string]$Hex) {
    if ($script:Theme -ne "dark") { return $Hex }
    $h = $Hex.TrimStart('#')
    $r = 255 - [Convert]::ToInt32($h.Substring(0,2),16)
    $g = 255 - [Convert]::ToInt32($h.Substring(2,2),16)
    $b = 255 - [Convert]::ToInt32($h.Substring(4,2),16)
    return "#" + $r.ToString("X2") + $g.ToString("X2") + $b.ToString("X2")
}

function New-StatePanelText([string]$Title, [string]$Detail, [string]$Color) {
    $border = New-Object System.Windows.Controls.Border
    $border.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString((Get-ThemeColor "#F5F5F5"))
    $border.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($Color)
    $border.BorderThickness = [System.Windows.Thickness]::new(2, 0, 0, 0)
    $border.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $border.Margin = [System.Windows.Thickness]::new(0, 0, 0, 7)
    $border.Padding = [System.Windows.Thickness]::new(10, 7, 10, 7)
    $panel = New-Object System.Windows.Controls.StackPanel
    $titleBlock = New-Object System.Windows.Controls.TextBlock
    $titleBlock.Text = $Title
    $titleBlock.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString((Get-ThemeColor "#1C1C1C"))
    $titleBlock.FontWeight = [System.Windows.FontWeights]::SemiBold
    $titleBlock.TextWrapping = [System.Windows.TextWrapping]::Wrap
    $detailBlock = New-Object System.Windows.Controls.TextBlock
    $detailBlock.Text = $Detail
    $detailBlock.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString((Get-ThemeColor "#737373"))
    $detailBlock.FontSize = 12
    $detailBlock.TextWrapping = [System.Windows.TextWrapping]::Wrap
    $panel.Children.Add($titleBlock) | Out-Null
    if (-not [string]::IsNullOrWhiteSpace($Detail)) { $panel.Children.Add($detailBlock) | Out-Null }
    $border.Child = $panel
    return $border
}

function Append-NewLogContent([string]$Path) {
    if (-not [System.IO.File]::Exists($Path)) { return }
    try {
        $length = [System.IO.FileInfo]::new($Path).Length
        $offset = 0
        if ($script:LogOffsets.ContainsKey($Path)) { $offset = [int64]$script:LogOffsets[$Path] }
        if ($length -lt $offset) { $offset = 0 }
        if ($length -eq $offset) { return }
        $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            [void]$stream.Seek($offset, [System.IO.SeekOrigin]::Begin)
            $bytes = New-Object byte[] ($length - $offset)
            $read = $stream.Read($bytes, 0, $bytes.Length)
            if ($read -lt $bytes.Length) { $bytes = if ($read -eq 0) { @() } else { $bytes[0..($read - 1)] } }
        } finally { $stream.Close() }
        if ($bytes.Length -eq 0) { return }
        $chunk = $Utf8NoBom.GetString($bytes)
        if ($chunk.Contains([char]0xfffd)) { $chunk = [System.Text.Encoding]::GetEncoding(850).GetString($bytes) }
        $script:LogOffsets[$Path] = $length
        foreach ($line in ($chunk -split "`r?`n")) {
            if ($line.Trim() -ne "") { Append-UiLog ("  " + $line.TrimEnd()) }
        }
    } catch { Write-UiError "LogTail" $_ }
}

function Get-CurrentProjectPath {
    $base = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
    return Resolve-ProjectPath $script:Controls.ProjectPathTextBox.Text.Trim() $base
}

function Test-UiProcessRunning($Process) {
    if ($null -eq $Process) { return $false }
    try {
        Get-Process -Id $Process.Id -ErrorAction Stop | Out-Null
        return $true
    } catch { return $false }
}

function Get-ControlledProcessPath($Snapshot, [string]$Prefix) {
    if ($null -eq $Snapshot) { return "" }
    return Join-Path $Snapshot.StateDir ("control-center-" + $Prefix + ".pid")
}

function Remove-ControlledProcessPath([string]$PidPath) {
    if ($PidPath -and [System.IO.File]::Exists($PidPath)) { [System.IO.File]::Delete($PidPath) }
}

function Remove-ControlledProcessFile($Snapshot, [string]$Prefix) {
    Remove-ControlledProcessPath (Get-ControlledProcessPath $Snapshot $Prefix)
}

function Get-UiProcessCommandLine([int]$ProcessId) {
    try {
        $entry = Get-CimInstance Win32_Process -Filter ("ProcessId = " + $ProcessId) -ErrorAction Stop
        return [string]$entry.CommandLine
    } catch { return "" }
}

function Restore-ControlledProcess($Snapshot, [string]$Prefix, [string]$ExpectedScript) {
    $pidPath = Get-ControlledProcessPath $Snapshot $Prefix
    if (-not $pidPath -or -not [System.IO.File]::Exists($pidPath)) { return }
    $processId = 0
    if (-not [int]::TryParse((Read-Utf8File $pidPath).Trim(), [ref]$processId)) {
        Remove-ControlledProcessFile $Snapshot $Prefix
        return
    }
    try { $process = Get-Process -Id $processId -ErrorAction Stop }
    catch {
        Remove-ControlledProcessFile $Snapshot $Prefix
        return
    }
    $commandLine = Get-UiProcessCommandLine $processId
    $isExpected = $commandLine -match [regex]::Escape($ExpectedScript)
    if ($Prefix -eq "runner" -and $commandLine -match 'agent-loop(\.exe)?"?\s+run\b') { $isExpected = $true }
    if (-not $isExpected) {
        Remove-ControlledProcessFile $Snapshot $Prefix
        return
    }
    if ($Prefix -eq "runner" -and $null -eq $script:RunnerProcess) {
        $script:RunnerProcess = $process
        $script:RunnerPidPath = $pidPath
        Append-UiLog "Laufenden Runner übernommen (PID $processId)."
    } elseif ($Prefix -eq "gates" -and $null -eq $script:GateProcess) {
        $script:GateProcess = $process
        $script:GatePidPath = $pidPath
        Append-UiLog "Laufende Gates übernommen (PID $processId)."
    }
}

function Restore-ControlledProcesses($Snapshot) {
    if (-not $Snapshot.Installed) { return }
    Restore-ControlledProcess $Snapshot "runner" (Join-Path $Snapshot.LoopDir "run-loop.ps1")
    Restore-ControlledProcess $Snapshot "gates" (Join-Path $Snapshot.LoopDir "gates.ps1")
}

function Get-UiProcessExitText($Process) {
    try { $Process.Refresh(); if ($Process.HasExited) { return " mit Exit-Code $($Process.ExitCode)" } } catch { }
    return ""
}

function Update-ProcessState {
    if ($null -ne $script:RunnerProcess -and -not (Test-UiProcessRunning $script:RunnerProcess)) {
        Append-UiLog ("Runner beendet" + (Get-UiProcessExitText $script:RunnerProcess) + ".")
        $script:RunnerProcess = $null
        Remove-ControlledProcessPath $script:RunnerPidPath
        $script:RunnerPidPath = $null
    }
    if ($null -ne $script:GateProcess -and -not (Test-UiProcessRunning $script:GateProcess)) {
        Append-UiLog ("Gates beendet" + (Get-UiProcessExitText $script:GateProcess) + ".")
        $script:GateProcess = $null
        Remove-ControlledProcessPath $script:GatePidPath
        $script:GatePidPath = $null
    }
}

function Update-Dashboard {
    $project = Get-CurrentProjectPath
    $snapshot = Get-LoopSnapshot $project
    $script:LastSnapshot = $snapshot
    Restore-ControlledProcesses $snapshot
    Update-ProcessState
    $recommendations = @(Get-Recommendations $snapshot)
    $frequency = Update-HealthMemory $snapshot $recommendations
    foreach ($item in $recommendations) {
        $repeatCount = 0
        if ($frequency.ContainsKey($item.Key)) { $repeatCount = [int](@($frequency[$item.Key])[0]) }
        $score = ([int](@($item.Severity)[0]) * 1000) + $repeatCount
        $item | Add-Member -MemberType NoteProperty -Name Score -Value $score -Force
    }
    $recommendations = @($recommendations | Sort-Object -Property Score -Descending)

    if (-not $snapshot.Installed) {
        $script:Controls.StatusText.Text = "Nicht installiert"
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString((Get-ThemeColor "#8E8E8E"))
    } elseif ($snapshot.Enabled) {
        $script:Controls.StatusText.Text = "Loop aktiv"
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString((Get-ThemeColor "#000000"))
    } else {
        $script:Controls.StatusText.Text = "Loop aus"
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString((Get-ThemeColor "#666666"))
    }
    $script:Controls.ToggleLoopText.Text = if ($snapshot.Enabled) { "Loop aus" } else { "Loop ein" }
    $script:Controls.RunnerStateText.Text = if ($null -ne $script:RunnerProcess) { "Runner läuft (PID $($script:RunnerProcess.Id))" } elseif ($null -ne $script:GateProcess) { "Gates laufen" } else { "kein Lauf aktiv" }
    $script:Controls.OpenCountText.Text = [string]($snapshot.OpenCount + $snapshot.InProgressCount)
    $script:Controls.DoneCountText.Text = [string]$snapshot.DoneCount
    $script:Controls.EscalationCountText.Text = [string]@($snapshot.Escalations).Count
    $script:Controls.AgentText.Text = "Worker: $($snapshot.Agent) · Verifier: $($snapshot.Verifier)"
    $script:Controls.CurrentTaskText.Text = "Aktuell: $($snapshot.CurrentTask)"
    $script:Controls.LastRefreshText.Text = "aktualisiert " + (Get-Date).ToString("HH:mm:ss")

    $script:Controls.TasksPanel.Children.Clear()
    if (-not $snapshot.Installed) {
        $script:Controls.TasksPanel.Children.Add((New-StatePanelText "Kein Loop gefunden" "Wähle ein Projekt mit installiertem loop/ oder installiere Agent Loop zuerst." "#8E8E8E")) | Out-Null
    } elseif (@($snapshot.Tasks).Count -eq 0) {
        $script:Controls.TasksPanel.Children.Add((New-StatePanelText "Backlog leer" "Trage Tasks in loop/tasks/todo.md ein." "#8E8E8E")) | Out-Null
    } else {
        foreach ($task in @($snapshot.Tasks | Select-Object -First 8)) {
            $color = switch ($task.Status) {
                "done" { "#000000" }
                "in-progress" { "#000000" }
                "escalated" { "#000000" }
                default { "#8E8E8E" }
            }
            $critical = if ($task.Critical) { " · critical" } else { "" }
            $script:Controls.TasksPanel.Children.Add((New-StatePanelText "$($task.Id) — $($task.Title)" "Status: $($task.Status)$critical" ([string](@($color)[0])))) | Out-Null
        }
    }

    $script:Controls.RecommendationsPanel.Children.Clear()
    foreach ($item in @($recommendations | Select-Object -First 5)) {
        $color = switch ($item.Severity) { 3 { "#000000" } 2 { "#666666" } 1 { "#000000" } default { "#000000" } }
        $learned = ""
        if ($frequency.ContainsKey($item.Key) -and $frequency[$item.Key] -gt 3) { $learned = " · wiederkehrend ($($frequency[$item.Key])×)" }
        $script:Controls.RecommendationsPanel.Children.Add((New-StatePanelText $item.Text $learned ([string](@($color)[0])))) | Out-Null
    }

    $script:Controls.EscalationsPanel.Children.Clear()
    if (@($snapshot.Escalations).Count -eq 0) {
        $script:Controls.EscalationsPanel.Children.Add((New-StatePanelText "Keine Eskalationen" "Der Loop bleibt autonom." "#000000")) | Out-Null
    } else {
        foreach ($esc in @($snapshot.Escalations | Select-Object -Last 4)) {
            $script:Controls.EscalationsPanel.Children.Add((New-StatePanelText "$($esc.Id) eskaliert" "$($esc.Date) · Quelle: $($esc.Source)" "#000000")) | Out-Null
        }
    }

    foreach ($logPath in @(
        (Join-Path $snapshot.StateDir "control-center-runner.out.log"),
        (Join-Path $snapshot.StateDir "control-center-runner.err.log"),
        (Join-Path $snapshot.StateDir "control-center-gates.out.log"),
        (Join-Path $snapshot.StateDir "control-center-gates.err.log")
    )) { Append-NewLogContent $logPath }
}

function Set-LoopEnabled([bool]$Enabled) {
    $snapshot = $script:LastSnapshot
    if ($null -eq $snapshot -or -not $snapshot.Installed) { Append-UiLog "Kein installiertes Loop-Verzeichnis gefunden."; return }
    if (-not [System.IO.Directory]::Exists($snapshot.StateDir)) { [System.IO.Directory]::CreateDirectory($snapshot.StateDir) | Out-Null }
    $flag = Join-Path $snapshot.StateDir "loop.enabled"
    if ($Enabled) {
        Write-Utf8File $flag ("enabled " + (Get-Date).ToString("yyyy-MM-dd HH:mm:ss"))
        Append-UiLog "Loop eingeschaltet."
    } else {
        if ([System.IO.File]::Exists($flag)) { [System.IO.File]::Delete($flag) }
        Append-UiLog "Loop ausgeschaltet."
    }
    Update-Dashboard
}

function Start-LoggedProcess([string]$FilePath, [string]$Arguments, [string]$WorkingDirectory, [string]$Prefix) {
    $snapshot = Get-LoopSnapshot $WorkingDirectory
    if (-not [System.IO.Directory]::Exists($snapshot.StateDir)) { [System.IO.Directory]::CreateDirectory($snapshot.StateDir) | Out-Null }
    $outLog = Join-Path $snapshot.StateDir ("control-center-" + $Prefix + ".out.log")
    $errLog = Join-Path $snapshot.StateDir ("control-center-" + $Prefix + ".err.log")
    foreach ($log in @($outLog, $errLog)) {
        if ([System.IO.File]::Exists($log)) { [System.IO.File]::Delete($log) }
        if ($script:LogOffsets.ContainsKey($log)) { $script:LogOffsets[$log] = 0 }
    }
    # cmd.exe besitzt die Dateiumleitung selbst. Dadurch bleiben die Logdateien
    # nicht im UI-Prozess offen (bei Start-Process -RedirectStandardOutput wären
    # sie genau das), und Exit-Codes sowie Live-Tailing sind zuverlässig.
    $exe = if ($FilePath -match '\s') { '"' + $FilePath + '"' } else { $FilePath }
    $cmdLine = $exe + " " + $Arguments + " > `"" + $outLog + "`" 2> `"" + $errLog + "`""
    $psi = New-Object System.Diagnostics.ProcessStartInfo("cmd.exe", ("/d /s /c `"" + $cmdLine + "`""))
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $process = [System.Diagnostics.Process]::Start($psi)
    if ($null -ne $process) { Write-Utf8File (Get-ControlledProcessPath $snapshot $Prefix) ([string]$process.Id) }
    return $process
}

$script:Controls.ThemeButton.Add_Click({
    $nextTheme = if ($script:Theme -eq "dark") { "light" } else { "dark" }
    Write-Utf8File $script:ThemePath $nextTheme
    $project = Get-CurrentProjectPath
    $scriptPath = Join-Path $script:ToolkitRoot "ui\windows\AgentLoopControlCenter.ps1"
    $restartArguments = '-NoProfile -ExecutionPolicy Bypass -File ' + (ConvertTo-QuotedProcessArgument $scriptPath) + ' -ProjectDir ' + (ConvertTo-QuotedProcessArgument $project) + ' -Theme ' + $nextTheme
    $restartInfo = New-Object System.Diagnostics.ProcessStartInfo("powershell", $restartArguments)
    $restartInfo.WorkingDirectory = $script:ToolkitRoot
    $restartInfo.UseShellExecute = $false
    $restartInfo.CreateNoWindow = $true
    [void][System.Diagnostics.Process]::Start($restartInfo)
    $script:Window.Close()
})

$script:Controls.BrowseButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = "Projekt mit installiertem Agent Loop auswählen"
    $dialog.ShowNewFolderButton = $false
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:Controls.ProjectPathTextBox.Text = $dialog.SelectedPath
        Append-UiLog "Projekt gewechselt: $($dialog.SelectedPath)"
        Update-Dashboard
    }
})

$script:Controls.ToggleLoopButton.Add_Click({
    if ($null -ne $script:LastSnapshot) { Set-LoopEnabled (-not $script:LastSnapshot.Enabled) }
})

$script:Controls.RunButton.Add_Click({
    $snapshot = $script:LastSnapshot
    if ($null -eq $snapshot -or -not $snapshot.Installed) { Append-UiLog "Start abgebrochen: Agent Loop ist nicht installiert."; return }
    if (-not $snapshot.Enabled) { Append-UiLog "Start abgebrochen: Loop ist aus. Erst einschalten."; return }
    if ($null -ne $script:RunnerProcess) { Append-UiLog "Runner läuft bereits."; return }
    $runner = Join-Path $snapshot.LoopDir "run-loop.ps1"
    if (-not [System.IO.File]::Exists($runner)) { Append-UiLog "Start abgebrochen: loop/run-loop.ps1 fehlt."; return }
    $args = '-NoProfile -ExecutionPolicy Bypass -File ' + (ConvertTo-QuotedProcessArgument $runner) + ' -ProjectDir ' + (ConvertTo-QuotedProcessArgument $snapshot.ProjectPath)
    try {
        $script:RunnerProcess = Start-LoggedProcess "powershell" $args $snapshot.ProjectPath "runner"
        $script:RunnerPidPath = Get-ControlledProcessPath $snapshot "runner"
        Append-UiLog "Autonomer Lauf gestartet (PID $($script:RunnerProcess.Id))."
    } catch { Append-UiLog "Runner konnte nicht gestartet werden: $($_.Exception.Message)" }
    Update-Dashboard
})

$script:Controls.StopButton.Add_Click({
    if ($null -eq $script:RunnerProcess) { Append-UiLog "Kein Runner aktiv."; return }
    try {
        cmd /c ("taskkill /T /F /PID " + $script:RunnerProcess.Id + " >nul 2>&1")
        Append-UiLog "Runner-Prozessbaum gestoppt."
        Remove-ControlledProcessPath $script:RunnerPidPath
        $script:RunnerPidPath = $null
        $script:RunnerProcess = $null
    } catch { Append-UiLog "Stoppen fehlgeschlagen: $($_.Exception.Message)" }
    Update-Dashboard
})

$script:Controls.GatesButton.Add_Click({
    $snapshot = $script:LastSnapshot
    if ($null -eq $snapshot -or -not $snapshot.Installed) { Append-UiLog "Gates nicht gefunden."; return }
    if ($null -ne $script:GateProcess) { Append-UiLog "Gates laufen bereits."; return }
    $gates = Join-Path $snapshot.LoopDir "gates.ps1"
    $args = '-NoProfile -ExecutionPolicy Bypass -File "' + $gates + '"'
    try {
        $script:GateProcess = Start-LoggedProcess "powershell" $args $snapshot.ProjectPath "gates"
        $script:GatePidPath = Get-ControlledProcessPath $snapshot "gates"
        Append-UiLog "Quality Gates gestartet."
    } catch { Append-UiLog "Gates konnten nicht gestartet werden: $($_.Exception.Message)" }
    Update-Dashboard
})

$script:Controls.ReportButton.Add_Click({
    $snapshot = $script:LastSnapshot
    if ($null -eq $snapshot -or -not $snapshot.Installed) { Append-UiLog "Report nicht möglich: loop/ fehlt."; return }
    $report = Join-Path $snapshot.LoopDir "report.ps1"
    if (-not [System.IO.File]::Exists($report)) { Append-UiLog "loop/report.ps1 fehlt."; return }
    try {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $report -ProjectDir $snapshot.ProjectPath 2>&1
        Append-UiLog (($out | Select-Object -Last 2) -join " ")
    } catch { Append-UiLog "Report fehlgeschlagen: $($_.Exception.Message)" }
    Update-Dashboard
})

$script:Controls.OpenReportButton.Add_Click({
    $snapshot = $script:LastSnapshot
    if ($null -eq $snapshot) { return }
    if ([System.IO.File]::Exists($snapshot.ReportPath)) { Start-Process $snapshot.ReportPath; Append-UiLog "Report geöffnet." } else { Append-UiLog "Noch kein report.html vorhanden — erst erzeugen." }
})

$script:Controls.OpenConfigButton.Add_Click({
    $snapshot = $script:LastSnapshot
    if ($null -eq $snapshot) { return }
    $config = Join-Path $snapshot.LoopDir "loop.config.json"
    if ([System.IO.File]::Exists($config)) { Start-Process notepad.exe $config; Append-UiLog "Konfiguration in Notepad geöffnet." } else { Append-UiLog "loop.config.json fehlt." }
})

$script:Controls.InstallButton.Add_Click({
    $project = Get-CurrentProjectPath
    if ([System.IO.Directory]::Exists((Join-Path $project "loop"))) { Append-UiLog "Installation übersprungen: loop/ existiert bereits."; return }
    $installer = Join-Path $script:ToolkitRoot "install.ps1"
    if (-not [System.IO.File]::Exists($installer)) { Append-UiLog "install.ps1 im Toolkit nicht gefunden."; return }
    Append-UiLog "Installation gestartet: $project"
    try {
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $installer -Target $project -Agent claude-code 2>&1
        if ($LASTEXITCODE -eq 0) {
            Append-UiLog "Installation abgeschlossen. Gates befüllen, Tasks schreiben, committen — dann einschalten."
        } else {
            $detail = (@($output) | Select-Object -Last 3) -join " "
            Append-UiLog "Installation fehlgeschlagen: $detail"
        }
    } catch { Append-UiLog "Installation fehlgeschlagen: $($_.Exception.Message)" }
    Update-Dashboard
})

$script:Controls.OptimizeButton.Add_Click({
    $snapshot = $script:LastSnapshot
    if ($null -eq $snapshot) { return }
    $repairs = @(Repair-SafeLoopState $snapshot)
    if ($repairs.Count -eq 0) { Append-UiLog "Selbstoptimierung: keine sicheren Reparaturen nötig; Empfehlungen wurden neu priorisiert." }
    else { foreach ($repair in $repairs) { Append-UiLog "Repariert: $repair" } }
    Update-Dashboard
})

$script:Controls.ProjectPathTextBox.Add_LostFocus({ Update-Dashboard })
$script:Controls.ProjectPathTextBox.Add_KeyDown({ if ($_.Key -eq [System.Windows.Input.Key]::Enter) { Update-Dashboard } })

$script:Window.Add_Loaded({
    if ([string]::IsNullOrWhiteSpace($ProjectDir)) {
        $demo = Join-Path $script:ToolkitRoot "demo-run"
        if ([System.IO.Directory]::Exists((Join-Path $demo "loop"))) { $script:Controls.ProjectPathTextBox.Text = $demo }
        else { $script:Controls.ProjectPathTextBox.Text = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath }
    } else {
        $script:Controls.ProjectPathTextBox.Text = $ProjectDir
    }
    try {
        if ($null -ne $script:Controls.ThemeText) { $script:Controls.ThemeText.Text = if ($script:Theme -eq "dark") { "Hell" } else { "Dunkel" } }
        Append-UiLog "Control Center bereit. Native WPF-UI, PowerShell $($PSVersionTable.PSVersion)."
        Update-Dashboard
    } catch {
        Write-UiError "Loaded" $_
        Append-UiLog "UI-Fehler: $($_.Exception.Message)"
    }
})

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(4)
$timer.Add_Tick({
    try {
        if ($script:Controls.AutoOptimizeCheckBox.IsChecked -and $null -ne $script:LastSnapshot -and $script:LastSnapshot.Enabled) {
            $null = @(Repair-SafeLoopState $script:LastSnapshot)
        }
        Update-Dashboard
    } catch {
        Write-UiError "Timer" $_
    }
})
$timer.Start()

if ($SelfTest) { exit 0 }
$null = $script:Window.ShowDialog()
