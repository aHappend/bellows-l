using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

public sealed class K1Step
{
    public readonly int Mode, Capacity, Readback;
    public readonly bool FromPrevious;
    public readonly byte[] Source;

    public K1Step(int mode, int capacity, int readback, bool fromPrevious, string sourceHex)
    {
        if (mode < 0 || mode > 3 || capacity < 0 || readback <= capacity || readback > 32768 ||
            sourceHex.Length > 65536 || sourceHex.Length % 2 != 0 || (fromPrevious && sourceHex.Length != 0))
            throw new ArgumentException("Invalid K1 descriptor or readback geometry");
        Mode = mode;
        Capacity = capacity;
        Readback = readback;
        FromPrevious = fromPrevious;
        Source = new byte[sourceHex.Length / 2];
        for (int i = 0; i < Source.Length; ++i)
            Source[i] = byte.Parse(sourceHex.Substring(2 * i, 2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
    }
}

public sealed class K1Observation
{
    public string Utc { get; set; }
    public string Operation { get; set; }
    public int Slot { get; set; }
    public string ValueHex { get; set; }
}

public sealed class K1Run
{
    public long Cycles { get; set; }
    public string OutputHex { get; set; }
    public object[] Transactions { get; set; }
    public K1Observation[] Observations { get; set; }
}

public sealed class K1Device : IDisposable
{
    private const int Bar0SoftRegs = 0x800000;
    private const uint MapBar0 = 0xB0B28004U;
    private const int DdrA = 0x10000, DdrB = 0x20000;
    private const byte Guard = 0xA5;
    private readonly SafeFileHandle handle;
    private readonly IntPtr bar;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security,
        uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DeviceIoControl(SafeFileHandle file, uint code, IntPtr input, uint inputBytes,
        [Out] byte[] output, uint outputBytes, out uint returned, IntPtr overlapped);

    public K1Device(string path)
    {
        if (!BitConverter.IsLittleEndian || IntPtr.Size != 8 || String.IsNullOrEmpty(path) ||
            !path.StartsWith(@"\\?\PCI#", StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("Managed 64-bit PCIe device interface required");
        handle = CreateFileW(path, 0xC0000000U, 3U, IntPtr.Zero, 3U, 0U, IntPtr.Zero);
        if (handle.IsInvalid)
        {
            int error = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(error, "Open NETSYS17 PCIe device");
        }
        try
        {
            byte[] response = new byte[16];
            uint returned;
            if (!DeviceIoControl(handle, MapBar0, IntPtr.Zero, 0U, response, 16U, out returned, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Map NETSYS17 BAR0");
            if (returned < 8 || BitConverter.ToInt64(response, 0) == 0)
                throw new IOException("BAR0 mapping returned no address");
            bar = new IntPtr(BitConverter.ToInt64(response, 0));
        }
        catch
        {
            handle.Dispose();
            throw;
        }
    }

    public void Dispose()
    {
        handle.Dispose();
    }

    private ulong Load(int slot)
    {
        Thread.MemoryBarrier();
        ulong value = unchecked((ulong)Marshal.ReadInt64(IntPtr.Add(bar, Bar0SoftRegs + 8 * slot)));
        Thread.MemoryBarrier();
        return value;
    }

    private void Store(int slot, ulong value)
    {
        Thread.MemoryBarrier();
        Marshal.WriteInt64(IntPtr.Add(bar, Bar0SoftRegs + 8 * slot), unchecked((long)value));
        Thread.MemoryBarrier();
    }

    private static K1Observation Observe(int slot, string operation, ulong value)
    {
        return new K1Observation {
            Slot = slot, Operation = operation, Utc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture),
            ValueHex = "0x" + value.ToString("x16", CultureInfo.InvariantCulture)
        };
    }

    public K1Observation Read(int slot)
    {
        if (slot < 0 || slot > 31) throw new ArgumentOutOfRangeException("slot");
        return Observe(slot, "read", Load(slot));
    }

    private ulong WaitDone(int slot)
    {
        var timer = Stopwatch.StartNew();
        int polls = 0;
        while (timer.Elapsed < TimeSpan.FromSeconds(10))
        {
            ulong state = Load(slot);
            if ((state & 3) == 2) return state;
            if ((++polls & 63) == 0) Thread.Yield();
        }
        throw new TimeoutException("Timed out polling K1 SoftReg " + slot);
    }

    private void WriteRow(int address, byte[] input, int offset, byte pad)
    {
        Store(18, (ulong)address);
        for (int slot = 0; slot < 8; ++slot)
        {
            ulong word = 0;
            for (int b = 0; b < 8; ++b)
            {
                int index = offset + slot * 8 + b;
                word |= (ulong)(index < input.Length ? input[index] : pad) << (8 * b);
            }
            Store(24 + slot, word);
        }
        Store(19, 2);
        if (WaitDone(19) != 2) throw new IOException("K1 DDR window write failed");
    }

    private void ReadRow(int address, byte[] output, int offset)
    {
        Store(18, (ulong)address);
        Store(19, 1);
        if (WaitDone(19) != 2) throw new IOException("K1 DDR window read failed");
        for (int slot = 0; slot < 8; ++slot)
        {
            ulong word = Load(24 + slot);
            for (int b = 0; b < 8; ++b)
            {
                int index = offset + slot * 8 + b;
                if (index < output.Length) output[index] = (byte)(word >> (8 * b));
            }
        }
    }

    private void AssertGuardRow(int address)
    {
        byte[] buffer = new byte[64];
        ReadRow(address, buffer, 0);
        foreach (byte value in buffer)
            if (value != Guard) throw new IOException("Outer destination guard changed");
    }

    private static string Hex(byte[] data)
    {
        const string digits = "0123456789abcdef";
        char[] result = new char[data.Length * 2];
        for (int i = 0; i < data.Length; ++i)
        {
            result[2 * i] = digits[data[i] >> 4];
            result[2 * i + 1] = digits[data[i] & 15];
        }
        return new string(result);
    }

    public K1Run Execute(K1Step[] steps)
    {
        if (steps.Length == 0 || steps.Length > 12) throw new ArgumentException("Invalid K1 step count");
        var observations = new List<K1Observation>();
        var transactions = new List<object>();
        int previousDst = 0, previousSize = 0, previousStatus = -1;
        long totalCycles = 0;
        using (var wire = new MemoryStream())
        using (var writer = new BinaryWriter(wire, Encoding.UTF8, true))
        {
            for (int i = 0; i < steps.Length; ++i)
            {
                K1Step step = steps[i];
                int src = DdrA;
                int size = step.Source.Length;
                if (step.FromPrevious)
                {
                    if (previousStatus != 0 || previousSize < 1)
                        throw new IOException("No successful prior DDR output to feed the next job");
                    src = previousDst;
                    size = previousSize;
                }
                else
                {
                    for (int b = 0; b < size; b += 64)
                        WriteRow(src + b, step.Source, b, 0xC7);
                }
                int dst = src == DdrA ? DdrB : DdrA;
                int guardEnd = (step.Readback + 63) & ~63;
                byte[] empty = new byte[0];
                for (int b = -64; b <= guardEnd; b += 64)
                    WriteRow(dst + b, empty, 0, Guard);
                Store(5, 0);
                Store(6, (ulong)size);
                Store(7, 0);
                Store(8, (ulong)step.Capacity);
                Store(9, (ulong)src);
                Store(10, (ulong)dst);
                Store(20, (ulong)step.Mode);
                Store(3, 8);
                observations.Add(Observe(3, "write", 8));
                ulong statusWord = WaitDone(4);
                observations.Add(Observe(4, "read", statusWord));
                byte status = (byte)(statusWord >> 8);
                uint consumed = checked((uint)Load(11));
                uint produced = checked((uint)Load(12));
                ulong coreCycles = Load(13), ddrBeats = Load(14), pcieBeats = Load(15);
                ulong jobCycles = Load(17);
                if (produced > step.Capacity || consumed > size || jobCycles == 0 ||
                    pcieBeats != 0 || (status != 2 && status < 4 && (coreCycles == 0 || ddrBeats == 0)))
                    throw new IOException("Invalid K1 completion counters");
                totalCycles = checked(totalCycles + (long)jobCycles);
                byte[] readback = new byte[step.Readback];
                for (int b = 0; b < readback.Length; b += 64) ReadRow(dst + b, readback, b);
                AssertGuardRow(dst - 64);
                AssertGuardRow(dst + guardEnd);
                writer.Write(status);
                writer.Write(consumed);
                writer.Write(produced);
                writer.Write((uint)readback.Length);
                writer.Write(readback);
                transactions.Add(new {
                    step = i, mode = step.Mode, resident = true, from_prior_ddr = step.FromPrevious,
                    source_address = src, destination_address = dst, input_bytes = size,
                    capacity = step.Capacity, status = status, consumed = consumed, produced = produced,
                    readback_bytes = readback.Length, core_cycles = coreCycles, job_cycles = jobCycles,
                    ddr_beats = ddrBeats, pcie_dma_beats = pcieBeats, outer_guards_intact = true
                });
                previousStatus = status;
                previousSize = (int)produced;
                previousDst = dst;
            }
            writer.Flush();
            return new K1Run {
                Cycles = totalCycles, OutputHex = Hex(wire.ToArray()),
                Transactions = transactions.ToArray(), Observations = observations.ToArray()
            };
        }
    }
}
