<#
.SYNOPSIS
    Mic Volume Guard - locks the volume of EVERY microphone (recording device) in Windows at 100%.

.DESCRIPTION
    Event-driven microphone volume locker for Windows.

    Instead of polling the audio API in a loop, the script subscribes to the Core Audio
    notifications (IAudioEndpointVolumeCallback + IMMNotificationClient). The moment any
    application, driver, game, Discord, Zoom, OBS or the user moves a microphone slider,
    the change is reverted back to the target level (100% by default) within milliseconds.

    New devices (USB headsets, webcams, virtual cables) are picked up automatically as
    soon as Windows reports them.

    CPU usage while idle is effectively zero: the process sleeps until Windows wakes it.

.PARAMETER Target
    Target volume in percent (0-100). Default: 100.

.PARAMETER Unmute
    Also keep the microphone unmuted. Off by default.

.PARAMETER RescanSeconds
    Safety net: how often to re-enumerate devices and re-check levels, in seconds.
    Set to 0 to disable. Default: 30.

.PARAMETER Once
    Apply the target volume once and exit (no locking, no background loop).

.PARAMETER Status
    Print all recording devices with their current volume and exit.

.PARAMETER LogPath
    Log file path. Default: %LOCALAPPDATA%\MicVolumeGuard\MicVolumeGuard.log

.PARAMETER Quiet
    Do not write to the console (used by the hidden background launcher).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\MicVolumeGuard.ps1
    Locks every microphone at 100% and keeps running.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\MicVolumeGuard.ps1 -Target 85 -Unmute
    Locks every microphone at 85% and keeps it unmuted.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\MicVolumeGuard.ps1 -Status
    Shows the current level of every recording device.

.LINK
    https://github.com/w1zardz/mic-volume-guard
#>
[CmdletBinding()]
param(
    [ValidateRange(0, 100)]
    [int]$Target = 100,

    [switch]$Unmute,

    [ValidateRange(0, 86400)]
    [int]$RescanSeconds = 30,

    [switch]$Once,

    [switch]$Status,

    [string]$LogPath,

    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# ---------------------------------------------------------------------------
# Single instance guard
# ---------------------------------------------------------------------------
$script:Mutex = $null
if (-not $Once -and -not $Status) {
    $created = $false
    $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $script:Mutex = New-Object System.Threading.Mutex($true, ('Local\MicVolumeGuard_' + $userSid), [ref]$created)
    if (-not $created) {
        Write-Host 'Mic Volume Guard is already running. Exiting.'
        exit 0
    }
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
if (-not $LogPath) {
    $logDir = Join-Path $env:LOCALAPPDATA 'MicVolumeGuard'
    $LogPath = Join-Path $logDir 'MicVolumeGuard.log'
} else {
    $logDir = Split-Path -Parent $LogPath
}
if ($logDir -and -not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}

function Write-Log {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message
    if (-not $Quiet) { Write-Host $line }
    try {
        # Rotate at 1 MB
        if ((Test-Path -LiteralPath $LogPath) -and ((Get-Item -LiteralPath $LogPath).Length -gt 1MB)) {
            Move-Item -LiteralPath $LogPath -Destination ($LogPath + '.1') -Force
        }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    } catch { }
}

# ---------------------------------------------------------------------------
# Core Audio interop (WASAPI / MMDevice API)
# ---------------------------------------------------------------------------
if (-not ('MicVolumeGuard.MicLock' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

namespace MicVolumeGuard
{
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumeratorComObject { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
        [PreserveSig] int RegisterEndpointNotificationCallback(IMMNotificationClient client);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IMMNotificationClient client);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams,
                                   [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out uint state);
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioEndpointVolume
    {
        [PreserveSig] int RegisterControlChangeNotify(IAudioEndpointVolumeCallback client);
        [PreserveSig] int UnregisterControlChangeNotify(IAudioEndpointVolumeCallback client);
        [PreserveSig] int GetChannelCount(out uint count);
        [PreserveSig] int SetMasterVolumeLevel(float level, ref Guid eventContext);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid eventContext);
        [PreserveSig] int GetMasterVolumeLevel(out float level);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
        [PreserveSig] int SetChannelVolumeLevel(uint channel, float level, ref Guid eventContext);
        [PreserveSig] int SetChannelVolumeLevelScalar(uint channel, float level, ref Guid eventContext);
        [PreserveSig] int GetChannelVolumeLevel(uint channel, out float level);
        [PreserveSig] int GetChannelVolumeLevelScalar(uint channel, out float level);
        [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid eventContext);
        [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
        [PreserveSig] int GetVolumeStepInfo(out uint step, out uint stepCount);
        [PreserveSig] int VolumeStepUp(ref Guid eventContext);
        [PreserveSig] int VolumeStepDown(ref Guid eventContext);
        [PreserveSig] int QueryHardwareSupport(out uint mask);
        [PreserveSig] int GetVolumeRange(out float min, out float max, out float increment);
    }

    [ComImport, Guid("657804FA-D6AD-4496-8A60-352752AF4F89"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioEndpointVolumeCallback
    {
        [PreserveSig] int OnNotify(IntPtr notifyData);
    }

    [ComImport, Guid("7991EEC9-7E89-4D85-8390-6C703CEC60C0"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMNotificationClient
    {
        [PreserveSig] int OnDeviceStateChanged([MarshalAs(UnmanagedType.LPWStr)] string deviceId, uint newState);
        [PreserveSig] int OnDeviceAdded([MarshalAs(UnmanagedType.LPWStr)] string deviceId);
        [PreserveSig] int OnDeviceRemoved([MarshalAs(UnmanagedType.LPWStr)] string deviceId);
        [PreserveSig] int OnDefaultDeviceChanged(int flow, int role, [MarshalAs(UnmanagedType.LPWStr)] string deviceId);
        [PreserveSig] int OnPropertyValueChanged([MarshalAs(UnmanagedType.LPWStr)] string deviceId, PropertyKey key);
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct PropertyKey
    {
        public Guid fmtid;
        public int pid;
    }

    /// <summary>
    /// PROPVARIANT. The two 64-bit slots pad the struct to 24 bytes so that the buffer we hand
    /// to IPropertyStore.GetValue is never smaller than the one COM writes into (24 bytes on x64).
    /// </summary>
    [StructLayout(LayoutKind.Explicit)]
    internal struct PropVariant
    {
        [FieldOffset(0)] public short vt;
        [FieldOffset(2)] public short wReserved1;
        [FieldOffset(4)] public short wReserved2;
        [FieldOffset(6)] public short wReserved3;
        [FieldOffset(8)] public IntPtr pointerValue;
        [FieldOffset(8)] public long slot1;
        [FieldOffset(16)] public long slot2;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    internal struct VolumeNotificationHeader
    {
        public Guid guidEventContext;
        public int bMuted;
        public float fMasterVolume;
        public uint nChannels;
    }

    /// <summary>Volume change callback for a single endpoint. Never calls back into COM directly.</summary>
    internal class VolumeCallback : IAudioEndpointVolumeCallback
    {
        private readonly string _deviceId;

        public VolumeCallback(string deviceId) { _deviceId = deviceId; }

        public int OnNotify(IntPtr notifyData)
        {
            try
            {
                if (notifyData != IntPtr.Zero)
                {
                    VolumeNotificationHeader h = (VolumeNotificationHeader)Marshal.PtrToStructure(
                        notifyData, typeof(VolumeNotificationHeader));
                    // Ignore the notification produced by our own write - otherwise we would loop.
                    if (h.guidEventContext == MicLock.EventContext) return 0;
                }
                MicLock.QueueEnforce(_deviceId);
            }
            catch { }
            return 0;
        }
    }

    /// <summary>Device add/remove/state callback.</summary>
    internal class DeviceCallback : IMMNotificationClient
    {
        public int OnDeviceStateChanged(string deviceId, uint newState) { MicLock.QueueRescan(); return 0; }
        public int OnDeviceAdded(string deviceId) { MicLock.QueueRescan(); return 0; }
        public int OnDeviceRemoved(string deviceId) { MicLock.QueueRescan(); return 0; }
        public int OnDefaultDeviceChanged(int flow, int role, string deviceId) { MicLock.QueueRescan(); return 0; }
        public int OnPropertyValueChanged(string deviceId, PropertyKey key) { return 0; }
    }

    internal class Endpoint
    {
        public string Id;
        public string Name;
        public IMMDevice Device;
        public IAudioEndpointVolume Volume;
        public VolumeCallback Callback;
        public DateTime LastLog = DateTime.MinValue;
    }

    /// <summary>
    /// Locks every capture endpoint (microphone) at a fixed volume using Core Audio events.
    /// </summary>
    public static class MicLock
    {
        private const int E_CAPTURE = 1;                 // EDataFlow.eCapture
        private const int DEVICE_STATE_ACTIVE = 0x1;
        private const int CLSCTX_ALL = 23;
        private const int STGM_READ = 0;
        private const float EPSILON = 0.0005f;

        private static readonly Guid IID_IAudioEndpointVolume = new Guid("5CDF2C82-841E-4546-9722-0CF74078229A");
        private static readonly PropertyKey PKEY_Device_FriendlyName = MakeKey(
            "A45C254E-DF1C-4EFD-8020-67D146A850E0", 14);

        internal static readonly Guid EventContext = Guid.NewGuid();

        private static readonly object _sync = new object();
        private static readonly Dictionary<string, Endpoint> _endpoints = new Dictionary<string, Endpoint>();
        private static readonly ConcurrentQueue<string> _work = new ConcurrentQueue<string>();
        private static readonly ConcurrentDictionary<string, byte> _pending = new ConcurrentDictionary<string, byte>();
        private static readonly ConcurrentQueue<string> _log = new ConcurrentQueue<string>();
        private static readonly AutoResetEvent _signal = new AutoResetEvent(false);
        private static readonly AutoResetEvent _logSignal = new AutoResetEvent(false);

        private static IMMDeviceEnumerator _enumerator;
        private static DeviceCallback _deviceCallback;
        private static Thread _worker;
        private static volatile bool _running;
        private static float _target = 1.0f;
        private static bool _unmute;

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PropVariant pvar);

        private static PropertyKey MakeKey(string guid, int pid)
        {
            PropertyKey k = new PropertyKey();
            k.fmtid = new Guid(guid);
            k.pid = pid;
            return k;
        }

        private static void Log(string message)
        {
            _log.Enqueue(message);
            _logSignal.Set();
        }

        /// <summary>Sleeps until a log, worker exit, or the safety-rescan deadline.</summary>
        public static void WaitForLog(int milliseconds) { _logSignal.WaitOne(milliseconds); }

        /// <summary>Pops one pending log line, or null when the queue is empty.</summary>
        public static string DequeueLog()
        {
            string line;
            if (_log.TryDequeue(out line)) return line;
            return null;
        }

        internal static void QueueEnforce(string deviceId)
        {
            if (_running && _pending.TryAdd(deviceId, 0))
            {
                _work.Enqueue(deviceId);
                _signal.Set();
            }
        }

        internal static void QueueRescan()
        {
            QueueEnforce("*");
        }

        /// <summary>Forces a full re-enumeration and re-check of every microphone.</summary>
        public static void Rescan()
        {
            QueueRescan();
        }

        public static bool IsRunning { get { return _running; } }

        /// <summary>Reports every active recording device as "name|volume%|muted".</summary>
        public static string[] ListDevices()
        {
            List<string> result = new List<string>();
            IMMDeviceEnumerator enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
            IMMDeviceCollection collection = null;
            try
            {
                Marshal.ThrowExceptionForHR(enumerator.EnumAudioEndpoints(E_CAPTURE, DEVICE_STATE_ACTIVE, out collection));
                uint count;
                Marshal.ThrowExceptionForHR(collection.GetCount(out count));
                for (uint i = 0; i < count; i++)
                {
                    IMMDevice device;
                    if (collection.Item(i, out device) != 0) continue;
                    IAudioEndpointVolume vol = null;
                    try
                    {
                        string id;
                        Marshal.ThrowExceptionForHR(device.GetId(out id));
                        string name = GetFriendlyName(device);
                        object volObject;
                        Guid iid = IID_IAudioEndpointVolume;
                        if (device.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out volObject) != 0) continue;
                        vol = (IAudioEndpointVolume)volObject;
                        float level;
                        if (vol.GetMasterVolumeLevelScalar(out level) != 0) continue;
                        bool muted;
                        if (vol.GetMute(out muted) != 0) continue;
                        result.Add(string.Format("{0}|{1:0.#}|{2}|{3}", name, level * 100f, muted ? "muted" : "on", id));
                    }
                    finally
                    {
                        if (vol != null) Marshal.ReleaseComObject(vol);
                        Marshal.ReleaseComObject(device);
                    }
                }
            }
            finally
            {
                if (collection != null) Marshal.ReleaseComObject(collection);
                Marshal.ReleaseComObject(enumerator);
            }
            return result.ToArray();
        }

        /// <summary>Applies the target volume to every microphone once, without installing hooks.</summary>
        public static int ApplyOnce(float targetPercent, bool unmute)
        {
            float target = Clamp(targetPercent / 100f);
            int changed = 0;
            IMMDeviceEnumerator enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
            IMMDeviceCollection collection = null;
            Guid ctx = EventContext;
            try
            {
                Marshal.ThrowExceptionForHR(enumerator.EnumAudioEndpoints(E_CAPTURE, DEVICE_STATE_ACTIVE, out collection));
                uint count;
                Marshal.ThrowExceptionForHR(collection.GetCount(out count));
                for (uint i = 0; i < count; i++)
                {
                    IMMDevice device;
                    if (collection.Item(i, out device) != 0) continue;
                    IAudioEndpointVolume vol = null;
                    try
                    {
                        object volObject;
                        Guid iid = IID_IAudioEndpointVolume;
                        Marshal.ThrowExceptionForHR(device.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out volObject));
                        vol = (IAudioEndpointVolume)volObject;
                        float level;
                        Marshal.ThrowExceptionForHR(vol.GetMasterVolumeLevelScalar(out level));
                        if (Math.Abs(level - target) > EPSILON)
                        {
                            Marshal.ThrowExceptionForHR(vol.SetMasterVolumeLevelScalar(target, ref ctx));
                            changed++;
                            Log(string.Format("set {0}: {1:0.#}% -> {2:0.#}%", GetFriendlyName(device), level * 100f, target * 100f));
                        }
                        if (unmute)
                        {
                            bool muted;
                            Marshal.ThrowExceptionForHR(vol.GetMute(out muted));
                            if (muted)
                            {
                                Marshal.ThrowExceptionForHR(vol.SetMute(false, ref ctx));
                                changed++;
                                Log("unmuted " + GetFriendlyName(device));
                            }
                        }
                    }
                    finally
                    {
                        if (vol != null) Marshal.ReleaseComObject(vol);
                        Marshal.ReleaseComObject(device);
                    }
                }
            }
            finally
            {
                if (collection != null) Marshal.ReleaseComObject(collection);
                Marshal.ReleaseComObject(enumerator);
            }
            return changed;
        }

        /// <summary>Starts the lock: hooks every microphone and reverts any volume change.</summary>
        public static void Start(float targetPercent, bool unmute)
        {
            lock (_sync)
            {
                if (_running) return;
                _target = Clamp(targetPercent / 100f);
                _unmute = unmute;
                _running = true;

                _worker = new Thread(WorkerLoop);
                _worker.IsBackground = true;
                _worker.SetApartmentState(ApartmentState.MTA);
                _worker.Start();
            }
        }

        public static void Stop()
        {
            lock (_sync)
            {
                _running = false;
                _signal.Set();
            }
            if (_worker != null) _worker.Join(3000);
        }

        private static float Clamp(float v)
        {
            if (v < 0f) return 0f;
            if (v > 1f) return 1f;
            return v;
        }

        private static void WorkerLoop()
        {
            try
            {
                _enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
                _deviceCallback = new DeviceCallback();
                Marshal.ThrowExceptionForHR(_enumerator.RegisterEndpointNotificationCallback(_deviceCallback));
                RefreshEndpoints();
                EnforceAll();

                while (_running)
                {
                    _signal.WaitOne();
                    if (!_running) break;

                    string item;
                    bool rescan = false;
                    HashSet<string> ids = new HashSet<string>();
                    // Bound each batch so a noisy driver cannot starve enforcement.
                    int batchSize = _work.Count;
                    for (int i = 0; i < batchSize && _work.TryDequeue(out item); i++)
                    {
                        byte ignored;
                        _pending.TryRemove(item, out ignored);
                        if (item == "*") rescan = true;
                        else ids.Add(item);
                    }

                    if (rescan)
                    {
                        RefreshEndpoints();
                        EnforceAll();
                    }
                    else
                    {
                        foreach (string id in ids) Enforce(id);
                    }
                }
            }
            catch (Exception ex)
            {
                Log("worker error: " + ex.Message);
            }
            finally
            {
                try { Cleanup(); }
                finally { _running = false; _logSignal.Set(); }
            }
        }

        private static void Cleanup()
        {
            lock (_sync)
            {
                foreach (Endpoint ep in _endpoints.Values) DetachEndpoint(ep);
                _endpoints.Clear();
                string ignored;
                while (_work.TryDequeue(out ignored)) { }
                _pending.Clear();
                if (_enumerator != null)
                {
                    try
                    {
                        if (_deviceCallback != null) _enumerator.UnregisterEndpointNotificationCallback(_deviceCallback);
                        Marshal.ReleaseComObject(_enumerator);
                    }
                    catch { }
                    _enumerator = null;
                }
            }
        }

        private static void DetachEndpoint(Endpoint ep)
        {
            try
            {
                if (ep.Volume != null)
                {
                    if (ep.Callback != null) ep.Volume.UnregisterControlChangeNotify(ep.Callback);
                    Marshal.ReleaseComObject(ep.Volume);
                }
            }
            catch { }
            finally
            {
                if (ep.Device != null) { try { Marshal.ReleaseComObject(ep.Device); } catch { } }
            }
        }

        private static string GetFriendlyName(IMMDevice device)
        {
            IPropertyStore store = null;
            try
            {
                if (device.OpenPropertyStore(STGM_READ, out store) != 0 || store == null) return "Unknown microphone";
                PropertyKey key = PKEY_Device_FriendlyName;
                PropVariant value;
                if (store.GetValue(ref key, out value) != 0) return "Unknown microphone";
                try
                {
                    if (value.vt == 31 && value.pointerValue != IntPtr.Zero) // VT_LPWSTR
                        return Marshal.PtrToStringUni(value.pointerValue);
                    return "Unknown microphone";
                }
                finally { PropVariantClear(ref value); }
            }
            catch { return "Unknown microphone"; }
            finally { if (store != null) Marshal.ReleaseComObject(store); }
        }

        /// <summary>Enumerates capture endpoints, hooking new ones and dropping the gone ones.</summary>
        private static void RefreshEndpoints()
        {
            lock (_sync)
            {
                if (_enumerator == null) return;
                IMMDeviceCollection collection;
                Marshal.ThrowExceptionForHR(_enumerator.EnumAudioEndpoints(E_CAPTURE, DEVICE_STATE_ACTIVE, out collection));
                HashSet<string> present = new HashSet<string>();
                try
                {
                    uint count;
                    Marshal.ThrowExceptionForHR(collection.GetCount(out count));
                    for (uint i = 0; i < count; i++)
                    {
                        IMMDevice device;
                        if (collection.Item(i, out device) != 0) continue;
                        Endpoint ep = new Endpoint();
                        ep.Device = device;
                        try
                        {
                            string id;
                            Marshal.ThrowExceptionForHR(device.GetId(out id));
                            present.Add(id);
                            if (_endpoints.ContainsKey(id)) continue;

                            ep.Id = id;
                            ep.Name = GetFriendlyName(device);
                            object volObject;
                            Guid iid = IID_IAudioEndpointVolume;
                            Marshal.ThrowExceptionForHR(device.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out volObject));
                            ep.Volume = (IAudioEndpointVolume)volObject;
                            ep.Callback = new VolumeCallback(id);
                            Marshal.ThrowExceptionForHR(ep.Volume.RegisterControlChangeNotify(ep.Callback));
                            _endpoints[id] = ep;
                            Log("locked: " + ep.Name);
                            ep = null; // The endpoint dictionary now owns the COM references.
                        }
                        catch (Exception ex) { Log("attach error on " + ep.Name + ": " + ex.Message); }
                        finally { if (ep != null) DetachEndpoint(ep); }
                    }
                }
                finally { Marshal.ReleaseComObject(collection); }

                List<string> gone = new List<string>();
                foreach (string id in _endpoints.Keys) if (!present.Contains(id)) gone.Add(id);
                foreach (string id in gone)
                {
                    Log("released: " + _endpoints[id].Name);
                    DetachEndpoint(_endpoints[id]);
                    _endpoints.Remove(id);
                }
            }
        }

        private static void EnforceAll()
        {
            List<string> ids = new List<string>();
            lock (_sync) { foreach (string id in _endpoints.Keys) ids.Add(id); }
            foreach (string id in ids) Enforce(id);
        }

        private static void Enforce(string deviceId)
        {
            Endpoint ep;
            lock (_sync) { if (!_endpoints.TryGetValue(deviceId, out ep)) return; }
            try
            {
                Guid ctx = EventContext;
                float level;
                Marshal.ThrowExceptionForHR(ep.Volume.GetMasterVolumeLevelScalar(out level));
                if (Math.Abs(level - _target) > EPSILON)
                {
                    Marshal.ThrowExceptionForHR(ep.Volume.SetMasterVolumeLevelScalar(_target, ref ctx));
                    // Throttle the log so a driver fighting back cannot flood the file.
                    if ((DateTime.UtcNow - ep.LastLog).TotalSeconds >= 2)
                    {
                        ep.LastLog = DateTime.UtcNow;
                        Log(string.Format("reverted {0}: {1:0.#}% -> {2:0.#}%", ep.Name, level * 100f, _target * 100f));
                    }
                }
                if (_unmute)
                {
                    bool muted;
                    Marshal.ThrowExceptionForHR(ep.Volume.GetMute(out muted));
                    if (muted)
                    {
                        Marshal.ThrowExceptionForHR(ep.Volume.SetMute(false, ref ctx));
                        if ((DateTime.UtcNow - ep.LastLog).TotalSeconds >= 2)
                        {
                            ep.LastLog = DateTime.UtcNow;
                            Log("unmuted " + ep.Name);
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                Log("enforce error on " + ep.Name + ": " + ex.Message);
                // A stale endpoint (for example after an audio-service restart) must
                // be opened again at the next device event or safety rescan.
                lock (_sync) { _endpoints.Remove(deviceId); }
                DetachEndpoint(ep);
            }
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
# Entry points
# ---------------------------------------------------------------------------
function Show-Status {
    $devices = [MicVolumeGuard.MicLock]::ListDevices()
    if ($devices.Count -eq 0) {
        Write-Host 'No active recording devices found.'
        return
    }
    $devices | ForEach-Object {
        $parts = $_ -split '\|'
        [pscustomobject]@{
            Microphone = $parts[0]
            Volume     = '{0}%' -f $parts[1]
            State      = $parts[2]
        }
    } | Format-Table -AutoSize
}

function Drain-Log {
    while ($true) {
        $line = [MicVolumeGuard.MicLock]::DequeueLog()
        if ($null -eq $line) { break }
        Write-Log $line
    }
}

if ($Status) {
    Show-Status
    return
}

if ($Once) {
    $changed = [MicVolumeGuard.MicLock]::ApplyOnce([float]$Target, [bool]$Unmute)
    Drain-Log
    Write-Log ('Applied {0}% to all microphones ({1} change(s)).' -f $Target, $changed)
    return
}

Write-Log ('Mic Volume Guard started. Target: {0}%. Unmute: {1}. Safety rescan: {2}s. PID {3}.' -f `
    $Target, [bool]$Unmute, $RescanSeconds, $PID)

[MicVolumeGuard.MicLock]::Start([float]$Target, [bool]$Unmute)

$null = Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action { [MicVolumeGuard.MicLock]::Stop() }

try {
    $rescanClock = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        Drain-Log
        if (-not [MicVolumeGuard.MicLock]::IsRunning) {
            throw 'The audio worker stopped. Exiting with an error so Task Scheduler can restart the guard.'
        }
        $waitMilliseconds = -1
        if ($RescanSeconds -gt 0 -and $rescanClock.Elapsed.TotalSeconds -ge $RescanSeconds) {
            $rescanClock.Restart()
            [MicVolumeGuard.MicLock]::Rescan()
        }
        if ($RescanSeconds -gt 0) {
            $waitMilliseconds = [Math]::Max(1, [int]([long]$RescanSeconds * 1000 - $rescanClock.ElapsedMilliseconds))
        }
        [MicVolumeGuard.MicLock]::WaitForLog($waitMilliseconds)
    }
} finally {
    [MicVolumeGuard.MicLock]::Stop()
    Drain-Log
    Write-Log 'Mic Volume Guard stopped.'
    if ($script:Mutex) { $script:Mutex.ReleaseMutex() | Out-Null; $script:Mutex.Dispose() }
}
