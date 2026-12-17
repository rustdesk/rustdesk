// Dead-key probe for #17693: a German-layout text box that types four
// dead-key sequences into itself and writes what it received.
using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public static class Probe
{
    [DllImport("user32.dll")] static extern IntPtr LoadKeyboardLayout(string id, uint flags);
    [DllImport("user32.dll")] static extern IntPtr ActivateKeyboardLayout(IntPtr hkl, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetKeyboardLayout(uint thread);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);

    const uint KEYUP = 2, SCANCODE = 8;
    static readonly string Expected = new string(new[] { (char)0xB4, (char)0xE9, (char)0x60, (char)0xE0, (char)0x78 });

    static void Key(byte scan, bool up)
    {
        keybd_event(0, scan, SCANCODE | (up ? KEYUP : 0), UIntPtr.Zero);
        Thread.Sleep(80);
    }

    static void Tap(byte scan) { Key(scan, false); Key(scan, true); }

    [STAThread]
    public static int Main(string[] args)
    {
        string outFile = args[0];
        string shot = args.Length > 1 ? args[1] : null;
        var form = new Form
        {
            Text = "dead-key probe",
            Width = 560,
            Height = 150,
            TopMost = true,
            StartPosition = FormStartPosition.Manual,
            Location = new Point(60, 60),
        };
        var box = new TextBox { Dock = DockStyle.Fill, Font = new Font("Consolas", 30), Multiline = true };
        form.Controls.Add(box);
        form.Shown += (s, e) =>
        {
            ActivateKeyboardLayout(LoadKeyboardLayout("00000407", 1), 0);
            for (int i = 0; i < 30 && GetForegroundWindow() != form.Handle; i++)
            {
                uint fgThread = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero);
                uint me = GetCurrentThreadId();
                AttachThreadInput(me, fgThread, true);
                SetForegroundWindow(form.Handle);
                form.Activate();
                AttachThreadInput(me, fgThread, false);
                Application.DoEvents();
                Thread.Sleep(100);
            }
            box.Focus();
            new Thread(() => Run(form, box, outFile, shot)).Start();
        };
        Application.Run(form);
        return 0;
    }

    static void Run(Form form, TextBox box, string outFile, string shot)
    {
        Thread.Sleep(1000);
        // German layout: scan 0x0D is the dead acute, Shift+0x0D the dead grave.
        Tap(0x0D); Tap(0x39);
        Tap(0x0D); Tap(0x12);
        Key(0x2A, false); Tap(0x0D); Key(0x2A, true); Tap(0x39);
        Key(0x2A, false); Tap(0x0D); Key(0x2A, true); Tap(0x1E);
        Tap(0x2D);
        Thread.Sleep(1000);
        form.Invoke((Action)(() =>
        {
            string text = box.Text;
            var codes = new StringBuilder();
            foreach (char c in text) codes.AppendFormat("U+{0:X4} ", (int)c);
            bool fg = GetForegroundWindow() == form.Handle;
            string layout = GetKeyboardLayout(0).ToInt64().ToString("X");
            File.WriteAllText(outFile,
                "result=" + (text == Expected ? "PASS" : "FAIL") +
                "\ncodes=" + codes.ToString().Trim() +
                "\nforeground=" + fg + "\nlayout=" + layout + "\n", Encoding.UTF8);
            if (shot != null)
            {
                using (var bmp = new Bitmap(form.Width, form.Height))
                {
                    form.DrawToBitmap(bmp, new Rectangle(0, 0, form.Width, form.Height));
                    bmp.Save(shot);
                }
            }
            Application.Exit();
        }));
    }
}
