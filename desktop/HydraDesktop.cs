using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

class HydraDesktop
{
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }

    const uint MOUSEEVENTF_LEFTDOWN = 0x0002, MOUSEEVENTF_LEFTUP = 0x0004;
    const uint MOUSEEVENTF_RIGHTDOWN = 0x0008, MOUSEEVENTF_RIGHTUP = 0x0010;

    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            if (args.Length == 0) { Usage(); return 2; }
            string cmd = args[0].ToLowerInvariant();
            switch (cmd)
            {
                case "info": return Info();
                case "screenshot": return Screenshot(args.Length > 1 ? args[1] : Path.Combine(Path.GetTempPath(), "opencode", "screen.png"));
                case "windows": return Windows();
                case "focus": return Focus(args.Length > 1 ? args[1] : "", true);
                case "minimize": return Focus(args.Length > 1 ? args[1] : "", false);
                case "move": Require(args, 3); SetCursorPos(int.Parse(args[1]), int.Parse(args[2])); Console.WriteLine("OK"); return 0;
                case "click": return Click(args);
                case "type": case "paste": Require(args, 2); return Paste(string.Join(" ", args, 1, args.Length - 1));
                case "keys": Require(args, 2); SendKeys.SendWait(string.Join(" ", args, 1, args.Length - 1)); Console.WriteLine("OK"); return 0;
                case "clipboard-set": Require(args, 2); Clipboard.SetText(string.Join(" ", args, 1, args.Length - 1)); Console.WriteLine("OK"); return 0;
                case "clipboard-get": Console.WriteLine(Clipboard.ContainsText() ? Clipboard.GetText() : ""); return 0;
                default: Usage(); return 2;
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine("ERR: " + ex.Message);
            return 1;
        }
    }

    static void Require(string[] a, int n) { if (a.Length < n) throw new Exception("missing arguments"); }
    static void Usage()
    {
        Console.WriteLine("HydraDesktop commands:");
        Console.WriteLine("  info");
        Console.WriteLine("  screenshot [path]");
        Console.WriteLine("  windows");
        Console.WriteLine("  focus <title-substring|pid>");
        Console.WriteLine("  move <x> <y>");
        Console.WriteLine("  click <x> <y> [left|right|double]");
        Console.WriteLine("  type <text> | paste <text>");
        Console.WriteLine("  keys <sendkeys e.g. {ENTER} or ^c>");
        Console.WriteLine("  clipboard-get | clipboard-set <text>");
    }

    static int Info()
    {
        Console.WriteLine("user=" + Environment.UserName);
        Console.WriteLine("desktop=" + (Environment.UserInteractive ? "interactive" : "noninteractive"));
        Console.WriteLine("screen=" + SystemInformation.VirtualScreen.Width + "x" + SystemInformation.VirtualScreen.Height);
        Console.WriteLine("foreground=" + WindowTitle(GetForegroundWindow()));
        return 0;
    }

    static int Screenshot(string path)
    {
        string dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
        Rectangle b = SystemInformation.VirtualScreen;
        using (Bitmap bmp = new Bitmap(b.Width, b.Height))
        using (Graphics g = Graphics.FromImage(bmp))
        {
            g.CopyFromScreen(b.Left, b.Top, 0, 0, b.Size);
            bmp.Save(path, ImageFormat.Png);
        }
        Console.WriteLine("OK " + path + " " + b.Width + "x" + b.Height);
        return 0;
    }

    static string WindowTitle(IntPtr h)
    {
        var sb = new StringBuilder(512);
        GetWindowText(h, sb, sb.Capacity);
        return sb.ToString();
    }

    static int Windows()
    {
        var list = new List<string>();
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            if (!IsWindowVisible(h)) return true;
            string t = WindowTitle(h);
            if (string.IsNullOrWhiteSpace(t)) return true;
            uint pid; GetWindowThreadProcessId(h, out pid);
            RECT r; GetWindowRect(h, out r);
            string pname = "";
            try { pname = Process.GetProcessById((int)pid).ProcessName; } catch { }
            list.Add(string.Format("{0}\t{1}\t{2},{3},{4},{5}\t{6}", pid, pname, r.Left, r.Top, r.Right, r.Bottom, t));
            return true;
        }, IntPtr.Zero);
        foreach (string s in list) Console.WriteLine(s);
        return 0;
    }

    static int Focus(string key, bool activate)
    {
        uint pidTarget = 0; uint.TryParse(key, out pidTarget);
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            if (!IsWindowVisible(h)) return true;
            string t = WindowTitle(h);
            if (string.IsNullOrWhiteSpace(t)) return true;
            uint pid; GetWindowThreadProcessId(h, out pid);
            bool match = false;
            if (pidTarget != 0) match = (pid == pidTarget);
            else if (!string.IsNullOrEmpty(key)) match = t.IndexOf(key, StringComparison.OrdinalIgnoreCase) >= 0;
            if (match) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        if (found == IntPtr.Zero) { Console.Error.WriteLine("window not found"); return 1; }
        if (!activate)
        {
            ShowWindow(found, 6);
            Console.WriteLine("OK minimized " + WindowTitle(found));
            return 0;
        }
        ShowWindow(found, 9);
        keybd_event(0x12, 0, 0, UIntPtr.Zero);
        keybd_event(0x12, 0, 2, UIntPtr.Zero);
        SetWindowPos(found, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002);
        BringWindowToTop(found);
        SetForegroundWindow(found);
        SetWindowPos(found, new IntPtr(-2), 0, 0, 0, 0, 0x0001 | 0x0002);
        SetForegroundWindow(found);
        Thread.Sleep(200);
        Console.WriteLine("OK " + WindowTitle(found));
        return 0;
    }

    static int Click(string[] a)
    {
        Require(a, 3);
        int x = int.Parse(a[1]), y = int.Parse(a[2]);
        string mode = a.Length > 3 ? a[3].ToLowerInvariant() : "left";
        SetCursorPos(x, y);
        Thread.Sleep(60);
        if (mode == "right")
        {
            mouse_event(MOUSEEVENTF_RIGHTDOWN, 0, 0, 0, UIntPtr.Zero);
            mouse_event(MOUSEEVENTF_RIGHTUP, 0, 0, 0, UIntPtr.Zero);
        }
        else
        {
            int n = (mode == "double") ? 2 : 1;
            for (int i = 0; i < n; i++)
            {
                mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, UIntPtr.Zero);
                mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, UIntPtr.Zero);
                Thread.Sleep(80);
            }
        }
        Console.WriteLine("OK");
        return 0;
    }

    static int Paste(string text)
    {
        Clipboard.SetText(text);
        Thread.Sleep(80);
        SendKeys.SendWait("^v");
        Console.WriteLine("OK");
        return 0;
    }
}
