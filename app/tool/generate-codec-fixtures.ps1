param(
  [Parameter(Mandatory=$true)][string]$FfmpegBin,
  [Parameter(Mandatory=$true)][string]$OutputDirectory
)
# Offline development only. No FFmpeg/x264/x265 code is shipped in the app.
$ErrorActionPreference='Stop'
$ff=Join-Path $FfmpegBin 'ffmpeg.exe'
$probe=Join-Path $FfmpegBin 'ffprobe.exe'
$folder=[IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Force -Path $folder | Out-Null
function Run-Ffmpeg([string[]]$Arguments) {
  & $ff -hide_banner -loglevel error -y @Arguments
  if ($LASTEXITCODE -ne 0) { throw 'Fixture generation failed' }
}
function Generate-Hevc([string]$Name,[string]$Size,[int]$Frames,[string]$Pixel,[string]$Vui,[string]$Primary,[string]$Transfer,[string]$Matrix) {
  Run-Ffmpeg @('-f','lavfi','-i',"testsrc2=size=${Size}:rate=30",'-f','lavfi','-i','sine=frequency=440:sample_rate=48000',
    '-frames:v',"$Frames",'-t',($Frames/30).ToString([Globalization.CultureInfo]::InvariantCulture),
    '-c:v','libx265','-preset','ultrafast','-x265-params',"pools=1:frame-threads=1:bframes=0:keyint=30:${Vui}:range=limited",
    '-pix_fmt',$Pixel,'-tag:v','hvc1','-color_primaries',$Primary,'-color_trc',$Transfer,'-colorspace',$Matrix,
    '-color_range','tv','-c:a','aac','-ac','2','-b:a','128k','-movflags','+faststart',(Join-Path $folder $Name))
}
$sdr='colorprim=1:transfer=1:colormatrix=1'
Generate-Hevc 'hevc8-hvc1.mp4' '320x180' 30 'yuv420p' $sdr 'bt709' 'bt709' 'bt709'
Generate-Hevc 'hevc8-1080p.mp4' '1920x1080' 90 'yuv420p' $sdr 'bt709' 'bt709' 'bt709'
Generate-Hevc 'hevc10-sdr.mp4' '320x180' 15 'yuv420p10le' $sdr 'bt709' 'bt709' 'bt709'
Generate-Hevc 'hevc10-hdr.mp4' '320x180' 15 'yuv420p10le' 'colorprim=9:transfer=18:colormatrix=9' 'bt2020' 'arib-std-b67' 'bt2020nc'
Generate-Hevc 'hevc8-unspecified.mp4' '320x180' 30 'yuv420p' 'colorprim=2:transfer=2:colormatrix=1' 'unknown' 'unknown' 'bt709'
$source=Join-Path $folder 'hevc8-hvc1.mp4'
Run-Ffmpeg @('-i',$source,'-c','copy','-tag:v','hev1',"$folder/hevc8-hev1.mp4")
Run-Ffmpeg @('-display_rotation:v:0','90','-i',$source,'-c','copy',"$folder/hevc8-rotate90.mp4")
"1`n00:00:00,000 --> 00:00:00,900`nOwn subtitle fixture`n" | Set-Content -LiteralPath "$folder/subtitle.srt" -Encoding utf8
Run-Ffmpeg @('-i',$source,'-i',"$folder/subtitle.srt",'-map','0:v','-map','0:a','-map','1','-c:v','copy','-c:a','copy','-c:s','mov_text',"$folder/hevc8-subtitles.mp4")
Run-Ffmpeg @('-i',$source,'-c:v','copy','-c:a','libmp3lame','-ar','48000','-ac','2','-b:a','128k',"$folder/hevc8-mp3.mp4")
Run-Ffmpeg @('-i',"$folder/hevc8-mp3.mp4",'-c:v','libx264','-preset','ultrafast','-crf','38','-x264-params','colorprim=bt709:transfer=bt709:colormatrix=bt709:bframes=0','-c:a','copy','-tag:v','avc1',"$folder/h264-mp3-output.mp4")
$manifest=foreach($file in Get-ChildItem -LiteralPath $folder -Filter '*.mp4') {
  $raw=& $probe -v error -show_streams -show_format -of json $file.FullName
  if ($LASTEXITCODE -ne 0) { throw 'Fixture probe failed' }
  [ordered]@{name=$file.Name;bytes=$file.Length;sha256=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant();probe=($raw|ConvertFrom-Json)}
}
$manifest | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath "$folder/manifest.json" -Encoding utf8
Write-Output "Generated own test patterns in $folder. Inspect raw HEVC VUI and rotation before embedding fixtures."
