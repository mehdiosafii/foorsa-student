# The installer for Windows laptops: packages the app with the voice program beside it and makes
# Foorsa-Setup-<version>.exe of it. It is not signed: Windows asks before it runs.
#   desktop\win\make-installer.ps1 <folder named "voice", from voice\build-windows.ps1> <outDir>
param([Parameter(Mandatory)][string]$Voice, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'
# The NSIS that electron-builder keeps; every installer so far was made with it.
$nsis = 'nsis-3.0.4.1'
$sha256 = '9877df902530f96357d13a7a31ae2b9df67f48b11ffc9a1700a7c961574ec5fa'
$work = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid())
New-Item -ItemType Directory -Force $work, $Out | Out-Null
$Out = (Resolve-Path $Out).Path
$Voice = (Resolve-Path $Voice).Path
$version = (Get-Content "$PSScriptRoot\..\package.json" -Raw | ConvertFrom-Json).version
$setup = "$Out\Foorsa-Setup-$version.exe"
Push-Location $PSScriptRoot
try {
  npm ci --ignore-scripts
  if ($LASTEXITCODE) { throw 'npm ci failed' }
  node package-win.mjs "$work\app" $Voice
  if ($LASTEXITCODE) { throw 'the app was not packaged' }

  curl.exe -fsSL --retry 3 -o "$work\nsis.7z" "https://github.com/electron-userland/electron-builder-binaries/releases/download/$nsis/$nsis.7z"
  if ($LASTEXITCODE) { throw 'NSIS was not downloaded' }
  if ((Get-FileHash "$work\nsis.7z" -Algorithm SHA256).Hash -ne $sha256) { throw 'NSIS is not the file it should be' }
  7z x -y "-o$work\nsis" "$work\nsis.7z" | Out-Null
  if ($LASTEXITCODE) { throw 'NSIS was not unpacked' }
  $env:NSISDIR = "$work\nsis"
  & "$work\nsis\Bin\makensis.exe" -V2 "-DVERSION=$version" "-DSRC=$work\app\Foorsa-win32-x64" "-DASSETS=$PSScriptRoot" "-DOUTFILE=$setup" "$PSScriptRoot\foorsa.nsi"
  if ($LASTEXITCODE) { throw 'the installer was not made' }
} finally {
  Pop-Location
  Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
"{0}: {1:N1} MB, SHA-256 {2}" -f (Split-Path $setup -Leaf), ((Get-Item $setup).Length / 1MB), (Get-FileHash $setup -Algorithm SHA256).Hash.ToLower()
