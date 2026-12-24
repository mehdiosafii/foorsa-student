# "Foorsa Voice" (foorsa-voice.cc) for Windows, with the ONNX Runtime library it uses and the C++ runtime that
# library needs, which a laptop may not have.
#   desktop\voice\build-windows.ps1 <outDir>
param([Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'
$version = '1.23.2'
$sha256 = '0b38df9af21834e41e73d602d90db5cb06dbd1ca618948b8f1d66d607ac9f3cd'
$name = "onnxruntime-win-x64-$version"
$work = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid())
New-Item -ItemType Directory -Force $work, $Out | Out-Null
$Out = (Resolve-Path $Out).Path
try {
  curl.exe -fsSL --retry 3 -o "$work\runtime.zip" "https://github.com/microsoft/onnxruntime/releases/download/v$version/$name.zip"
  if ($LASTEXITCODE) { throw 'ONNX Runtime was not downloaded' }
  if ((Get-FileHash "$work\runtime.zip" -Algorithm SHA256).Hash -ne $sha256) { throw 'ONNX Runtime is not the file it should be' }
  Expand-Archive "$work\runtime.zip" $work

  $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
  if (-not $vs) { throw 'Visual C++ is not on this computer' }
  # Its own C++ runtime is inside the program (/MT); a string of commands, because vcvars64 only sets the shell it runs in.
  $build = "call `"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul && cl /nologo /std:c++17 /O2 /MT /EHsc /utf-8 /W3 /external:W0 /external:I `"$work\$name\include`" /Fo`"$work\\`" /Fe`"$Out\foorsa-voice.exe`" `"$PSScriptRoot\foorsa-voice.cc`" /link /SUBSYSTEM:CONSOLE"
  Set-Content "$work\build.cmd" "@echo off`r`n$build`r`nexit /b %errorlevel%" -Encoding ascii
  & "$work\build.cmd"
  if ($LASTEXITCODE) { throw 'the voice program did not build' }

  Copy-Item "$work\$name\lib\onnxruntime.dll" $Out
  $crt = Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Sort-Object { [version]$_.Parent.Parent.Name } | Select-Object -Last 1
  foreach ($file in 'msvcp140.dll', 'msvcp140_1.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') { Copy-Item (Join-Path $crt.FullName $file) $Out }
} finally { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
Get-ChildItem $Out | Select-Object Name, Length, @{ n = 'Version'; e = { $_.VersionInfo.FileVersion } } | Format-Table | Out-String | Write-Host
