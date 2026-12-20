// Windows peer probe for issue #13566: a full-screen text box that logs what the session injects (low-level hook,
// with the injected and extended flags), the async Shift state whenever it changes, and the form thread's own view of
// Shift on every key. Shift+Delete opens a Yes/No confirm on another thread, like Explorer's permanent-delete prompt.
using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

public class PeerMon : Form
{
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string name);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] static extern short GetKeyState(int vk);
    [StructLayout(LayoutKind.Sequential)] struct KBD { public uint vk, scan, flags, time; public UIntPtr extra; }

    static HookProc proc;
    static IntPtr hook;
    static StreamWriter w;
    static string stopFile;
    static readonly object lk = new object();

    static void Log(string s)
    {
        lock (lk) { w.WriteLine(DateTime.UtcNow.ToString("HH:mm:ss.fff") + " " + s); w.Flush(); }
    }

    static IntPtr Hook(int code, IntPtr wp, IntPtr lp)
    {
        if (code >= 0)
        {
            var k = (KBD)Marshal.PtrToStructure(lp, typeof(KBD));
            int m = wp.ToInt32();
            Log(string.Format("ll vk={0:X2} sc={1:X2} fl={2:X2} {3}", k.vk, k.scan, k.flags, (m == 0x101 || m == 0x105) ? "up" : "down"));
        }
        return CallNextHookEx(hook, code, wp, lp);
    }

    static int A(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0 ? 1 : 0; }
    static int T(int vk) { return (GetKeyState(vk) & 0x8000) != 0 ? 1 : 0; }
    static string Async() { return string.Format("async LShift={0} RShift={1} Shift={2}", A(0xA0), A(0xA1), A(0x10)); }
    static string Thr() { return string.Format("thread LShift={0} RShift={1} Shift={2}", T(0xA0), T(0xA1), T(0x10)); }

    readonly TextBox tb;
    string last = "";

    PeerMon()
    {
        Text = "peer probe";
        FormBorderStyle = FormBorderStyle.None;
        WindowState = FormWindowState.Maximized;
        tb = new TextBox { Multiline = true, Dock = DockStyle.Fill, Font = new Font("Consolas", 18) };
        Controls.Add(tb);
        tb.KeyDown += (s, e) =>
        {
            Log(string.Format("form down {0} shift={1} {2} {3}", e.KeyCode, e.Shift, Thr(), Async()));
            if (e.KeyCode == Keys.Delete && e.Shift)
            {
                Log("Shift+Delete: confirm dialog");
                var t = new Thread(() =>
                {
                    var r = MessageBox.Show("Permanently delete this file?", "Delete File", MessageBoxButtons.YesNo);
                    Log("dialog closed " + r + " " + Async());
                });
                t.SetApartmentState(ApartmentState.STA);
                t.Start();
            }
        };
        tb.KeyUp += (s, e) => Log(string.Format("form up {0} shift={1} {2}", e.KeyCode, e.Shift, Thr()));
        tb.KeyPress += (s, e) => Log("char " + (e.KeyChar < 32 ? "\\x" + ((int)e.KeyChar).ToString("x2") : e.KeyChar.ToString()));
        Activated += (s, e) => Log("form activated " + Thr() + " " + Async());
        Deactivate += (s, e) => Log("form deactivated");
        var timer = new System.Windows.Forms.Timer { Interval = 50 };
        timer.Tick += (s, e) =>
        {
            var a = Async();
            if (a != last) { Log("state " + a); last = a; }
            if (File.Exists(stopFile)) { timer.Stop(); Log("end " + Async()); Close(); }
        };
        timer.Start();
    }

    [STAThread]
    public static int Main(string[] args)
    {
        w = new StreamWriter(args[0], true);
        stopFile = args[1];
        proc = Hook;
        hook = SetWindowsHookEx(13, proc, GetModuleHandle(null), 0);
        Log("hook " + (hook != IntPtr.Zero));
        Application.Run(new PeerMon());
        return 0;
    }
}
