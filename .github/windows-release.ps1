# Windows release checks run only on the disposable GitHub runner.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_OS -ne 'Windows') { throw 'Requires Windows Actions runner' }

New-Item -ItemType Directory -Force ..\dist | Out-Null
Compress-Archive -Path build\windows\x64\runner\Release\* `
  -DestinationPath ..\dist\Paattu-${env:PAATTU_VERSION}-windows-x64-portable.zip

if (-not (Get-Command iscc -ErrorAction SilentlyContinue)) {
  if (-not (Test-Path "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe")) { choco install innosetup -y --no-progress }
  $env:PATH += ";${env:ProgramFiles(x86)}\Inno Setup 6"
}
iscc /Qp /DAppVersion=${env:PAATTU_VERSION} windows\installer\paattu.iss
if ($LASTEXITCODE) { throw "Inno Setup failed" }
Copy-Item build\installer\*.exe ..\dist\

if ($env:GITHUB_REF -eq 'refs/tags/v1.7.0') {
    $previous = Join-Path $env:RUNNER_TEMP 'previous-setup.exe'
    Invoke-WebRequest 'https://github.com/sudharamachandranrajeev/paattu-music-player/releases/download/v1.6.2/Paattu-1.6.2-windows-x64-setup.exe' -OutFile $previous
    if ((Get-FileHash $previous).Hash -ne '1ef5fa9d71505c16c376d99d3d3740dab76dc81553a61b2dad7802c9cff61daa') { throw 'Unexpected previous installer' }
    $p = Start-Process $previous -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER' -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw 'Previous setup failed' }
    $data = Join-Path $env:APPDATA 'Paattu\Paattu'
    New-Item -ItemType Directory -Path $data -ErrorAction Stop | Out-Null
    '{"version":1,"users":{},"removed":{},"mixes":[],"playlists":{"paattu-drive":{"id":"paattu-drive","title":"Drive","local":true,"saved":true,"tracks":["a"]}},"tracks":{"a":{"id":"a","title":"Rain"}}}' | Set-Content "$data\library.json" -Encoding utf8NoBOM
    '{"theme":"kasavu","balanceVolume":false,"discoverHome":false}' | Set-Content "$data\settings.json" -Encoding utf8NoBOM
    '{"version":1,"plays":[{"id":"a","at":1700000000,"heard":80,"length":200}],"removed":[],"tracks":{"a":{"id":"a","title":"Rain"}}}' | Set-Content "$data\history.json" -Encoding utf8NoBOM
    $old = Start-Process (Join-Path $env:LOCALAPPDATA 'Programs\Paattu\paattu.exe') -PassThru
    if ($old.WaitForExit(15000)) { throw 'Previous app exited early' }
    if (!(Select-String -LiteralPath "$data\paattu.log" -SimpleMatch 'Paattu 1.6.2 on windows' -Quiet)) { throw 'Old app did not open the expected profile' }
    $old.Kill()
    if (!$old.WaitForExit(10000)) { throw 'Previous app did not close' }
    Write-Output 'Official Windows 1.6.2 opened the test profile'
}

Set-Location ..\dist
$setup = (Get-Item Paattu-*-setup.exe).FullName
$log = Join-Path $env:RUNNER_TEMP 'setup.log'
$p = Start-Process $setup -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', "/LOG=$log" -Wait -PassThru
if ($p.ExitCode -ne 0) { Get-Content $log; throw "setup exited with $($p.ExitCode)" }
$dir = Join-Path $env:LOCALAPPDATA 'Programs\Paattu'
Get-ChildItem $dir | Format-Table Name, Length
# Up for 20 s with libmpv loaded means main() got past MediaKit.
$app = Start-Process (Join-Path $dir 'paattu.exe') -PassThru
Start-Sleep -Seconds 20
if ($app.HasExited) { throw "Paattu exited with $($app.ExitCode) within 20 s" }
$modules = (Get-Process -Id $app.Id).Modules.ModuleName
try {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $shot = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
  [System.Drawing.Graphics]::FromImage($shot).CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
  New-Item -ItemType Directory -Force (Join-Path $env:RUNNER_TEMP smoke) | Out-Null
  $shot.Save((Join-Path $env:RUNNER_TEMP 'smoke\windows.png'))
} catch { Write-Warning "no screenshot: $_" }
Stop-Process -Id $app.Id -Force
if ($modules -notcontains 'libmpv-2.dll') { throw "Paattu is running but libmpv-2.dll isn't loaded" }
if ($env:GITHUB_REF -eq 'refs/tags/v1.7.0') {
  $data = Join-Path $env:APPDATA 'Paattu\Paattu'
  if (!(Select-String -LiteralPath "$data\paattu.log" -SimpleMatch 'Paattu 1.7.0 on windows' -Quiet)) { throw 'New version did not open the same profile' }
  $library = Get-Content "$data\library.json" -Raw | ConvertFrom-Json
  $prefs = Get-Content "$data\settings.json" -Raw | ConvertFrom-Json
  $history = Get-Content "$data\history.json" -Raw | ConvertFrom-Json
  if ($library.playlists.'paattu-drive'.tracks[0] -ne 'a' -or $library.tracks.a.title -ne 'Rain') { throw 'Playlist lost' }
  if ($prefs.theme -ne 'kasavu' -or $false -ne $prefs.balanceVolume -or $false -ne $prefs.discoverHome) { throw 'Settings lost' }
  if ($history.plays[0].id -ne 'a' -or $history.plays[0].heard -ne 80) { throw 'History lost' }
  Write-Output 'Windows 1.6.2 upgraded in place with playlist, settings and play history intact'
}
Start-Sleep -Seconds 2
Start-Process (Join-Path $dir 'unins000.exe') -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait
for ($i = 0; $i -lt 30 -and (Test-Path (Join-Path $dir 'paattu.exe')); $i++) { Start-Sleep -Seconds 1 }
if (Test-Path (Join-Path $dir 'paattu.exe')) { throw "paattu.exe is still there after uninstalling" }
'Installed, ran for 20 s with libmpv loaded, uninstalled'
