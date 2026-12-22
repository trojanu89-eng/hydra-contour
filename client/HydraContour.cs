using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;
using System.Runtime.InteropServices;

namespace HydraContourApp
{
    public class AppConfig
    {
        public string address = "192.177.26.105";
        public int port = 443;
        public string uuid = "";
        public string publicKey = "";
        public string shortId = "";
        public string serverName = "dl.google.com";
        public string fingerprint = "chrome";
        public string flow = "xtls-rprx-vision";
        public string network = "xhttp";
        public string path = "";
        public string mode = "auto";
        public int socksPort = 20808;
        public int httpPort = 20809;
        public string iface = "";
        public string localAddress = "";
        public int relayPort = 24443;
        public string gatewayInterface = "";
        public string expectedIp = "";
        public bool autoSystemProxy = false;
    }

    public class TraceResult
    {
        public bool ok;
        public string ip = "";
        public string loc = "";
        public string colo = "";
        public string error = "";
    }

    public class MainForm : Form
    {
        AppConfig cfg;
        string configPath;
        string xrayPath;
        string runDir;
        string xrayCfgPath;
        Process xrayProc;
        bool running;
        bool exiting;
        bool restoringProxy;
        int failCount;
        bool proxySaved;
        bool autoMode;
        bool starting;
        int tickCount;
        int origProxyEnable;
        string origProxyServer;
        string origProxyOverride;
        string activeInterface;
        IPAddress relayBindIp;
        TcpListener relayListener;
        volatile bool relayRunning;
        readonly object relayLock = new object();

        Label lblStatus;
        Label lblDetail;
        Label lblIp;
        Button btnToggle;
        Button btnCheck;
        CheckBox chkSystemProxy;
        CheckBox chkAutostart;
        NotifyIcon tray;
        System.Windows.Forms.Timer healthTimer;
        SynchronizationContext ui;

        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        const string AppRunName = "HydraContour";
        const string IEKey = @"Software\Microsoft\Windows\CurrentVersion\Internet Settings";

        [DllImport("wininet.dll", SetLastError = true)]
        static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);
        [DllImport("user32.dll", CharSet = CharSet.Auto)]
        static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);

        public MainForm()
        {
            LoadConfig();
            BuildUi();
            try
            {
                ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072;
                ServicePointManager.Expect100Continue = false;
            }
            catch { }
            string[] args = Environment.GetCommandLineArgs();
            bool minimized = false;
            foreach (string a in args)
            {
                if (a == "--minimized") minimized = true;
                if (a == "--auto") autoMode = true;
            }
            if (minimized)
            {
                Shown += delegate { Hide(); BeginInvoke((Action)delegate { if (autoMode) StartTunnel(); }); };
            }
            else if (autoMode)
            {
                Shown += delegate { BeginInvoke((Action)delegate { StartTunnel(); }); };
            }
        }

        void PostUi(MethodInvoker m)
        {
            try
            {
                if (IsHandleCreated && !IsDisposed) BeginInvoke(m);
            }
            catch { }
        }

        void LoadConfig()
        {
            string exeDir = AppDomain.CurrentDomain.BaseDirectory;
            string local = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "hydra-contour");
            configPath = FindExisting(new string[] {
                Path.Combine(exeDir, "client.json"),
                Path.Combine(local, "client.json")
            });
            if (configPath == null) configPath = Path.Combine(local, "client.json");
            cfg = new AppConfig();
            if (File.Exists(configPath))
            {
                try
                {
                    var ser = new JavaScriptSerializer();
                    var d = ser.Deserialize<Dictionary<string, object>>(File.ReadAllText(configPath, Encoding.UTF8));
                    if (d != null)
                    {
                        cfg.address = GetStr(d, "address", cfg.address);
                        cfg.port = GetInt(d, "port", cfg.port);
                        cfg.uuid = GetStr(d, "uuid", cfg.uuid);
                        cfg.publicKey = GetStr(d, "publicKey", cfg.publicKey);
                        cfg.shortId = GetStr(d, "shortId", cfg.shortId);
                        cfg.serverName = GetStr(d, "serverName", cfg.serverName);
                        cfg.fingerprint = GetStr(d, "fingerprint", cfg.fingerprint);
                        cfg.flow = GetStr(d, "flow", cfg.flow);
                        cfg.network = GetStr(d, "network", cfg.network);
                        cfg.path = GetStr(d, "path", cfg.path);
                        cfg.mode = GetStr(d, "mode", cfg.mode);
                        cfg.socksPort = GetInt(d, "socksPort", cfg.socksPort);
                        cfg.httpPort = GetInt(d, "httpPort", cfg.httpPort);
                        cfg.iface = GetStr(d, "interface", cfg.iface);
                        cfg.localAddress = GetStr(d, "localAddress", cfg.localAddress);
                        cfg.relayPort = GetInt(d, "relayPort", cfg.relayPort);
                        cfg.gatewayInterface = GetStr(d, "gatewayInterface", cfg.gatewayInterface);
                        cfg.expectedIp = GetStr(d, "expectedIp", cfg.expectedIp);
                        cfg.autoSystemProxy = GetBool(d, "autoSystemProxy", cfg.autoSystemProxy);
                    }
                }
                catch { }
            }
            xrayPath = FindExisting(new string[] {
                Path.Combine(exeDir, "xray", "xray.exe"),
                Path.Combine(local, "xray", "xray.exe")
            });
            runDir = Path.Combine(local, "run");
            Directory.CreateDirectory(runDir);
            xrayCfgPath = Path.Combine(runDir, "config.json");
        }

        static string FindExisting(string[] paths)
        {
            foreach (string p in paths) if (File.Exists(p)) return p;
            return null;
        }
        static string GetStr(Dictionary<string, object> d, string k, string def)
        {
            object v; if (d.TryGetValue(k, out v) && v != null) return v.ToString(); return def;
        }
        static int GetInt(Dictionary<string, object> d, string k, int def)
        {
            object v; int n; if (d.TryGetValue(k, out v) && v != null && int.TryParse(v.ToString(), out n)) return n; return def;
        }
        static bool GetBool(Dictionary<string, object> d, string k, bool def)
        {
            object v; if (!d.TryGetValue(k, out v) || v == null) return def;
            if (v is bool) return (bool)v;
            bool b; return bool.TryParse(v.ToString(), out b) ? b : def;
        }

        void BuildUi()
        {
            Text = "Hydra Contour — личный канал";
            Width = 520;
            Height = 330;
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            try { Icon = SystemIcons.Shield; } catch { }

            lblStatus = new Label();
            lblStatus.Text = "ОТКЛЮЧЕНО";
            lblStatus.Font = new Font("Segoe UI", 18f, FontStyle.Bold);
            lblStatus.ForeColor = Color.DimGray;
            lblStatus.SetBounds(20, 18, 460, 38);
            Controls.Add(lblStatus);

            lblDetail = new Label();
            lblDetail.Text = "Локальные прокси: 127.0.0.1:" + cfg.httpPort + " (HTTP) / " + cfg.socksPort + " (SOCKS5)";
            lblDetail.Font = new Font("Segoe UI", 9f);
            lblDetail.SetBounds(22, 58, 470, 22);
            Controls.Add(lblDetail);

            lblIp = new Label();
            lblIp.Text = "Внешний IP: —";
            lblIp.Font = new Font("Segoe UI", 11f, FontStyle.Bold);
            lblIp.SetBounds(22, 86, 470, 26);
            Controls.Add(lblIp);

            btnToggle = new Button();
            btnToggle.Text = "Подключить";
            btnToggle.SetBounds(22, 126, 160, 40);
            btnToggle.Click += delegate { if (running) StopTunnel(); else StartTunnel(); };
            Controls.Add(btnToggle);

            btnCheck = new Button();
            btnCheck.Text = "Проверить IP";
            btnCheck.SetBounds(192, 126, 150, 40);
            btnCheck.Click += delegate { ThreadPool.QueueUserWorkItem(delegate { DoCheck(true); }); };
            Controls.Add(btnCheck);

            chkSystemProxy = new CheckBox();
            chkSystemProxy.Text = "Системный прокси Windows (весь трафик через канал, авт-откат)";
            chkSystemProxy.SetBounds(22, 182, 470, 24);
            chkSystemProxy.Enabled = false;
            chkSystemProxy.CheckedChanged += delegate { if (restoringProxy) return; if (chkSystemProxy.Checked) EnableSystemProxy(); else DisableSystemProxy(true); };
            Controls.Add(chkSystemProxy);

            chkAutostart = new CheckBox();
            chkAutostart.Text = "Автозапуск с Windows (канал стартует в трее, прокси не включается)";
            chkAutostart.SetBounds(22, 210, 470, 24);
            chkAutostart.Checked = IsAutostartEnabled();
            chkAutostart.CheckedChanged += delegate { SetAutostart(chkAutostart.Checked); };
            Controls.Add(chkAutostart);

            Label note = new Label();
            note.Text = "При включённом системном прокси приложение проверяет канал каждые 10 с и само отключает прокси при сбое, чтобы не оставить без интернета.";
            note.ForeColor = Color.Gray;
            note.Font = new Font("Segoe UI", 8f);
            note.SetBounds(22, 242, 470, 40);
            Controls.Add(note);

            tray = new NotifyIcon();
            tray.Icon = SystemIcons.Shield;
            tray.Text = "Hydra Contour";
            tray.Visible = true;
            ContextMenuStrip menu = new ContextMenuStrip();
            menu.Items.Add("Открыть", null, delegate { Show(); Activate(); });
            menu.Items.Add("Подключить", null, delegate { StartTunnel(); });
            menu.Items.Add("Отключить", null, delegate { StopTunnel(); });
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Выход", null, delegate { exiting = true; Close(); });
            tray.ContextMenuStrip = menu;
            tray.DoubleClick += delegate { Show(); Activate(); };

            healthTimer = new System.Windows.Forms.Timer();
            healthTimer.Interval = 10000;
            healthTimer.Tick += delegate
            {
                tickCount++;
                if (running) ThreadPool.QueueUserWorkItem(delegate { DoCheck(false); });
                else if (autoMode && !starting && (tickCount % 6) == 0) StartTunnel();
            };
            healthTimer.Start();

            // safety: if previous crash left our system proxy set and tunnel is down, roll it back
            TryHealLeftoverProxy();

            FormClosing += delegate(object s, FormClosingEventArgs e)
            {
                if (!exiting && e.CloseReason == CloseReason.UserClosing)
                {
                    e.Cancel = true;
                    Hide();
                    return;
                }
                if (chkSystemProxy.Checked) DisableSystemProxy(false);
                StopXray();
                StopRelay();
                tray.Visible = false;
            };
            Resize += delegate { if (WindowState == FormWindowState.Minimized) { Hide(); } };
        }

        bool IsAutostartEnabled()
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RunKey))
            {
                if (k == null) return false;
                object v = k.GetValue(AppRunName);
                return v != null && v.ToString().IndexOf("HydraContour", StringComparison.OrdinalIgnoreCase) >= 0;
            }
        }

        void SetAutostart(bool on)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RunKey))
                {
                    if (on) k.SetValue(AppRunName, "\"" + Application.ExecutablePath + "\" --minimized");
                    else k.DeleteValue(AppRunName, false);
                }
            }
            catch { }
        }

        string DetectInterface(out IPAddress localIp)
        {
            localIp = null;
            IPAddress forced;
            if (!string.IsNullOrEmpty(cfg.localAddress) && IPAddress.TryParse(cfg.localAddress, out forced))
            {
                localIp = forced;
                return cfg.iface;
            }
            string best = "";
            int bestScore = -1;
            IPAddress bestIp = null;
            try
            {
                foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (ni.OperationalStatus != OperationalStatus.Up) continue;
                    if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback || ni.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                    string desc = (ni.Name + " " + ni.Description).ToLowerInvariant();
                    if (desc.Contains("tun") || desc.Contains("wintun") || desc.Contains("incy") || desc.Contains("tailscale") ||
                        desc.Contains("hyper-v") || desc.Contains("wsl") || desc.Contains("npcap") || desc.Contains("bluetooth") ||
                        desc.Contains("virtual") || desc.Contains("vmware") || desc.Contains("loopback")) continue;
                    bool hasGw = false;
                    foreach (GatewayIPAddressInformation gw in ni.GetIPProperties().GatewayAddresses)
                        if (gw.Address.AddressFamily == AddressFamily.InterNetwork && !gw.Address.Equals(IPAddress.Any)) hasGw = true;
                    if (!hasGw) continue;
                    int score = 10;
                    if (ni.NetworkInterfaceType == NetworkInterfaceType.Wireless80211) score = 100;
                    else if (ni.NetworkInterfaceType == NetworkInterfaceType.Ethernet) score = 50;
                    if (score > bestScore)
                    {
                        IPAddress ip = null;
                        foreach (UnicastIPAddressInformation ua in ni.GetIPProperties().UnicastAddresses)
                            if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address)) { ip = ua.Address; break; }
                        if (ip != null && !ip.ToString().StartsWith("169.254."))
                        {
                            bestScore = score; best = ni.Name; bestIp = ip;
                        }
                    }
                }
            }
            catch { }
            localIp = bestIp;
            return best;
        }

        void StartRelay()
        {
            lock (relayLock)
            {
                if (relayRunning) return;
                relayListener = new TcpListener(IPAddress.Loopback, cfg.relayPort);
                relayListener.Start();
                relayRunning = true;
                Thread t = new Thread(RelayAcceptLoop);
                t.IsBackground = true;
                t.Start();
            }
        }

        void StopRelay()
        {
            lock (relayLock)
            {
                relayRunning = false;
                try { if (relayListener != null) relayListener.Stop(); } catch { }
                relayListener = null;
                relayBindIp = null;
            }
        }

        void RelayAcceptLoop()
        {
            while (relayRunning)
            {
                TcpClient client = null;
                try { client = relayListener.AcceptTcpClient(); }
                catch { if (!relayRunning) break; continue; }
                Thread t = new Thread(delegate(object o) { HandleRelayClient((TcpClient)o); });
                t.IsBackground = true;
                t.Start(client);
            }
        }

        void HandleRelayClient(TcpClient client)
        {
            TcpClient upstream = null;
            try
            {
                client.NoDelay = true;
                IPAddress bindIp = relayBindIp;
                if (bindIp != null) upstream = new TcpClient(new IPEndPoint(bindIp, 0));
                else upstream = new TcpClient();
                upstream.NoDelay = true;
                IAsyncResult ar = upstream.BeginConnect(cfg.address, cfg.port, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(8000)) { upstream.Close(); client.Close(); return; }
                upstream.EndConnect(ar);
                NetworkStream cs = client.GetStream();
                NetworkStream us = upstream.GetStream();
                Thread up = new Thread(delegate() { try { cs.CopyTo(us); } catch { } try { us.Close(); } catch { } try { client.Close(); } catch { } });
                up.IsBackground = true;
                up.Start();
                try { us.CopyTo(cs); } catch { }
                try { cs.Close(); } catch { }
                try { us.Close(); } catch { }
                try { client.Close(); } catch { }
                try { upstream.Close(); } catch { }
            }
            catch
            {
                try { if (client != null) client.Close(); } catch { }
                try { if (upstream != null) upstream.Close(); } catch { }
            }
        }

        bool GatewayInterfaceReady(string name)
        {
            if (string.IsNullOrEmpty(name)) return false;
            try
            {
                foreach (NetworkInterface ni in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (!string.Equals(ni.Name, name, StringComparison.OrdinalIgnoreCase)) continue;
                    if (ni.OperationalStatus != OperationalStatus.Up) return false;
                    foreach (UnicastIPAddressInformation ua in ni.GetIPProperties().UnicastAddresses)
                    {
                        if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address) && !ua.Address.ToString().StartsWith("169.254.")) return true;
                    }
                }
            }
            catch { }
            return false;
        }

        void StartTunnel()
        {
            if (running || starting) return;
            bool useGateway = GatewayInterfaceReady(cfg.gatewayInterface);
            if (!useGateway && (string.IsNullOrEmpty(cfg.uuid) || string.IsNullOrEmpty(cfg.publicKey) || string.IsNullOrEmpty(cfg.shortId)))
            {
                SetStatus("НЕТ КОНФИГА", Color.Firebrick, "Не найден client.json с параметрами канала");
                if (!autoMode) MessageBox.Show("Не найден client.json с параметрами канала (uuid, publicKey, shortId).", "Hydra Contour");
                return;
            }
            if (xrayPath == null || !File.Exists(xrayPath))
            {
                SetStatus("НЕТ XRAY", Color.Firebrick, "Не найден xray.exe");
                if (!autoMode) MessageBox.Show("Не найден xray.exe. Запустите install.ps1 или положите xray рядом с приложением.", "Hydra Contour");
                return;
            }
            starting = true;
            IPAddress foundIp;
            if (useGateway)
            {
                activeInterface = cfg.gatewayInterface;
                SetStatus("ПОДКЛЮЧЕНИЕ...", Color.DarkOrange, "Шлюз контура: " + activeInterface + " -> AWG -> VPS");
            }
            else
            {
                activeInterface = DetectInterface(out foundIp);
                SetStatus("ПОДКЛЮЧЕНИЕ...", Color.DarkOrange, "Физический интерфейс: " + (string.IsNullOrEmpty(activeInterface) ? "авто" : activeInterface) + " · VLESS " + cfg.address + ":" + cfg.port);
            }
            btnToggle.Enabled = false;
            ThreadPool.QueueUserWorkItem(delegate
            {
                string err = null;
                try
                {
                    StopXray();
                    StopRelay();
                    WriteXrayConfig(useGateway);
                    ProcessStartInfo psi = new ProcessStartInfo();
                    psi.FileName = xrayPath;
                    psi.Arguments = "run -c \"" + xrayCfgPath + "\"";
                    psi.WorkingDirectory = Path.GetDirectoryName(xrayPath);
                    psi.UseShellExecute = false;
                    psi.CreateNoWindow = true;
                    psi.RedirectStandardOutput = true;
                    psi.RedirectStandardError = true;
                    Process p = new Process();
                    p.StartInfo = psi;
                    p.OutputDataReceived += delegate { };
                    p.ErrorDataReceived += delegate { };
                    p.Start();
                    p.BeginOutputReadLine();
                    p.BeginErrorReadLine();
                    xrayProc = p;
                    bool portOk = false;
                    for (int i = 0; i < 20; i++)
                    {
                        Thread.Sleep(150);
                        if (p.HasExited) break;
                        if (PortOpen(cfg.httpPort)) { portOk = true; break; }
                    }
                    if (!portOk) err = "Xray не открыл локальный порт " + cfg.httpPort;
                    else
                    {
                        TraceResult tr = CheckOnce();
                        if (!tr.ok) err = "Канал не отвечает: " + tr.error;
                    }
                }
                catch (Exception ex) { err = ex.Message; }
                PostUi(delegate
                {
                    btnToggle.Enabled = true;
                    starting = false;
                    if (err != null)
                    {
                        StopXray();
                        StopRelay();
                        running = false;
                        btnToggle.Text = "Подключить";
                        chkSystemProxy.Enabled = false;
                        SetStatus("ОШИБКА", Color.Firebrick, err);
                    }
                    else
                    {
                        running = true;
                        failCount = 0;
                        btnToggle.Text = "Отключить";
                        chkSystemProxy.Enabled = true;
                        SetStatus("ПОДКЛЮЧЕНО", Color.ForestGreen, "Локальные прокси: 127.0.0.1:" + cfg.httpPort + " (HTTP) / " + cfg.socksPort + " (SOCKS5)");
                        if (autoMode && cfg.autoSystemProxy && !chkSystemProxy.Checked) chkSystemProxy.Checked = true;
                        ThreadPool.QueueUserWorkItem(delegate { DoCheck(true); });
                    }
                });
            });
        }

        void WriteXrayConfig(bool useGateway)
        {
            var ser = new JavaScriptSerializer();
            var inbounds = new List<object>();
            inbounds.Add(new Dictionary<string, object> {
                {"tag", "socks-in"}, {"listen", "127.0.0.1"}, {"port", cfg.socksPort}, {"protocol", "socks"},
                {"settings", new Dictionary<string, object> {{"auth", "noauth"}, {"udp", true}}},
                {"sniffing", new Dictionary<string, object> {{"enabled", true}, {"destOverride", new object[] {"http", "tls", "quic"}}}}
            });
            inbounds.Add(new Dictionary<string, object> {
                {"tag", "http-in"}, {"listen", "127.0.0.1"}, {"port", cfg.httpPort}, {"protocol", "http"},
                {"settings", new Dictionary<string, object>()}
            });
            var outbounds = new List<object>();
            if (useGateway)
            {
                var gwStream = new Dictionary<string, object> {
                    {"sockopt", new Dictionary<string, object> {{"interface", cfg.gatewayInterface}}}
                };
                outbounds.Add(new Dictionary<string, object> {
                    {"tag", "proxy"}, {"protocol", "freedom"},
                    {"settings", new Dictionary<string, object> {{"domainStrategy", "ForceIPv4"}}},
                    {"streamSettings", gwStream}
                });
            }
            else
            {
                var stream = new Dictionary<string, object>();
                stream["network"] = cfg.network;
                stream["security"] = "reality";
                stream["realitySettings"] = new Dictionary<string, object> {
                    {"serverName", cfg.serverName}, {"fingerprint", cfg.fingerprint}, {"publicKey", cfg.publicKey},
                    {"shortId", cfg.shortId}, {"spiderX", "/"}
                };
                if (cfg.network == "xhttp")
                    stream["xhttpSettings"] = new Dictionary<string, object> {{"path", cfg.path}, {"mode", cfg.mode}};
                if (!string.IsNullOrEmpty(activeInterface))
                    stream["sockopt"] = new Dictionary<string, object> {{"interface", activeInterface}};
                var vless = new Dictionary<string, object> {
                    {"address", cfg.address}, {"port", cfg.port}, {"id", cfg.uuid},
                    {"encryption", "none"}
                };
                if (!string.IsNullOrEmpty(cfg.flow)) vless["flow"] = cfg.flow;
                outbounds.Add(new Dictionary<string, object> {
                    {"tag", "proxy"}, {"protocol", "vless"},
                    {"settings", vless},
                    {"streamSettings", stream}
                });
            }
            outbounds.Add(new Dictionary<string, object> {{"tag", "direct"}, {"protocol", "freedom"}});
            outbounds.Add(new Dictionary<string, object> {{"tag", "block"}, {"protocol", "blackhole"}});
            var routing = new Dictionary<string, object> {
                {"domainStrategy", "AsIs"},
                {"rules", new object[] {
                    new Dictionary<string, object> {
                        {"type", "field"},
                        {"ip", new string[] {"127.0.0.0/8","10.0.0.0/8","172.16.0.0/12","192.168.0.0/16","169.254.0.0/16","::1/128","fc00::/7","fe80::/10"}},
                        {"outboundTag", "direct"}
                    }
                }}
            };
            var root = new Dictionary<string, object> {
                {"log", new Dictionary<string, object> {{"loglevel", "warning"}}},
                {"inbounds", inbounds}, {"outbounds", outbounds}, {"routing", routing}
            };
            if (useGateway)
            {
                root["dns"] = new Dictionary<string, object> {
                    {"servers", new string[] {"https://1.1.1.1/dns-query", "https://8.8.8.8/dns-query"}},
                    {"queryStrategy", "UseIPv4"}
                };
            }
            File.WriteAllText(xrayCfgPath, ser.Serialize(root), new UTF8Encoding(false));
        }

        static bool PortOpen(int port)
        {
            try
            {
                using (TcpClient c = new TcpClient())
                {
                    IAsyncResult ar = c.BeginConnect("127.0.0.1", port, null, null);
                    if (!ar.AsyncWaitHandle.WaitOne(300)) return false;
                    c.EndConnect(ar);
                    return true;
                }
            }
            catch { return false; }
        }

        TraceResult CheckOnce()
        {
            TraceResult r = new TraceResult();
            try
            {
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create("https://1.1.1.1/cdn-cgi/trace");
                req.Proxy = new WebProxy("http://127.0.0.1:" + cfg.httpPort);
                req.Timeout = 8000;
                req.ReadWriteTimeout = 8000;
                req.KeepAlive = false;
                using (WebResponse resp = req.GetResponse())
                using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string body = sr.ReadToEnd();
                    foreach (string line in body.Split('\n'))
                    {
                        string l = line.Trim();
                        if (l.StartsWith("ip=")) r.ip = l.Substring(3);
                        else if (l.StartsWith("loc=")) r.loc = l.Substring(4);
                        else if (l.StartsWith("colo=")) r.colo = l.Substring(5);
                    }
                    string expected = string.IsNullOrEmpty(cfg.expectedIp) ? cfg.address : cfg.expectedIp;
                    r.ok = !string.IsNullOrEmpty(r.ip) && string.Equals(r.ip, expected, StringComparison.OrdinalIgnoreCase);
                    if (string.IsNullOrEmpty(r.ip)) r.error = "пустой ответ trace";
                    else if (!r.ok) r.error = "внешний IP " + r.ip + " не совпадает с контуром " + expected;
                }
            }
            catch (Exception ex) { r.ok = false; r.error = ex.Message; }
            return r;
        }

        void DoCheck(bool userInitiated)
        {
            TraceResult tr = CheckOnce();
            PostUi(delegate
            {
                if (tr.ok)
                {
                    failCount = 0;
                    lblIp.Text = "Внешний IP: " + tr.ip + "  (" + tr.loc + " / " + tr.colo + ")";
                    lblIp.ForeColor = Color.ForestGreen;
                    if (userInitiated) SetDetail("Проверка пройдена: " + tr.ip + " · " + tr.loc + " · " + tr.colo);
                }
                else
                {
                    if (userInitiated) SetDetail("Проверка не прошла: " + tr.error);
                    if (running)
                    {
                        failCount++;
                        if (failCount >= 2)
                        {
                            if (chkSystemProxy.Checked) DisableSystemProxy(true);
                            StopXray();
                            running = false;
                            btnToggle.Text = "Подключить";
                            chkSystemProxy.Enabled = false;
                            SetStatus("ОШИБКА КАНАЛА", Color.Firebrick, "Канал упал, прокси отключён. " + tr.error);
                        }
                    }
                }
            });
        }

        void StopTunnel()
        {
            if (chkSystemProxy.Checked) DisableSystemProxy(true);
            StopXray();
            StopRelay();
            running = false;
            btnToggle.Text = "Подключить";
            chkSystemProxy.Enabled = false;
            SetStatus("ОТКЛЮЧЕНО", Color.DimGray, "Локальные прокси остановлены");
            lblIp.Text = "Внешний IP: —";
            lblIp.ForeColor = Color.Black;
        }

        void StopXray()
        {
            try
            {
                if (xrayProc != null && !xrayProc.HasExited) { xrayProc.Kill(); xrayProc.WaitForExit(1500); }
            }
            catch { }
            xrayProc = null;
            try
            {
                foreach (Process p in Process.GetProcessesByName("xray"))
                {
                    try
                    {
                        string f = p.MainModule.FileName;
                        if (f != null && f.IndexOf("hydra-contour", StringComparison.OrdinalIgnoreCase) >= 0) p.Kill();
                    }
                    catch { }
                }
            }
            catch { }
        }

        void SetStatus(string s, Color c, string detail)
        {
            lblStatus.Text = s;
            lblStatus.ForeColor = c;
            lblDetail.Text = detail;
            tray.Text = "Hydra Contour: " + s;
        }
        void SetDetail(string s) { lblDetail.Text = s; }

        void SaveProxyOriginal()
        {
            if (proxySaved) return;
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(IEKey))
            {
                if (k != null)
                {
                    object v = k.GetValue("ProxyEnable");
                    origProxyEnable = (v == null) ? 0 : Convert.ToInt32(v);
                    object s = k.GetValue("ProxyServer");
                    origProxyServer = (s == null) ? null : s.ToString();
                    object o = k.GetValue("ProxyOverride");
                    origProxyOverride = (o == null) ? null : o.ToString();
                    proxySaved = true;
                }
            }
        }

        void ApplyProxyRegistry(int enable, string server, string over)
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(IEKey, true))
            {
                if (k == null) return;
                k.SetValue("ProxyEnable", enable, RegistryValueKind.DWord);
                if (server == null) k.DeleteValue("ProxyServer", false); else k.SetValue("ProxyServer", server);
                if (over == null) k.DeleteValue("ProxyOverride", false); else k.SetValue("ProxyOverride", over);
            }
            try
            {
                InternetSetOption(IntPtr.Zero, 39, IntPtr.Zero, 0);
                InternetSetOption(IntPtr.Zero, 37, IntPtr.Zero, 0);
                UIntPtr res;
                SendMessageTimeout(new IntPtr(0xffff), 0x001A, UIntPtr.Zero, "Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings", 2, 1000, out res);
            }
            catch { }
        }

        void EnableSystemProxy()
        {
            SetDetail("Проверяю канал перед включением системного прокси...");
            ThreadPool.QueueUserWorkItem(delegate
            {
                TraceResult tr = CheckOnce();
                PostUi(delegate
                {
                    if (!tr.ok)
                    {
                        restoringProxy = true;
                        try { chkSystemProxy.Checked = false; } catch { }
                        restoringProxy = false;
                        SetDetail("Канал не прошёл проверку, системный прокси НЕ включён. " + tr.error);
                        if (!autoMode) MessageBox.Show("Канал не прошёл проверку, системный прокси не включён. " + tr.error, "Hydra Contour");
                        return;
                    }
                    SaveProxyOriginal();
                    string over = "localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>";
                    ApplyProxyRegistry(1, "127.0.0.1:" + cfg.httpPort, over);
                    SetDetail("Системный прокси активен: " + tr.ip + " (" + tr.loc + ")");
                });
            });
        }

        void DisableSystemProxy(bool updateCheckbox)
        {
            try
            {
                if (proxySaved) ApplyProxyRegistry(origProxyEnable, origProxyServer, origProxyOverride);
                else ApplyProxyRegistry(0, null, null);
            }
            catch { }
            if (updateCheckbox)
            {
                restoringProxy = true;
                try { chkSystemProxy.Checked = false; } catch { }
                restoringProxy = false;
            }
            proxySaved = false;
        }

        void TryHealLeftoverProxy()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(IEKey))
                {
                    if (k == null) return;
                    int en = 0; try { en = Convert.ToInt32(k.GetValue("ProxyEnable", 0)); } catch { }
                    string srv = (k.GetValue("ProxyServer") as string) ?? "";
                    if (en == 1 && srv.IndexOf("127.0.0.1:" + cfg.httpPort, StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        if (!PortOpen(cfg.httpPort))
                        {
                            using (RegistryKey wk = Registry.CurrentUser.OpenSubKey(IEKey, true))
                            {
                                if (wk != null)
                                {
                                    wk.SetValue("ProxyEnable", 0, RegistryValueKind.DWord);
                                    wk.DeleteValue("ProxyServer", false);
                                    wk.DeleteValue("ProxyOverride", false);
                                }
                            }
                            InternetSetOption(IntPtr.Zero, 39, IntPtr.Zero, 0);
                            InternetSetOption(IntPtr.Zero, 37, IntPtr.Zero, 0);
                        }
                    }
                }
            }
            catch { }
        }
    }

    static class Program
    {
        [STAThread]
        static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }
    }
}
