// Thin .NET bridge to Molecular Devices' AxMultiClampMsg.dll (MultiClamp Commander API 1.0.0.9).
// MATLAB's loadlibrary needs a C compiler to parse the vendor header; .NET P/Invoke does not,
// and the C# compiler ships with Windows. MultiClamp700B.m builds this file on first use.
//
// The SDK's settings follow one pattern, MCCMSG_Get<X>(h, T* value, int* err) /
// MCCMSG_Set<X>(h, T value, int* err) with T = double, UINT or BOOL, plus actions
// MCCMSG_<X>(h, int* err). Functions are therefore resolved by name at run time.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace Sabalab
{
    public class MultiClampMsg : IDisposable
    {
        const int NoError = 6000;           // MCCMSG_ERROR_NOERROR
        public const uint HwType700B = 1;   // MCCMSG_HW_TYPE_MC700B

        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate IntPtr CreateFn(ref int e);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate void DestroyFn(IntPtr h);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetDoubleFn(IntPtr h, out double v, ref int e);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int SetDoubleFn(IntPtr h, double v, ref int e);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int GetUIntFn(IntPtr h, out uint v, ref int e);   // also BOOL*
        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int SetUIntFn(IntPtr h, uint v, ref int e);       // also BOOL
        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int ActionFn(IntPtr h, ref int e);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)] delegate int MeterFn(IntPtr h, out double v, uint meter, ref int e);
        [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Ansi)]
        delegate int FindFn(IntPtr h, out uint model, StringBuilder sn, uint bufSize, out uint com, out uint dev, out uint chan, ref int e);
        [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Ansi)]
        delegate int SelectFn(IntPtr h, uint model, string sn, uint com, uint dev, uint chan, ref int e);
        [UnmanagedFunctionPointer(CallingConvention.StdCall, CharSet = CharSet.Ansi)]
        delegate int ErrTextFn(IntPtr h, int e, StringBuilder buf, uint max);

        readonly IntPtr lib;
        IntPtr h = IntPtr.Zero;
        readonly Dictionary<string, Delegate> fns = new Dictionary<string, Delegate>();

        // The SDK keeps ONE selected amplifier channel per process (verified 2026-12-11: two
        // objects selecting channels 1 and 2 both acted on the last one). Each object therefore
        // remembers its selection and re-selects before any call if another object was last.
        static MultiClampMsg active;
        uint selModel, selCom, selDev; string selSn; bool selected;

        public bool IsSelected { get { return selected && active == this; } }

        public string Serial { get; private set; }
        public uint Channel { get; private set; }

        public MultiClampMsg(string dllPath, uint timeoutMs)
        {
            lib = LoadLibrary(dllPath);
            if (lib == IntPtr.Zero)
                throw new Exception("Cannot load " + dllPath + " (Win32 error " + Marshal.GetLastWin32Error() + ")");
            int e = NoError;
            h = Fn<CreateFn>("MCCMSG_CreateObject")(ref e);
            if (h == IntPtr.Zero) Check(e, "CreateObject");
            SetUInt("TimeOut", timeoutMs);
        }

        // ---- generic access: name is the part after MCCMSG_Get / MCCMSG_Set / MCCMSG_ ----
        public double GetDouble(string name)
        {
            Ensure(); double v; int e = NoError;
            Fn<GetDoubleFn>("MCCMSG_Get" + name)(h, out v, ref e); Check(e, "Get" + name); return v;
        }
        public void SetDouble(string name, double v)
        {
            Ensure(); int e = NoError; Fn<SetDoubleFn>("MCCMSG_Set" + name)(h, v, ref e); Check(e, "Set" + name);
        }
        public uint GetUInt(string name)
        {
            Ensure(); uint v; int e = NoError;
            Fn<GetUIntFn>("MCCMSG_Get" + name)(h, out v, ref e); Check(e, "Get" + name); return v;
        }
        public void SetUInt(string name, uint v)
        {
            Ensure(); int e = NoError; Fn<SetUIntFn>("MCCMSG_Set" + name)(h, v, ref e); Check(e, "Set" + name);
        }
        public bool GetBool(string name) { return GetUInt(name) != 0; }
        public void SetBool(string name, bool v) { SetUInt(name, v ? 1u : 0u); }
        public void Run(string name)
        {
            Ensure(); int e = NoError; Fn<ActionFn>("MCCMSG_" + name)(h, ref e); Check(e, name);
        }
        public void QuickSelectButton(uint button)
        {
            Ensure(); int e = NoError; Fn<SetUIntFn>("MCCMSG_QuickSelectButton")(h, button, ref e); Check(e, "QuickSelectButton");
        }
        public double GetMeterValue(uint meter)
        {
            // meters are shared by both channels (index 0-3), so no channel selection is needed
            double v; int e = NoError;
            Fn<MeterFn>("MCCMSG_GetMeterValue")(h, out v, meter, ref e); Check(e, "GetMeterValue"); return v;
        }
        public bool HasFunction(string fullName)
        {
            return GetProcAddress(lib, fullName) != IntPtr.Zero;
        }

        // Feedback resistor selector for the selected channel; vc=true for voltage clamp.
        public uint GetFeedbackResistor(bool vc)
        {
            return GetUInt("FeedbackResistor" + (vc ? "VC" : "IC") + (Channel == 2 ? "2" : "1"));
        }

        // ---- amplifier discovery ----
        // Every amplifier Commander knows about, as "model|serial|com|device|channel".
        public string[] List()
        {
            var list = new List<string>();
            uint model, com, dev, chan; int e = NoError;
            var sn = new StringBuilder(32);
            bool ok = Fn<FindFn>("MCCMSG_FindFirstMultiClamp")(h, out model, sn, (uint)sn.Capacity, out com, out dev, out chan, ref e) != 0;
            while (ok)
            {
                list.Add(string.Format("{0}|{1}|{2}|{3}|{4}", model, sn, com, dev, chan));
                sn.Clear();
                ok = Fn<FindFn>("MCCMSG_FindNextMultiClamp")(h, out model, sn, (uint)sn.Capacity, out com, out dev, out chan, ref e) != 0;
            }
            active = null;   // enumeration may move the selection
            return list.ToArray();
        }

        // Select a 700B channel (1 or 2); serial "" = first 700B found.
        // Commander may enumerate a 700B once rather than once per channel, so
        // match the amplifier by serial and pass the requested channel to Select.
        public void Select(uint channel, string serial)
        {
            if (channel != 1 && channel != 2) throw new ArgumentException("Channel must be 1 or 2.");
            foreach (var s in List())
            {
                var f = s.Split('|');
                uint model = uint.Parse(f[0]);
                if (model == HwType700B && (serial == "" || serial == f[1]))
                {
                    int e = NoError;
                    Fn<SelectFn>("MCCMSG_SelectMultiClamp")(h, model, f[1], uint.Parse(f[2]), uint.Parse(f[3]), channel, ref e);
                    Check(e, "SelectMultiClamp");
                    Serial = f[1]; Channel = channel;
                    selModel = model; selSn = f[1]; selCom = uint.Parse(f[2]); selDev = uint.Parse(f[3]);
                    selected = true; active = this;
                    return;
                }
            }
            throw new Exception("No MultiClamp 700B" + (serial == "" ? "" : " " + serial) + " found. Is MultiClamp Commander running?");
        }

        void Ensure()
        {
            if (!selected || active == this) return;
            int e = NoError;
            Fn<SelectFn>("MCCMSG_SelectMultiClamp")(h, selModel, selSn, selCom, selDev, Channel, ref e);
            Check(e, "SelectMultiClamp");
            active = this;
        }

        public void Dispose()
        {
            if (active == this) active = null;
            if (h != IntPtr.Zero) { Fn<DestroyFn>("MCCMSG_DestroyObject")(h); h = IntPtr.Zero; }
        }

        T Fn<T>(string name) where T : class
        {
            Delegate d;
            if (!fns.TryGetValue(name, out d))
            {
                IntPtr p = GetProcAddress(lib, name);
                if (p == IntPtr.Zero) throw new Exception("AxMultiClampMsg has no function " + name);
                d = Marshal.GetDelegateForFunctionPointer(p, typeof(T));
                fns[name] = d;
            }
            T t = d as T;
            if (t == null) throw new Exception(name + " was already used with a different signature");
            return t;
        }

        void Check(int e, string what)
        {
            if (e == NoError) return;
            var sb = new StringBuilder(256);
            try { Fn<ErrTextFn>("MCCMSG_BuildErrorText")(h, e, sb, (uint)sb.Capacity); } catch { }
            throw new Exception(what + " failed: " + (sb.Length > 0 ? sb.ToString() : "error " + e));
        }

        [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr LoadLibrary(string path);
        [DllImport("kernel32", CharSet = CharSet.Ansi, ExactSpelling = true)] static extern IntPtr GetProcAddress(IntPtr lib, string name);
    }
}
