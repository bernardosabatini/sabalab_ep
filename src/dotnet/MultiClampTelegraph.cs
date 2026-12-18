// Listener for MultiClamp Commander telegraphs (Telegraph SDK, "MCTG"). Commander sends a
// packet for a channel with its mode, output signals, gains, filters, scale factors, external
// command sensitivity and whole-cell compensation, without the SDK's per-process channel
// selection (which also switches Commander's tab).
// Commander is meant to push a packet on every change to subscribed channels, but it does not
// always do so (seen 2026-12-18: only the reply to the first request arrived). So the listener
// also asks for every subscribed channel's packet every PollMs, and Count() counts only
// packets whose contents changed: a new count always means a new state.
// A hidden top-level window on its own thread receives the packets; MATLAB reads the latest
// one per channel. MultiClamp700B.m compiles this file together with MultiClampMsg.cs.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace Sabalab
{
    public static class MultiClampTelegraph
    {
        static readonly object gate = new object();
        static Listener window;
        static Thread thread;
        static readonly Dictionary<string, byte[]> packets = new Dictionary<string, byte[]>();
        static readonly Dictionary<string, int> counts = new Dictionary<string, int>();     // distinct states
        static readonly Dictionary<string, int> received = new Dictionary<string, int>();   // all packets
        static System.Windows.Forms.Timer poll;

        // How often every subscribed channel's packet is requested (ms); 0 = never (rely on pushes).
        public static int PollMs = 250;
        static readonly HashSet<long> subscribed = new HashSet<long>();

        static uint openMsg, closeMsg, requestMsg, reconnectMsg;
        static readonly IntPtr HWND_BROADCAST = new IntPtr(0xffff);
        const int WM_COPYDATA = 0x004A;

        // Subscribe to a 700B channel. Safe to call repeatedly.
        public static void Open(string serial, uint channel)
        {
            Start();
            long id = Pack(serial, channel);
            lock (gate) subscribed.Add(id);
            PostMessage(HWND_BROADCAST, openMsg, window.Handle, new IntPtr(id));
        }

        // Ask Commander to send a packet now (also works without a subscription).
        public static void Request(string serial, uint channel)
        {
            Start();
            PostMessage(HWND_BROADCAST, requestMsg, window.Handle, new IntPtr(Pack(serial, channel)));
        }

        public static void Close(string serial, uint channel)
        {
            if (window == null) return;
            long id = Pack(serial, channel);
            lock (gate) subscribed.Remove(id);
            PostMessage(HWND_BROADCAST, closeMsg, window.Handle, new IntPtr(id));
        }

        // Number of distinct states received for this channel (a new count = a new state).
        public static int Count(string serial, uint channel)
        {
            lock (gate) { int n; return counts.TryGetValue(Key(serial, channel), out n) ? n : 0; }
        }

        // Packets received for this channel, changed or not (requests included).
        public static int Received(string serial, uint channel)
        {
            lock (gate) { int n; return received.TryGetValue(Key(serial, channel), out n) ? n : 0; }
        }

        // Latest raw packet for this channel, or an empty array.
        public static byte[] Packet(string serial, uint channel)
        {
            lock (gate) { byte[] b; return packets.TryGetValue(Key(serial, channel), out b) ? (byte[])b.Clone() : new byte[0]; }
        }

        static void Start()
        {
            lock (gate)
            {
                if (window != null) return;
                openMsg = RegisterWindowMessage("MultiClampTelegraphOpenMsg");
                closeMsg = RegisterWindowMessage("MultiClampTelegraphCloseMsg");
                requestMsg = RegisterWindowMessage("MultiClampTelegraphRequestMsg");
                reconnectMsg = RegisterWindowMessage("MultiClampTelegraphReconnectMsg");
                var ready = new ManualResetEvent(false);
                thread = new Thread(() =>
                {
                    window = new Listener();
                    window.CreateHandle(new CreateParams { Caption = "SabalabMultiClampTelegraph" });
                    poll = new System.Windows.Forms.Timer();
                    poll.Interval = 250;
                    poll.Tick += (s, e) => PollAll();
                    poll.Start();
                    ready.Set();
                    Application.Run();
                });
                thread.IsBackground = true;
                thread.SetApartmentState(ApartmentState.STA);
                thread.Start();
                ready.WaitOne();
            }
        }

        // Runs on the listener thread: ask Commander for every subscribed channel's packet.
        static void PollAll()
        {
            if (PollMs <= 0) return;
            if (poll.Interval != PollMs) poll.Interval = PollMs;
            long[] ids; lock (gate) { ids = new long[subscribed.Count]; subscribed.CopyTo(ids); }
            foreach (long id in ids) PostMessage(HWND_BROADCAST, requestMsg, window.Handle, new IntPtr(id));
        }

        // 700B signal IDs: channel in the top 4 bits, serial number in the low 28.
        static long Pack(string serial, uint channel)
        {
            uint sn = uint.Parse(serial.Trim());
            return (long)(((ulong)channel << 28) | (sn & 0x0FFFFFFFu));
        }
        static string Key(string serial, uint channel) { return uint.Parse(serial.Trim()) + "|" + channel; }

        class Listener : NativeWindow
        {
            [StructLayout(LayoutKind.Sequential)]
            struct COPYDATASTRUCT { public IntPtr dwData; public int cbData; public IntPtr lpData; }

            protected override void WndProc(ref Message m)
            {
                if (m.Msg == WM_COPYDATA)
                {
                    var cds = (COPYDATASTRUCT)Marshal.PtrToStructure(m.LParam, typeof(COPYDATASTRUCT));
                    if ((uint)cds.dwData.ToInt64() == requestMsg && cds.cbData >= 64)
                    {
                        var b = new byte[cds.cbData];
                        Marshal.Copy(cds.lpData, b, 0, cds.cbData);
                        Store(b);
                        m.Result = new IntPtr(1);
                        return;
                    }
                }
                else if (reconnectMsg != 0 && m.Msg == (int)reconnectMsg)
                {
                    // Commander restarted: re-open every subscription it asks about.
                    long id = m.LParam.ToInt64() & 0xFFFFFFFFL;
                    bool mine; lock (gate) mine = subscribed.Contains(id);
                    if (mine) PostMessage(HWND_BROADCAST, openMsg, Handle, new IntPtr(id));
                }
                base.WndProc(ref m);
            }
        }

        // Layout (MCTelegraphs.hpp, 700B): UINT uVersion, uStructSize, uComPortID, uAxoBusID,
        // uChannelID, ... szSerialNumber[16] at 156. Packed: see MultiClamp700B.telegraph() for every field.
        static void Store(byte[] b)
        {
            uint channel = BitConverter.ToUInt32(b, 16);
            string sn = SerialOf(b);
            if (sn == null) return;
            string key = sn + "|" + channel;
            lock (gate)
            {
                byte[] old;
                bool same = packets.TryGetValue(key, out old) && Same(old, b);
                packets[key] = b;
                int r; received.TryGetValue(key, out r); received[key] = r + 1;
                if (same) return;
                int n; counts.TryGetValue(key, out n); counts[key] = n + 1;
            }
        }

        static bool Same(byte[] a, byte[] b)
        {
            if (a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }

        const int SerialOffset = 156;          // szSerialNumber[16]; struct is packed (verified 2026-12-11)
        static string SerialOf(byte[] b)
        {
            const int off = SerialOffset;
            if (off + 16 > b.Length) return null;
            string s = System.Text.Encoding.ASCII.GetString(b, off, 16).TrimEnd('\0').Trim();
            uint v; return uint.TryParse(s, out v) ? v.ToString() : null;
        }

        [DllImport("user32", CharSet = CharSet.Ansi)] static extern uint RegisterWindowMessage(string name);
        [DllImport("user32")] static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    }
}
