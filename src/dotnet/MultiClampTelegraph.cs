// Listener for MultiClamp Commander telegraphs (Telegraph SDK, "MCTG"). Commander pushes a
// packet for a channel whenever its mode, output signals, gains, filters, scale factors,
// external command sensitivity or membrane capacitance change, for every subscribed channel,
// without the SDK's per-process channel selection (which also switches Commander's tab).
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
        static readonly Dictionary<string, int> counts = new Dictionary<string, int>();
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

        // Number of packets received for this channel so far (changes => new state).
        public static int Count(string serial, uint channel)
        {
            lock (gate) { int n; return counts.TryGetValue(Key(serial, channel), out n) ? n : 0; }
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
                    ready.Set();
                    Application.Run();
                });
                thread.IsBackground = true;
                thread.SetApartmentState(ApartmentState.STA);
                thread.Start();
                ready.WaitOne();
            }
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
                packets[key] = b;
                int n; counts.TryGetValue(key, out n); counts[key] = n + 1;
            }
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
