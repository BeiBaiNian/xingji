# Single source of the release version: pubspec.yaml ("version: x.y.z+n").
#
#   $AppVersion    x.y.z      application / installer / file names
#   $BuildNumber   n          Windows build number (installer file version x.y.z.n)
#   $AndroidBuildNumber       Android versionCode. It must only ever grow so that the
#                             APK keeps upgrading in place, and it is ahead of the
#                             pubspec build number, so it lives in
#                             tool/android_build_number.txt (one integer).
#
# Only assigns variables; safe to dot-source more than once.

. "$PSScriptRoot\paths.ps1"

$PubspecPath = Join-Path $ProjectRoot 'pubspec.yaml'
$VersionLine = Get-Content -LiteralPath $PubspecPath -Encoding UTF8 |
  Where-Object { $_ -match '^version:\s*\d+\.\d+\.\d+\+\d+\s*$' } | Select-Object -First 1
if (-not $VersionLine) { throw "pubspec.yaml has no 'version: x.y.z+n' line." }
$null = $VersionLine -match '^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$'
$AppVersion = $Matches[1]
$BuildNumber = $Matches[2]

$AndroidBuildNumberPath = Join-Path $PSScriptRoot 'android_build_number.txt'
$AndroidBuildNumber = (Get-Content -LiteralPath $AndroidBuildNumberPath -Raw -Encoding UTF8).Trim()
if ($AndroidBuildNumber -notmatch '^\d+$') { throw "tool/android_build_number.txt must contain one integer." }
