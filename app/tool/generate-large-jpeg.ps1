param([Parameter(Mandatory)][string]$OutputFile,[int]$Width=16000,[int]$Height=15000)
$ErrorActionPreference='Stop'
if ($OutputFile -notmatch '^[A-Za-z]:[\\/]' -or (Test-Path -LiteralPath $OutputFile)) { throw 'Use a new absolute fixture path' }
if ($Width -le 0 -or $Height -le 0) { throw 'Positive dimensions required' }
$needed=[long]$Width*$Height*8
$available=[long](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory*1024
if ($needed -gt $available/2) { throw 'Not enough physical memory to safely generate this fixture' }
# Use Windows PowerShell 5.1's OS System.Drawing assembly (through run-silent).
Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class DenseJpegFixture {
  public static void Generate(string path, int width, int height) {
    using(var bitmap=new Bitmap(width,height,PixelFormat.Format24bppRgb)) {
      var data=bitmap.LockBits(new Rectangle(0,0,width,height),ImageLockMode.WriteOnly,PixelFormat.Format24bppRgb);
      try {
        var row=new byte[Math.Abs(data.Stride)]; uint state=0x12345678;
        for(int y=0;y<height;y++) {
          for(int x=0;x<width*3;x++) { state^=state<<13; state^=state>>17; state^=state<<5; row[x]=(byte)state; }
          Marshal.Copy(row,0,IntPtr.Add(data.Scan0,y*data.Stride),row.Length);
        }
      } finally { bitmap.UnlockBits(data); }
      using(var parameters=new EncoderParameters(1)) {
        parameters.Param[0]=new EncoderParameter(System.Drawing.Imaging.Encoder.Quality,100L);
        foreach(var codec in ImageCodecInfo.GetImageEncoders()) if(codec.MimeType=="image/jpeg") {
          bitmap.Save(path,codec,parameters); return;
        }
        throw new InvalidOperationException("JPEG encoder unavailable");
      }
    }
  }
}
'@
[DenseJpegFixture]::Generate($OutputFile,$Width,$Height)
Get-Item -LiteralPath $OutputFile | Select-Object Name,Length
Get-FileHash -LiteralPath $OutputFile -Algorithm SHA256
