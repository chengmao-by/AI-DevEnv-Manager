using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public sealed class DevEnvStorageMetrics
{
    [StructLayout(LayoutKind.Sequential)]
    private struct FileStandardInfo
    {
        public long AllocationSize;
        public long EndOfFile;
        public uint NumberOfLinks;
        public byte DeletePending;
        public byte Directory;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileIdentity
    {
        public ulong VolumeSerialNumber;
        public ulong FileIdLow;
        public ulong FileIdHigh;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string path, uint access, uint share,
        IntPtr security, uint creation, uint flags, IntPtr template);

    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetStandard(SafeFileHandle file, int infoClass,
        out FileStandardInfo info, uint size);

    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetIdentity(SafeFileHandle file, int infoClass,
        out FileIdentity info, uint size);

    private readonly HashSet<string> linkedFiles = new HashSet<string>(StringComparer.Ordinal);
    public long AllocatedBytes { get; private set; }
    public long UnknownFiles { get; private set; }
    public long DuplicateLinks { get; private set; }

    public void Add(string path, DevEnvStorageMetrics combined)
    {
        if (!path.StartsWith(@"\\?\", StringComparison.Ordinal))
            path = path.StartsWith(@"\\", StringComparison.Ordinal)
                ? @"\\?\UNC\" + path.Substring(2) : @"\\?\" + path;
        // Metadata-only access, share with running applications, open the link itself.
        using (SafeFileHandle handle = CreateFile(path, 0x80, 7, IntPtr.Zero, 3, 0x00200000, IntPtr.Zero))
        {
            FileStandardInfo info;
            if (handle.IsInvalid || !GetStandard(handle, 1, out info, (uint)Marshal.SizeOf(typeof(FileStandardInfo))))
            {
                UnknownFiles++;
                if (combined != null) combined.UnknownFiles++;
                return;
            }
            FileIdentity id;
            string key = null;
            if (GetIdentity(handle, 18, out id, (uint)Marshal.SizeOf(typeof(FileIdentity))))
                key = id.VolumeSerialNumber.ToString("X16") + id.FileIdHigh.ToString("X16") + id.FileIdLow.ToString("X16");
            Record(info.AllocationSize, info.NumberOfLinks > 1, key);
            if (combined != null) combined.Record(info.AllocationSize, info.NumberOfLinks > 1, key);
        }
    }

    private void Record(long size, bool multipleLinks, string key)
    {
        // A combined measurement receives only non-overlapping directory roots.
        if (multipleLinks && key == null)
        {
            UnknownFiles++;
            return;
        }
        if (multipleLinks && !linkedFiles.Add(key))
        {
            DuplicateLinks++;
            return;
        }
        AllocatedBytes += size;
    }
}
