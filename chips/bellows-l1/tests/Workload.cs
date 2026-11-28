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

public sealed class BellowsWorkload : IDisposable
{
    const string Magic = "0x42454c4c4f574c31";
    const string Protocol = "softreg-readback/v1";
    const ulong InputBase = 0, OutputBase = 0x20000;
    const int TraceLimit = 3 * 1024 * 1024;
    readonly SafeFileHandle handle;
    readonly IntPtr bar;
    readonly Stopwatch campaign = Stopwatch.StartNew();

    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode,
        SetLastError = true, ExactSpelling = true)]
    static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security,
        uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(SafeFileHandle file, uint code, IntPtr input,
        uint inputSize, [Out] byte[] output, uint outputSize, out uint returned, IntPtr overlapped);

    BellowsWorkload(string device)
    {
        Require(Environment.Is64BitProcess && device.StartsWith(@"\\?\PCI#", StringComparison.OrdinalIgnoreCase),
            "64-bit process and admitted PCIe interface required");
        handle = CreateFile(device, 0xC0000000U, 3U, IntPtr.Zero, 3U, 0U, IntPtr.Zero);
        if (handle.IsInvalid) {
            int error = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(error, "Cannot open the admitted PCIe interface");
        }
        byte[] response = new byte[16];
        uint returned;
        if (!DeviceIoControl(handle, 0xB0B28004U, IntPtr.Zero, 0U, response, 16U, out returned, IntPtr.Zero)) {
            int error = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new Win32Exception(error, "BAR0 mapping failed");
        }
        long pointer = BitConverter.ToInt64(response, 0);
        if (returned < 8 || pointer == 0) {
            handle.Dispose();
            throw new IOException("BAR0 mapping is incomplete");
        }
        bar = new IntPtr(pointer);
    }

    public void Dispose() { handle.Dispose(); }

    static void Require(bool good, string detail)
    {
        if (!good) throw new InvalidDataException(detail);
    }

    ulong Read(int word)
    {
        Thread.MemoryBarrier();
        ulong value = unchecked((ulong)Marshal.ReadInt64(IntPtr.Add(bar, 0x800000 + 8 * word)));
        Thread.MemoryBarrier();
        return value;
    }

    void Write(int word, ulong value)
    {
        Thread.MemoryBarrier();
        Marshal.WriteInt64(IntPtr.Add(bar, 0x800000 + 8 * word), unchecked((long)value));
        Thread.MemoryBarrier();
    }

    static string Hex(ulong value) { return "0x" + value.ToString("x16", CultureInfo.InvariantCulture); }
    static string Hex(byte[] value) { return BitConverter.ToString(value).Replace("-", "").ToLowerInvariant(); }

    static byte[] Unhex(string encoded)
    {
        Require(encoded.Length >= 2 && encoded.Length <= 2 * 65536 && encoded.Length % 2 == 0,
            "Compressed length outside admitted bounds");
        byte[] bytes = new byte[encoded.Length / 2];
        for (int i = 0; i < bytes.Length; i++)
            bytes[i] = byte.Parse(encoded.Substring(i * 2, 2), NumberStyles.AllowHexSpecifier,
                CultureInfo.InvariantCulture);
        return bytes;
    }

    static object Transaction(string operation, int word, ulong value)
    {
        return new { Utc = DateTime.UtcNow.ToString("o"), Operation = operation, Word = word, ValueHex = Hex(value) };
    }

    ulong AwaitDone(int word, long localMilliseconds)
    {
        long deadline = campaign.ElapsedMilliseconds + localMilliseconds;
        while (campaign.ElapsedMilliseconds < Math.Min(deadline, 150000)) {
            ulong state = Read(word);
            if (word == 19 && (state & 4) != 0)
                throw new IOException("DDR window rejected or aborted: " + Hex(state));
            if ((state & 3) == 2) return state;
            Thread.SpinWait(32);
        }
        throw new TimeoutException("Timed out waiting for SoftReg word " + word);
    }

    void Window(ulong start, byte[] bytes, bool write, List<object> trace)
    {
        byte[] beat = new byte[64];
        for (int offset = 0; offset < bytes.Length; offset += beat.Length) {
            int count = Math.Min(beat.Length, bytes.Length - offset);
            ulong cursor = start + (ulong)offset;
            Write(18, cursor);
            if (write) {
                Array.Clear(beat, 0, beat.Length);
                Buffer.BlockCopy(bytes, offset, beat, 0, count);
                for (int word = 0; word < 8; word++)
                    Write(24 + word, BitConverter.ToUInt64(beat, word * 8));
            }
            Write(19, write ? 2UL : 1UL);
            ulong flags = AwaitDone(19, 1000);
            if (!write) {
                for (int word = 0; word < 8; word++)
                    Buffer.BlockCopy(BitConverter.GetBytes(Read(24 + word)), 0, beat, word * 8, 8);
                Buffer.BlockCopy(beat, 0, bytes, offset, count);
            }
            trace.Add(new { Operation = write ? "write" : "read", WindowByteAddress = cursor,
                WindowFlags = flags, StagingWords = 8, LogicalBytes = count });
        }
    }

    object Execute(Vector vector)
    {
        List<object> trace = new List<object>();
        Stopwatch wall = Stopwatch.StartNew();
        Window(InputBase, vector.Compressed, true, trace);
        long staged = wall.ElapsedTicks;
        Write(3, 2);
        ulong clear = Read(4);
        Require((clear & 3) == 0, "Previous job not idle or done did not clear");
        ulong[] desc = { 0, (ulong)vector.Compressed.Length, 0, (ulong)vector.Capacity, InputBase, OutputBase };
        for (int i = 0; i < desc.Length; i++) {
            Write(5 + i, desc[i]);
            trace.Add(Transaction("write", 5 + i, desc[i]));
        }
        long started = wall.ElapsedTicks;
        Write(3, 8);
        ulong status = AwaitDone(4, 5000);
        long completed = wall.ElapsedTicks;
        trace.Add(Transaction("write", 3, 8));
        trace.Add(Transaction("read", 4, status));
        ulong[] counters = new ulong[7];
        for (int i = 0; i < counters.Length; i++) {
            counters[i] = Read(11 + i);
            trace.Add(Transaction("read", 11 + i, counters[i]));
        }
        byte core = (byte)((status >> 2) & 7);
        byte transport = (byte)((status >> 5) & 1);
        ulong consumed = counters[0], produced = counters[1], coreCycles = counters[2];
        ulong ddr = counters[3], dma = counters[4], diagnostic = counters[5], jobCycles = counters[6];
        Require(status >> 6 == 0 && core == vector.Status && transport == 0 && diagnostic == 0,
            vector.Id + ": job status or transport diagnostic differs");
        Require(consumed == (ulong)vector.Compressed.Length && produced == (ulong)vector.Output &&
            coreCycles > 0 && jobCycles >= coreCycles && dma == 0 &&
            ddr == (consumed + 63) / 64 + (produced + 63) / 64,
            vector.Id + ": job length, cycle or transport counters differ");
        byte[] output = new byte[checked((int)produced)];
        Window(OutputBase, output, false, trace);
        long end = wall.ElapsedTicks;
        byte[] observed = new byte[18 + output.Length];
        observed[0] = core;
        observed[1] = transport;
        Buffer.BlockCopy(BitConverter.GetBytes(consumed), 0, observed, 2, 8);
        Buffer.BlockCopy(BitConverter.GetBytes(produced), 0, observed, 10, 8);
        Buffer.BlockCopy(output, 0, observed, 18, output.Length);
        using (var sha = SHA256.Create())
            Require(Hex(sha.ComputeHash(observed)) == vector.ExpectedSha256,
                vector.Id + ": actual encoded readback differs from the independent expected digest");
        double nanos = 1e9 / Stopwatch.Frequency;
        return new { id = vector.Id, cycles = jobCycles, core_cycles = coreCycles, job_cycles = jobCycles,
            ddr_beats = ddr, dma_beats = dma, batch_size = 1, softreg_elapsed_ns = end * nanos, stage_ns = staged * nanos,
            start_to_done_ns = (completed - started) * nanos, telemetry_and_readback_ns = (end - completed) * nanos,
            transactions = trace, output_hex = Hex(observed) };
    }

    sealed class Vector
    {
        public string Id, ExpectedSha256;
        public byte[] Compressed;
        public int Capacity, Status, Output;
    }

    static List<List<Vector>> Parse(object parsed)
    {
        var doc = (Dictionary<string, object>)parsed;
        Require(Convert.ToInt32(doc["schema"]) == 1 && (string)doc["workload_protocol"] == Protocol,
            "Unknown staged-vector envelope");
        var runs = new List<List<Vector>>();
        foreach (Dictionary<string, object> run in (IEnumerable)doc["runs"]) {
            var vectors = new List<Vector>();
            var ids = new HashSet<string>();
            foreach (Dictionary<string, object> row in (IEnumerable)run["vectors"]) {
                var input = (Dictionary<string, object>)row["inputs"];
                var v = new Vector { Id = (string)row["id"], Compressed = Unhex((string)input["compressed_hex"]),
                    Capacity = Convert.ToInt32(input["capacity"]), Status = Convert.ToInt32(input["core_status"]),
                    Output = Convert.ToInt32(input["output_bytes"]), ExpectedSha256 = (string)input["expected_sha256"] };
                Require(Regex.IsMatch(v.Id, @"\A[A-Za-z0-9_-]+\z") && ids.Add(v.Id) &&
                    v.Capacity > 0 && v.Capacity <= 65536 && v.Status >= 0 && v.Status <= 4 &&
                    v.Output >= 0 && v.Output <= v.Capacity &&
                    Regex.IsMatch(v.ExpectedSha256, @"\A[0-9a-f]{64}\z"), "Invalid staged vector");
                vectors.Add(v);
            }
            Require(vectors.Count >= 3, "Missing physical vectors");
            runs.Add(vectors);
        }
        Require(runs.Count >= 3, "Missing physical repetitions");
        return runs;
    }

    public static void Run(string expectedMagic, string identity, string device, string inputPath,
        string inputSha, string tracePath)
    {
        Require(expectedMagic == Magic && !String.IsNullOrEmpty(identity) && !String.IsNullOrEmpty(tracePath),
            "Unexpected board identity or missing trace binding");
        byte[] staged = File.ReadAllBytes(inputPath);
        using (var sha = SHA256.Create())
            Require(Hex(sha.ComputeHash(staged)) == inputSha, "Staged vector SHA-256 changed");
        var json = new JavaScriptSerializer { MaxJsonLength = TraceLimit };
        List<List<Vector>> input = Parse(json.DeserializeObject(new UTF8Encoding(false, true).GetString(staged)));
        var output = new List<object>();
        var observations = new List<object>();
        int comparisons = 0;
        string observedMagic;
        using (var workload = new BellowsWorkload(device)) {
            ulong magic = workload.Read(0);
            observedMagic = Hex(magic);
            observations.Add(Transaction("read", 0, magic));
            Require(observedMagic == expectedMagic && workload.Read(1) == 0x00020000 &&
                workload.Read(2) == 0x0002424c, "Bellows App2 SoftReg identity mismatch");
            foreach (List<Vector> run in input) {
                var vectors = new List<object>();
                foreach (Vector v in run) {
                    vectors.Add(workload.Execute(v));
                    comparisons++;
                }
                output.Add(new { vectors = vectors });
            }
        }
        string trace = json.Serialize(new { workload_protocol = Protocol, passed = true, hardware_access = true,
            run_identity = identity, device_path = device, input_sha256 = inputSha,
            expected_magic = expectedMagic, observed_magic = observedMagic,
            comparisons = comparisons, mismatches = 0, observations = observations, runs = output });
        byte[] wire = new UTF8Encoding(false, true).GetBytes(trace);
        Require(wire.Length < TraceLimit, "Trace exceeds the bounded native capture");
        using (var file = new FileStream(tracePath, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
            file.Write(wire, 0, wire.Length);
            file.Flush(true);
        }
        using (Stream stdout = Console.OpenStandardOutput()) {
            stdout.Write(wire, 0, wire.Length);
            stdout.Flush();
        }
    }
}
