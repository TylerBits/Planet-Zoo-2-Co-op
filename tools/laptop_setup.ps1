# Second test PC, one-time setup (run ON THE LAPTOP from the project folder; Windows asks once for administrator rights):
#   powershell -ExecutionPolicy Bypass -File tools\laptop_setup.ps1          set up
#   powershell -ExecutionPolicy Bypass -File tools\laptop_setup.ps1 -Undo    take everything back
#
# What it does: OpenSSH server that accepts only the main PC's key (no passwords) and only from the home network,
# an on-demand task that starts the game on the signed-in desktop, and no sleep while plugged in.
# What it printed is also in build\laptop_setup.log.
# Needs build\peer_key.pub, made on the main PC by: python tools/peer.py key
# Writes build\peer.json (name, address, SSH host key: nothing secret), which tools/peer.py reads on the main PC.
param([switch]$Undo)
$ErrorActionPreference = 'Stop'

$Root = Split-Path -Parent $PSScriptRoot
$PeerDir = 'C:\PZ2CoopPeer'
$StateFile = Join-Path $PeerDir 'setup_state.json'
$TaskName = 'PZ2CoopPeer'
$RuleName = 'PZ2CoopPeer-SSH'
$SshDir = Join-Path $env:ProgramData 'ssh'
$SshdConfig = Join-Path $SshDir 'sshd_config'
$Begin, $End = '# BEGIN PZ2CoopPeer', '# END PZ2CoopPeer'
$PubFile = Join-Path $Root 'build\peer_key.pub'
$LogFile = Join-Path $Root 'build\laptop_setup.log'
$PowerSettings = @(
    @('SUB_SLEEP', 'STANDBYIDLE'), @('SUB_SLEEP', 'HIBERNATEIDLE'),
    @('SUB_VIDEO', 'VIDEOIDLE'), @('SUB_BUTTONS', 'LIDACTION'))

$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    # Asks for the rights itself: one "Yes" in the Windows prompt.
    $list = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`"" + $(if ($Undo) { ' -Undo' } else { '' })
    $p = Start-Process powershell.exe -Verb RunAs -ArgumentList $list -Wait -PassThru
    if (Test-Path $LogFile) { Get-Content $LogFile }
    exit $p.ExitCode
}
$mainFile = Join-Path $Root 'build\main_pc.txt'
if ((Test-Path $mainFile) -and (Get-Content $mainFile -Raw).Trim() -eq $env:COMPUTERNAME) {
    throw 'This is the main PC. Run this on the laptop.'
}
Start-Transcript -Path $LogFile -Force | Out-Null

function Remove-SshdBlock {
    if (-not (Test-Path $SshdConfig)) { return }
    $text = [IO.File]::ReadAllText($SshdConfig)
    $text = [regex]::Replace($text, "(?s)$([regex]::Escape($Begin)).*?$([regex]::Escape($End))\r?\n", '')
    [IO.File]::WriteAllText($SshdConfig, $text)
}

function Get-AcValue($sub, $setting) {
    # The last two hex numbers are the plugged-in and battery values, whatever the Windows language is.
    $hex = [regex]::Matches((powercfg /query SCHEME_CURRENT $sub $setting | Out-String), '0x([0-9a-fA-F]{8})')
    if ($hex.Count -lt 2) { return $null }
    return [Convert]::ToInt64($hex[$hex.Count - 2].Groups[1].Value, 16)
}

function Get-KeyFile($user) {
    # Windows OpenSSH reads administrators' keys from one shared file.
    $sid = (New-Object Security.Principal.NTAccount $user).Translate([Security.Principal.SecurityIdentifier]).Value
    $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' | ForEach-Object { $_.SID.Value })
    if ($admins -contains $sid) { return Join-Path $SshDir 'administrators_authorized_keys' }
    $userHome = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$sid").ProfileImagePath
    return Join-Path $userHome '.ssh\authorized_keys'
}

if ($Undo) {
    $state = if (Test-Path $StateFile) { Get-Content $StateFile -Raw | ConvertFrom-Json } else { $null }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Remove-NetFirewallRule -Name $RuleName -ErrorAction SilentlyContinue
    Remove-SshdBlock
    if ($state) {
        if (Test-Path $state.keyFile) {
            $keep = @(Get-Content $state.keyFile | Where-Object { $_.Trim() -ne $state.key })
            Set-Content -Path $state.keyFile -Value $keep -Encoding ascii
        }
        foreach ($p in $state.power) {
            if ($null -ne $p.value) { powercfg /setacvalueindex SCHEME_CURRENT $p.sub $p.setting $p.value }
        }
        powercfg /setactive SCHEME_CURRENT
        if ($state.sshdWasInstalled) {
            if ($state.defaultRuleWasOn) { Enable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue }
            Restart-Service sshd -ErrorAction SilentlyContinue
        } else {
            Stop-Service sshd -ErrorAction SilentlyContinue
            Remove-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null
        }
        Remove-Item $StateFile
    }
    Write-Host "Undone. $PeerDir (test copy and logs) is left; delete it if you like."
    return
}

if (-not (Test-Path $PubFile)) {
    throw "$PubFile is missing. On the main PC run: python tools/peer.py key   Then wait until OneDrive has synced."
}
$key = (Get-Content $PubFile -Raw).Trim()
if ($key -notmatch '^ssh-ed25519 [A-Za-z0-9+/=]+( \S+)?$') { throw "$PubFile is not an ed25519 public key." }

# The person at the desktop: the game must run in that session, also when another account gave the admin password.
$user = (Get-CimInstance Win32_ComputerSystem).UserName
if (-not $user) { throw 'Nobody is signed in at the desktop.' }
$shortUser = $user.Split('\')[-1]

Write-Host '1/5 Python'
$python = $null
$candidates = @(Get-ChildItem "$env:ProgramFiles\Python3*\python.exe",
    "C:\Users\$shortUser\AppData\Local\Programs\Python\Python3*\python.exe" -ErrorAction SilentlyContinue |
    Where-Object { $_.VersionInfo.FileVersion -match '^3\.(1[1-9])\.' })
if ($candidates.Count -eq 0) {
    winget install --id Python.Python.3.11 --exact --scope machine --silent --accept-package-agreements --accept-source-agreements
    $candidates = @(Get-ChildItem "$env:ProgramFiles\Python3*\python.exe" -ErrorAction SilentlyContinue)
}
if ($candidates.Count -eq 0) { throw 'Python 3.11 did not install. Install it from python.org for all users, then run this again.' }
$python = $candidates[0].FullName

Write-Host '2/5 OpenSSH server (can take a few minutes)'
$old = if (Test-Path $StateFile) { Get-Content $StateFile -Raw | ConvertFrom-Json } else { $null }
$hadSshd = $null -ne (Get-Service sshd -ErrorAction SilentlyContinue)
if (-not $hadSshd) { Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null }
$defaultRule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
$defaultOn = $hadSshd -and $defaultRule -and $defaultRule.Enabled -eq 'True'
# Closed before the server starts for the first time: the stock rule lets any address in.
if ($defaultRule) { Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' }
if (-not (Test-Path $SshdConfig)) { Start-Service sshd; Stop-Service sshd } # the first start writes config and host keys

New-Item -ItemType Directory -Force $PeerDir | Out-Null
$keyFile = Get-KeyFile $user
# A second run keeps what the first run found, so -Undo still restores the original settings.
$power = if ($old) { $old.power } else {
    @($PowerSettings | ForEach-Object { @{ sub = $_[0]; setting = $_[1]; value = Get-AcValue $_[0] $_[1] } })
}
@{
    key = $key; keyFile = $keyFile; power = $power
    sshdWasInstalled = $(if ($old) { $old.sshdWasInstalled } else { $hadSshd })
    defaultRuleWasOn = $(if ($old) { $old.defaultRuleWasOn } else { [bool]$defaultOn })
} | ConvertTo-Json -Depth 4 | Set-Content $StateFile -Encoding utf8

Write-Host '3/5 Key, sign-in rules, firewall'
New-Item -ItemType Directory -Force (Split-Path $keyFile) | Out-Null
if (-not (Test-Path $keyFile)) { New-Item -ItemType File $keyFile | Out-Null }
if (@(Get-Content $keyFile | ForEach-Object { $_.Trim() }) -notcontains $key) { Add-Content $keyFile $key -Encoding ascii }
if ($keyFile -like "$SshDir*") {
    # sshd ignores this file unless only SYSTEM and Administrators can open it (SIDs: names depend on the language).
    icacls $keyFile /inheritance:r /grant '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
}
Remove-SshdBlock
# First value wins in sshd_config, so this goes on top.
$block = "$Begin`r`nPubkeyAuthentication yes`r`nPasswordAuthentication no`r`nKbdInteractiveAuthentication no`r`n" +
    "AllowUsers $($shortUser.ToLower())`r`n$End`r`n"
[IO.File]::WriteAllText($SshdConfig, $block + [IO.File]::ReadAllText($SshdConfig))
Remove-NetFirewallRule -Name $RuleName -ErrorAction SilentlyContinue
New-NetFirewallRule -Name $RuleName -DisplayName 'PZ2 Coop test link (SSH, home network only)' -Direction Inbound `
    -Protocol TCP -LocalPort 22 -RemoteAddress LocalSubnet -Action Allow | Out-Null
Set-Service sshd -StartupType Automatic
Restart-Service sshd

Write-Host '4/5 Task that starts the game on this desktop'
icacls $PeerDir /grant "${user}:(OI)(CI)M" | Out-Null
$action = New-ScheduledTaskAction -Execute $python -Argument "$PeerDir\repo\tools\peer.py worker" -WorkingDirectory $PeerDir
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null

Write-Host '5/5 Stay awake while plugged in'
foreach ($p in $PowerSettings) { powercfg /setacvalueindex SCHEME_CURRENT $p[0] $p[1] 0 }
powercfg /setactive SCHEME_CURRENT

$addresses = @(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway } | ForEach-Object { $_.IPv4Address.IPAddress })
$hostKey = ((Get-Content (Join-Path $SshDir 'ssh_host_ed25519_key.pub') -Raw).Trim() -split ' ')[0..1] -join ' '
@{ host = $env:COMPUTERNAME; addresses = $addresses; user = $shortUser; python = $python; hostKey = $hostKey } |
    ConvertTo-Json | Set-Content (Join-Path $Root 'build\peer.json') -Encoding utf8
Write-Host "`nDone. Leave this laptop plugged in and unlocked with Steam open, and tell Claude it is ready."
