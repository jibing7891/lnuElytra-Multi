# Build the Flutter app and its Rust bridge for the matching Windows host.
[CmdletBinding()]
param(
    [string] $FlutterRoot = (Join-Path $PSScriptRoot '..\..\target\flutter'),
    [string] $ReleaseZip = (Join-Path $PSScriptRoot '..\..\target\downloads\lnu_elytra-1.0.3-windows-x64.zip')
)
$ErrorActionPreference = 'Stop'
$archive = (Resolve-Path -LiteralPath $ReleaseZip).Path
$root = (Resolve-Path -LiteralPath $FlutterRoot).Path
$flutter = Join-Path $root 'bin\flutter.bat'
$dart = Join-Path $root 'bin\dart.bat'
if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne '03658bc20c43e8b929cebb6b56ea2e6cce9cd7d319f51fcc740a94bbaa3dfc94') {
    throw 'Expected the official v20260828 windows-x64.zip'
}
$env:FLUTTER_ROOT = $root
$env:CI = 'true'
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:NO_PROXY = 'localhost,127.0.0.1'
if (-not $env:PUB_CACHE) {
    $env:PUB_CACHE = Join-Path (Split-Path -Parent $root) 'pub-cache'
}
Push-Location (Join-Path $PSScriptRoot '..')
try {
    & $flutter --no-version-check precache --windows
    if ($LASTEXITCODE) { throw 'Precache failed' }
    & $dart pub get --enforce-lockfile
    if ($LASTEXITCODE) { throw 'Package resolution failed' }
    $native = Join-Path $root 'bin\cache\artifacts\engine\windows-x64-release\flutter_windows.dll'
    $output = Join-Path $PWD ('build\multi-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $output | Out-Null
    Expand-Archive -LiteralPath $archive -DestinationPath $output
    if ((Get-FileHash -LiteralPath $native).Hash -ne (Get-FileHash -LiteralPath "$output\flutter_windows.dll").Hash) {
        throw 'Flutter engine mismatch. Use Flutter 3.47.2 Windows x64.'
    }
    # The official archive contains an older, incompatible Rust bridge.
    $rustTarget = Join-Path $PWD 'rust\target'
    & cargo build --manifest-path rust/Cargo.toml --locked --release --lib --target-dir $rustTarget
    if ($LASTEXITCODE) { throw 'Rust bridge build failed' }
    $bridge = Join-Path $rustTarget 'release\rust_lib_lnu_elytra.dll'
    $env:LNU_TEST_NATIVE_LIBRARY = Join-Path $output 'rust_lib_lnu_elytra.dll'
    Copy-Item -LiteralPath $bridge -Destination $env:LNU_TEST_NATIVE_LIBRARY -Force
    if ((Get-FileHash -LiteralPath $bridge).Hash -ne (Get-FileHash -LiteralPath $env:LNU_TEST_NATIVE_LIBRARY).Hash) {
        throw 'Packaged Rust bridge differs from the release build'
    }
    & $dart analyze lib test
    if ($LASTEXITCODE) { throw 'Static analysis failed' }
    & $flutter --no-version-check test --no-pub -r expanded
    if ($LASTEXITCODE) { throw 'Test suite failed' }
    # Incremental Windows builds can reuse the previous subset when only
    # Dart icon references changed. Regenerate it from this release's code.
    $iconSubset = 'build\flutter_assets\fonts\MaterialIcons-Regular.otf'
    if (Test-Path -LiteralPath $iconSubset -PathType Leaf) {
        Remove-Item -LiteralPath $iconSubset -Force
    }
    & $flutter --no-version-check assemble --output=build '-dTargetPlatform=windows-x64' '-dTrackWidgetCreation=false' '-dBuildMode=release' '-dTargetFile=lib/main.dart' '-dTreeShakeIcons=true' '-dDartObfuscation=false' release_bundle_windows-x64_assets
    if ($LASTEXITCODE) { throw 'Windows AOT build failed' }
    if (-not (Test-Path -LiteralPath $iconSubset -PathType Leaf)) { throw 'Missing Material icon font' }
    Copy-Item -LiteralPath 'build\windows\app.so' -Destination "$output\data\app.so" -Force
    Copy-Item -Path 'build\flutter_assets\*' -Destination "$output\data\flutter_assets" -Recurse -Force
    Copy-Item -LiteralPath 'LICENSE','MULTI_ACCOUNT.md' -Destination $output
    Write-Output "Release folder $output"
} finally {
    Pop-Location
}
