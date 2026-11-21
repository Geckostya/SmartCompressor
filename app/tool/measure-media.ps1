param(
  [Parameter(Mandatory)][ValidateSet('android','windows')][string]$PlatformName,
  [Parameter(Mandatory)][ValidateSet('photo-30mp.jpg','photo-240mp.jpg','tos-720-real.mp4','tos-4k-real.mp4','tos-720-aac.mp4','tos-4k-aac.mp4')][string]$Fixture,
  [Parameter(Mandatory)][string]$OutputDirectory,
  [Parameter(Mandatory)][string]$FixtureRoot,
  [string]$Serial='emulator-5582'
)
$ErrorActionPreference='Stop'
$app=(Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$sdk=if ($env:ANDROID_SDK_ROOT) {$env:ANDROID_SDK_ROOT} elseif ($env:ANDROID_HOME) {$env:ANDROID_HOME} else {Join-Path $env:LOCALAPPDATA 'Android\Sdk'}
$adb=Join-Path $sdk 'platform-tools\adb.exe'
$flutter=(Get-Command flutter -ErrorAction Stop).Source
$cmd=Join-Path $env:SystemRoot 'System32\cmd.exe'
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Use a fresh measurement directory' }
New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
if ($PlatformName -eq 'android' -and (& $adb -s $Serial shell getprop ro.kernel.qemu).Trim() -ne '1') {
  throw 'Only a disposable emulator is allowed'
}
$device=if ($PlatformName -eq 'android') {$Serial} else {'windows'}
$out=Join-Path $OutputDirectory 'stdout.log'
$err=Join-Path $OutputDirectory 'stderr.log'
$arguments=@('/d','/c',$flutter,'test','--no-uninstall',
 'integration_test/resource_benchmark_test.dart','-d',$device,'--reporter','expanded',
 '--dart-define=SC_RESOURCE_BENCH=true',"--dart-define=SC_BENCH_FILE=$Fixture",
 "--dart-define=SC_BENCH_ROOT=$FixtureRoot")
$process=Start-Process -FilePath $cmd -ArgumentList $arguments -WindowStyle Hidden -WorkingDirectory $app -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
$watch=[Diagnostics.Stopwatch]::StartNew()
$metrics=@{platform=$PlatformName;device=$device;fixture=$Fixture;rootProcess=$process.Id;sampleIntervalSeconds=0.1;
 peakSumWorkingSetBytes=0L;peakSumPrivateBytes=0L;peakAppRssBytes=0L;peakAppPssBytes=0L;peakCodecPssBytes=0L;samples=0;processes=@{};errors=0}
$parents=@{}
function Is-Owned([int]$candidate) {
  $seen=@{}
  while ($candidate -gt 0 -and !$seen.ContainsKey($candidate)) {
    if ($candidate -eq $process.Id) { return $true }
    $seen[$candidate]=$true
    if (!$parents.ContainsKey($candidate)) {
      $entry=Get-CimInstance Win32_Process -Filter "ProcessId=$candidate" -ErrorAction SilentlyContinue
      $parents[$candidate]=if ($entry) {[int]$entry.ParentProcessId} else {0}
    }
    $candidate=$parents[$candidate]
  }
  return $false
}
$stream=[IO.StreamWriter]::new((Join-Path $OutputDirectory 'samples.jsonl'),$false,[Text.UTF8Encoding]::new($false))
$lastPss=-10.0
try {
  while (!$process.HasExited) {
    if ($watch.Elapsed.TotalSeconds -gt 5400) { throw 'Benchmark harness exceeded 90 minutes' }
    $log=if (Test-Path $out) { Get-Content -LiteralPath $out -Raw } else {''}
    if ($log -and $log.Contains('SC_BENCH_BEGIN')) {
      $row=@{seconds=$watch.Elapsed.TotalSeconds;processes=@()}
      if ($PlatformName -eq 'windows') {
        $sumWorking=0L; $sumPrivate=0L
        foreach ($item in Get-Process -Name smart_compressor,sc_media_worker -ErrorAction SilentlyContinue) {
          if (!(Is-Owned $item.Id)) { continue }
          try {
            $item.Refresh()
            $key=[string]$item.Id
            $entry=@{name=$item.ProcessName;id=$item.Id;workingSet=$item.WorkingSet64;privateBytes=$item.PrivateMemorySize64;peakWorkingSet=$item.PeakWorkingSet64;peakPagedBytes=$item.PeakPagedMemorySize64}
            if (!$metrics.processes.ContainsKey($key) -or $entry.peakWorkingSet -gt $metrics.processes[$key].peakWorkingSet) { $metrics.processes[$key]=$entry }
            $row.processes+=,$entry
            $sumWorking+=$entry.workingSet; $sumPrivate+=$entry.privateBytes
          } catch { $metrics.errors++ }
        }
        $metrics.peakSumWorkingSetBytes=[Math]::Max($metrics.peakSumWorkingSetBytes,$sumWorking)
        $metrics.peakSumPrivateBytes=[Math]::Max($metrics.peakSumPrivateBytes,$sumPrivate)
      } else {
        $ids=(& $adb -s $Serial shell pidof com.example.smart_compressor 2>$null) -join ' '
        if ($ids -match '^\s*([0-9]+)\s*$') {
          $appId=[int]$Matches[1]
          $status=(& $adb -s $Serial exec-out run-as com.example.smart_compressor cat "/proc/$appId/status" 2>$null) -join "`n"
          $entry=@{name='app';id=$appId}
          foreach ($field in @('VmRSS','VmHWM')) {
            if ($status -match "(?m)^${field}:\s*([0-9]+) kB") { $entry[$field]=[long]$Matches[1]*1024 }
          }
          if ($entry.ContainsKey('VmHWM')) { $metrics.peakAppRssBytes=[Math]::Max($metrics.peakAppRssBytes,$entry.VmHWM) }
          if ($watch.Elapsed.TotalSeconds-$lastPss -ge 2) {
            $memory=(& $adb -s $Serial shell dumpsys meminfo $appId 2>$null) -join "`n"
            if ($memory -match '(?m)^\s*TOTAL\s+([0-9]+)') {
              $entry['pssBytes']=[long]$Matches[1]*1024
              $metrics.peakAppPssBytes=[Math]::Max($metrics.peakAppPssBytes,$entry.pssBytes)
            }
            $codecPss=0L
            foreach ($service in @('media.codec','media.swcodec')) {
              $serviceId=((& $adb -s $Serial shell pidof $service 2>$null) -join ' ').Trim()
              if ($serviceId -notmatch '^[0-9]+$') { continue }
              $details=(& $adb -s $Serial shell dumpsys meminfo $serviceId 2>$null) -join "`n"
              if ($details -match '(?m)^\s*TOTAL\s+([0-9]+)') { $codecPss+=[long]$Matches[1]*1024 }
            }
            $entry['codecPssBytes']=$codecPss
            $metrics.peakCodecPssBytes=[Math]::Max($metrics.peakCodecPssBytes,$codecPss)
            $lastPss=$watch.Elapsed.TotalSeconds
          }
          $row.processes+=,$entry
        }
      }
      $metrics.samples++
      $stream.WriteLine(($row|ConvertTo-Json -Depth 6 -Compress)); $stream.Flush()
    }
    Start-Sleep -Milliseconds 100
    $process.Refresh()
  }
  $process.WaitForExit()
  $metrics.exitCode=$process.ExitCode
} finally {
  $stream.Dispose()
  $metrics.elapsedSeconds=$watch.Elapsed.TotalSeconds
  $metrics|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $OutputDirectory 'memory.json') -Encoding UTF8
}
Get-Content -LiteralPath $out -Tail 8
Get-Content -LiteralPath $err -Tail 5
Write-Output "Memory: $(Join-Path $OutputDirectory 'memory.json')"
exit $process.ExitCode
