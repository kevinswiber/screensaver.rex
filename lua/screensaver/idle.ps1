# How long ago the person at this PC last touched it, for idle.lua. Windows tells that only to
# programs on the person's own desktop.
#
#   (nothing)      print a line about every second: seconds since any input, then seconds since
#                  input that didn't move the pointer, or the word "service" when this isn't
#                  running on a desktop, and stop
#   -Report FILE   keep the latest line in FILE instead, after the time it was written, for a Rex
#                  server that runs as a Windows service
param([string]$Report)
$ErrorActionPreference = 'Stop'
if ((Get-Process -Id $PID).SessionId -eq 0) { 'service'; exit 0 }
Add-Type -TypeDefinition @'
using System;
using System.Globalization;
using System.Runtime.InteropServices;
public static class ScreensaverIdle {
  [StructLayout(LayoutKind.Sequential)] struct Input { public uint Size; public uint Time; }
  [StructLayout(LayoutKind.Sequential)] struct Point { public int X; public int Y; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref Input input);
  [DllImport("user32.dll")] static extern bool GetCursorPos(out Point point);
  static bool started;
  static uint last, other;
  static Point at;
  // Call this often: input is put down to the pointer when the pointer moved since the last call.
  public static string Look() {
    var input = new Input { Size = 8 };
    if (!GetLastInputInfo(ref input)) return null;
    Point now;
    // Fails while the screen is locked. The pointer then counts as still.
    if (!GetCursorPos(out now)) now = at;
    bool moved = now.X != at.X || now.Y != at.Y;
    if (!started || (input.Time != last && !moved)) other = input.Time;
    started = true; last = input.Time; at = now;
    uint tick = unchecked((uint)Environment.TickCount);
    return string.Format(CultureInfo.InvariantCulture, "{0:F1} {1:F1}",
      unchecked(tick - last) / 1000.0, unchecked(tick - other) / 1000.0);
  }
}
'@
$epoch = New-Object DateTime 1970, 1, 1, 0, 0, 0, ([DateTimeKind]::Utc)
for ($count = 0; ; $count++) {
  $line = [ScreensaverIdle]::Look()
  if ($line -and $count % 4 -eq 0) {
    if ($Report) {
      $time = [long]([DateTime]::UtcNow - $epoch).TotalSeconds
      # A reader may have the file open just now. The next line will do.
      try { [IO.File]::WriteAllText($Report, "$time $line`n") } catch { }
    } else {
      # Fails, and so ends this, once nobody reads it.
      [Console]::Out.WriteLine($line); [Console]::Out.Flush()
    }
  }
  Start-Sleep -Milliseconds 250
}
