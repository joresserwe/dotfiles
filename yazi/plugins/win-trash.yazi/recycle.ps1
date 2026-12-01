$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class Recycle {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SHFILEOPSTRUCT {
        public IntPtr hwnd;
        public uint wFunc;
        public string pFrom;
        public string pTo;
        public ushort fFlags;
        [MarshalAs(UnmanagedType.Bool)] public bool fAnyOperationsAborted;
        public IntPtr hNameMappings;
        public string lpszProgressTitle;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHFileOperation(ref SHFILEOPSTRUCT op);

    const uint FO_DELETE = 3;
    const ushort FOF_SILENT = 0x4, FOF_NOCONFIRMATION = 0x10, FOF_ALLOWUNDO = 0x40,
        FOF_NOERRORUI = 0x400, FOF_WANTNUKEWARNING = 0x4000;

    public static int Run(string[] paths) {
        var op = new SHFILEOPSTRUCT {
            wFunc = FO_DELETE,
            pFrom = string.Join("\0", paths) + "\0\0",
            fFlags = (ushort)(FOF_SILENT | FOF_NOCONFIRMATION | FOF_ALLOWUNDO | FOF_NOERRORUI | FOF_WANTNUKEWARNING),
        };
        int rc = SHFileOperation(ref op);
        if (rc != 0) return rc;
        return op.fAnyOperationsAborted ? -1 : 0;
    }
}
'@

$rc = [Recycle]::Run([string[]]$args)
if ($rc -eq -1) {
    [Console]::Error.WriteLine('aborted')
    exit 2
}
if ($rc -ne 0) {
    [Console]::Error.WriteLine(('SHFileOperation 0x{0:X}' -f $rc))
    exit 1
}
