param(
    [ValidateSet('integration_test/workspace_navigation_test.dart', 'integration_test/acceptance_test.dart', 'integration_test/comparison_layout_test.dart')]
    [string]$Target = 'integration_test/workspace_navigation_test.dart',
    [ValidateSet('windows-navigation-process', 'windows-core-process', 'windows-comparison-process')]
    [string]$LogName = 'windows-navigation-process'
)
$ErrorActionPreference = 'Stop'
$app = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$pythonw = (Get-Command pythonw.exe -ErrorAction Stop).Source
$flutter = (Get-Command flutter -ErrorAction Stop).Source
$launcher = (Resolve-Path (Join-Path $PSScriptRoot 'run-silent.pyw')).Path
$logDir = Join-Path $app "build/verification/$LogName"
$env:SC_NATIVE_PREVIEW_DIR = Join-Path $app 'build/verification/windows-navigation'
if (Test-Path $logDir) { throw 'Use a fresh checkout for native CI verification' }

$start = [System.Diagnostics.ProcessStartInfo]::new()
$start.FileName = $pythonw
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$arguments = @(
    $launcher, '--cwd', $app, '--log-dir', $logDir,
    '--timeout-seconds', '1200', '--',
    (Join-Path $env:SystemRoot 'System32/cmd.exe'), '/d', '/c',
    $flutter, 'test', $Target,
    '-d', 'windows', '--reporter', 'expanded'
)
if ($Target -eq 'integration_test/comparison_layout_test.dart') {
    $arguments += '--dart-define=SC_COMPARE_REVIEW=true'
}
foreach ($arg in $arguments) { $start.ArgumentList.Add($arg) }
$process = [System.Diagnostics.Process]::Start($start)
$process.WaitForExit()
$resultPath = Join-Path $logDir 'result.json'
$outputPath = Join-Path $logDir 'output.log'
if (Test-Path $outputPath) { Get-Content $outputPath }
if (-not (Test-Path $resultPath)) { throw 'Native test launcher produced no result' }
$result = Get-Content $resultPath -Raw | ConvertFrom-Json
if ($result.error -or $result.timedOut -or $result.code -ne 0) {
    throw "Native Windows check failed: $(Get-Content $resultPath -Raw)"
}
Write-Output "Native Windows check passed: $Target. Not physical-device acceptance."
