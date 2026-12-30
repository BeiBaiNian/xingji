param([switch]$SkipTests)
. "$PSScriptRoot\release_temp.ps1"
. "$PSScriptRoot\version.ps1"
# Flutter, MSVC and Inno Setup write progress and notices to stderr. Keep a
# redirected or merged build log from turning those notices into terminating
# errors; every step below still checks its own exit code.
$ErrorActionPreference = 'Continue'

Invoke-XingJiRelease -Build {
  Get-XingJiDependencies
  Invoke-XingJiTool $FlutterExe @('analyze', '--no-pub') 'Static analysis failed'
  $VsWhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  $VsInstance = & $VsWhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -format json | ConvertFrom-Json | Select-Object -First 1
  $VsRoot = $VsInstance.installationPath
  if (-not $VsRoot) { throw 'Visual Studio or Build Tools with the C++ x64 toolchain was not found' }
  $portableVsWhere = Join-Path $ToolRoot 'vswhere-shim\Microsoft Visual Studio\Installer\vswhere.exe'
  if ($VsWhere -eq $portableVsWhere -and -not $env:CMAKE_TOOLCHAIN_FILE) {
    $v = [version]$VsInstance.installationVersion
    $buildVersion = [version]::new($v.Major, $v.Minor, [Math]::Max(0, $v.Build), [Math]::Max(0, $v.Revision))
    $env:XINGJI_PORTABLE_VS_INSTANCE = "$($VsRoot.Replace('\','/')),version=$buildVersion"
    $env:CMAKE_TOOLCHAIN_FILE = Join-Path $PSScriptRoot 'portable_msvc.cmake'
  }

  # Use the MSVC Rust toolchain when installed (even if GNU is the host default),
  # and keep Cargo's build directory in the release temp dir so tests/binaries
  # are never affected by workspace integrity labels.
  $CargoToolchain = @()
  $rustupList = & rustup toolchain list 2>$null
  if ($rustupList -match 'stable-x86_64-pc-windows-msvc') {
    $CargoToolchain = @('+stable-x86_64-pc-windows-msvc')
  }
  $MsvcRoot = Get-ChildItem -LiteralPath (Join-Path $VsRoot 'VC\Tools\MSVC') -Directory |
    Sort-Object Name -Descending | Select-Object -First 1
  if (-not $MsvcRoot) { throw 'MSVC toolset directory not found' }
  $MsvcBin = Join-Path $MsvcRoot.FullName 'bin\Hostx64\x64'
  $MsvcLink = Join-Path $MsvcBin 'link.exe'
  $MsvcLib = Join-Path $MsvcRoot.FullName 'lib\x64'
  $SdkRoots = @()
  $kitsReg = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows Kits\Installed Roots' -ErrorAction SilentlyContinue
  if ($kitsReg -and $kitsReg.KitsRoot10) { $SdkRoots += $kitsReg.KitsRoot10 }
  $SdkRoots += @("${env:ProgramFiles(x86)}\Windows Kits\10", "$env:ProgramFiles\Windows Kits\10", 'D:\Windows Kits\10')
  $SdkRoot = $SdkRoots | Where-Object { $_ -and (Test-Path -LiteralPath (Join-Path $_ 'Lib') -PathType Container) } | Select-Object -First 1
  if (-not $SdkRoot) { throw 'Windows 10/11 SDK not found' }
  $SdkVersion = Get-ChildItem -LiteralPath (Join-Path $SdkRoot 'Lib') -Directory |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'um\x64\kernel32.lib') } |
    Sort-Object Name -Descending | Select-Object -First 1
  if (-not $SdkVersion) { throw 'Windows SDK x64 libraries not found' }
  $SdkBin = Join-Path $SdkRoot "bin\$($SdkVersion.Name)\x64"
  $SdkRc = Join-Path $SdkBin 'rc.exe'
  $SdkUcrtLib = Join-Path $SdkVersion.FullName 'ucrt\x64'
  $SdkUmLib = Join-Path $SdkVersion.FullName 'um\x64'

  $SavedCargoEnv = @{}
  foreach ($k in 'PATH','LIB','WindowsSdkDir','CARGO_TARGET_DIR','CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER','XINGJI_RC','XINGJI_VERSION','XINGJI_BUILD') {
    $SavedCargoEnv[$k] = [Environment]::GetEnvironmentVariable($k)
  }
  try {
    $env:PATH = "$MsvcBin;$SdkBin;$env:PATH"
    $env:LIB = "$MsvcLib;$SdkUcrtLib;$SdkUmLib"
    $env:WindowsSdkDir = $SdkRoot
    $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER = $MsvcLink
    if (Test-Path -LiteralPath $SdkRc -PathType Leaf) { $env:XINGJI_RC = $SdkRc }
    $DaemonTargetDir = Join-Path $env:TEMP 'cargo-target'
    $env:CARGO_TARGET_DIR = $DaemonTargetDir
    $env:XINGJI_VERSION = $AppVersion
    $env:XINGJI_BUILD = "$BuildNumber"

    if (-not $SkipTests) {
      Invoke-XingJiTool $FlutterExe @('test', '--no-pub', '--concurrency=1') 'Tests failed'
      Invoke-XingJiTool 'cargo' ($CargoToolchain + @('test', '--target', 'x86_64-pc-windows-msvc', '--manifest-path', '.\windows\reminder_daemon\Cargo.toml')) 'Reminder daemon tests failed'
    }
    Invoke-XingJiTool $FlutterExe @('build', 'windows', '--release', '--no-pub', '--target=lib/main.dart') 'Windows build failed'
    # Native reminder daemon (needs the Rust MSVC toolchain on the build machine only).
    Invoke-XingJiTool 'cargo' ($CargoToolchain + @('build', '--release', '--target', 'x86_64-pc-windows-msvc', '--manifest-path', '.\windows\reminder_daemon\Cargo.toml')) 'Reminder daemon build failed'
    $ReleaseDirectory = (Resolve-Path '.\build\windows\x64\runner\Release' -ErrorAction Stop).Path
    Copy-Item -LiteralPath (Join-Path $DaemonTargetDir 'x86_64-pc-windows-msvc\release\xingji_reminder.exe') -Destination $ReleaseDirectory -Force -ErrorAction Stop
  } finally {
    foreach ($k in $SavedCargoEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $SavedCargoEnv[$k]) }
  }
  $RuntimeDirectory = Get-ChildItem -LiteralPath (Join-Path $VsRoot 'VC\Redist\MSVC') -Directory |
    Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'x64\Microsoft.VC143.CRT' } |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  if (-not $RuntimeDirectory) { throw 'MSVC redistributable DLLs not found' }
  Get-ChildItem -LiteralPath $RuntimeDirectory -Filter '*.dll' -ErrorAction Stop | Copy-Item -Destination $ReleaseDirectory -ErrorAction Stop
  & "$PSScriptRoot\collect_notices.ps1"
  if (-not $IsccExe) {
    throw 'Inno Setup compiler not found. Install Inno Setup or set XINGJI_ISCC to ISCC.exe.'
  }
  Invoke-XingJiTool $IsccExe @('.\installer\xingji.iss', "/DDistDir=$DistRoot", "/DAppVersion=$AppVersion", "/DAppBuild=$BuildNumber") 'Installer compilation failed'
  & "$PSScriptRoot\package_release.ps1" -Version $AppVersion
}
