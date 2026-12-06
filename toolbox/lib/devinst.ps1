# devinst.ps1 - 用 Windows SetupAPI 创建 Root\MttVDD 设备实例
# 背景：pnputil /add-driver 只把驱动加进仓库，不创建设备；必须显式创建 Root 设备实例，
#       MTT VDD 才会真正出现在"设备管理器→显示适配器"里并出屏。
# 不依赖 devcon / 第三方工具，纯 Windows 内置 SetupAPI。

if (-not ('MttDevInst' -as [type])) {
    $src = @'
using System;
using System.Runtime.InteropServices;

public static class MttDevInst {
    [StructLayout(LayoutKind.Sequential)]
    public struct SP_DEVINFO_DATA {
        public uint cbSize;
        public Guid ClassGuid;
        public uint DevInst;
        public IntPtr Reserved;
    }

    // DIF (Device Installation Function) codes
    const uint DIF_INSTALLDEVICE = 0x00000012;
    const uint DIF_REMOVE = 0x00000005;
    // SPDRP (Device Property) codes
    const uint SPDRP_HARDWAREID = 0x00000001;
    // CreateDevice flags: DICD_GENERATE_ID = 系统自动生成完整实例 ID (Root\MttVDD\0000)
    // 注意：用此标志时 DeviceName 只能传纯设备 ID（"MttVDD"），不能带 "Root\" 前缀
    const uint DICD_GENERATE_ID = 0x00000001;

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid ClassGuid, IntPtr hwndParent);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool SetupDiCreateDeviceInfo(
        IntPtr DeviceInfoSet, string DeviceName, ref Guid ClassGuid,
        string DeviceDescription, IntPtr hwndParent, uint CreationFlags,
        out SP_DEVINFO_DATA DeviceInfoData);

    [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool SetupDiSetDeviceRegistryProperty(
        IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData,
        uint Property, byte[] PropertyBuffer, uint PropertyBufferSize);

    [DllImport("setupapi.dll", SetLastError = true)]
    static extern bool SetupDiCallClassInstaller(
        uint InstallFunction, IntPtr DeviceInfoSet, ref SP_DEVINFO_DATA DeviceInfoData);

    [DllImport("setupapi.dll", SetLastError = true)]
    static extern bool SetupDiDestroyDeviceInfoList(IntPtr DeviceInfoSet);

    static Guid DisplayClass = new Guid("4D36E968-E325-11CE-BFC1-08002BE10318");

    // 创建 Root\<hwId> 设备并返回可读结果。hwId 例："MttVDD"
    public static string Create(string hwId) {
        IntPtr h = SetupDiCreateDeviceInfoList(ref DisplayClass, IntPtr.Zero);
        if (h == IntPtr.Zero) return "ERR CreateDeviceInfoList win32=" + Marshal.GetLastWin32Error();
        try {
            SP_DEVINFO_DATA data;
            data.cbSize = (uint)Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
            data.ClassGuid = Guid.Empty;
            data.DevInst = 0;
            data.Reserved = IntPtr.Zero;
            // DICD_GENERATE_ID 要求 DeviceName 是纯设备 ID，不带枚举器前缀。
            // 系统据此生成完整实例 ID "Root\MttVDD\0000"。
            // 之前传 "Root\MttVDD" 导致 win32=0xE0000205（设备实例名非法）。
            if (!SetupDiCreateDeviceInfo(h, hwId, ref DisplayClass, null, IntPtr.Zero,
                    DICD_GENERATE_ID, out data))
                return "ERR CreateDeviceInfo win32=" + Marshal.GetLastWin32Error();

            // 硬件 ID 必须是 double-NUL 结尾的 UNICODE 多字符串，且与 INF 里 Root\MttVDD 一致
            string fullId = "Root\\" + hwId;
            byte[] hwidBytes = System.Text.Encoding.Unicode.GetBytes(fullId + "\0\0");
            if (!SetupDiSetDeviceRegistryProperty(h, ref data, SPDRP_HARDWAREID,
                    hwidBytes, (uint)hwidBytes.Length))
                return "ERR SetHardwareId win32=" + Marshal.GetLastWin32Error();

            if (!SetupDiCallClassInstaller(DIF_INSTALLDEVICE, h, ref data))
                return "ERR CallClassInstaller(DIF_INSTALLDEVICE) win32=" + Marshal.GetLastWin32Error();

            return "OK created " + fullId;
        } finally {
            SetupDiDestroyDeviceInfoList(h);
        }
    }
}
'@
    Add-Type -TypeDefinition $src -Language CSharp -ErrorAction Stop
}

function New-MttRootDevice {
    param([string]$HardwareId = 'MttVDD')
    return [MttDevInst]::Create($HardwareId)
}
