# The Windows installer on this computer, without anybody answering its questions. Not on a computer where
# somebody uses Foorsa: it ends by removing Foorsa with its sign-in and settings.
#   desktop\test\installer-check.ps1 install <folder with the installer>   puts Foorsa on this computer
#   desktop\test\installer-check.ps1 rest <folder with the installer>      installs over a running Foorsa, then removes it
param([Parameter(Mandatory)][ValidateSet('install', 'rest')][string]$Part, [Parameter(Mandatory)][string]$From)
$ErrorActionPreference = 'Stop'
$version = (Get-Content "$PSScriptRoot\..\package.json" -Raw | ConvertFrom-Json).version
$setup = (Get-Item "$From\Foorsa-Setup-$version.exe").FullName
$folder = "$env:LOCALAPPDATA\Programs\Foorsa"
$data = "$env:APPDATA\foorsa-desktop"
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\ma.foorsa.home.desktop'
$startMenu = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Foorsa.lnk"
$desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Foorsa.lnk'
$files = @('Foorsa.exe', 'Uninstall Foorsa.exe', 'resources\app.asar') + ('foorsa-voice.exe', 'onnxruntime.dll', 'msvcp140.dll', 'msvcp140_1.dll', 'vcruntime140.dll', 'vcruntime140_1.dll' | ForEach-Object { "resources\voice\$_" })
$script:failed = 0
function Line($ok, $what, $more = '') { if (-not $ok) { $script:failed++ }; "$(if ($ok) { '  ok  ' } else { ' FAIL ' }) $what$(if ($more -ne '') { ": $more" })" }
function Run-Setup { $from = Get-Date; $p = Start-Process $setup '/S' -PassThru -Wait; "       setup answered $($p.ExitCode) after $([int]((Get-Date) - $from).TotalSeconds) s" }
function Installed {
  $missing = $files | Where-Object { -not (Test-Path "$folder\$_") }
  Line (-not $missing) 'every file is there' ($missing -join ', ')
  $entry = Get-ItemProperty $key -ErrorAction SilentlyContinue
  Line ($entry.DisplayVersion -eq $version -and $entry.DisplayName -eq 'Foorsa') 'Installed apps shows it' "$($entry.DisplayName) $($entry.DisplayVersion), $([int]($entry.EstimatedSize / 1024)) MB"
  Line ((Get-Item "$folder\Foorsa.exe").VersionInfo.ProductVersion -eq $version) 'Foorsa.exe is this version' (Get-Item "$folder\Foorsa.exe").VersionInfo.ProductVersion
  Line (Test-Path $startMenu) 'it is in the Start menu'
}

if ($Part -eq 'install') {
  Run-Setup
  Installed
  Line (Test-Path $desktop) 'it is on the desktop'
} else {
  # What setup has to replace while it is in use, a few bytes longer as an older version would be: Windows runs it all the same.
  $inUse = 'foorsa-voice.exe', 'onnxruntime.dll' | ForEach-Object { "$folder\resources\voice\$_" }
  $right = ($inUse | Get-FileHash).Hash -join ' '
  foreach ($file in $inUse) { $f = [IO.File]::Open($file, 'Append'); $f.Write([byte[]](1..16), 0, 16); $f.Close() }
  Line ((($inUse | Get-FileHash).Hash -join ' ') -ne $right) 'an older voice program is there'
  # A Foorsa that is open, and its voice program working for a call. No network: it only has to be open.
  Remove-Item $desktop -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Force $data | Out-Null
  Start-Process "$folder\Foorsa.exe" '"--host-resolver-rules=MAP * ~NOTFOUND"' | Out-Null
  $start = [Diagnostics.ProcessStartInfo]::new("$folder\resources\voice\foorsa-voice.exe")
  $start.RedirectStandardInput = $true; $start.RedirectStandardOutput = $true
  $start.ArgumentList.Add("$data\voice"); $start.ArgumentList.Add("$folder\resources\voice\onnxruntime.dll")
  $voice = [Diagnostics.Process]::Start($start)
  Start-Sleep 12
  Line ([bool](Get-Process Foorsa -ErrorAction SilentlyContinue)) 'Foorsa is open'
  Line (-not $voice.HasExited) 'its voice program is running'
  Run-Setup
  Line (-not (Get-Process Foorsa, foorsa-voice -ErrorAction SilentlyContinue)) 'setup closed them both'
  Line ((($inUse | Get-FileHash).Hash -join ' ') -eq $right) 'the voice program is the new one'
  Installed
  Line (-not (Test-Path $desktop)) 'a desktop shortcut that was thrown away stays away'

  Start-Process "$folder\Uninstall Foorsa.exe" '/S' -Wait
  for ($i = 0; $i -lt 60 -and ((Test-Path $key) -or (Test-Path $data) -or (Test-Path $folder)); $i++) { Start-Sleep 1 }   # it goes on by itself, from a copy
  Line (-not (Test-Path $folder)) 'removed: the app' $(if (Test-Path $folder) { (Get-ChildItem $folder -Recurse -Name | Select-Object -First 5) -join ', ' } else { '' })
  Line (-not (Test-Path $key)) 'removed: from Installed apps'
  Line (-not (Test-Path $startMenu)) 'removed: from the Start menu'
  Line (-not (Test-Path $data)) 'removed: the sign-in and settings'
}
if ($script:failed) { "`n$($script:failed) FAILED"; exit 1 }
"`nall as it should be"
