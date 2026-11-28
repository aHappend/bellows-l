using System;
using System.Collections;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using Microsoft.Win32.SafeHandles;

public static class BellowsWorkload
{
    const string Protocol = "softreg-readback/v1";
    const string ExpectedRoleMagic = "0x42454c4c4f574c32";
    const ulong VersionAndId = 0x000200000002424dUL;
    const byte Canary = 0xa5;
    const int BeatBytes = 64;
    const int MaxInput = 65536;
    const int DestinationSpan = 0x20000;
    const int VectorCount = 12;
    const int WindowPolls = 8;
    const int JobPolls = 10000;
    const int CaptureLimit = 4 * 1024 * 1024;

    // Runtime stages only the frozen inputs; use the frozen outputs for local DDR readback checks.
    static readonly Dictionary<string, string> FrozenOutputHex = new Dictionary<string, string>(StringComparer.Ordinal) {
        { "compress_overlap", "16410100504141414141" },
        { "decode_external", "414241424142414241424344454647" },
        { "roundtrip_distinct", "0102030405060708090a0b0c0d0e0f10" },
        { "compress_empty", "00" },
    };

    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security,
                                            uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool DeviceIoControl(SafeFileHandle device, uint control, IntPtr input, uint inputSize,
                                       [Out] byte[] output, uint outputSize, out uint returned, IntPtr overlapped);

    sealed class Registers : IDisposable
    {
        readonly SafeFileHandle handle;
        readonly IntPtr bar;
        public readonly List<object> Trace = new List<object>();

        public Registers(string path)
        {
            handle = CreateFile(path, 0xc0000000U, 3U, IntPtr.Zero, 3U, 0U, IntPtr.Zero);
            if (handle.IsInvalid) {
                var error = new Win32Exception(Marshal.GetLastWin32Error(), "CreateFileW for staged PCIe device failed");
                handle.Dispose();
                throw error;
            }
            try {
                byte[] response = new byte[16];
                uint returned;
                if (!DeviceIoControl(handle, 0xb0b28004U, IntPtr.Zero, 0, response, 16, out returned, IntPtr.Zero))
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "BAR0 mapping failed");
                Require(returned >= 8 && returned <= 16 && BitConverter.ToInt64(response, 0) != 0,
                        "Invalid BAR0 mapping response");
                bar = new IntPtr(BitConverter.ToInt64(response, 0));
            } catch {
                handle.Dispose();
                throw;
            }
        }

        IntPtr Address(int index)
        {
            Require(index >= 0 && index < 32, "SoftReg offset outside workload ABI");
            return IntPtr.Add(bar, 0x800000 + 8 * index);
        }

        void Record(string operation, int index, ulong value)
        {
            Trace.Add(new { Utc = UtcNow(), Operation = operation, Register = index, ValueHex = WordHex(value) });
        }

        ulong ReadWord(int index)
        {
            IntPtr address = Address(index);
            Thread.MemoryBarrier();
            ulong value = unchecked((ulong)Marshal.ReadInt64(address));
            Thread.MemoryBarrier();
            return value;
        }

        void WriteWord(int index, ulong value)
        {
            IntPtr address = Address(index);
            Thread.MemoryBarrier();
            Marshal.WriteInt64(address, unchecked((long)value));
            Thread.MemoryBarrier();
        }

        public ulong Read(int index)
        {
            ulong value = ReadWord(index);
            Record("read", index, value);
            return value;
        }

        public void Write(int index, ulong value)
        {
            WriteWord(index, value);
            Record("write", index, value);
        }

        void WaitIdleDone(int register, int maxPolls, StringBuilder samples, string context)
        {
            Stopwatch wait = Stopwatch.StartNew();
            for (int i = 0; i < maxPolls && wait.Elapsed < TimeSpan.FromSeconds(10); ++i) {
                ulong status = ReadWord(register);
                Require(status <= 7 && (register != 0x13 || (status & 4) == 0),
                        context + ": invalid status " + WordHex(status));
                samples.Append((char)('0' + (int)status));
                if ((status & 3) == 2) return;
                if (i + 1 < maxPolls) Thread.Sleep(1);
            }
            throw new TimeoutException(context + ": no idle/done within poll budget; samples " + samples);
        }

        public void WaitForJob(string id)
        {
            string started = UtcNow();
            var samples = new StringBuilder();
            WaitIdleDone(3, JobPolls, samples, id + ": resident job");
            Trace.Add(new { Utc = started, Operation = "poll", Register = 3, StatusSamplesHex = samples.ToString() });
        }

        public void Transfer(ulong address, byte[] bytes, bool write)
        {
            if (bytes.Length == 0) return;
            string started = UtcNow();
            Stopwatch wall = Stopwatch.StartNew();
            ulong command = write ? 2UL : 1UL;
            var samples = new StringBuilder();
            // In beat order: cursor, write lanes (writes only), command, status samples, read lanes (reads only).
            // Each slash separates one beat's complete status samples; data includes every physical lane.
            for (int first = 0; first < bytes.Length; first += BeatBytes) {
                ulong cursor = address + (ulong)first;
                WriteWord(0x12, cursor);
                if (write) {
                    for (int i = 0; i < 8; ++i) WriteWord(0x18 + i, BitConverter.ToUInt64(bytes, first + 8 * i));
                }
                WriteWord(0x13, command);
                if (first != 0) samples.Append('/');
                WaitIdleDone(0x13, WindowPolls, samples, "DDR command " + command + " at " + WordHex(cursor));
                if (!write) {
                    for (int i = 0; i < 8; ++i)
                        Buffer.BlockCopy(BitConverter.GetBytes(ReadWord(0x18 + i)), 0, bytes, first + 8 * i, 8);
                }
            }
            Trace.Add(new { Utc = started, Operation = write ? "ddr_window_write" : "ddr_window_read",
                            FirstByteAddress = WordHex(address), Command = command, DataHexLe = Hex(bytes),
                            StatusSamplesHex = samples.ToString(), MmioNs = Nanoseconds(wall) });
        }

        public void Dispose() { handle.Dispose(); }
    }

    sealed class Vector
    {
        public string Id, ResultSha256;
        public int Mode, Capacity, Size, Code, InputSpan, OutputSpan;
        public ulong Source, Destination;
        public byte[] Input;
    }

    static void Require(bool condition, string message)
    {
        if (!condition) throw new InvalidDataException(message);
    }

    static string Hex(byte[] data)
    {
        return BitConverter.ToString(data).Replace("-", "").ToLowerInvariant();
    }

    static string WordHex(ulong value)
    {
        return "0x" + value.ToString("x16", CultureInfo.InvariantCulture);
    }

    static string UtcNow()
    {
        return DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture);
    }

    static double Nanoseconds(Stopwatch watch)
    {
        return watch.Elapsed.TotalMilliseconds * 1000000.0;
    }

    static string Digest(byte[] bytes)
    {
        using (SHA256 hash = SHA256.Create()) return Hex(hash.ComputeHash(bytes));
    }

    static string StringField(Dictionary<string, object> doc, string key)
    {
        object field;
        Require(doc.TryGetValue(key, out field) && field is string, "Invalid string field: " + key);
        return (string)field;
    }

    static int Number(Dictionary<string, object> doc, string key, int low, int high)
    {
        object field;
        Require(doc.TryGetValue(key, out field) && field is int && (int)field >= low && (int)field <= high,
                "Invalid numeric field: " + key);
        return (int)field;
    }

    static uint UnsignedWord(Dictionary<string, object> doc, string key)
    {
        object field;
        Require(doc.TryGetValue(key, out field), "Missing packed input word: " + key);
        if (field is int && (int)field >= 0) return (uint)(int)field;
        if (field is long && (long)field >= 0 && (long)field <= uint.MaxValue) return (uint)(long)field;
        throw new InvalidDataException("Invalid unsigned packed input word: " + key);
    }

    static Dictionary<string, object> ObjectField(Dictionary<string, object> doc, string key)
    {
        object field;
        Require(doc.TryGetValue(key, out field) && field is Dictionary<string, object>, "Invalid object: " + key);
        return (Dictionary<string, object>)field;
    }

    static IList ArrayField(Dictionary<string, object> doc, string key, int low, int high)
    {
        object field;
        Require(doc.TryGetValue(key, out field) && field is IList, "Invalid array: " + key);
        IList array = (IList)field;
        Require(array.Count >= low && array.Count <= high, "Invalid array count: " + key);
        return array;
    }

    static byte[] HexBytes(string hex)
    {
        Require(hex.Length <= 2 * MaxInput && hex.Length % 2 == 0 &&
                Regex.IsMatch(hex, @"\A[0-9a-f]+\z"), "Invalid DDR byte string");
        byte[] bytes = new byte[hex.Length / 2];
        for (int i = 0; i < bytes.Length; ++i)
            bytes[i] = byte.Parse(hex.Substring(i * 2, 2), NumberStyles.HexNumber, CultureInfo.InvariantCulture);
        return bytes;
    }

    static int AlignBeat(int bytes)
    {
        return (bytes + BeatBytes - 1) & ~(BeatBytes - 1);
    }

    static Vector ParseVector(Dictionary<string, object> row, int ordinal)
    {
        var inputs = ObjectField(row, "inputs");
        var vector = new Vector();
        vector.Id = StringField(row, "id");
        Require(Regex.IsMatch(vector.Id, @"\A[A-Za-z0-9_-]+\z"), "Invalid vector identifier");
        vector.Mode = Number(inputs, "mode", 0, 2);
        vector.Capacity = Number(inputs, "output_capacity", 1, DestinationSpan - BeatBytes);
        string expectedHex;
        if (!FrozenOutputHex.TryGetValue(vector.Id, out expectedHex)) {
            Require(inputs.Count == 6, vector.Id + ": unexpected hex workload fields");
            vector.Size = Number(inputs, "expected_output_length", 1, vector.Capacity);
            int code = vector.Id == "decode_truncated_prefix" ? 0x21 : 0;
            Require(code == 0 || vector.Mode == 1, "Only external decode may expect truncation");
            vector.Code = Number(inputs, "expected_completion", code, code);
            vector.ResultSha256 = StringField(inputs, "expected_output_sha256");
            Require(Regex.IsMatch(vector.ResultSha256, @"\A[0-9a-f]{64}\z"), "Invalid expected output hash");
            vector.Input = HexBytes(StringField(inputs, "input_hex"));
        } else {
            Require(inputs.Count == 7, "Unexpected packed workload fields");
            int length = Number(inputs, "input_length", 0, 16);
            vector.Input = new byte[length];
            for (int i = 0; i < 4; ++i) {
                uint word = UnsignedWord(inputs, "input_w" + i.ToString(CultureInfo.InvariantCulture));
                for (int j = 0; j < 4 && i * 4 + j < length; ++j)
                    vector.Input[i * 4 + j] = (byte)((word >> (8 * j)) & 0xffU);
            }
            byte[] expected = HexBytes(expectedHex);
            Require(expected.Length <= vector.Capacity, "Frozen output exceeds capacity: " + vector.Id);
            vector.Size = expected.Length;
            vector.Code = 0;
            vector.ResultSha256 = Digest(expected);
        }
        Require(vector.Input.Length > 0 || vector.Mode == 0, vector.Id + ": invalid empty descriptor");
        vector.Source = 0x02000000UL + (ulong)ordinal * 0x40000UL;
        vector.Destination = vector.Source + MaxInput;
        vector.InputSpan = AlignBeat(vector.Input.Length);
        vector.OutputSpan = AlignBeat(vector.Capacity) + BeatBytes;
        Require((vector.Source % BeatBytes) == 0 && (vector.Destination % BeatBytes) == 0 &&
                vector.Source + (ulong)vector.InputSpan <= vector.Destination &&
                vector.OutputSpan <= DestinationSpan && vector.Destination + (ulong)vector.OutputSpan <= 0x100000000UL,
                vector.Id + ": invalid aligned DDR scratch extents");
        return vector;
    }

    static byte[] Padded(int length)
    {
        byte[] bytes = new byte[length];
        for (int i = 0; i < length; ++i) bytes[i] = Canary;
        return bytes;
    }

    static object Execute(Registers regs, Vector vector)
    {
        regs.Trace.Clear();
        Stopwatch wall = Stopwatch.StartNew();
        byte[] input = Padded(vector.InputSpan);
        Buffer.BlockCopy(vector.Input, 0, input, 0, vector.Input.Length);
        byte[] output = Padded(vector.OutputSpan);
        regs.Transfer(vector.Source, input, true);
        regs.Transfer(vector.Destination, output, true);
        double stagingNs = Nanoseconds(wall);
        regs.Write(2, 2);
        Require(regs.Read(3) == 0, vector.Id + ": role not idle before resident start");
        regs.Write(4, (ulong)vector.Mode);
        regs.Write(7, (ulong)vector.Input.Length);
        regs.Write(8, (ulong)vector.Capacity);
        regs.Write(9, vector.Source);
        regs.Write(10, vector.Destination);
        Stopwatch jobWall = Stopwatch.StartNew();
        regs.Write(2, 8);
        regs.WaitForJob(vector.Id);
        jobWall.Stop();
        ulong status = regs.Read(3);
        ulong count = regs.Read(11);
        ulong code = regs.Read(12);
        ulong cycles = regs.Read(13);
        ulong pcie = regs.Read(14);
        ulong ddr = regs.Read(15);
        ulong expectedStatus = vector.Code == 0 ? 2UL : 6UL;
        Require(status == expectedStatus && code == (ulong)vector.Code && count == (ulong)vector.Size &&
                cycles > 0 && cycles <= (ulong)long.MaxValue && pcie == 0 && ddr == (ulong)vector.Input.Length + count,
                String.Format(CultureInfo.InvariantCulture,
                    "{0}: wrong resident status={1} code={2} length={3} cycles={4} PCIe={5} DDR={6}",
                    vector.Id, status, code, count, cycles, pcie, ddr));
        Stopwatch readbackWall = Stopwatch.StartNew();
        regs.Transfer(vector.Destination, output, false);
        readbackWall.Stop();
        byte[] exact = new byte[(int)count];
        Buffer.BlockCopy(output, 0, exact, 0, exact.Length);
        Require(Digest(exact) == vector.ResultSha256, vector.Id + ": physical DDR readback mismatch");
        for (int i = exact.Length; i < output.Length; ++i)
            if (output[i] != Canary)
                throw new InvalidDataException(vector.Id + ": destination canary changed at byte " + i);
        return new { id = vector.Id, cycles = (long)cycles, transactions = regs.Trace.ToArray(), status = status,
                     output_hex = Hex(exact), completion_code = code, output_length = count,
                     logical_pcie_bytes = pcie, logical_ddr_bytes = ddr,
                     staging_mmio_ns = stagingNs, resident_job_mmio_ns = Nanoseconds(jobWall),
                     readback_mmio_ns = Nanoseconds(readbackWall),
                     staging_and_readback_mmio_ns = Nanoseconds(wall) };
    }

    public static string Run(string expectedMagic, string identity, string device, string path, string expectedHash)
    {
        Require(expectedMagic == ExpectedRoleMagic && !String.IsNullOrWhiteSpace(identity) && !String.IsNullOrEmpty(device) &&
                device.StartsWith(@"\\?\PCI#", StringComparison.OrdinalIgnoreCase) && BitConverter.IsLittleEndian &&
                IntPtr.Size == 8, "Unexpected managed board or workload identity");
        Require(!String.IsNullOrWhiteSpace(path) && Regex.IsMatch(expectedHash, @"\A[0-9a-f]{64}\z"),
                "Missing managed input binding");
        byte[] raw = File.ReadAllBytes(path);
        Require(raw.Length <= CaptureLimit && Digest(raw) == expectedHash, "Staged input SHA-256 mismatch");
        var json = new JavaScriptSerializer { MaxJsonLength = CaptureLimit };
        var envelope = json.Deserialize<Dictionary<string, object>>(new UTF8Encoding(false, true).GetString(raw));
        Require(Number(envelope, "schema", 1, 1) == 1 && StringField(envelope, "workload_protocol") == Protocol,
                "Unexpected staged workload envelope");
        var scheduled = new List<List<Vector>>();
        long boundedTraceBytes = 4096;
        int ordinal = 0;
        foreach (Dictionary<string, object> run in ArrayField(envelope, "runs", 3, 3)) {
            var vectors = new List<Vector>();
            var ids = new HashSet<string>();
            foreach (Dictionary<string, object> row in ArrayField(run, "vectors", VectorCount, VectorCount)) {
                Vector vector = ParseVector(row, ordinal++);
                Require(ids.Add(vector.Id), "Duplicate vector identifier");
                vectors.Add(vector);
                int beats = (vector.InputSpan + 2 * vector.OutputSpan) / BeatBytes;
                boundedTraceBytes += (2 * BeatBytes + WindowPolls + 1) * beats + 2 * vector.Size + JobPolls + 4096;
            }
            scheduled.Add(vectors);
        }
        Require(boundedTraceBytes < CaptureLimit, "Scheduled trace exceeds the managed capture budget");
        var runs = new List<object>();
        string magic;
        object[] observations;
        int comparisons = 0;
        using (var regs = new Registers(device)) {
            magic = WordHex(regs.Read(0));
            Require(magic == expectedMagic && regs.Read(1) == VersionAndId, "Physical role identity mismatch");
            observations = regs.Trace.ToArray();
            foreach (var run in scheduled) {
                var vectors = new List<object>();
                foreach (Vector vector in run) {
                    vectors.Add(Execute(regs, vector));
                    ++comparisons;
                }
                runs.Add(new { vectors = vectors.ToArray() });
            }
        }
        string result = json.Serialize(new { workload_protocol = Protocol, passed = true, hardware_access = true,
            run_identity = identity, device_path = device, input_sha256 = expectedHash,
            expected_magic = expectedMagic, observed_magic = magic, comparisons = comparisons,
            mismatches = 0, observations = observations, runs = runs.ToArray() });
        Require(Encoding.UTF8.GetByteCount(result) < CaptureLimit, "Physical trace exceeds the managed capture budget");
        return result;
    }
}
