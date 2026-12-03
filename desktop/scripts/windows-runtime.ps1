param(
    [Parameter(Mandatory)][string]$Bridge,
    [Parameter(Mandatory)][string]$Package,
    [Parameter(Mandatory)][string]$Version
)

$ErrorActionPreference = 'Stop'
$bridgePath = (Resolve-Path -LiteralPath $Bridge).Path
$packagePath = (Resolve-Path -LiteralPath $Package).Path
$target = swift -print-target-info | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Could not resolve Swift runtime paths' }
$runtimeSuffix = '[\\/]Runtimes[\\/]' + [regex]::Escape($Version) + '[\\/]usr[\\/]bin[\\/]?$'
$runtimePath = @($target.paths.runtimeLibraryPaths | Where-Object { $_ -match $runtimeSuffix } | Select-Object -Unique)
if ($runtimePath.Count -ne 1) { throw "Expected one Swift $Version runtime in the target metadata" }
$runtimeRoot = (Resolve-Path -LiteralPath $runtimePath[0]).Path.TrimEnd('\') + '\'

function Get-BridgeModules([string]$executable) {
    $demo = '{"action":"new"}' | & $executable | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or !$demo.project) { throw "Bridge startup failed: $executable" }
    $header = @{ project = $demo.project; end = 1 } | ConvertTo-Json -Depth 100 -Compress
    $start = [System.Diagnostics.ProcessStartInfo]::new($executable, '--frames')
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardInputEncoding = [System.Text.UTF8Encoding]::new($false)
    $child = [System.Diagnostics.Process]::Start($start)
    try {
        $child.StandardInput.WriteLine($header)
        $child.StandardInput.WriteLine('{"time":0}')
        $child.StandardInput.Flush()
        $reply = $child.StandardOutput.ReadLineAsync()
        if (!$reply.Wait(12000) -or !$reply.Result) { throw 'The Swift frame worker did not respond' }
        if (!($reply.Result | ConvertFrom-Json).layers) { throw 'The Swift frame worker did not return a layer' }
        $child.Modules | ForEach-Object { $_.FileName }
        $child.StandardInput.Close()
        if (!$child.WaitForExit(5000) -or $child.ExitCode -ne 0) { throw 'The Swift frame worker did not exit cleanly' }
    } finally {
        if (!$child.HasExited) { $child.Kill(); $child.WaitForExit() }
        $child.Dispose()
    }
}

$installedBridge = Join-Path $packagePath 'resources\bridge\ApertureCueBridge.exe'
if (!(Test-Path -LiteralPath $installedBridge -PathType Leaf)) { throw 'The desktop package is missing its bridge' }
$modules = @(Get-BridgeModules $bridgePath)
$libraries = @($modules | Where-Object { $_.StartsWith($runtimeRoot, [StringComparison]::OrdinalIgnoreCase) })
if (!($libraries | Where-Object { [IO.Path]::GetFileName($_) -ieq 'swiftCore.dll' })) {
    throw "The bridge did not load swiftCore.dll from the Swift $Version runtime"
}
foreach ($library in $libraries) {
    if ([IO.Path]::GetExtension($library) -ine '.dll') { throw "Unexpected Swift runtime module: $library" }
    Copy-Item -LiteralPath $library -Destination (Split-Path $installedBridge)
}

$licenses = Join-Path $packagePath 'swift-runtime-licenses'
New-Item -ItemType Directory -Path $licenses | Out-Null
$swiftTag = "swift-$Version-RELEASE"
$notices = [ordered]@{
    'Swift.txt' = "https://raw.githubusercontent.com/swiftlang/swift/$swiftTag/LICENSE.txt"
    'Foundation.txt' = "https://raw.githubusercontent.com/swiftlang/swift-foundation/$swiftTag/LICENSE.md"
    'Corelibs-Foundation.txt' = "https://raw.githubusercontent.com/swiftlang/swift-corelibs-foundation/$swiftTag/LICENSE"
    'Corelibs-Dispatch.txt' = "https://raw.githubusercontent.com/swiftlang/swift-corelibs-libdispatch/$swiftTag/LICENSE"
    'ICU.txt' = 'https://raw.githubusercontent.com/unicode-org/icu/release-76-1/LICENSE'
}
foreach ($notice in $notices.GetEnumerator()) {
    Invoke-WebRequest -Uri $notice.Value -OutFile (Join-Path $licenses $notice.Key)
}
$notices.GetEnumerator() | ForEach-Object { "$($_.Key) $($_.Value)" } |
    Set-Content -LiteralPath (Join-Path $licenses 'Sources.txt')

$oldPath = $env:PATH
try {
    $env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
    $localModules = @(Get-BridgeModules $installedBridge)
    $localRoot = (Split-Path $installedBridge).TrimEnd('\') + '\'
    foreach ($library in $libraries) {
        $expected = Join-Path $localRoot ([IO.Path]::GetFileName($library))
        if ($localModules -inotcontains $expected) { throw "Bridge did not load its app-local runtime library: $expected" }
    }
} finally { $env:PATH = $oldPath }
Write-Host "PASS app-local Swift $Version with toolchain removed from PATH: $($libraries.Count) libraries"
