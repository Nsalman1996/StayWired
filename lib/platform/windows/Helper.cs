// Compiled by Windows PowerShell's built-in compiler, which supports C# 5 only.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace StayWired
{
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumerator { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        void EnumAudioEndpoints(int flow, int stateMask, out IMMDeviceCollection devices);
        void GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
        void GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection
    {
        void GetCount(out int count);
        void Item(int index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        void Activate(ref Guid iid, int context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object instance);
        void OpenPropertyStore(int access, out IntPtr store);
        void GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    }

    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionManager2
    {
        void GetAudioSessionControl(IntPtr sessionId, int flags, out IntPtr control);
        void GetSimpleAudioVolume(IntPtr sessionId, int flags, out IntPtr volume);
        void GetSessionEnumerator(out IAudioSessionEnumerator sessions);
    }

    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionEnumerator
    {
        void GetCount(out int count);
        void GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object session);
    }

    [ComImport, Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionControl2
    {
        void GetState(out int state);
        void GetDisplayName(out IntPtr name);
        void SetDisplayName(IntPtr name, IntPtr context);
        void GetIconPath(out IntPtr path);
        void SetIconPath(IntPtr path, IntPtr context);
        void GetGroupingParam(out Guid group);
        void SetGroupingParam(IntPtr group, IntPtr context);
        void RegisterAudioSessionNotification(IntPtr client);
        void UnregisterAudioSessionNotification(IntPtr client);
        void GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
        void GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetProcessId(out uint pid);
    }

    [ComImport, Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISimpleAudioVolume
    {
        void SetMasterVolume(float level, ref Guid context);
        void GetMasterVolume(out float level);
        void SetMute([MarshalAs(UnmanagedType.Bool)] bool muted, ref Guid context);
        void GetMute([MarshalAs(UnmanagedType.Bool)] out bool muted);
    }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume
    {
        void RegisterControlChangeNotify(IntPtr client);
        void UnregisterControlChangeNotify(IntPtr client);
        void GetChannelCount(out int count);
        void SetMasterVolumeLevel(float level, ref Guid context);
        void SetMasterVolumeLevelScalar(float level, ref Guid context);
        void GetMasterVolumeLevel(out float level);
        void GetMasterVolumeLevelScalar(out float level);
    }

    public class StreamInfo
    {
        public string id;
        public int pid;
        public string app;
        public bool muted;
    }

    public class VolumeInfo
    {
        public string device;
        public float level;
    }

    public static class Helper
    {
        const int Render = 0, Capture = 1, ActiveDevices = 1, ActiveSession = 1, ExpiredSession = 2, AllContexts = 23;
        static readonly object output = new object();
        static readonly HashSet<string> mutedHere = new HashSet<string>();
        static Tray tray;
        static volatile bool stopping;
        public static int GuardedProcess;

        class Session
        {
            public string Id;
            public int Pid, State;
            public ISimpleAudioVolume Volume;
        }

        public static void Emit(string line)
        {
            lock (output) { Console.Out.WriteLine(line); Console.Out.Flush(); }
        }

        internal static void EmitEvent(string name) { Emit("{\"event\":\"" + name + "\"}"); }

        /// Reads the next request. Caller audio lines are played here, without the cost of JSON.
        public static string ReadRequest()
        {
            while (true)
            {
                var line = Console.In.ReadLine();
                if (line == null || !line.StartsWith("P ")) return line;
                try { CallAudio.Play(Convert.FromBase64String(line.Substring(2))); } catch (FormatException) { }
            }
        }

        public static void Start()
        {
            var ready = new ManualResetEvent(false);
            var ui = new Thread(() =>
            {
                tray = new Tray();
                var handle = tray.Handle;
                ready.Set();
                Application.Run();
            });
            ui.SetApartmentState(ApartmentState.STA);
            ui.IsBackground = true;
            ui.Start();
            ready.WaitOne();
            new Thread(Watch) { IsBackground = true }.Start();
        }

        public static void Stop()
        {
            stopping = true;
            CallAudio.Close();
            foreach (var session in Sessions(Render))
                if (mutedHere.Contains(session.Id)) SetMute(session, false);
            if (GuardedProcess != 0)
            {
                var kill = new ProcessStartInfo("taskkill", "/T /F /PID " + GuardedProcess) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
                try { Process.Start(kill).WaitForExit(3000); } catch (Exception) { }
            }
            tray.Invoke(new Action(() => { tray.Close(); Application.ExitThread(); }));
        }

        // Polled, because a new app must be muted within moments of making its first sound.
        static void Watch()
        {
            var last = "";
            while (!stopping)
            {
                try
                {
                    var now = string.Join("|", Sessions(Render).Select(s => s.Id).OrderBy(id => id));
                    if (now != last) { last = now; EmitEvent("streams"); }
                }
                catch (Exception error) { Console.Error.WriteLine("watch: " + error.Message); Thread.Sleep(1000); }
                Thread.Sleep(100);
            }
        }

        static object Activate(IMMDevice device, Type type)
        {
            var iid = type.GUID;
            object instance;
            device.Activate(ref iid, AllContexts, IntPtr.Zero, out instance);
            return instance;
        }

        static List<Session> Sessions(int flow)
        {
            var found = new List<Session>();
            var enumerator = (IMMDeviceEnumerator)new MMDeviceEnumerator();
            IMMDeviceCollection devices;
            enumerator.EnumAudioEndpoints(flow, ActiveDevices, out devices);
            int deviceCount;
            devices.GetCount(out deviceCount);
            for (var d = 0; d < deviceCount; d++)
            {
                // Devices and sessions can vanish while they are being listed.
                try
                {
                    IMMDevice device;
                    devices.Item(d, out device);
                    IAudioSessionEnumerator sessions;
                    ((IAudioSessionManager2)Activate(device, typeof(IAudioSessionManager2))).GetSessionEnumerator(out sessions);
                    int count;
                    sessions.GetCount(out count);
                    for (var i = 0; i < count; i++)
                    {
                        object raw;
                        sessions.GetSession(i, out raw);
                        var control = (IAudioSessionControl2)raw;
                        var session = new Session { Volume = (ISimpleAudioVolume)raw };
                        control.GetState(out session.State);
                        if (session.State == ExpiredSession) continue;
                        uint pid;
                        control.GetProcessId(out pid);
                        session.Pid = (int)pid;
                        control.GetSessionInstanceIdentifier(out session.Id);
                        found.Add(session);
                    }
                }
                catch (COMException) { }
            }
            return found;
        }

        static string AppName(int pid)
        {
            if (pid == 0) return "System sounds";
            try { using (var process = Process.GetProcessById(pid)) return process.ProcessName; }
            catch (Exception) { return "unknown"; }
        }

        static void SetMute(Session session, bool muted)
        {
            var context = Guid.Empty;
            try { session.Volume.SetMute(muted, ref context); } catch (COMException) { }
        }

        public static StreamInfo[] ListStreams()
        {
            return Sessions(Render).Select(session =>
            {
                bool muted;
                session.Volume.GetMute(out muted);
                return new StreamInfo { id = session.Id, pid = session.Pid, app = AppName(session.Pid), muted = muted };
            }).ToArray();
        }

        public static void SetMuted(string id, bool muted)
        {
            if (muted) mutedHere.Add(id); else mutedHere.Remove(id);
            foreach (var session in Sessions(Render)) if (session.Id == id) SetMute(session, muted);
        }

        public static string[] MicrophoneUsers()
        {
            return Sessions(Capture).Where(s => s.State == ActiveSession && s.Pid != 0).Select(s => AppName(s.Pid)).Distinct().ToArray();
        }

        public static VolumeInfo GetVolume()
        {
            IMMDevice device;
            ((IMMDeviceEnumerator)new MMDeviceEnumerator()).GetDefaultAudioEndpoint(Render, 1, out device);
            var info = new VolumeInfo();
            device.GetId(out info.device);
            ((IAudioEndpointVolume)Activate(device, typeof(IAudioEndpointVolume))).GetMasterVolumeLevelScalar(out info.level);
            return info;
        }

        public static void SetVolume(string id, float level)
        {
            IMMDevice device;
            ((IMMDeviceEnumerator)new MMDeviceEnumerator()).GetDevice(id, out device);
            var context = Guid.Empty;
            ((IAudioEndpointVolume)Activate(device, typeof(IAudioEndpointVolume))).SetMasterVolumeLevelScalar(Math.Max(0, Math.Min(1, level)), ref context);
        }

        public static void Notify(string text) { tray.BeginInvoke(new Action(() => tray.Notify(text))); }
        public static void ShowState(string source, string text, string call) { tray.BeginInvoke(new Action(() => tray.ShowState(source, text, call))); }
        public static void ShowCall(string text) { tray.BeginInvoke(new Action(() => tray.ShowCall(text))); }
        public static void ShowInCall(string text) { tray.BeginInvoke(new Action(() => tray.ShowInCall(text))); }
        public static void HideCall() { tray.BeginInvoke(new Action(() => tray.HideCall())); }
    }

    /// The caller's voice out and the microphone in, as 16 kHz mono 16-bit PCM. Nothing is stored.
    public static class CallAudio
    {
        const int Rate = 16000, ChunkBytes = 640, InputBuffers = 6, MaxQueued = 12, Done = 1, DefaultDevice = -1;

        [StructLayout(LayoutKind.Sequential, Pack = 2)]
        struct Format { public short Tag, Channels; public int Rate, BytesPerSecond; public short Block, Bits, Extra; }

        [StructLayout(LayoutKind.Sequential)]
        struct Header { public IntPtr Data; public int Length, Recorded; public IntPtr User; public int Flags, Loops; public IntPtr Next, Reserved; }

        [DllImport("winmm.dll")] static extern int waveOutOpen(out IntPtr handle, int device, ref Format format, IntPtr callback, IntPtr instance, int flags);
        [DllImport("winmm.dll")] static extern int waveOutPrepareHeader(IntPtr handle, IntPtr header, int size);
        [DllImport("winmm.dll")] static extern int waveOutUnprepareHeader(IntPtr handle, IntPtr header, int size);
        [DllImport("winmm.dll")] static extern int waveOutWrite(IntPtr handle, IntPtr header, int size);
        [DllImport("winmm.dll")] static extern int waveOutReset(IntPtr handle);
        [DllImport("winmm.dll")] static extern int waveOutClose(IntPtr handle);
        [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr handle, int device, ref Format format, IntPtr callback, IntPtr instance, int flags);
        [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr handle, IntPtr header, int size);
        [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr handle, IntPtr header, int size);
        [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr handle, IntPtr header, int size);
        [DllImport("winmm.dll")] static extern int waveInStart(IntPtr handle);
        [DllImport("winmm.dll")] static extern int waveInReset(IntPtr handle);
        [DllImport("winmm.dll")] static extern int waveInClose(IntPtr handle);

        static readonly int HeaderSize = Marshal.SizeOf(typeof(Header));
        static readonly object gate = new object();
        static readonly Queue<IntPtr> playing = new Queue<IntPtr>();
        static IntPtr output, input;
        static Thread recorder;
        static volatile bool recording;

        static IntPtr NewHeader(int bytes)
        {
            var header = Marshal.AllocHGlobal(HeaderSize);
            Marshal.StructureToPtr(new Header { Data = Marshal.AllocHGlobal(bytes), Length = bytes }, header, false);
            return header;
        }

        static Header Read(IntPtr header) { return (Header)Marshal.PtrToStructure(header, typeof(Header)); }

        static void Free(IntPtr header)
        {
            Marshal.FreeHGlobal(Read(header).Data);
            Marshal.FreeHGlobal(header);
        }

        static void Check(int result, string what)
        {
            if (result != 0) throw new InvalidOperationException("Opening the " + what + " failed (" + result + ")");
        }

        public static void Open()
        {
            Close();
            var format = new Format { Tag = 1, Channels = 1, Rate = Rate, BytesPerSecond = Rate * 2, Block = 2, Bits = 16 };
            lock (gate) Check(waveOutOpen(out output, DefaultDevice, ref format, IntPtr.Zero, IntPtr.Zero, 0), "headset");
            Check(waveInOpen(out input, DefaultDevice, ref format, IntPtr.Zero, IntPtr.Zero, 0), "microphone");
            recording = true;
            recorder = new Thread(Record) { IsBackground = true };
            recorder.Start();
        }

        static void Record()
        {
            var headers = Enumerable.Range(0, InputBuffers).Select(i => NewHeader(ChunkBytes)).ToArray();
            foreach (var header in headers)
            {
                waveInPrepareHeader(input, header, HeaderSize);
                waveInAddBuffer(input, header, HeaderSize);
            }
            waveInStart(input);
            for (var next = 0; recording;)
            {
                var header = Read(headers[next]);
                if ((header.Flags & Done) == 0) { Thread.Sleep(5); continue; }
                if (header.Recorded > 0)
                {
                    var voice = new byte[header.Recorded];
                    Marshal.Copy(header.Data, voice, 0, voice.Length);
                    Helper.Emit("{\"event\":\"voice\",\"data\":\"" + Convert.ToBase64String(voice) + "\"}");
                }
                waveInAddBuffer(input, headers[next], HeaderSize);
                next = (next + 1) % headers.Length;
            }
            waveInReset(input);
            foreach (var header in headers)
            {
                waveInUnprepareHeader(input, header, HeaderSize);
                Free(header);
            }
            waveInClose(input);
        }

        public static void Play(byte[] caller)
        {
            lock (gate)
            {
                if (output == IntPtr.Zero || caller.Length == 0) return;
                while (playing.Count > 0 && (Read(playing.Peek()).Flags & Done) != 0) Release(playing.Dequeue());
                // Dropping late audio keeps the conversation from drifting behind.
                if (playing.Count >= MaxQueued) return;
                var header = NewHeader(caller.Length);
                Marshal.Copy(caller, 0, Read(header).Data, caller.Length);
                waveOutPrepareHeader(output, header, HeaderSize);
                waveOutWrite(output, header, HeaderSize);
                playing.Enqueue(header);
            }
        }

        static void Release(IntPtr header)
        {
            waveOutUnprepareHeader(output, header, HeaderSize);
            Free(header);
        }

        public static void Close()
        {
            if (recording)
            {
                recording = false;
                recorder.Join(2000);
            }
            lock (gate)
            {
                if (output == IntPtr.Zero) return;
                waveOutReset(output);
                while (playing.Count > 0) Release(playing.Dequeue());
                waveOutClose(output);
                output = IntPtr.Zero;
            }
        }
    }

    /// Floats above other windows without taking keyboard focus.
    class CallPrompt : Form
    {
        static readonly Color Green = Color.FromArgb(40, 160, 70), Red = Color.FromArgb(210, 50, 50), Gray = Color.FromArgb(110, 118, 129);
        readonly Label title = new Label { Font = new Font("Segoe UI", 12, FontStyle.Bold), Location = new Point(16, 14), Size = new Size(280, 26) };
        readonly Button[] ringing, inCall;
        readonly Label detail = new Label { Location = new Point(16, 44), Size = new Size(280, 40) };

        public CallPrompt()
        {
            Text = "StayWired";
            FormBorderStyle = FormBorderStyle.FixedToolWindow;
            ControlBox = false;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            ClientSize = new Size(312, 140);
            BackColor = Color.White;
            Controls.Add(title);
            Controls.Add(detail);
            ringing = new[] { Choice("Allow", "allow", Green, 16), Choice("Reject", "reject", Red, 160) };
            inCall = new[] { Choice("End call", "hangup", Red, 16), Choice("Move to phone", "call-phone", Gray, 160) };
            Controls.AddRange(ringing);
            Controls.AddRange(inCall);
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        Button Choice(string text, string name, Color color, int left)
        {
            var button = new Button { Text = text, BackColor = color, ForeColor = Color.White, FlatStyle = FlatStyle.Flat, Font = new Font("Segoe UI", 10, FontStyle.Bold), Location = new Point(left, 92), Size = new Size(136, 34) };
            button.Click += delegate { Hide(); Helper.EmitEvent(name); };
            return button;
        }

        public void ShowRinging(string text) { ShowWith("Incoming phone call", text, ringing); }
        public void ShowInCall(string text) { ShowWith("You are on a call", text, inCall); }

        void ShowWith(string heading, string text, Button[] shown)
        {
            title.Text = heading;
            detail.Text = text;
            foreach (var button in ringing.Concat(inCall)) button.Visible = shown.Contains(button);
            if (Visible) return;
            var area = Screen.PrimaryScreen.WorkingArea;
            Location = new Point(area.Right - Width - 16, area.Bottom - Height - 16);
            Show();
        }
    }

    class Tray : Form
    {
        const int HotKeyMessage = 0x0312, Alt = 1, Control = 2, Shift = 4, NoRepeat = 0x4000;
        [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr window, int id, int modifiers, int key);
        [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr window, int id);

        class Shortcut { public string Label; public int Modifiers; public Keys Key; }
        static readonly Shortcut[] Shortcuts =
        {
            new Shortcut { Label = "Alt+Q", Modifiers = Alt, Key = Keys.Q },
            new Shortcut { Label = "Ctrl+F12", Modifiers = Control, Key = Keys.F12 },
            new Shortcut { Label = "Ctrl+Alt+Shift+S", Modifiers = Control | Alt | Shift, Key = Keys.S },
        };
        static readonly string ShortcutFile = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "staywired", "shortcut.txt");

        readonly CallPrompt prompt = new CallPrompt();
        readonly ToolStripMenuItem toggle = new ToolStripMenuItem("Switch to Phone");
        readonly ToolStripMenuItem shortcuts = new ToolStripMenuItem("Shortcut");
        readonly ToolStripMenuItem takeCall = new ToolStripMenuItem("Move call here");
        readonly ToolStripMenuItem giveCall = new ToolStripMenuItem("Move call to phone");
        readonly ToolStripMenuItem hangUp = new ToolStripMenuItem("Hang up");
        Shortcut shortcut = Shortcuts[0];
        readonly NotifyIcon icon = new NotifyIcon();
        readonly ToolStripMenuItem phone = new ToolStripMenuItem("Phone");
        readonly ToolStripMenuItem computer = new ToolStripMenuItem("Computer");
        readonly ToolStripMenuItem status = new ToolStripMenuItem("Starting") { Enabled = false };

        public Tray()
        {
            toggle.Click += delegate { Helper.EmitEvent("toggle"); };
            takeCall.Click += delegate { Helper.EmitEvent("call-here"); };
            giveCall.Click += delegate { Helper.EmitEvent("call-phone"); };
            hangUp.Click += delegate { Helper.EmitEvent("hangup"); };
            foreach (var option in Shortcuts)
            {
                var choice = option;
                shortcuts.DropDownItems.Add(new ToolStripMenuItem(choice.Label, null, delegate { Pick(choice); }));
            }
            ShowState("computer", "Starting", "");
            phone.Click += delegate { Helper.EmitEvent("phone"); };
            computer.Click += delegate { Helper.EmitEvent("computer"); };
            var quit = new ToolStripMenuItem("Quit");
            quit.Click += delegate { Helper.EmitEvent("quit"); };
            var menu = new ContextMenuStrip();
            menu.Items.AddRange(new ToolStripItem[] { toggle, new ToolStripSeparator(), phone, computer, new ToolStripSeparator(), status, takeCall, giveCall, hangUp, shortcuts, new ToolStripSeparator(), quit });
            icon.ContextMenuStrip = menu;
            icon.Icon = SystemIcons.Application;
            icon.Text = "StayWired";
            icon.Visible = true;
        }

        protected override void SetVisibleCore(bool value) { base.SetVisibleCore(false); }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            try
            {
                var saved = File.ReadAllText(ShortcutFile).Trim();
                shortcut = Shortcuts.FirstOrDefault(s => s.Label == saved) ?? shortcut;
            }
            catch (IOException) { }
            Register();
        }

        void Register()
        {
            UnregisterHotKey(Handle, 1);
            foreach (ToolStripMenuItem item in shortcuts.DropDownItems) item.Checked = item.Text == shortcut.Label;
            toggle.ShortcutKeyDisplayString = shortcut.Label;
            if (!RegisterHotKey(Handle, 1, shortcut.Modifiers | NoRepeat, (int)shortcut.Key))
                Notify(shortcut.Label + " is taken by another app. Pick another under Shortcut.");
        }

        void Pick(Shortcut choice)
        {
            shortcut = choice;
            Register();
            try { File.WriteAllText(ShortcutFile, choice.Label); } catch (IOException) { }
        }

        public void ShowCall(string text) { prompt.ShowRinging(text); }
        public void ShowInCall(string text) { prompt.ShowInCall(text); }
        public void HideCall() { prompt.Hide(); }

        protected override void WndProc(ref Message message)
        {
            if (message.Msg == HotKeyMessage) Helper.EmitEvent("toggle");
            base.WndProc(ref message);
        }

        public void Notify(string text) { icon.ShowBalloonTip(4000, "StayWired", text, ToolTipIcon.Info); }

        public void ShowState(string source, string text, string call)
        {
            toggle.Text = source == "phone" ? "Switch to Computer" : "Switch to Phone";
            takeCall.Visible = call == "phone";
            giveCall.Visible = call == "here";
            hangUp.Visible = call == "here" || call == "phone";
            phone.Checked = source == "phone";
            computer.Checked = source == "computer";
            status.Text = text;
            var tip = "Audio: " + (source == "phone" ? "Phone" : "Computer") + " - " + text;
            icon.Text = tip.Length > 63 ? tip.Substring(0, 63) : tip;
        }

        protected override void OnFormClosed(FormClosedEventArgs e)
        {
            UnregisterHotKey(Handle, 1);
            prompt.Close();
            icon.Visible = false;
            icon.Dispose();
            base.OnFormClosed(e);
        }
    }
}
