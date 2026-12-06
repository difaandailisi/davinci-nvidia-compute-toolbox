# -*- coding: utf-8 -*-
"""
zako-ctl.py - Python reimplementation of qiin2333/zako-vdd's vdd_command.exe.
Sends UTF-16 commands to the ZakoVDD driver via its WDF control interface IOCTL.

v2 fix (2026-12-06): replaced the SetupDiEnumDeviceInterfaces path (which returned
err=259 on this machine even though the interface IS registered) with a direct
registry-derived symbolic-link path. Interface class GUID is read from
HKLM\\SYSTEM\\CurrentControlSet\\Control\\DeviceClasses\\{guid}; each subkey name is
"##?#ROOT#DISPLAY#0001#{guid}" and maps to "\\\\?\\ROOT#DISPLAY#0001#{guid}".

Protocol (Common/Include/vdd_control_ioctl.h @ v0.18.2):
  GUID_DEVINTERFACE_ZAKO_VDD_CONTROL = {DA9F8C2B-7E4F-49A1-9D4E-6F2B0E1A0C4D}
  IOCTL_VDD_COMMAND = CTL_CODE(FILE_DEVICE_UNKNOWN, 0x800, METHOD_BUFFERED, FILE_WRITE_DATA)
  IOCTL_VDD_PING    = CTL_CODE(FILE_DEVICE_UNKNOWN, 0x801, METHOD_BUFFERED, FILE_READ_ACCESS)

Usage: python zako-ctl.py PING
       python zako-ctl.py CREATEMONITOR
       python zako-ctl.py SETGPU "NVIDIA Tesla V100-SXM2-16GB"
       python zako-ctl.py RELOAD_DRIVER
       python zako-ctl.py DESTROYMONITOR
Requires administrator.
"""
import sys, ctypes, winreg
from ctypes import wintypes

K32 = ctypes.windll.kernel32

GUID_STR = '{da9f8c2b-7e4f-49a1-9d4e-6f2b0e1a0c4d}'
REG_BASE = 'SYSTEM\\CurrentControlSet\\Control\\DeviceClasses\\' + GUID_STR

# CTL_CODE(FILE_DEVICE_UNKNOWN, function, METHOD_BUFFERED, access)
def ctl_code(function, access):
    FILE_DEVICE_UNKNOWN = 0x22
    METHOD_BUFFERED = 0
    return ((FILE_DEVICE_UNKNOWN << 16) | (access << 14) |
            (function << 2) | METHOD_BUFFERED) & 0xFFFFFFFF

IOCTL_VDD_COMMAND = ctl_code(0x800, 0x2)   # FILE_WRITE_DATA  -> 0x22A000
IOCTL_VDD_PING    = ctl_code(0x801, 0x1)   # FILE_READ_ACCESS -> 0x226004

INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value

K32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
    ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
K32.CreateFileW.restype = wintypes.HANDLE
K32.DeviceIoControl.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.c_void_p,
    wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(wintypes.DWORD),
    ctypes.c_void_p]
K32.DeviceIoControl.restype = wintypes.BOOL
K32.GetLastError.restype = wintypes.DWORD


def find_interface_paths():
    """Read registered device-interface symbolic links from the registry."""
    paths = []
    try:
        key = winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, REG_BASE)
    except OSError as e:
        raise RuntimeError('Cannot open interface class registry key: %s' % e)
    i = 0
    while True:
        try:
            sub = winreg.EnumKey(key, i)
        except OSError:
            break
        i += 1
        # "##?#ROOT#DISPLAY#0001#{guid}" -> "\\?\ROOT#DISPLAY#0001#{guid}"
        if sub.startswith('##?'):
            paths.append('\\\\?\\' + sub[4:])
    winreg.CloseKey(key)
    if not paths:
        raise RuntimeError('Interface class registered but no instance subkey found')
    return paths


def open_control_device():
    tried = []
    for path in find_interface_paths():
        # GENERIC_READ|GENERIC_WRITE, FILE_SHARE_READ|FILE_SHARE_WRITE, OPEN_EXISTING
        h = K32.CreateFileW(path, 0x80000000 | 0x40000000, 0x01 | 0x02,
                            None, 3, 0, None)
        err = K32.GetLastError() if h in (None, INVALID_HANDLE_VALUE) else 0
        tried.append('%s err=%d' % (path, err))
        if h not in (None, INVALID_HANDLE_VALUE):
            return h, path
    raise RuntimeError('Cannot open ZakoVDD control interface. Tried:\n  ' +
                       '\n  '.join(tried) + '\n(are you running as Administrator?)')


def send_command(cmd):
    h, path = open_control_device()
    try:
        data = (cmd + '\x00').encode('utf-16-le')
        out = wintypes.DWORD(0)
        ok = K32.DeviceIoControl(h, IOCTL_VDD_COMMAND,
                                 ctypes.create_string_buffer(data), len(data),
                                 None, 0, ctypes.byref(out), None)
        if not ok:
            raise RuntimeError('DeviceIoControl(CMD) failed err=%d' % K32.GetLastError())
        print('device=' + path)
        print('command=' + cmd + ' status=SUCCESS')
    finally:
        K32.CloseHandle(h)


def ping():
    h, path = open_control_device()
    try:
        out = wintypes.DWORD(0)
        ok = K32.DeviceIoControl(h, IOCTL_VDD_PING, None, 0, None, 0,
                                 ctypes.byref(out), None)
        err = 0 if ok else K32.GetLastError()
        print('device=' + path)
        print('IOCTL_PING=0x%08X' % IOCTL_VDD_PING)
        print('PING status=' + ('OK' if ok else 'FAILED err=%d' % err))
        return ok
    finally:
        K32.CloseHandle(h)


if __name__ == '__main__':
    print('IOCTL_COMMAND=0x%08X  IOCTL_PING=0x%08X' % (IOCTL_VDD_COMMAND, IOCTL_VDD_PING))
    if len(sys.argv) < 2:
        print('Usage: python zako-ctl.py <COMMAND|PING> [args...]')
        sys.exit(2)
    if sys.argv[1].upper() == 'PING':
        sys.exit(0 if ping() else 1)
    cmd = ' '.join(sys.argv[1:])
    try:
        send_command(cmd)
    except Exception as e:
        print('ERROR: ' + str(e))
        sys.exit(1)
