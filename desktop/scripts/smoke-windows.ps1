# Installs a built Windows installer (NSIS) the way a user does, silently and for the current user, starts the
# installed app (a release build, so it has none of the self-test's hooks) and checks that it really came up, then
# uninstalls it again. CI: pwsh scripts/smoke-windows.ps1 -Installer <PDFoundry-X.Y.Z-windows-x64.exe> [-Picture <png>]
#
# What it proves, in order:
#  1. the installer runs silently and puts PDFoundry.exe and its uninstaller in %LOCALAPPDATA%\PDFoundry;
#  2. the app opens its window "PDFoundry" and keeps running;
#  3. the app's setup ran: in its data folder it wrote settings.json (welcomed) and the welcome guide;
#  4. the window's page loaded and drew: in a picture of the window (PrintWindow, which WebView2 content reaches) the
#     web view below the title and menu bars has the orange Open button, which the page's script makes;
#     a page that did not load leaves it without;
#  5. ten seconds later it still runs;
#  6. closing its window (WM_CLOSE, as the close button does) ends it: the close request goes through the app's queue
#     and, with nothing unsaved, closes the window without a question.
# With -Before (the installer of the version before) that one is installed and started first, and the new one is
# installed over it: what was saved before the update must still be there.
# If it is still running at the end (a failed check), it is stopped by its process id. Then the uninstaller removes
# it: the program and the installer's registry key must be gone, the keys of other apps of the same publisher not.
# At last the .pdf file type: after an uninstall it must be what it was, also when another program had it before or has
# taken it over since.
# Any failure ends with an error.
param(
  [Parameter(Mandatory)] [string] $Installer,
  [string] $Picture = '',
  [string] $Before = ''
)
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win {
  [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
}
'@

function Fail([string] $message) {
  Write-Output "::error::$message"
  throw $message
}

# The window as a picture, and how much of the orange Open button its web view has: only the page's script makes the
# button, so a page that did not load, or whose script did not run, has none. Looked for at the top right, below the title
# bar and the menu bar; every second pixel is enough.
function Orange([IntPtr] $hwnd, [string] $save) {
  $rect = New-Object Win+Rect
  if (-not [Win]::GetWindowRect($hwnd, [ref] $rect)) { return 0 }
  $width = $rect.Right - $rect.Left
  $height = $rect.Bottom - $rect.Top
  if ($width -le 0 -or $height -le 0) { return 0 }
  $bitmap = New-Object System.Drawing.Bitmap $width, $height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $hdc = $graphics.GetHdc()
    # 2 = PW_RENDERFULLCONTENT: includes content drawn by DirectComposition (WebView2).
    $null = [Win]::PrintWindow($hwnd, $hdc, 2)
    $graphics.ReleaseHdc($hdc)
    if ($save) { $bitmap.Save($save, [System.Drawing.Imaging.ImageFormat]::Png) }
    $orange = 0
    for ($y = 56; $y -lt [Math]::Min(160, $height); $y += 2) {
      for ($x = [int]($width / 2); $x -lt $width - 12; $x += 2) {
        $c = $bitmap.GetPixel($x, $y)
        if ($c.R -gt 180 -and $c.G -gt 40 -and $c.G -lt 110 -and $c.B -lt 60) { $orange++ }
      }
    }
    return $orange
  } finally {
    $graphics.Dispose()
    $bitmap.Dispose()
  }
}

# 1. Install.
$folder = Join-Path $env:LOCALAPPDATA 'PDFoundry'
$exe = Join-Path $folder 'PDFoundry.exe'
$uninstaller = Join-Path $folder 'uninstall.exe'
$data = Join-Path $env:APPDATA 'io.pdfoundry.desktop'
$saved = Join-Path $PSScriptRoot 'smoke-data.py'
# What .pdf is before the install. Our own class there is a leftover of an older version and counts as nothing.
$typeBefore = "$((Get-Item 'HKCU:\Software\Classes\.pdf' -ErrorAction SilentlyContinue)?.GetValue(''))"
if ($typeBefore -eq 'PDF document') { $typeBefore = '' }
if ($Before) {
  $setup = Start-Process -FilePath (Resolve-Path $Before) -ArgumentList '/S' -Wait -PassThru
  if ($setup.ExitCode -ne 0 -or -not (Test-Path $exe)) { Fail "the installer of the version before ended with $($setup.ExitCode)" }
  Write-Output "installed the version before: $((Get-Item $exe).VersionInfo.ProductVersion)"
  $old = Start-Process -FilePath $exe -PassThru
  $guide = Join-Path $data 'Documents\Welcome to PDFoundry.pdf'
  for ($i = 0; $i -lt 90 -and -not (Test-Path $guide); $i++) { Start-Sleep -Seconds 1 }
  Start-Sleep -Seconds 5
  $old.Refresh()
  if ($old.HasExited) { Fail "the version before ended by itself ($($old.ExitCode))" }
  $null = $old.CloseMainWindow()
  if (-not $old.WaitForExit(20000)) { Stop-Process -Id $old.Id -Force; $old.WaitForExit(30000) | Out-Null }
  python $saved change $data
  if ($LASTEXITCODE -ne 0) { Fail 'the data of the version before could not be changed' }
}
$setup = Start-Process -FilePath (Resolve-Path $Installer) -ArgumentList '/S' -Wait -PassThru
if ($setup.ExitCode -ne 0) { Fail "the installer ended with $($setup.ExitCode)" }
if (-not (Test-Path $exe)) {
  Get-ChildItem $folder -ErrorAction SilentlyContinue | Format-Table Name, Length
  Fail "the installer did not put PDFoundry.exe in $folder"
}
if (-not (Test-Path $uninstaller)) { Fail "no uninstaller in $folder" }
Write-Output "installed: $exe $((Get-Item $exe).VersionInfo.ProductVersion)"

$app = Start-Process -FilePath $exe -PassThru
try {
  # 2. The window.
  $hwnd = [IntPtr]::Zero
  for ($i = 0; $i -lt 90; $i++) {
    $app.Refresh()
    if ($app.HasExited) { Fail "the app ended by itself ($($app.ExitCode))" }
    if ($app.MainWindowTitle -eq 'PDFoundry') { $hwnd = $app.MainWindowHandle; break }
    Start-Sleep -Seconds 1
  }
  if ($hwnd -eq [IntPtr]::Zero) { Fail 'no PDFoundry window after 90 seconds' }
  Write-Output "window $hwnd (process $($app.Id))"

  # 3. The app's setup.
  $settings = Join-Path $data 'settings.json'
  for ($i = 0; $i -lt 30 -and -not (Test-Path $settings); $i++) { Start-Sleep -Seconds 1 }
  if (-not (Test-Path $settings) -or -not ((Get-Content -Raw $settings) -match '"welcomed":\s*true')) {
    Fail "no settings.json with welcomed in $data"
  }
  if (-not (Test-Path (Join-Path $data 'Documents\Welcome to PDFoundry.pdf'))) { Fail "no welcome guide in $data" }
  Write-Output "data folder written: $data"

  # 4. The page drew.
  $orange = 0
  for ($i = 0; $i -lt 45; $i++) {
    $app.Refresh()
    if ($app.HasExited) { Fail "the app ended by itself ($($app.ExitCode))" }
    $orange = Orange $hwnd ''
    if ($orange -ge 150) { break }
    Start-Sleep -Seconds 2
  }
  if ($Picture) {
    Start-Sleep -Seconds 3 # the list gets its pictures
    $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Picture)
    $null = Orange $hwnd $Picture
  }
  if ($orange -lt 150) { Fail "the web view shows no Open button ($orange orange pixels): its page did not draw" }
  Write-Output "the web view shows the Open button ($orange orange pixels)"

  # 5. Still running.
  Start-Sleep -Seconds 10
  $app.Refresh()
  if ($app.HasExited) { Fail "the app ended by itself ($($app.ExitCode))" }

  # 6. Close the window.
  if (-not $app.CloseMainWindow()) { Fail 'the window did not take the close request' }
  if (-not $app.WaitForExit(20000)) { Fail 'closing the window did not end the app within 20 seconds' }
  Write-Output 'closed by its window'
} finally {
  if (-not $app.HasExited) {
    Stop-Process -Id $app.Id -Force
    $app.WaitForExit(30000) | Out-Null
  }
}

if ($Before) {
  python $saved check $data
  if ($LASTEXITCODE -ne 0) { Fail 'what the version before saved is not there any more' }
}

# The installer's own key, and the keys beside it: they belong to other apps.
$publisher = 'HKCU:\Software\Fahed Alhammadi'
$key = Join-Path $publisher 'PDFoundry'
if (-not (Test-Path $key)) { Fail "the installer wrote no ${key}: the check after uninstalling looks in the wrong place" }
$others = @(Get-ChildItem $publisher | Where-Object PSChildName -ne 'PDFoundry' | ForEach-Object PSChildName)

# Uninstall. The NSIS uninstaller copies itself to a temporary folder and returns at once: wait for the app to go.
$remove = Start-Process -FilePath $uninstaller -ArgumentList '/S' -Wait -PassThru
if ($remove.ExitCode -ne 0) { Fail "the uninstaller ended with $($remove.ExitCode)" }
for ($i = 0; $i -lt 60 -and (Test-Path $exe); $i++) { Start-Sleep -Seconds 1 }
if (Test-Path $exe) { Fail "PDFoundry.exe is still there after uninstalling" }
# The keys go last, a moment after the program.
$gone = { -not (Test-Path $key) -and ($others.Count -gt 0 -or -not (Test-Path $publisher)) }
for ($i = 0; $i -lt 20 -and -not (& $gone); $i++) { Start-Sleep -Seconds 1 }
if (-not (& $gone)) { Fail "the uninstaller left its registry key behind: $(if (Test-Path $key) { $key } else { $publisher })" }
foreach ($other in $others) {
  if (-not (Test-Path (Join-Path $publisher $other))) { Fail "the uninstaller removed the key of another app: $other" }
}
Write-Output "registry key removed (other apps' keys still there: $($others.Count))"

# The file type. Its key is shared with other programs: nothing of ours may stay, and nothing of theirs may go.
$type = 'HKCU:\Software\Classes\.pdf'
$class = 'PDF document' # the name in tauri.conf.json
function TypeNow { if (Test-Path $type) { (Get-Item $type).GetValue('') } }
function SetType([string] $to) { if (-not (Test-Path $type)) { $null = New-Item $type }; Set-Item $type $to }
function Run([string] $file) {
  $run = Start-Process -FilePath $file -ArgumentList '/S' -Wait -PassThru
  if ($run.ExitCode -ne 0) { Fail "$file ended with $($run.ExitCode)" }
}
function CheckType([string] $case, [string] $want) {
  # The uninstaller works on for a moment after it returned.
  $right = { -not (Test-Path $uninstaller) -and -not (Test-Path "HKCU:\Software\Classes\$class") -and
    "$(TypeNow)" -eq $want -and -not ((Test-Path $type) -and (Get-Item $type).Property -contains "${class}_backup") -and
    ($want -or -not (Test-Path $type) -or (Get-Item $type).SubKeyCount -or (Get-Item $type).ValueCount) -and
    ($want -or -not (Test-Path $type) -or (Get-Item $type).Property -notcontains '(default)') }
  for ($i = 0; $i -lt 20 -and -not (& $right); $i++) { Start-Sleep -Seconds 1 }
  if (-not (& $right)) {
    Get-Item $type -ErrorAction SilentlyContinue | Out-String | Write-Output
    Fail "the .pdf file type after uninstalling ($case): '$(TypeNow)', not '$want', or something of ours stayed"
  }
  Write-Output ".pdf after uninstalling, ${case}: as it was ('$want')"
}
$new = (Resolve-Path $Installer).Path
CheckType 'installed as above' $typeBefore
try {
  SetType 'Smoke.Before'
  Run $new; Run $new # twice: an update installs over the version before
  if ((TypeNow) -ne $class) { Fail "the installer did not take .pdf: '$(TypeNow)'" }
  Run $uninstaller
  CheckType 'another program had it' 'Smoke.Before'
  Run $new
  SetType 'Smoke.Since'
  Run $uninstaller
  CheckType 'another program took it over' 'Smoke.Since'
} finally {
  if ($typeBefore) { SetType $typeBefore } elseif (Test-Path $type) {
    $null = reg delete 'HKCU\Software\Classes\.pdf' /ve /f 2>&1 # Remove-ItemProperty can't remove a default value
    if (-not (Get-Item $type).SubKeyCount -and -not (Get-Item $type).ValueCount) { Remove-Item $type }
  }
}
Write-Output "uninstalled; ok: $Installer"
