$ErrorActionPreference = 'Stop'
$app = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$pythonw = (Get-Command pythonw.exe -ErrorAction Stop).Source
$flutter = (Get-Command flutter -ErrorAction Stop).Source
$launcher = (Resolve-Path (Join-Path $PSScriptRoot 'run-silent.pyw')).Path
$logDir = Join-Path $app 'build/verification/windows-navigation-process'
$env:SC_NATIVE_PREVIEW_DIR = Join-Path $app 'build/verification/windows-navigation'
if (Test-Path $logDir) { throw 'Use a fresh checkout for native CI verification' }

$start = [System.Diagnostics.ProcessStartInfo]::new()
$start.FileName = $pythonw
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
foreach ($arg in @(
    $launcher, '--cwd', $app, '--log-dir', $logDir,
    '--timeout-seconds', '1200', '--',
    (Join-Path $env:SystemRoot 'System32/cmd.exe'), '/d', '/c',
    $flutter, 'test', 'integration_test/workspace_navigation_test.dart',
    '-d', 'windows', '--reporter', 'expanded'
)) { $start.ArgumentList.Add($arg) }
$process = [System.Diagnostics.Process]::Start($start)
$process.WaitForExit()
$resultPath = Join-Path $logDir 'result.json'
$outputPath = Join-Path $logDir 'output.log'
if (Test-Path $outputPath) { Get-Content $outputPath }
if (-not (Test-Path $resultPath)) { throw 'Native test launcher produced no result' }
$result = Get-Content $resultPath -Raw | ConvertFrom-Json
if ($result.error -or $result.timedOut -or $result.code -ne 0) {
    throw "Native navigation check failed: $(Get-Content $resultPath -Raw)"
}
Write-Output 'Native Windows navigation smoke passed. Not physical input or codec acceptance.'
