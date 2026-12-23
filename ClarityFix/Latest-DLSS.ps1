# Lets Silver Palace use the newest DLSS the NVIDIA driver has downloaded, instead of the older files
# that come with the game, and picks Ray Reconstruction's AI model. No app needed: this sets the
# driver's own per-game DLSS override, the one the NVIDIA app shows. No game file is touched.
#   powershell -ExecutionPolicy Bypass -File Latest-DLSS.ps1             newest files, model F (DLSS 4.5)
#   powershell -ExecutionPolicy Bypass -File Latest-DLSS.ps1 -Preset E   newest files, model E
#   powershell -ExecutionPolicy Bypass -File Latest-DLSS.ps1 -Undo       back to the game's own files
# Run it with the game closed. IDs, values and layouts: NVIDIA's nvapi.h and NvApiDriverSettings.h.
param([ValidateSet("D", "E", "F")] [string]$Preset = "F", [switch]$Undo)
$ErrorActionPreference = "Stop"

Add-Type @"
using System; using System.Text; using System.Runtime.InteropServices;
public static class DlssOverride {
  const string Exe = "silverpalaceclient-win64-shipping.exe";
  const int NotFound = -160; // the setting is not in the profile
  [DllImport("nvapi64.dll", EntryPoint = "nvapi_QueryInterface", CallingConvention = CallingConvention.Cdecl)] static extern IntPtr Query(uint id);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Plain();
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Create(out IntPtr session);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int OnSession(IntPtr session);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int FindApp(IntPtr session, byte[] name, out IntPtr profile, byte[] app);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Set(IntPtr session, IntPtr profile, byte[] setting);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Get(IntPtr session, IntPtr profile, uint id, byte[] setting);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Delete(IntPtr session, IntPtr profile, uint id);
  static T F<T>(uint id) {
    IntPtr p = Query(id);
    if (p == IntPtr.Zero) throw new Exception("this driver lacks a function this needs (" + id.ToString("x8") + ")");
    return (T)(object)Marshal.GetDelegateForFunctionPointer(p, typeof(T));
  }
  static byte[] Struct(int size) { byte[] b = new byte[size]; BitConverter.GetBytes(size | 1 << 16).CopyTo(b, 0); return b; }
  static void Check(int result, string what) {
    if (result == -137) throw new Exception(what + ": needs administrator rights");
    if (result != 0) throw new Exception(what + ": driver error " + result);
  }
  static IntPtr Open(out IntPtr profile) {
    IntPtr session;
    Check(F<Plain>(0x0150e828)(), "starting");
    Check(F<Create>(0x0694d52e)(out session), "session");
    Check(F<OnSession>(0x375dbd6b)(session), "reading the driver's profiles");
    byte[] name = new byte[4096]; Encoding.Unicode.GetBytes(Exe).CopyTo(name, 0);
    Check(F<FindApp>(0xeee566b2)(session, name, out profile, Struct(12296)), "finding Silver Palace's profile (driver too old?)");
    return session;
  }
  static void Close(IntPtr session) { F<OnSession>(0xdad9cff8)(session); F<Plain>(0xd22bdd7e)(); }
  // Sets each setting to its value, or takes it out of the profile (value < 0), and saves.
  public static void Apply(uint[] ids, long[] values) {
    IntPtr profile, session = Open(out profile);
    try {
      for (int i = 0; i < ids.Length; i++) {
        if (values[i] < 0) {
          int r = F<Delete>(0xe4a26362)(session, profile, ids[i]);
          if (r != NotFound) Check(r, "removing a setting");
        } else {
          byte[] s = Struct(12320); // id at 4100, type at 4104 (0 = number), value at 8220
          BitConverter.GetBytes(ids[i]).CopyTo(s, 4100);
          BitConverter.GetBytes((uint)values[i]).CopyTo(s, 8220);
          Check(F<Set>(0x577dd202)(session, profile, s), "changing a setting");
        }
      }
      Check(F<OnSession>(0xfcbc7e14)(session), "saving");
    } finally { Close(session); }
  }
  // A setting's value as saved; -1: not set.
  public static long Read(uint id) {
    IntPtr profile, session = Open(out profile);
    try {
      byte[] s = Struct(12320);
      int r = F<Get>(0x73bf8338)(session, profile, id, s);
      if (r == NotFound) return -1;
      Check(r, "reading a setting");
      return BitConverter.ToUInt32(s, 8220);
    } finally { Close(session); }
  }
}
"@

$Wanted = [ordered]@{
    "Ray Reconstruction: newest file" = 0x10E41E02, 1
    "Ray Reconstruction: model"       = 0x10E41DF7, (" DEF".IndexOf($Preset) + 3)
    "Super Resolution: newest file"   = 0x10E41E01, 1
}
if ($Undo) { foreach ($k in @($Wanted.Keys)) { $Wanted[$k] = $Wanted[$k][0], -1 } }
[DlssOverride]::Apply([uint32[]]($Wanted.Values | % { $_[0] }), [long[]]($Wanted.Values | % { $_[1] }))
foreach ($k in $Wanted.Keys) {
    $now = [DlssOverride]::Read($Wanted[$k][0])
    if ($now -ne $Wanted[$k][1]) { throw "$k was not saved (is $now)" }
    "{0}: {1}" -f $k, $(if ($now -lt 0) { "the game's own" } elseif ($k -like "*model") { $Preset } else { "on" })
}
$Models = "$env:ProgramData\NVIDIA\NGX\models\dlssd\versions"
$Newest = Get-ChildItem $Models -Recurse -Filter "*_E658700.bin" -ErrorAction SilentlyContinue | % { $_.VersionInfo.FileVersion -replace ",", "." } | sort { [version]$_ } | select -Last 1
if (-not $Undo) { "The driver's Ray Reconstruction file: " + $(if ($Newest) { $Newest } else { "none downloaded yet; the game keeps using its own until the driver gets one" }) }
"Done. Takes effect the next time the game starts."
