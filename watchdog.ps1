# watchdog.ps1 - legacy PowerShell logon agent (kept for older installs).
# New installs use the native payload/watchdog.exe agent instead.
# Runs at logon from a hidden random folder, waits for HD-Player.exe and
# loads msftedit_1.dll next to this script once per emulator start.
$ErrorActionPreference = 'SilentlyContinue'

$dll = Join-Path $PSScriptRoot 'msftedit_1.dll'
if (-not (Test-Path -LiteralPath $dll)) { return }

Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class HostCtl
{
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr VirtualAllocEx(IntPtr h, IntPtr addr, UIntPtr size, uint type, uint prot);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool WriteProcessMemory(IntPtr h, IntPtr addr, byte[] buf, UIntPtr size, out UIntPtr written);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool VirtualFreeEx(IntPtr h, IntPtr addr, UIntPtr size, uint type);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr GetProcAddress(IntPtr mod, string name);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool Thread32First(IntPtr snap, ref THREADENTRY32 te);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool Thread32Next(IntPtr snap, ref THREADENTRY32 te);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenThread(uint access, bool inherit, uint tid);
    [DllImport("ntdll.dll")] static extern int NtCreateThreadEx(out IntPtr h, uint access, IntPtr attr, IntPtr proc, IntPtr start, IntPtr arg, uint flags, UIntPtr zeroBits, UIntPtr stackSize, UIntPtr maxStack, IntPtr attrList);
    [DllImport("ntdll.dll")] static extern int NtQueueApcThread(IntPtr thread, IntPtr routine, IntPtr arg, IntPtr a, IntPtr b);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr OpenFileMapping(uint access, bool inherit, string name);

    [StructLayout(LayoutKind.Sequential)]
    struct THREADENTRY32
    {
        public uint dwSize;
        public uint cntUsage;
        public uint th32ThreadID;
        public uint th32OwnerProcessID;
        public int tpBasePri;
        public int tpDeltaPri;
        public uint dwFlags;
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int NtCreateThreadExFn(out IntPtr h, uint access, IntPtr attr, IntPtr proc, IntPtr start, IntPtr arg, uint flags, UIntPtr zeroBits, UIntPtr stackSize, UIntPtr maxStack, IntPtr attrList);

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int NtQueueApcThreadFn(IntPtr thread, IntPtr routine, IntPtr arg, IntPtr a, IntPtr b);

    public static bool IsUp()
    {
        IntPtr h = OpenFileMapping(0x0004, false, "Local\\EdgeUpdSt");
        if (h == IntPtr.Zero) return false;
        CloseHandle(h);
        return true;
    }

    public static bool Attach(int pid, string path)
    {
        IntPtr h = OpenProcess(0x043A, false, pid);
        if (h == IntPtr.Zero) return false;

        byte[] b = Encoding.Unicode.GetBytes(path + "\0");
        IntPtr r = VirtualAllocEx(h, IntPtr.Zero, (UIntPtr)b.Length, 0x3000, 0x04);
        if (r == IntPtr.Zero) { CloseHandle(h); return false; }
        UIntPtr w;
        if (!WriteProcessMemory(h, r, b, (UIntPtr)b.Length, out w))
        {
            VirtualFreeEx(h, r, UIntPtr.Zero, 0x8000);
            CloseHandle(h);
            return false;
        }

        IntPtr k32 = GetModuleHandle("kernel32.dll");
        IntPtr fn = (k32 == IntPtr.Zero) ? IntPtr.Zero : GetProcAddress(k32, "LoadLibraryW");
        if (fn == IntPtr.Zero)
        {
            VirtualFreeEx(h, r, UIntPtr.Zero, 0x8000);
            CloseHandle(h);
            return false;
        }

        bool ok = false;
        bool freed = false;
        IntPtr ntd = GetModuleHandle("ntdll.dll");
        if (ntd != IntPtr.Zero)
        {
            IntPtr pCreate = GetProcAddress(ntd, "NtCreateThreadEx");
            if (pCreate != IntPtr.Zero)
            {
                NtCreateThreadExFn nt = (NtCreateThreadExFn)Marshal.GetDelegateForFunctionPointer(pCreate, typeof(NtCreateThreadExFn));
                IntPtr t = IntPtr.Zero;
                int st = nt(out t, 0x1FFFFF, IntPtr.Zero, h, fn, r, 0, UIntPtr.Zero, UIntPtr.Zero, UIntPtr.Zero, IntPtr.Zero);
                if (st == 0 && t != IntPtr.Zero)
                {
                    if (WaitForSingleObject(t, 15000) == 0) freed = true;
                    CloseHandle(t);
                    ok = true;
                }
            }
            if (!ok)
            {
                IntPtr pApc = GetProcAddress(ntd, "NtQueueApcThread");
                if (pApc != IntPtr.Zero)
                {
                    NtQueueApcThreadFn apc = (NtQueueApcThreadFn)Marshal.GetDelegateForFunctionPointer(pApc, typeof(NtQueueApcThreadFn));
                    IntPtr snap = CreateToolhelp32Snapshot(0x00000004, 0);
                    if (snap != IntPtr.Zero && snap != new IntPtr(-1))
                    {
                        THREADENTRY32 te = new THREADENTRY32();
                        te.dwSize = (uint)Marshal.SizeOf(typeof(THREADENTRY32));
                        bool any = false;
                        if (Thread32First(snap, ref te))
                        {
                            do
                            {
                                if (te.th32OwnerProcessID == (uint)pid)
                                {
                                    IntPtr th = OpenThread(0x0010, false, te.th32ThreadID);
                                    if (th != IntPtr.Zero)
                                    {
                                        apc(th, fn, r, IntPtr.Zero, IntPtr.Zero);
                                        CloseHandle(th);
                                        any = true;
                                    }
                                }
                            } while (Thread32Next(snap, ref te));
                        }
                        CloseHandle(snap);
                        if (any)
                        {
                            System.Threading.Thread.Sleep(3000);
                            ok = true;
                        }
                    }
                }
            }
        }
        if (!ok || freed) VirtualFreeEx(h, r, UIntPtr.Zero, 0x8000);
        CloseHandle(h);
        return ok;
    }
}
'@

while ($true) {
    $p = Get-Process HD-Player -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p -and -not [HostCtl]::IsUp()) {
        [HostCtl]::Attach($p.Id, $dll) | Out-Null
    }
    Start-Sleep -Seconds 4
}
