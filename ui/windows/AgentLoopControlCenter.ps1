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
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Agent Loop Control Center" Width="1280" Height="820" MinWidth="1080" MinHeight="720"
        WindowStartupLocation="CenterScreen" Background="#070B16" Foreground="#EDF2FF"
        FontFamily="Segoe UI" FontSize="14">
  <Window.Resources>
    <SolidColorBrush x:Key="PanelBrush" Color="#101827"/>
    <SolidColorBrush x:Key="CardBrush" Color="#151F33"/>
    <SolidColorBrush x:Key="CardBrush2" Color="#111A2D"/>
    <SolidColorBrush x:Key="StrokeBrush" Color="#263650"/>
    <SolidColorBrush x:Key="TextMutedBrush" Color="#91A1BA"/>
    <SolidColorBrush x:Key="AccentBrush" Color="#7C5CFF"/>
    <SolidColorBrush x:Key="Accent2Brush" Color="#00D4FF"/>
    <SolidColorBrush x:Key="GreenBrush" Color="#33D69F"/>
    <SolidColorBrush x:Key="RedBrush" Color="#FF5C7A"/>
    <SolidColorBrush x:Key="AmberBrush" Color="#FFC857"/>

    <StreamGeometry x:Key="IconLoop">M12 3a9 9 0 1 0 8.48 6h-2.06A7 7 0 1 1 12 5c1.93 0 3.68.78 4.95 2.05L14 10h7V3l-2.42 2.42A8.96 8.96 0 0 0 12 3Z</StreamGeometry>
    <StreamGeometry x:Key="IconPower">M13 3h-2v10h2V3Zm4.83 2.17-1.42 1.42A7 7 0 1 1 12 5c1.27 0 2.45.37 3.44 1l-1.45 1.45A5 5 0 1 0 17 12c0-1.02-.31-1.97-.84-2.76l1.45-1.45c.42.63.74 1.33.94 2.09A7 7 0 0 0 17.83 5.17Z</StreamGeometry>
    <StreamGeometry x:Key="IconPlay">M8 5v14l11-7L8 5Z</StreamGeometry>
    <StreamGeometry x:Key="IconStop">M6 6h12v12H6V6Z</StreamGeometry>
    <StreamGeometry x:Key="IconShield">M12 2 4 5v6c0 5.55 3.84 9.74 8 11 4.16-1.26 8-5.45 8-11V5l-8-3Zm-2 15-4-4 1.41-1.41L10 14.17l6.59-6.59L18 9l-8 8Z</StreamGeometry>
    <StreamGeometry x:Key="IconReport">M4 20V4h2v16H4Zm4 0v-6h2v6H8Zm4 0V8h2v12h-2Zm4 0v-4h2v4h-2Zm4 0V6h2v14h-2Z</StreamGeometry>
    <StreamGeometry x:Key="IconFolder">M10 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-8l-2-2Z</StreamGeometry>
    <StreamGeometry x:Key="IconGear">M19.14 12.94a7.07 7.07 0 0 0 0-1.88l2.03-1.58-2-3.46-2.39.96a7.04 7.04 0 0 0-1.62-.94L14.8 3.5h-4l-.36 2.54c-.58.23-1.12.54-1.62.94l-2.39-.96-2 3.46 2.03 1.58a7.07 7.07 0 0 0 0 1.88l-2.03 1.58 2 3.46 2.39-.96c.5.4 1.04.71 1.62.94l.36 2.54h4l.36-2.54c.58-.23 1.12-.54 1.62-.94l2.39.96 2-3.46-2.03-1.58ZM12.2 15.5a3.5 3.5 0 1 1 0-7 3.5 3.5 0 0 1 0 7Z</StreamGeometry>
    <StreamGeometry x:Key="IconTerminal">M4 4h16a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2Zm3.3 4.3L5.58 10l1.7 1.7-1.4 1.42L8.99 10 5.88 6.88l1.42 1.42ZM11 14h6v2h-6v-2Z</StreamGeometry>
    <StreamGeometry x:Key="IconInstall">M11 3h2v8h3l-4 5-4-5h3V3Zm-7 15h16v2H4v-2Z</StreamGeometry>
    <StreamGeometry x:Key="IconSpark">M12 2 9.4 8.6 3 11.2l6.4 2.6L12 20.4l2.6-6.6 6.4-2.6-6.4-2.6L12 2Zm7 12-1.3 3.3L14.4 18.6l3.3 1.3L19 23.2l1.3-3.3 3.3-1.3-3.3-1.3L19 14Z</StreamGeometry>

    <Style x:Key="CardStyle" TargetType="Border">
      <Setter Property="Background" Value="{StaticResource CardBrush}"/>
      <Setter Property="BorderBrush" Value="{StaticResource StrokeBrush}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="14"/>
      <Setter Property="Padding" Value="16"/>
      <Setter Property="Margin" Value="7"/>
      <Setter Property="Effect">
        <Setter.Value><DropShadowEffect Color="#000000" Opacity="0.28" BlurRadius="18" ShadowDepth="0"/></Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="ActionButtonStyle" TargetType="Button">
      <Setter Property="Height" Value="44"/>
      <Setter Property="Margin" Value="0 4"/>
      <Setter Property="Foreground" Value="#EDF2FF"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="border" Background="#1A2540" BorderBrush="#2D4163" BorderThickness="1" CornerRadius="11" Padding="12 0">
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Background" Value="#243354"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="border" Property="Background" Value="#31446F"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PrimaryButtonStyle" TargetType="Button" BasedOn="{StaticResource ActionButtonStyle}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="border" BorderThickness="0" CornerRadius="11" Padding="12 0">
              <Border.Background>
                <LinearGradientBrush StartPoint="0 0" EndPoint="1 1">
                  <GradientStop Color="#7C5CFF" Offset="0"/>
                  <GradientStop Color="#00B8D9" Offset="1"/>
                </LinearGradientBrush>
              </Border.Background>
              <ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Opacity" Value="0.86"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="278"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>

    <Border Grid.Column="0" Background="#0B1224" BorderBrush="#202C46" BorderThickness="0 0 1 0">
      <Grid Margin="18">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="2 2 0 22">
          <Border Width="50" Height="50" CornerRadius="16">
            <Border.Background>
              <LinearGradientBrush StartPoint="0 0" EndPoint="1 1">
                <GradientStop Color="#7C5CFF" Offset="0"/>
                <GradientStop Color="#00D4FF" Offset="1"/>
              </LinearGradientBrush>
            </Border.Background>
            <Path Data="{StaticResource IconLoop}" Fill="White" Width="28" Height="28" Stretch="Uniform"/>
          </Border>
          <StackPanel Margin="13 2 0 0">
            <TextBlock Text="Agent Loop" FontSize="22" FontWeight="Bold"/>
            <TextBlock Text="CONTROL CENTER" FontSize="10" Foreground="{StaticResource TextMutedBrush}"/>
          </StackPanel>
        </StackPanel>

        <StackPanel Grid.Row="1">
          <TextBlock Text="STEUERUNG" FontSize="10" Foreground="{StaticResource TextMutedBrush}" Margin="4 0 0 8"/>
          <Button x:Name="ToggleLoopButton" Style="{StaticResource ActionButtonStyle}">
            <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconPower}" Fill="#FFC857" Width="20" Height="20" Margin="0 0 12 0"/><TextBlock x:Name="ToggleLoopText" Text="Loop einschalten" VerticalAlignment="Center"/></StackPanel>
          </Button>
          <Button x:Name="RunButton" Style="{StaticResource PrimaryButtonStyle}">
            <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconPlay}" Fill="White" Width="19" Height="19" Margin="0 0 12 0"/><TextBlock Text="Autonomen Lauf starten" VerticalAlignment="Center"/></StackPanel>
          </Button>
          <Button x:Name="StopButton" Style="{StaticResource ActionButtonStyle}">
            <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconStop}" Fill="#FF5C7A" Width="18" Height="18" Margin="0 0 12 0"/><TextBlock Text="Lauf stoppen" VerticalAlignment="Center"/></StackPanel>
          </Button>
          <Button x:Name="GatesButton" Style="{StaticResource ActionButtonStyle}">
            <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconShield}" Fill="#33D69F" Width="20" Height="20" Margin="0 0 12 0"/><TextBlock Text="Quality Gates prüfen" VerticalAlignment="Center"/></StackPanel>
          </Button>
          <Button x:Name="ReportButton" Style="{StaticResource ActionButtonStyle}">
            <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconReport}" Fill="#00D4FF" Width="20" Height="20" Margin="0 0 12 0"/><TextBlock Text="Report erzeugen" VerticalAlignment="Center"/></StackPanel>
          </Button>
          <Button x:Name="OptimizeButton" Style="{StaticResource ActionButtonStyle}">
            <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconSpark}" Fill="#B99CFF" Width="21" Height="21" Margin="0 0 12 0"/><TextBlock Text="Selbstoptimierung" VerticalAlignment="Center"/></StackPanel>
          </Button>
          <Button x:Name="InstallButton" Style="{StaticResource ActionButtonStyle}">
            <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconInstall}" Fill="#7C5CFF" Width="20" Height="20" Margin="0 0 12 0"/><TextBlock Text="Loop installieren" VerticalAlignment="Center"/></StackPanel>
          </Button>
        </StackPanel>

        <StackPanel Grid.Row="2"/>

        <StackPanel Grid.Row="3">
          <Separator Background="#263650" Margin="0 10"/>
          <CheckBox x:Name="AutoOptimizeCheckBox" Content="Autopilot: sichere Reparaturen" IsChecked="True" Foreground="#C6D2EA" Margin="4 8"/>
          <TextBlock Text="Der Autopilot lernt aus wiederkehrenden Zuständen, priorisiert Empfehlungen und repariert nur nicht-destruktive Infrastruktur." TextWrapping="Wrap" Foreground="{StaticResource TextMutedBrush}" FontSize="12" Margin="4 2 0 0"/>
        </StackPanel>
      </Grid>
    </Border>

    <ScrollViewer Grid.Column="1" VerticalScrollBarVisibility="Auto">
      <Grid Margin="18 14">
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>

        <Border Grid.Row="0" Style="{StaticResource CardStyle}" Padding="20">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <StackPanel>
              <TextBlock Text="MISSION CONTROL" FontSize="10" Foreground="#00D4FF"/>
              <TextBlock Text="Autonome Qualitätsschleife für Windows" FontSize="27" FontWeight="Bold" Margin="0 3"/>
              <TextBlock Text="Projekt auswählen, Loop einschalten, Gates und Verifier beobachten — Eskalationen bleiben sichtbar, statt im Terminal zu verschwinden." Foreground="{StaticResource TextMutedBrush}" TextWrapping="Wrap"/>
            </StackPanel>
            <Grid Grid.Column="1" VerticalAlignment="Center">
              <Ellipse x:Name="StatusDot" Width="18" Height="18" Fill="#91A1BA"/>
              <Ellipse Width="38" Height="38" Fill="#00D4FF" Opacity="0.06"/>
            </Grid>
          </Grid>
        </Border>

        <Border Grid.Row="1" Style="{StaticResource CardStyle}">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBox x:Name="ProjectPathTextBox" Height="42" VerticalContentAlignment="Center" Padding="12 0" Background="#0D1527" BorderBrush="#2A3B5B" Foreground="#EDF2FF" CaretBrush="#00D4FF"/>
            <Button x:Name="BrowseButton" Grid.Column="1" Style="{StaticResource ActionButtonStyle}" Width="132" Margin="10 0 0 0">
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Center"><Path Data="{StaticResource IconFolder}" Fill="#FFC857" Width="18" Height="18" Margin="0 0 8 0"/><TextBlock Text="Projekt"/></StackPanel>
            </Button>
            <Button x:Name="OpenConfigButton" Grid.Column="2" Style="{StaticResource ActionButtonStyle}" Width="126" Margin="10 0 0 0">
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Center"><Path Data="{StaticResource IconGear}" Fill="#91A1BA" Width="18" Height="18" Margin="0 0 8 0"/><TextBlock Text="Config"/></StackPanel>
            </Button>
            <Button x:Name="OpenReportButton" Grid.Column="3" Style="{StaticResource ActionButtonStyle}" Width="128" Margin="10 0 0 0">
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Center"><Path Data="{StaticResource IconReport}" Fill="#00D4FF" Width="18" Height="18" Margin="0 0 8 0"/><TextBlock Text="Öffnen"/></StackPanel>
            </Button>
          </Grid>
        </Border>

        <Grid Grid.Row="2" Margin="-7 0">
          <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
          <Border Grid.Column="0" Style="{StaticResource CardStyle}">
            <StackPanel><TextBlock Text="STATUS" Foreground="{StaticResource TextMutedBrush}" FontSize="11"/><TextBlock x:Name="StatusText" Text="Unbekannt" FontSize="23" FontWeight="Bold" Margin="0 5 0 0"/><TextBlock x:Name="RunnerStateText" Text="kein Lauf aktiv" Foreground="{StaticResource TextMutedBrush}"/></StackPanel>
          </Border>
          <Border Grid.Column="1" Style="{StaticResource CardStyle}">
            <StackPanel><TextBlock Text="BACKLOG" Foreground="{StaticResource TextMutedBrush}" FontSize="11"/><TextBlock x:Name="OpenCountText" Text="0" FontSize="23" FontWeight="Bold" Margin="0 5 0 0"/><TextBlock Text="offene Tasks" Foreground="{StaticResource TextMutedBrush}"/></StackPanel>
          </Border>
          <Border Grid.Column="2" Style="{StaticResource CardStyle}">
            <StackPanel><TextBlock Text="VERIFIZIERT" Foreground="{StaticResource TextMutedBrush}" FontSize="11"/><TextBlock x:Name="DoneCountText" Text="0" FontSize="23" FontWeight="Bold" Margin="0 5 0 0"/><TextBlock Text="nach Gates + Verifier" Foreground="{StaticResource TextMutedBrush}"/></StackPanel>
          </Border>
          <Border Grid.Column="3" Style="{StaticResource CardStyle}">
            <StackPanel><TextBlock Text="ESKALATIONEN" Foreground="{StaticResource TextMutedBrush}" FontSize="11"/><TextBlock x:Name="EscalationCountText" Text="0" FontSize="23" FontWeight="Bold" Margin="0 5 0 0"/><TextBlock Text="menschliche Entscheidung" Foreground="{StaticResource TextMutedBrush}"/></StackPanel>
          </Border>
        </Grid>

        <Grid Grid.Row="3" Margin="-7 0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="1.25*"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions>
          <Border Grid.Column="0" Style="{StaticResource CardStyle}" MinHeight="250">
            <StackPanel>
              <Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <TextBlock Text="Task-Orchestrierung" FontSize="18" FontWeight="SemiBold"/>
                <TextBlock x:Name="AgentText" Text="Agent: —" Foreground="{StaticResource TextMutedBrush}" HorizontalAlignment="Right"/>
              </Grid>
              <TextBlock x:Name="CurrentTaskText" Text="Aktuell: —" Foreground="#00D4FF" Margin="0 7 0 10" TextWrapping="Wrap"/>
              <StackPanel x:Name="TasksPanel"/>
            </StackPanel>
          </Border>
          <Border Grid.Column="1" Style="{StaticResource CardStyle}" MinHeight="250">
            <StackPanel>
              <TextBlock Text="Autonome Optimierung" FontSize="18" FontWeight="SemiBold"/>
              <TextBlock Text="Heuristiken aus Gates, Verifier, Git-Zustand und Lessons" Foreground="{StaticResource TextMutedBrush}" Margin="0 4 0 10"/>
              <StackPanel x:Name="RecommendationsPanel"/>
              <Separator Background="#263650" Margin="0 12"/>
              <TextBlock Text="Eskalationen" FontSize="15" FontWeight="SemiBold"/>
              <StackPanel x:Name="EscalationsPanel" Margin="0 6 0 0"/>
            </StackPanel>
          </Border>
        </Grid>

        <Border Grid.Row="4" Style="{StaticResource CardStyle}" MinHeight="210">
          <Grid>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
            <Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconTerminal}" Fill="#00D4FF" Width="20" Height="20" Margin="0 0 9 0"/><TextBlock Text="Live Operations" FontSize="18" FontWeight="SemiBold" VerticalAlignment="Center"/></StackPanel>
              <TextBlock x:Name="LastRefreshText" Text="" Foreground="{StaticResource TextMutedBrush}" HorizontalAlignment="Right"/>
            </Grid>
            <TextBox x:Name="LogTextBox" Grid.Row="1" Margin="0 12 0 0" Background="#070C17" BorderBrush="#263650" Foreground="#BFD0EA" FontFamily="Consolas" FontSize="12" IsReadOnly="True" VerticalScrollBarVisibility="Auto" TextWrapping="Wrap" AcceptsReturn="True"/>
          </Grid>
        </Border>
      </Grid>
    </ScrollViewer>
  </Grid>
</Window>
'@

function Test-ControlCenterXaml {
    try {
        $null = [System.Windows.Markup.XamlReader]::Parse($ControlCenterXaml)
        return @{ Ok = $true; Error = "" }
    } catch {
        return @{ Ok = $false; Error = $_.Exception.Message }
    }
}

if ($SelfTest) {
    $xamlResult = Test-ControlCenterXaml
    if (-not $xamlResult.Ok) { Write-Output "FAIL XAML: $($xamlResult.Error)"; exit 1 }
    $probeWindow = [System.Windows.Markup.XamlReader]::Parse($ControlCenterXaml)
    foreach ($required in @("ToggleLoopButton", "RunButton", "StopButton", "GatesButton", "ReportButton", "OptimizeButton", "InstallButton", "ProjectPathTextBox", "TasksPanel", "RecommendationsPanel", "LogTextBox")) {
        if ($null -eq $probeWindow.FindName($required)) { Write-Output "FAIL Control fehlt: $required"; exit 1 }
    }
    $sample = Join-Path $env:TEMP "agent-loop-ui-selftest.md"
    Write-Utf8File $sample "## T-001: Beispiel [status: open] [critical: no]`n`n**Ziel:** Test`n"
    $parsed = @(Get-LoopTasks $sample)
    Remove-Item -LiteralPath $sample -Force -ErrorAction SilentlyContinue
    if ($parsed.Count -ne 1 -or $parsed[0].Id -ne "T-001" -or $parsed[0].Status -ne "open") { Write-Output "FAIL Parser"; exit 1 }
    Write-Output "OK: Control Center XAML und Parser"
    exit 0
}

$script:Window = [System.Windows.Markup.XamlReader]::Parse($ControlCenterXaml)
$script:Controls = @{}
foreach ($name in @(
    "ToggleLoopButton", "ToggleLoopText", "RunButton", "StopButton", "GatesButton", "ReportButton", "OptimizeButton", "InstallButton",
    "AutoOptimizeCheckBox", "StatusDot", "ProjectPathTextBox", "BrowseButton", "OpenConfigButton", "OpenReportButton",
    "StatusText", "RunnerStateText", "OpenCountText", "DoneCountText", "EscalationCountText", "AgentText",
    "CurrentTaskText", "TasksPanel", "RecommendationsPanel", "EscalationsPanel", "LogTextBox", "LastRefreshText"
)) { $script:Controls[$name] = $script:Window.FindName($name) }

$script:RunnerProcess = $null
$script:GateProcess = $null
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

function New-StatePanelText([string]$Title, [string]$Detail, [string]$Color) {
    $border = New-Object System.Windows.Controls.Border
    $border.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#111A2D")
    $border.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($Color)
    $border.BorderThickness = [System.Windows.Thickness]::new(2, 0, 0, 0)
    $border.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $border.Margin = [System.Windows.Thickness]::new(0, 0, 0, 7)
    $border.Padding = [System.Windows.Thickness]::new(10, 7, 10, 7)
    $panel = New-Object System.Windows.Controls.StackPanel
    $titleBlock = New-Object System.Windows.Controls.TextBlock
    $titleBlock.Text = $Title
    $titleBlock.Foreground = [System.Windows.Media.Brushes]::White
    $titleBlock.FontWeight = [System.Windows.FontWeights]::SemiBold
    $titleBlock.TextWrapping = [System.Windows.TextWrapping]::Wrap
    $detailBlock = New-Object System.Windows.Controls.TextBlock
    $detailBlock.Text = $Detail
    $detailBlock.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#91A1BA")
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
        $stream = [System.IO.File]::OpenRead($Path)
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

function Get-UiProcessExitText($Process) {
    try { $Process.Refresh(); if ($Process.HasExited) { return " mit Exit-Code $($Process.ExitCode)" } } catch { }
    return ""
}

function Update-ProcessState {
    if ($null -ne $script:RunnerProcess -and -not (Test-UiProcessRunning $script:RunnerProcess)) {
        Append-UiLog ("Runner beendet" + (Get-UiProcessExitText $script:RunnerProcess) + ".")
        $script:RunnerProcess = $null
    }
    if ($null -ne $script:GateProcess -and -not (Test-UiProcessRunning $script:GateProcess)) {
        Append-UiLog ("Gates beendet" + (Get-UiProcessExitText $script:GateProcess) + ".")
        $script:GateProcess = $null
    }
}

function Update-Dashboard {
    Update-ProcessState
    $project = Get-CurrentProjectPath
    $snapshot = Get-LoopSnapshot $project
    $script:LastSnapshot = $snapshot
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
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#91A1BA")
    } elseif ($snapshot.Enabled) {
        $script:Controls.StatusText.Text = "Loop aktiv"
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#33D69F")
    } else {
        $script:Controls.StatusText.Text = "Loop aus"
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FFC857")
    }
    $script:Controls.ToggleLoopText.Text = if ($snapshot.Enabled) { "Loop ausschalten" } else { "Loop einschalten" }
    $script:Controls.RunnerStateText.Text = if ($null -ne $script:RunnerProcess) { "Runner läuft (PID $($script:RunnerProcess.Id))" } elseif ($null -ne $script:GateProcess) { "Gates laufen" } else { "kein Lauf aktiv" }
    $script:Controls.OpenCountText.Text = [string]($snapshot.OpenCount + $snapshot.InProgressCount)
    $script:Controls.DoneCountText.Text = [string]$snapshot.DoneCount
    $script:Controls.EscalationCountText.Text = [string]@($snapshot.Escalations).Count
    $script:Controls.AgentText.Text = "Worker: $($snapshot.Agent) · Verifier: $($snapshot.Verifier)"
    $script:Controls.CurrentTaskText.Text = "Aktuell: $($snapshot.CurrentTask)"
    $script:Controls.LastRefreshText.Text = "aktualisiert " + (Get-Date).ToString("HH:mm:ss")

    $script:Controls.TasksPanel.Children.Clear()
    if (-not $snapshot.Installed) {
        $script:Controls.TasksPanel.Children.Add((New-StatePanelText "Kein Loop gefunden" "Wähle ein Projekt mit installiertem loop/ oder installiere Agent Loop zuerst." "#91A1BA")) | Out-Null
    } elseif (@($snapshot.Tasks).Count -eq 0) {
        $script:Controls.TasksPanel.Children.Add((New-StatePanelText "Backlog leer" "Trage Tasks in loop/tasks/todo.md ein." "#91A1BA")) | Out-Null
    } else {
        foreach ($task in @($snapshot.Tasks | Select-Object -First 8)) {
            $color = switch ($task.Status) {
                "done" { "#33D69F" }
                "in-progress" { "#00D4FF" }
                "escalated" { "#FF5C7A" }
                default { "#91A1BA" }
            }
            $critical = if ($task.Critical) { " · critical" } else { "" }
            $script:Controls.TasksPanel.Children.Add((New-StatePanelText "$($task.Id) — $($task.Title)" "Status: $($task.Status)$critical" ([string](@($color)[0])))) | Out-Null
        }
    }

    $script:Controls.RecommendationsPanel.Children.Clear()
    foreach ($item in @($recommendations | Select-Object -First 5)) {
        $color = switch ($item.Severity) { 3 { "#FF5C7A" } 2 { "#FFC857" } 1 { "#00D4FF" } default { "#33D69F" } }
        $learned = ""
        if ($frequency.ContainsKey($item.Key) -and $frequency[$item.Key] -gt 3) { $learned = " · wiederkehrend ($($frequency[$item.Key])×)" }
        $script:Controls.RecommendationsPanel.Children.Add((New-StatePanelText $item.Text $learned ([string](@($color)[0])))) | Out-Null
    }

    $script:Controls.EscalationsPanel.Children.Clear()
    if (@($snapshot.Escalations).Count -eq 0) {
        $script:Controls.EscalationsPanel.Children.Add((New-StatePanelText "Keine Eskalationen" "Der Loop bleibt autonom." "#33D69F")) | Out-Null
    } else {
        foreach ($esc in @($snapshot.Escalations | Select-Object -Last 4)) {
            $script:Controls.EscalationsPanel.Children.Add((New-StatePanelText "$($esc.Id) eskaliert" "$($esc.Date) · Quelle: $($esc.Source)" "#FF5C7A")) | Out-Null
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
    return [System.Diagnostics.Process]::Start($psi)
}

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
    $args = '-NoProfile -ExecutionPolicy Bypass -File "' + $runner + '" -ProjectDir "' + $snapshot.ProjectPath + '"'
    try {
        $script:RunnerProcess = Start-LoggedProcess "powershell" $args $snapshot.ProjectPath "runner"
        Append-UiLog "Autonomer Lauf gestartet (PID $($script:RunnerProcess.Id))."
    } catch { Append-UiLog "Runner konnte nicht gestartet werden: $($_.Exception.Message)" }
    Update-Dashboard
})

$script:Controls.StopButton.Add_Click({
    if ($null -eq $script:RunnerProcess) { Append-UiLog "Kein Runner aktiv."; return }
    try {
        cmd /c ("taskkill /T /F /PID " + $script:RunnerProcess.Id + " >nul 2>&1")
        Append-UiLog "Runner-Prozessbaum gestoppt."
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
        if ($script:Controls.AutoOptimizeCheckBox.IsChecked -and $null -ne $script:LastSnapshot) {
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
