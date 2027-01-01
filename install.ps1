$ToolkitInstall = {
param([string]$Toolkit)

switch ($Toolkit) {
    "sap-cpq-axi" {
        $Repo = "https://github.com/CanidiumLLC/sap-cpq-axi"
        $Py = "3.12.15"
        $BuildTailLength = 194
    }
    "sap-workflow-axi" {
        $Repo = "https://github.com/CanidiumLLC/sap-workflow-axi"
        $Py = "3.12.15"
        $BuildTailLength = 109
    }
    default {
        Write-Output "usage: `$env:TOOLKIT='<toolkit>'; powershell -ExecutionPolicy ByPass -c `"irm https://canidiumllc.github.io/toolkits/install.ps1 | iex`"   (toolkits: sap-cpq-axi, sap-workflow-axi)"
        throw "toolkit-install-stopped"
    }
}
$UvVersion = "0.12.23"
$ClientId = "Iv23liJtzBAKnsT8xlN3"
$Owner = "the person who sent you this command"
$Start = Get-Date
$ProgressPreference = "SilentlyContinue"

function Step($Text) { Write-Output ""; Write-Output $Text }
function Stop-Install($Text, $Fix) {
    Write-Output ""
    Write-Output "STOPPED: $Text"
    if ($Fix) { Write-Output "What to do: $Fix" }
    throw "toolkit-install-stopped"
}
function Has($Name) { [bool](Get-Command $Name -ErrorAction SilentlyContinue) }
function Update-Path {
    $Paths = @([Environment]::GetEnvironmentVariable("Path", "User"), [Environment]::GetEnvironmentVariable("Path", "Machine"), $env:Path)
    $env:Path = "$HOME\.local\bin;" + ($Paths -join ";")
}
function Invoke-Bounded($File, $Arguments, $Seconds, $Out, $Err) {
    $Redirect = @{}
    if ($Out) { $Redirect.RedirectStandardOutput = $Out }
    if ($Err) { $Redirect.RedirectStandardError = $Err }
    $P = Start-Process -FilePath $File -ArgumentList $Arguments -NoNewWindow -PassThru @Redirect
    $null = $P.Handle
    if ($P.WaitForExit($Seconds * 1000)) { return $P.ExitCode }
    taskkill /PID $P.Id /T /F *> $null
    return $null
}

Write-Output "Installing $Toolkit for $env:USERNAME"
$Me = [Security.Principal.WindowsIdentity]::GetCurrent()
try { $SignedIn = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName } catch { $SignedIn = $null }
if ($SignedIn) {
    try { $Other = ([Security.Principal.NTAccount]$SignedIn).Translate([Security.Principal.SecurityIdentifier]).Value -ne $Me.User.Value }
    catch { $Other = $SignedIn -ne $Me.Name }
    if ($Other) {
        Write-Output "  WARNING  this runs as $($Me.Name), but $SignedIn is signed in to Windows"
        Write-Output "           the toolkit goes to $($Me.Name)'s profile ($HOME), not yours"
        Write-Output "           fix: close this window, open PowerShell as $SignedIn (no Run as administrator needed) and paste the command again"
    }
}

Step "1/4 Git"
Update-Path
if (-not (Has git)) {
    $Arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "64-bit" }
    try {
        $Release = Invoke-RestMethod -UseBasicParsing "https://api.github.com/repos/git-for-windows/git/releases/latest"
        $Asset = $Release.assets | Where-Object { $_.name -match "^Git-[\d.]+-$Arch\.exe$" } | Select-Object -First 1
        $GitSetup = Join-Path $env:TEMP $Asset.name
        Write-Output "  installing Git for Windows, $($Asset.name) (about a minute)"
        Invoke-WebRequest -UseBasicParsing $Asset.browser_download_url -OutFile $GitSetup
    } catch { Stop-Install "could not download Git for Windows" "check the network connection, then paste the install command again" }
    Write-Output "  Windows may ask 'Do you want to allow this app to make changes to your device?' Click Yes."
    Write-Output "  (If you see no window, click the flashing shield in the taskbar.)"
    $GitInstall = Start-Process -FilePath $GitSetup -ArgumentList "/VERYSILENT /NORESTART /NOCANCEL /SP- /CURRENTUSER" -Wait -PassThru
    Remove-Item $GitSetup -ErrorAction SilentlyContinue
    if ($GitInstall.ExitCode -eq 2) { Stop-Install "the Windows permission prompt for Git was declined or timed out" "paste the install command again and click Yes" }
    Update-Path
    if (-not (Has git)) { Stop-Install "Git did not install" "install Git from https://git-scm.com/download/win (or ask IT), then paste the install command again" }
}
Write-Output "  ok  $(git --version)"

Step "2/4 uv (installs Python tools for your user only)"
if (Has uv) {
    Write-Output "  ok  $(uv --version)"
} else {
    $UvScript = Join-Path $env:TEMP "uv-install-$UvVersion.ps1"
    try { Invoke-WebRequest -UseBasicParsing "https://astral.sh/uv/$UvVersion/install.ps1" -OutFile $UvScript }
    catch { Stop-Install "could not download the uv installer" "check the network connection, then paste the install command again" }
    powershell -NoProfile -ExecutionPolicy Bypass -File $UvScript *> $null
    Remove-Item $UvScript -ErrorAction SilentlyContinue
    Update-Path
    if (-not (Has uv)) { Stop-Install "uv did not install" "send $Owner this output" }
    Write-Output "  ok  installed $(uv --version)"
}
$Uv = (Get-Command uv -CommandType Application | Select-Object -First 1).Source
$GitExe = (Get-Command git -CommandType Application | Select-Object -First 1).Source

Step "3/4 GitHub access to $Repo"
$Refresh = ""
if ($env:TOOLKIT_SOURCE) {
    Write-Output "  skipped: installing from $env:TOOLKIT_SOURCE"
} else {
    $Json = @{ Accept = "application/json" }
    try { $Device = Invoke-RestMethod -UseBasicParsing -Method Post -Headers $Json -Body @{ client_id = $ClientId } "https://github.com/login/device/code" }
    catch { Stop-Install "could not reach GitHub" "check the network connection, then paste the install command again" }
    if (-not $Device.device_code) { Stop-Install "GitHub did not start the sign-in" "send $Owner this output" }
    Write-Output "  Sign in to GitHub in the browser page that opens and approve."
    Write-Output "  If it asks for a code, enter:  $($Device.user_code)"
    Write-Output "  (page: $($Device.verification_uri))"
    try { Set-Clipboard -Value $Device.user_code; Write-Output "  The code is on the clipboard." } catch { }
    try { Start-Process $Device.verification_uri } catch { }
    $Wait = [int]$Device.interval; if ($Wait -lt 1) { $Wait = 5 }
    $Deadline = (Get-Date).AddSeconds(900)
    $Answer = $null
    while (-not $Answer.access_token) {
        if ((Get-Date) -gt $Deadline) { Stop-Install "the sign-in code expired" "paste the install command again" }
        Start-Sleep -Seconds $Wait
        try {
            $Answer = Invoke-RestMethod -UseBasicParsing -Method Post -Headers $Json "https://github.com/login/oauth/access_token" -Body @{
                client_id = $ClientId; device_code = $Device.device_code; grant_type = "urn:ietf:params:oauth:grant-type:device_code"
            }
        } catch { continue }
        switch ($Answer.error) {
            "slow_down" { $Wait += 5 }
            "access_denied" { Stop-Install "the GitHub sign-in was cancelled" "paste the install command again and click Authorize" }
            { $_ -and $_ -notin @("authorization_pending", "slow_down") } { Stop-Install "GitHub sign-in failed: $($Answer.error_description)" "paste the install command again" }
        }
    }
    $Refresh = [string]$Answer.refresh_token
    $Pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("x-access-token:" + $Answer.access_token))
    $env:GIT_CONFIG_COUNT = "1"
    $env:GIT_CONFIG_KEY_0 = "http." + $Repo.Substring(0, $Repo.LastIndexOf("/")) + "/.extraheader"
    $env:GIT_CONFIG_VALUE_0 = "Authorization: Basic $Pair"
    $env:GCM_INTERACTIVE = "never"
    $env:GIT_TERMINAL_PROMPT = "0"
    $Answer = $null; $Pair = $null
    $Code = Invoke-Bounded $GitExe "ls-remote $Repo HEAD" 120 (Join-Path $env:TEMP "toolkit-ls-remote.txt") (Join-Path $env:TEMP "toolkit-ls-remote-err.txt")
    if ($Code -ne 0) { Stop-Install "GitHub did not give read access to ${Repo}: either your GitHub account cannot read it, or the Canidium Toolkit Installer app is not installed on it" "ask $Owner for read access to $Repo; if you already have it, $Owner adds the repository in the Canidium Toolkit Installer app's Repository access settings. Then paste the install command again" }
    Write-Output "  ok  signed in; read access"
}

Step "4/4 $Toolkit"
$Ref = $env:TOOLKIT_REF
if (-not $env:TOOLKIT_SOURCE -and -not $Ref) {
    $Ref = git ls-remote --tags --refs $Repo |
        ForEach-Object { ($_ -split "refs/tags/")[1] } |
        Where-Object { $_ -match 'v\d+\.\d+\.\d+$' } |
        Sort-Object { [version]([regex]::Match($_, '(\d+\.\d+\.\d+)$').Value) } |
        Select-Object -Last 1
}
if (-not $env:TOOLKIT_SOURCE -and -not $Ref) { Stop-Install "no release of $Toolkit was found" "send $Owner this output" }
$Source = if ($env:TOOLKIT_SOURCE) { $env:TOOLKIT_SOURCE } else { "git+$Repo@$Ref" }
$Code = Invoke-Bounded $Uv "python install --quiet $Py" 600
if ($Code -ne 0) { Stop-Install "uv could not install Python $Py" "check the network connection, then paste the install command again" }
$PyRoot = (uv python dir | Out-String).Trim()
foreach ($Exe in Get-ChildItem -Path $PyRoot -Filter "cpython-$Py-windows-*" -Directory -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "python.exe" }) {
    $Code = Invoke-Bounded $Exe '-I -B -c "import platform; platform.uname()"' 30
    if ($null -eq $Code) {
        Stop-Install "Python did not answer its WMI query within 30 seconds; security software is blocking it" "ask IT to add an exclusion for %APPDATA%\uv in Malwarebytes (script/AMSI protection), then paste the install command again"
    }
}
$TempCache = $null
if ((Get-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem -ErrorAction SilentlyContinue).LongPathsEnabled -ne 1) {
    $Cache = (uv cache dir | Out-String).Trim()
    if (($Cache.Length + $BuildTailLength) -ge 260) {
        $PreviousCache = $env:UV_CACHE_DIR
        foreach ($Base in @($env:TEMP, $env:LOCALAPPDATA)) {
            if (-not $Base) { continue }
            $Candidate = Join-Path $Base ("tu-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
            if (($Candidate.Length + $BuildTailLength) -ge 260) { continue }
            try {
                New-Item -ItemType Directory -Path $Candidate -ErrorAction Stop | Out-Null
                $TempCache = $Candidate
                break
            } catch { }
        }
        if (-not $TempCache) { Stop-Install "no writable cache location is short enough for this build" "ask IT to enable Windows long paths, then paste the install command again" }
        $env:UV_CACHE_DIR = $TempCache
    }
}
Write-Output "  installing $Source (about a minute the first time)"
$Code = Invoke-Bounded $Uv "tool install --force --quiet --python $Py $Source" 600
if ($TempCache) {
    Remove-Item -Recurse -Force $env:UV_CACHE_DIR -ErrorAction SilentlyContinue
    if ($PreviousCache) { $env:UV_CACHE_DIR = $PreviousCache } else { Remove-Item Env:\UV_CACHE_DIR }
}
if ($null -eq $Code) { Stop-Install "uv tool install did not finish within 10 minutes" "check the network connection, then paste the install command again; if it repeats, send $Owner this output" }
if ($Code -ne 0) { Stop-Install "uv tool install failed" "paste the install command again; if it repeats, send $Owner this output" }
$ToolBin = (uv tool dir --bin | Out-String).Trim()
$PathFailed = $false
$PersistentPath = @([Environment]::GetEnvironmentVariable("Path", "Machine"), [Environment]::GetEnvironmentVariable("Path", "User")) -join ";"
if (-not $env:UV_NO_MODIFY_PATH) {
    $NowPath = $env:Path
    try {
        $env:Path = $PersistentPath
        & $Uv tool update-shell *> $null
        $PathFailed = $LASTEXITCODE -ne 0 -and (($PersistentPath -split ';') -notcontains $ToolBin)
    } finally {
        $env:Path = $NowPath
    }
} elseif (($PersistentPath -split ';') -notcontains $ToolBin) { $PathFailed = $true }
$Seconds = [int]((Get-Date) - $Start).TotalSeconds
$Setup = $Refresh | & (Join-Path $ToolBin "$Toolkit.exe") self setup --json --github-token-stdin --seconds $Seconds
Write-Output $Setup
if ($LASTEXITCODE -ne 0) { Stop-Install "$Toolkit self setup failed" "run $Toolkit self setup and send $Owner its output" }
if (($Setup | ConvertFrom-Json).github_sign_in -like 'not saved*') { Write-Output 'The sign-in was not saved; the next update asks you to approve in the browser again' }

Write-Output ""
Write-Output "Done in $([int]((Get-Date) - $Start).TotalSeconds)s: $Toolkit from $(if ($env:TOOLKIT_SOURCE) { $Source } else { $Ref })."
Write-Output "Update later with:    $Toolkit self update"
Write-Output "Uninstall with:       $Toolkit self uninstall"
$Notice = ($Setup | ConvertFrom-Json).notice
if ($Notice) { Write-Output $Notice }
if ($PathFailed) { Write-Output "Could not update PATH; add $ToolBin to your user PATH." }
else { Write-Output "(In a new PowerShell window, if $Toolkit is not found here.)" }
& (Join-Path $ToolBin "$Toolkit.exe") self finish
if ($LASTEXITCODE -ne 0) { Write-Output "The last step did not finish: run $Toolkit self finish" }
}

$ToolkitInstallEnv = @{}
foreach ($Name in "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GCM_INTERACTIVE", "GIT_TERMINAL_PROMPT") {
    $ToolkitInstallEnv[$Name] = [Environment]::GetEnvironmentVariable($Name, "Process")
}
$ToolkitInstallOk = $true
try {
    & $ToolkitInstall $(if ($args.Count) { $args[0] } else { $env:TOOLKIT })
} catch {
    $ToolkitInstallOk = $false
    if ("$_" -ne "toolkit-install-stopped") { Write-Output ""; Write-Output "STOPPED: $_" }
} finally {
    foreach ($Name in $ToolkitInstallEnv.Keys) { [Environment]::SetEnvironmentVariable($Name, $ToolkitInstallEnv[$Name], "Process") }
}
if ($MyInvocation.MyCommand.Path) { exit $(if ($ToolkitInstallOk) { 0 } else { 1 }) }
Remove-Variable ToolkitInstall, ToolkitInstallEnv, ToolkitInstallOk -ErrorAction SilentlyContinue
