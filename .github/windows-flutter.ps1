# Use the Windows runner's built-in tar. Git Bash no longer includes unzip.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows') { throw 'Requires Windows Actions runner' }
if ($env:FLUTTER_VERSION -ne '3.47.7') { throw 'Refresh the pinned Windows Flutter SDK checksum' }
$zip = Join-Path $env:RUNNER_TEMP 'flutter-sdk.zip'
$root = Join-Path $env:RUNNER_TEMP 'flutter'
curl.exe --fail --location --retry 4 --output $zip 'https://storage.googleapis.com/flutter_infra_release/releases/stable/windows/flutter_windows_3.47.7-stable.zip'
if ($LASTEXITCODE -ne 0) { throw 'Flutter download failed' }
if ((Get-FileHash -LiteralPath $zip).Hash -ne 'c2c875da25a1a1448d18ee4e8f398b2f6fce888b4775d8f9130538e16d826cb4') { throw 'Flutter SDK checksum mismatch' }
& "$env:SystemRoot\System32\tar.exe" -xf $zip -C $env:RUNNER_TEMP
if ($LASTEXITCODE -ne 0 -or !(Test-Path "$root\bin\flutter.bat")) { throw 'Flutter extraction failed' }
Remove-Item -LiteralPath $zip
"$root\bin" | Out-File -FilePath $env:GITHUB_PATH -Encoding utf8 -Append
"FLUTTER_ROOT=$root" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append
& "$root\bin\flutter.bat" --version
if ($LASTEXITCODE -ne 0) { throw 'Flutter SDK check failed' }
