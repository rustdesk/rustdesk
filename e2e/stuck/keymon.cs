// Low-level keyboard monitor for #17693: logs every key event it is shown,
// so a later hook that swallows a key hides it from this one.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

public static class KeyMon
{
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string name);
    [StructLayout(LayoutKind.Sequential)] struct KBD { public uint vk, scan, flags, time; public UIntPtr extra; }

    static HookProc proc = Hook;
    static IntPtr hook;
    static StringBuilder log = new StringBuilder();

    static IntPtr Hook(int code, IntPtr w, IntPtr l)
    {
        if (code >= 0)
        {
            var k = (KBD)Marshal.PtrToStructure(l, typeof(KBD));
            int msg = w.ToInt32();
            bool up = msg == 0x101 || msg == 0x105;
            log.AppendFormat("{0} {1:X2} {2:X2} {3:X2} {4} {5}\n", Environment.TickCount, k.vk, k.scan, k.flags, k.extra.ToUInt64(), up ? "up" : "down");
        }
        return CallNextHookEx(hook, code, w, l);
    }

    [STAThread]
    public static int Main(string[] args)
    {
        string outFile = args[0], stopFile = args[1];
        hook = SetWindowsHookEx(13, proc, GetModuleHandle(null), 0);
        File.WriteAllText(outFile + ".ready", hook == IntPtr.Zero ? "fail" : "ok");
        var sw = Stopwatch.StartNew();
        var t = new Timer { Interval = 200 };
        t.Tick += (s, e) => { if (File.Exists(stopFile) || sw.ElapsedMilliseconds > 300000) Application.ExitThread(); };
        t.Start();
        Application.Run();
        UnhookWindowsHookEx(hook);
        File.WriteAllText(outFile, log.ToString());
        return 0;
    }
}
