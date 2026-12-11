// Thin .NET bridge to Molecular Devices' AxMultiClampMsg.dll (MultiClamp Commander API 1.0.0.9).
// MATLAB's loadlibrary needs a C compiler to parse the vendor header; .NET P/Invoke does not,
// and the C# compiler ships with Windows. MultiClamp700B.m builds this file on first use.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace Sabalab
{
    public class MultiClampMsg : IDisposable
    {
        const string Dll = "AxMultiClampMsg.dll";
        const int NoError = 6000;           // MCCMSG_ERROR_NOERROR
        public const uint HwType700B = 1;   // MCCMSG_HW_TYPE_MC700B

        IntPtr h = IntPtr.Zero;
        public string Serial { get; private set; }
        public uint Channel { get; private set; }

        public MultiClampMsg(string dllPath, uint timeoutMs)
        {
            if (LoadLibrary(dllPath) == IntPtr.Zero)
                throw new Exception("Cannot load " + dllPath + " (Win32 error " + Marshal.GetLastWin32Error() + ")");
            int e = NoError;
            h = MCCMSG_CreateObject(ref e); Check(e, "CreateObject");
            MCCMSG_SetTimeOut(h, timeoutMs, ref e); Check(e, "SetTimeOut");
        }

        // Every amplifier channel Commander knows about, as "model|serial|com|device|channel".
        public string[] List()
        {
            var list = new List<string>();
            uint model, com, dev, chan; int e = NoError;
            var sn = new StringBuilder(32);
            bool ok = MCCMSG_FindFirstMultiClamp(h, out model, sn, (uint)sn.Capacity, out com, out dev, out chan, ref e);
            while (ok)
            {
                list.Add(string.Format("{0}|{1}|{2}|{3}|{4}", model, sn, com, dev, chan));
                sn.Clear();
                ok = MCCMSG_FindNextMultiClamp(h, out model, sn, (uint)sn.Capacity, out com, out dev, out chan, ref e);
            }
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
                    MCCMSG_SelectMultiClamp(h, model, f[1], uint.Parse(f[2]), uint.Parse(f[3]), channel, ref e);
                    Check(e, "SelectMultiClamp");
                    Serial = f[1]; Channel = channel;
                    return;
                }
            }
            throw new Exception("No MultiClamp 700B" + (serial == "" ? "" : " " + serial) + " found. Is MultiClamp Commander running?");
        }

        public uint GetMode() { uint v; int e = NoError; MCCMSG_GetMode(h, out v, ref e); Check(e, "GetMode"); return v; }
        public void SetMode(uint v) { int e = NoError; MCCMSG_SetMode(h, v, ref e); Check(e, "SetMode"); }
        public double GetHolding() { double v; int e = NoError; MCCMSG_GetHolding(h, out v, ref e); Check(e, "GetHolding"); return v; }
        public void SetHolding(double v) { int e = NoError; MCCMSG_SetHolding(h, v, ref e); Check(e, "SetHolding"); }
        public bool GetHoldingEnable() { int v; int e = NoError; MCCMSG_GetHoldingEnable(h, out v, ref e); Check(e, "GetHoldingEnable"); return v != 0; }
        public void SetHoldingEnable(bool v) { int e = NoError; MCCMSG_SetHoldingEnable(h, v ? 1 : 0, ref e); Check(e, "SetHoldingEnable"); }
        public uint GetPrimarySignal() { uint v; int e = NoError; MCCMSG_GetPrimarySignal(h, out v, ref e); Check(e, "GetPrimarySignal"); return v; }
        public double GetPrimarySignalGain() { double v; int e = NoError; MCCMSG_GetPrimarySignalGain(h, out v, ref e); Check(e, "GetPrimarySignalGain"); return v; }
        public void SetPrimarySignalGain(double v) { int e = NoError; MCCMSG_SetPrimarySignalGain(h, v, ref e); Check(e, "SetPrimarySignalGain"); }
        public double GetPrimarySignalLPF() { double v; int e = NoError; MCCMSG_GetPrimarySignalLPF(h, out v, ref e); Check(e, "GetPrimarySignalLPF"); return v; }
        public void SetPrimarySignalLPF(double v) { int e = NoError; MCCMSG_SetPrimarySignalLPF(h, v, ref e); Check(e, "SetPrimarySignalLPF"); }
        public uint GetSecondarySignal() { uint v; int e = NoError; MCCMSG_GetSecondarySignal(h, out v, ref e); Check(e, "GetSecondarySignal"); return v; }
        public double GetSecondarySignalGain() { double v; int e = NoError; MCCMSG_GetSecondarySignalGain(h, out v, ref e); Check(e, "GetSecondarySignalGain"); return v; }
        // Feedback resistor (ohms, as reported) for the selected channel; vc=true for voltage clamp.
        public uint GetFeedbackResistor(bool vc)
        {
            uint v; int e = NoError;
            if (Channel == 2) { if (vc) MCCMSG_GetFeedbackResistorVC2(h, out v, ref e); else MCCMSG_GetFeedbackResistorIC2(h, out v, ref e); }
            else { if (vc) MCCMSG_GetFeedbackResistorVC1(h, out v, ref e); else MCCMSG_GetFeedbackResistorIC1(h, out v, ref e); }
            Check(e, "GetFeedbackResistor");
            return v;
        }
        public double GetMeterValue(uint meter) { double v; int e = NoError; MCCMSG_GetMeterValue(h, out v, meter, ref e); Check(e, "GetMeterValue"); return v; }
        public void AutoPipetteOffset() { int e = NoError; MCCMSG_AutoPipetteOffset(h, ref e); Check(e, "AutoPipetteOffset"); }
        public void AutoFastComp() { int e = NoError; MCCMSG_AutoFastComp(h, ref e); Check(e, "AutoFastComp"); }
        public void AutoSlowComp() { int e = NoError; MCCMSG_AutoSlowComp(h, ref e); Check(e, "AutoSlowComp"); }

        public void Dispose()
        {
            if (h != IntPtr.Zero) { MCCMSG_DestroyObject(h); h = IntPtr.Zero; }
        }

        void Check(int e, string what)
        {
            if (e == NoError) return;
            var sb = new StringBuilder(256);
            try { MCCMSG_BuildErrorText(h, e, sb, (uint)sb.Capacity); } catch { }
            throw new Exception(what + " failed: " + (sb.Length > 0 ? sb.ToString() : "error " + e));
        }

        [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr LoadLibrary(string path);

        [DllImport(Dll)] static extern IntPtr MCCMSG_CreateObject(ref int e);
        [DllImport(Dll)] static extern void MCCMSG_DestroyObject(IntPtr h);
        [DllImport(Dll)] static extern bool MCCMSG_SetTimeOut(IntPtr h, uint ms, ref int e);
        [DllImport(Dll, CharSet = CharSet.Ansi)] static extern bool MCCMSG_FindFirstMultiClamp(IntPtr h, out uint model, StringBuilder sn, uint bufSize, out uint com, out uint dev, out uint chan, ref int e);
        [DllImport(Dll, CharSet = CharSet.Ansi)] static extern bool MCCMSG_FindNextMultiClamp(IntPtr h, out uint model, StringBuilder sn, uint bufSize, out uint com, out uint dev, out uint chan, ref int e);
        [DllImport(Dll, CharSet = CharSet.Ansi)] static extern bool MCCMSG_SelectMultiClamp(IntPtr h, uint model, string sn, uint com, uint dev, uint chan, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetMode(IntPtr h, out uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_SetMode(IntPtr h, uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetHolding(IntPtr h, out double v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_SetHolding(IntPtr h, double v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetHoldingEnable(IntPtr h, out int v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_SetHoldingEnable(IntPtr h, int v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetPrimarySignal(IntPtr h, out uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetPrimarySignalGain(IntPtr h, out double v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_SetPrimarySignalGain(IntPtr h, double v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetPrimarySignalLPF(IntPtr h, out double v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_SetPrimarySignalLPF(IntPtr h, double v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetSecondarySignal(IntPtr h, out uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetSecondarySignalGain(IntPtr h, out double v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetMeterValue(IntPtr h, out double v, uint meter, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetFeedbackResistorVC1(IntPtr h, out uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetFeedbackResistorIC1(IntPtr h, out uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetFeedbackResistorVC2(IntPtr h, out uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_GetFeedbackResistorIC2(IntPtr h, out uint v, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_AutoPipetteOffset(IntPtr h, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_AutoFastComp(IntPtr h, ref int e);
        [DllImport(Dll)] static extern bool MCCMSG_AutoSlowComp(IntPtr h, ref int e);
        [DllImport(Dll, CharSet = CharSet.Ansi)] static extern bool MCCMSG_BuildErrorText(IntPtr h, int e, StringBuilder buf, uint max);
    }
}
