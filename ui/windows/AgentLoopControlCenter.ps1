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
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Agent Loop Control Center" Width="1320" Height="850" MinWidth="1120" MinHeight="740"
        WindowStartupLocation="CenterScreen" Background="#F5F5F7" Foreground="#1D1D1F" FontFamily="Segoe UI" FontSize="14">
  <Window.Resources>
    <SolidColorBrush x:Key="InkBrush" Color="#1D1D1F"/><SolidColorBrush x:Key="MutedBrush" Color="#6E6E73"/><SolidColorBrush x:Key="CardBrush" Color="#FFFFFF"/><SolidColorBrush x:Key="StrokeBrush" Color="#E4E4E8"/><SolidColorBrush x:Key="BlueBrush" Color="#0A84FF"/><SolidColorBrush x:Key="GreenBrush" Color="#30D158"/><SolidColorBrush x:Key="OrangeBrush" Color="#FF9F0A"/><SolidColorBrush x:Key="RedBrush" Color="#FF453A"/><SolidColorBrush x:Key="PurpleBrush" Color="#BF5AF2"/>
    <!-- Eigenes Markenzeichen: zwei verschlungene Loop-Knoten, bewusst kein Standard-Icon. -->
    <StreamGeometry x:Key="IconBrandLoop">M7 4.2C3.8 4.2 1.2 6.8 1.2 10s2.6 5.8 5.8 5.8c2.1 0 4-1.1 5.1-2.8l-2-1.2c-.7 1-1.8 1.6-3.1 1.6-2 0-3.6-1.6-3.6-3.6S5 6.6 7 6.6c1.2 0 2.3.6 3 1.6l2-1.2C10.9 5.3 9.1 4.2 7 4.2Zm10 0c-2.1 0-4 1.1-5.1 2.8l2 1.2c.7-1 1.8-1.6 3.1-1.6 2 0 3.6 1.6 3.6 3.6s-1.6 3.6-3.6 3.6c-1.2 0-2.3-.6-3-1.6l-2 1.2c1.1 1.7 2.9 2.8 5 2.8 3.2 0 5.8-2.6 5.8-5.8s-2.6-5.8-5.8-5.8Z</StreamGeometry>
    <StreamGeometry x:Key="IconPower">M12 2.8c.9 0 1.6.7 1.6 1.6v6.4a1.6 1.6 0 1 1-3.2 0V4.4c0-.9.7-1.6 1.6-1.6Zm5.2 3.1c.7.6.8 1.7.2 2.4l-.6.7c1 .9 1.6 2.2 1.6 3.6 0 2.9-2.3 5.2-5.2 5.2h-2.4c-2.9 0-5.2-2.3-5.2-5.2 0-1.4.6-2.7 1.6-3.6l-.6-.7a1.8 1.8 0 0 1 2.6-2.4l3 2.8c.4.4 1.2.4 1.6 0l3-2.8Z</StreamGeometry>
    <StreamGeometry x:Key="IconPlay">M8.2 4.6c0-1.1 1.2-1.8 2.2-1.2l9 5.4c1 .6 1 2 0 2.6l-9 5.4c-1 .6-2.2-.1-2.2-1.2V4.6Z</StreamGeometry>
    <StreamGeometry x:Key="IconStop">M8.1 5h7.8c1.7 0 3.1 1.4 3.1 3.1v7.8c0 1.7-1.4 3.1-3.1 3.1H8.1A3.1 3.1 0 0 1 5 15.9V8.1C5 6.4 6.4 5 8.1 5Z</StreamGeometry>
    <StreamGeometry x:Key="IconShield">M12 2.2c2.2 1.4 4.5 2.1 7 2.1.8 0 1.5.7 1.5 1.5v5.1c0 4.9-3.3 8.4-8.1 10.4a1.7 1.7 0 0 1-1.2 0C6.7 19.3 3.4 15.8 3.4 10.9V5.8c0-.8.7-1.5 1.5-1.5 2.5 0 4.9-.7 7.1-2.1Zm4.3 6.5a1.4 1.4 0 0 0-2-2l-3.1 3.2-1.1-1.1a1.4 1.4 0 1 0-2 2l2.1 2.1c.6.6 1.5.6 2 0l4.1-4.2Z</StreamGeometry>
    <StreamGeometry x:Key="IconReport">M4 18.5c0-.8.7-1.5 1.5-1.5S7 17.7 7 18.5v2h-3v-2Zm6 0c0-.8.7-1.5 1.5-1.5s1.5.7 1.5 1.5v2h-3v-2Zm6 0c0-.8.7-1.5 1.5-1.5s1.5.7 1.5 1.5v2h-3v-2ZM3.5 13.6c-.8.8-.8 2 0 2.8.8.8 2 .8 2.8 0l3.4-3.4 2.1 2.1c.8.8 2 .8 2.8 0l5.9-5.9c.8-.8.8-2 0-2.8-.8-.8-2-.8-2.8 0l-4.5 4.5-2.1-2.1c-.8-.8-2-.8-2.8 0l-4.8 4.8Z</StreamGeometry>
    <StreamGeometry x:Key="IconFolder">M3.5 5.5c0-1.4 1.1-2.5 2.5-2.5h3.2c.7 0 1.3.3 1.8.8l1.4 1.4H18c1.4 0 2.5 1.1 2.5 2.5v8.8c0 1.4-1.1 2.5-2.5 2.5H6c-1.4 0-2.5-1.1-2.5-2.5V5.5Z</StreamGeometry>
    <StreamGeometry x:Key="IconTune">M5 7.4h5.2a2.9 2.9 0 0 1 5.6 0H19a1.2 1.2 0 1 1 0 2.4h-3.2a2.9 2.9 0 0 1-5.6 0H5a1.2 1.2 0 1 1 0-2.4Zm0 6.8h3.2a2.9 2.9 0 0 1 5.6 0H19a1.2 1.2 0 1 1 0 2.4h-5.2a2.9 2.9 0 0 1-5.6 0H5a1.2 1.2 0 1 1 0-2.4Z</StreamGeometry>
    <StreamGeometry x:Key="IconTerminal">M4.5 5.2c0-1.2 1-2.2 2.2-2.2h10.6c1.2 0 2.2 1 2.2 2.2v13.6c0 1.2-1 2.2-2.2 2.2H6.7c-1.2 0-2.2-1-2.2-2.2V5.2Zm3.2 3.3a1.2 1.2 0 0 0 0 1.7l2 2-2 2a1.2 1.2 0 1 0 1.7 1.7l2.8-2.8c.5-.5.5-1.2 0-1.7l-2.8-2.8a1.2 1.2 0 0 0-1.7-.1Zm6 7.2c0 .7.5 1.2 1.2 1.2h3.6a1.2 1.2 0 1 0 0-2.4h-3.6c-.7 0-1.2.5-1.2 1.2Z</StreamGeometry>
    <StreamGeometry x:Key="IconInstall">M12 3c.9 0 1.6.7 1.6 1.6v6.7l2.1-2.1a1.6 1.6 0 1 1 2.3 2.3l-4.8 4.8c-.6.6-1.7.6-2.3 0l-4.8-4.8a1.6 1.6 0 1 1 2.3-2.3l2 2.1V4.6c0-.9.8-1.6 1.6-1.6ZM5 17h14c.9 0 1.6.7 1.6 1.6v1.8c0 .9-.7 1.6-1.6 1.6H5a1.6 1.6 0 0 1-1.6-1.6v-1.8c0-.9.7-1.6 1.6-1.6Z</StreamGeometry>
    <StreamGeometry x:Key="IconSpark">M11 2.5c.8 0 1.4.5 1.6 1.2l1.2 3.9c.2.6.7 1.1 1.3 1.3l3.9 1.2c1.4.5 1.4 2.5 0 3l-3.9 1.2c-.6.2-1.1.7-1.3 1.3l-1.2 3.9c-.5 1.4-2.4 1.4-2.9 0l-1.2-3.9c-.2-.6-.7-1.1-1.3-1.3l-3.9-1.2c-1.4-.5-1.4-2.5 0-3l3.9-1.2c.6-.2 1.1-.7 1.3-1.3l1.2-3.9c.2-.7.9-1.2 1.3-1.2Zm8 12.8c.6 0 1.1.4 1.2 1l.5 1.6 1.6.5c1.2.4 1.2 2.1 0 2.5l-1.6.5-.5 1.6c-.4 1.2-2 1.2-2.4 0l-.5-1.6-1.6-.5c-1.2-.4-1.2-2.1 0-2.5l1.6-.5.5-1.6c.1-.6.6-1 1.2-1Z</StreamGeometry>
    <Style x:Key="CardStyle" TargetType="Border"><Setter Property="Background" Value="{StaticResource CardBrush}"/><Setter Property="BorderBrush" Value="{StaticResource StrokeBrush}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="24"/><Setter Property="Padding" Value="20"/><Setter Property="Margin" Value="8"/><Setter Property="Effect"><Setter.Value><DropShadowEffect Color="#7A7A80" Opacity="0.12" BlurRadius="24" ShadowDepth="2"/></Setter.Value></Setter></Style>
    <Style x:Key="IconTileStyle" TargetType="Border"><Setter Property="Width" Value="32"/><Setter Property="Height" Value="32"/><Setter Property="CornerRadius" Value="10"/><Setter Property="Margin" Value="0 0 11 0"/></Style>
    <Style x:Key="NavButtonStyle" TargetType="Button"><Setter Property="Height" Value="48"/><Setter Property="Margin" Value="0 3"/><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border x:Name="border" Background="Transparent" CornerRadius="16" Padding="11 0"><ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/></Border><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Background" Value="#F2F2F7"/></Trigger><Trigger Property="IsPressed" Value="True"><Setter TargetName="border" Property="Background" Value="#E8E8ED"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="PrimaryNavButtonStyle" TargetType="Button" BasedOn="{StaticResource NavButtonStyle}"><Setter Property="Foreground" Value="White"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border x:Name="border" CornerRadius="16" Padding="11 0"><Border.Background><LinearGradientBrush StartPoint="0 0" EndPoint="1 1"><GradientStop Color="#0A84FF" Offset="0"/><GradientStop Color="#5E5CE6" Offset="0.62"/><GradientStop Color="#BF5AF2" Offset="1"/></LinearGradientBrush></Border.Background><ContentPresenter HorizontalAlignment="Left" VerticalAlignment="Center"/></Border><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Opacity" Value="0.88"/></Trigger><Trigger Property="IsPressed" Value="True"><Setter TargetName="border" Property="Opacity" Value="0.74"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="PillButtonStyle" TargetType="Button"><Setter Property="Height" Value="42"/><Setter Property="MinWidth" Value="106"/><Setter Property="Margin" Value="8 0 0 0"/><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><Border x:Name="border" Background="#FFFFFF" BorderBrush="#D8D8DE" BorderThickness="1" CornerRadius="21" Padding="13 0"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="border" Property="Background" Value="#F2F2F7"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="InputTextBoxStyle" TargetType="TextBox"><Setter Property="Height" Value="44"/><Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="CaretBrush" Value="{StaticResource BlueBrush}"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox"><Border x:Name="border" Background="#FFFFFF" BorderBrush="#D8D8DE" BorderThickness="1" CornerRadius="15" Padding="14 0"><ScrollViewer x:Name="PART_ContentHost"/></Border><ControlTemplate.Triggers><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="border" Property="BorderBrush" Value="{StaticResource BlueBrush}"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
    <Style x:Key="SwitchCheckBoxStyle" TargetType="CheckBox"><Setter Property="Foreground" Value="{StaticResource InkBrush}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox"><StackPanel Orientation="Horizontal"><Border x:Name="track" Width="46" Height="28" CornerRadius="14" Background="#D1D1D6"><Ellipse x:Name="thumb" Width="24" Height="24" Fill="White" HorizontalAlignment="Left" Margin="2 0" VerticalAlignment="Center"><Ellipse.Effect><DropShadowEffect Color="#000000" Opacity="0.18" BlurRadius="5" ShadowDepth="1"/></Ellipse.Effect></Ellipse></Border><ContentPresenter Margin="10 0 0 0" VerticalAlignment="Center"/></StackPanel><ControlTemplate.Triggers><Trigger Property="IsChecked" Value="True"><Setter TargetName="track" Property="Background" Value="{StaticResource GreenBrush}"/><Setter TargetName="thumb" Property="HorizontalAlignment" Value="Right"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter></Style>
  </Window.Resources>
  <Grid Margin="14"><Grid.ColumnDefinitions><ColumnDefinition Width="292"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
    <Border Grid.Column="0" Background="#FFFFFF" BorderBrush="{StaticResource StrokeBrush}" BorderThickness="1" CornerRadius="28" Margin="0 0 8 0"><Border.Effect><DropShadowEffect Color="#7A7A80" Opacity="0.11" BlurRadius="28" ShadowDepth="2"/></Border.Effect><Grid Margin="20"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="2 2 0 26"><Border Width="56" Height="56" CornerRadius="18"><Border.Background><LinearGradientBrush StartPoint="0 0" EndPoint="1 1"><GradientStop Color="#0A84FF" Offset="0"/><GradientStop Color="#5E5CE6" Offset="0.55"/><GradientStop Color="#FF375F" Offset="1"/></LinearGradientBrush></Border.Background><Border.Effect><DropShadowEffect Color="#0A84FF" Opacity="0.22" BlurRadius="16" ShadowDepth="0"/></Border.Effect><Path Data="{StaticResource IconBrandLoop}" Fill="White" Width="35" Height="35" Stretch="Uniform" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><StackPanel Margin="14 3 0 0"><TextBlock Text="Agent Loop" FontSize="23" FontWeight="Bold"/><TextBlock Text="CONTROL STUDIO" FontSize="10" FontWeight="SemiBold" Foreground="{StaticResource BlueBrush}"/></StackPanel></StackPanel>
      <StackPanel Grid.Row="1"><TextBlock Text="Steuerung" FontSize="12" FontWeight="SemiBold" Foreground="{StaticResource MutedBrush}" Margin="5 0 0 8"/>
        <Button x:Name="ToggleLoopButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Horizontal"><Border Style="{StaticResource IconTileStyle}" Background="#FFF4DE"><Path Data="{StaticResource IconPower}" Fill="#FF9F0A" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock x:Name="ToggleLoopText" Text="Loop einschalten" VerticalAlignment="Center" FontWeight="SemiBold"/></StackPanel></Button>
        <Button x:Name="RunButton" Style="{StaticResource PrimaryNavButtonStyle}"><StackPanel Orientation="Horizontal"><Border Style="{StaticResource IconTileStyle}" Background="#33FFFFFF"><Path Data="{StaticResource IconPlay}" Fill="White" Width="17" Height="17" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Autonomen Lauf starten" VerticalAlignment="Center" FontWeight="SemiBold" Foreground="White"/></StackPanel></Button>
        <Button x:Name="StopButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Horizontal"><Border Style="{StaticResource IconTileStyle}" Background="#FFECEA"><Path Data="{StaticResource IconStop}" Fill="#FF453A" Width="17" Height="17" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Lauf stoppen" VerticalAlignment="Center" FontWeight="SemiBold"/></StackPanel></Button>
        <Button x:Name="GatesButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Horizontal"><Border Style="{StaticResource IconTileStyle}" Background="#E3F8EB"><Path Data="{StaticResource IconShield}" Fill="#30A64A" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Quality Gates prüfen" VerticalAlignment="Center" FontWeight="SemiBold"/></StackPanel></Button>
        <Button x:Name="ReportButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Horizontal"><Border Style="{StaticResource IconTileStyle}" Background="#E8F1FF"><Path Data="{StaticResource IconReport}" Fill="#0A84FF" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Report erzeugen" VerticalAlignment="Center" FontWeight="SemiBold"/></StackPanel></Button>
        <Button x:Name="OptimizeButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Horizontal"><Border Style="{StaticResource IconTileStyle}" Background="#F4E9FF"><Path Data="{StaticResource IconSpark}" Fill="#BF5AF2" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Selbstoptimierung" VerticalAlignment="Center" FontWeight="SemiBold"/></StackPanel></Button>
        <Button x:Name="InstallButton" Style="{StaticResource NavButtonStyle}"><StackPanel Orientation="Horizontal"><Border Style="{StaticResource IconTileStyle}" Background="#FFE9EF"><Path Data="{StaticResource IconInstall}" Fill="#FF375F" Width="18" Height="18" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border><TextBlock Text="Loop installieren" VerticalAlignment="Center" FontWeight="SemiBold"/></StackPanel></Button>
      </StackPanel><StackPanel Grid.Row="2"/>
      <Border Grid.Row="3" Background="#F5F5F7" CornerRadius="20" Padding="14"><StackPanel><CheckBox x:Name="AutoOptimizeCheckBox" Content="Autopilot" IsChecked="True" Style="{StaticResource SwitchCheckBoxStyle}" FontWeight="SemiBold"/><TextBlock Text="Lernt wiederkehrende Zustände und repariert nur sichere Infrastruktur." TextWrapping="Wrap" Foreground="{StaticResource MutedBrush}" FontSize="12" Margin="2 8 0 0"/></StackPanel></Border>
    </Grid></Border>
    <ScrollViewer Grid.Column="1" VerticalScrollBarVisibility="Auto"><Grid Margin="0 0 4 0"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
      <Border Grid.Row="0" Style="{StaticResource CardStyle}" Padding="24"><Border.Background><LinearGradientBrush StartPoint="0 0" EndPoint="1 1"><GradientStop Color="#FFFFFF" Offset="0"/><GradientStop Color="#F0F7FF" Offset="0.64"/><GradientStop Color="#FFF3F7" Offset="1"/></LinearGradientBrush></Border.Background><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><StackPanel><TextBlock Text="AGENT LOOP CONTROL STUDIO" FontSize="11" FontWeight="Bold" Foreground="{StaticResource BlueBrush}"/><TextBlock Text="Autonomie, sichtbar gemacht." FontSize="31" FontWeight="Bold" Margin="0 4 0 5"/><TextBlock Text="Ein ruhiges, präzises Cockpit für Gates, Verifier und Eskalationen — mit der Loop-Datei als einziger Wahrheit." Foreground="{StaticResource MutedBrush}" FontSize="15" TextWrapping="Wrap"/></StackPanel><Border Grid.Column="1" VerticalAlignment="Center" Background="#FFFFFF" CornerRadius="22" Padding="14 10" BorderBrush="{StaticResource StrokeBrush}" BorderThickness="1" Margin="20 0 0 0"><StackPanel Orientation="Horizontal"><Ellipse x:Name="StatusDot" Width="13" Height="13" Fill="#8E8E93" VerticalAlignment="Center"/><TextBlock Text="live" Foreground="{StaticResource MutedBrush}" FontSize="12" Margin="8 0 0 0" VerticalAlignment="Center"/></StackPanel></Border></Grid></Border>
      <Border Grid.Row="1" Style="{StaticResource CardStyle}" Padding="14"><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBox x:Name="ProjectPathTextBox" Style="{StaticResource InputTextBoxStyle}"/><Button x:Name="BrowseButton" Grid.Column="1" Style="{StaticResource PillButtonStyle}"><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconFolder}" Fill="#FF9F0A" Width="17" Height="17" Margin="0 0 8 0"/><TextBlock Text="Projekt"/></StackPanel></Button><Button x:Name="OpenConfigButton" Grid.Column="2" Style="{StaticResource PillButtonStyle}"><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconTune}" Fill="#6E6E73" Width="17" Height="17" Margin="0 0 8 0"/><TextBlock Text="Config"/></StackPanel></Button><Button x:Name="OpenReportButton" Grid.Column="3" Style="{StaticResource PillButtonStyle}"><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconReport}" Fill="#0A84FF" Width="17" Height="17" Margin="0 0 8 0"/><TextBlock Text="Report"/></StackPanel></Button></Grid></Border>
      <Grid Grid.Row="2" Margin="-8 0"><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions><Border Grid.Column="0" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Status" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="StatusText" Text="Unbekannt" FontSize="24" FontWeight="Bold" Margin="0 5 0 0"/><TextBlock x:Name="RunnerStateText" Text="kein Lauf aktiv" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border><Border Grid.Column="1" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Backlog" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="OpenCountText" Text="0" FontSize="24" FontWeight="Bold" Foreground="{StaticResource BlueBrush}" Margin="0 5 0 0"/><TextBlock Text="offene Tasks" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border><Border Grid.Column="2" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Verifiziert" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="DoneCountText" Text="0" FontSize="24" FontWeight="Bold" Foreground="#30A64A" Margin="0 5 0 0"/><TextBlock Text="nach Gates + Verifier" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border><Border Grid.Column="3" Style="{StaticResource CardStyle}"><StackPanel><TextBlock Text="Eskalationen" Foreground="{StaticResource MutedBrush}" FontSize="12" FontWeight="SemiBold"/><TextBlock x:Name="EscalationCountText" Text="0" FontSize="24" FontWeight="Bold" Foreground="{StaticResource RedBrush}" Margin="0 5 0 0"/><TextBlock Text="menschliche Entscheidung" Foreground="{StaticResource MutedBrush}"/></StackPanel></Border></Grid>
      <Grid Grid.Row="3" Margin="-8 0"><Grid.ColumnDefinitions><ColumnDefinition Width="1.25*"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions><Border Grid.Column="0" Style="{StaticResource CardStyle}" MinHeight="258"><StackPanel><Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBlock Text="Task-Orchestrierung" FontSize="19" FontWeight="Bold"/><TextBlock x:Name="AgentText" Text="Agent: —" Foreground="{StaticResource MutedBrush}" HorizontalAlignment="Right"/></Grid><TextBlock x:Name="CurrentTaskText" Text="Aktuell: —" Foreground="{StaticResource BlueBrush}" Margin="0 8 0 11" TextWrapping="Wrap" FontWeight="SemiBold"/><StackPanel x:Name="TasksPanel"/></StackPanel></Border><Border Grid.Column="1" Style="{StaticResource CardStyle}" MinHeight="258"><StackPanel><TextBlock Text="Autonome Optimierung" FontSize="19" FontWeight="Bold"/><TextBlock Text="Heuristiken aus Gates, Verifier, Git-Zustand und Lessons" Foreground="{StaticResource MutedBrush}" Margin="0 4 0 11"/><StackPanel x:Name="RecommendationsPanel"/><Separator Background="#ECECF0" Margin="0 13"/><TextBlock Text="Eskalationen" FontSize="16" FontWeight="Bold"/><StackPanel x:Name="EscalationsPanel" Margin="0 7 0 0"/></StackPanel></Border></Grid>
      <Border Grid.Row="4" Style="{StaticResource CardStyle}" MinHeight="218" Background="#1D1D1F" BorderThickness="0"><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><Grid><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><StackPanel Orientation="Horizontal"><Path Data="{StaticResource IconTerminal}" Fill="#30D158" Width="20" Height="20" Margin="0 0 9 0"/><TextBlock Text="Live Operations" FontSize="18" FontWeight="Bold" Foreground="#F5F5F7" VerticalAlignment="Center"/></StackPanel><TextBlock x:Name="LastRefreshText" Text="" Foreground="#8E8E93" HorizontalAlignment="Right"/></Grid><TextBox x:Name="LogTextBox" Grid.Row="1" Margin="0 13 0 0" Background="#101012" BorderBrush="#323236" Foreground="#D7FFD9" FontFamily="Consolas" FontSize="12" IsReadOnly="True" VerticalScrollBarVisibility="Auto" TextWrapping="Wrap" AcceptsReturn="True" Padding="10"/></Grid></Border>
    </Grid></ScrollViewer>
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
    $border.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F5F5F7")
    $border.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($Color)
    $border.BorderThickness = [System.Windows.Thickness]::new(2, 0, 0, 0)
    $border.CornerRadius = [System.Windows.CornerRadius]::new(8)
    $border.Margin = [System.Windows.Thickness]::new(0, 0, 0, 7)
    $border.Padding = [System.Windows.Thickness]::new(10, 7, 10, 7)
    $panel = New-Object System.Windows.Controls.StackPanel
    $titleBlock = New-Object System.Windows.Controls.TextBlock
    $titleBlock.Text = $Title
    $titleBlock.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#1D1D1F")
    $titleBlock.FontWeight = [System.Windows.FontWeights]::SemiBold
    $titleBlock.TextWrapping = [System.Windows.TextWrapping]::Wrap
    $detailBlock = New-Object System.Windows.Controls.TextBlock
    $detailBlock.Text = $Detail
    $detailBlock.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#6E6E73")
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
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#8E8E93")
    } elseif ($snapshot.Enabled) {
        $script:Controls.StatusText.Text = "Loop aktiv"
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#30D158")
    } else {
        $script:Controls.StatusText.Text = "Loop aus"
        $script:Controls.StatusDot.Fill = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#FF9F0A")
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
        $script:Controls.TasksPanel.Children.Add((New-StatePanelText "Kein Loop gefunden" "Wähle ein Projekt mit installiertem loop/ oder installiere Agent Loop zuerst." "#8E8E93")) | Out-Null
    } elseif (@($snapshot.Tasks).Count -eq 0) {
        $script:Controls.TasksPanel.Children.Add((New-StatePanelText "Backlog leer" "Trage Tasks in loop/tasks/todo.md ein." "#8E8E93")) | Out-Null
    } else {
        foreach ($task in @($snapshot.Tasks | Select-Object -First 8)) {
            $color = switch ($task.Status) {
                "done" { "#30D158" }
                "in-progress" { "#0A84FF" }
                "escalated" { "#FF453A" }
                default { "#8E8E93" }
            }
            $critical = if ($task.Critical) { " · critical" } else { "" }
            $script:Controls.TasksPanel.Children.Add((New-StatePanelText "$($task.Id) — $($task.Title)" "Status: $($task.Status)$critical" ([string](@($color)[0])))) | Out-Null
        }
    }

    $script:Controls.RecommendationsPanel.Children.Clear()
    foreach ($item in @($recommendations | Select-Object -First 5)) {
        $color = switch ($item.Severity) { 3 { "#FF453A" } 2 { "#FF9F0A" } 1 { "#0A84FF" } default { "#30D158" } }
        $learned = ""
        if ($frequency.ContainsKey($item.Key) -and $frequency[$item.Key] -gt 3) { $learned = " · wiederkehrend ($($frequency[$item.Key])×)" }
        $script:Controls.RecommendationsPanel.Children.Add((New-StatePanelText $item.Text $learned ([string](@($color)[0])))) | Out-Null
    }

    $script:Controls.EscalationsPanel.Children.Clear()
    if (@($snapshot.Escalations).Count -eq 0) {
        $script:Controls.EscalationsPanel.Children.Add((New-StatePanelText "Keine Eskalationen" "Der Loop bleibt autonom." "#30D158")) | Out-Null
    } else {
        foreach ($esc in @($snapshot.Escalations | Select-Object -Last 4)) {
            $script:Controls.EscalationsPanel.Children.Add((New-StatePanelText "$($esc.Id) eskaliert" "$($esc.Date) · Quelle: $($esc.Source)" "#FF453A")) | Out-Null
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
