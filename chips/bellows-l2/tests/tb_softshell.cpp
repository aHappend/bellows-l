#include "svdpi.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <limits>
#include <stdexcept>
#include <string>
#include <unordered_map>

namespace {
using U64 = unsigned long long;
using Mem = std::unordered_map<U64, uint8_t>;
struct Request {
    U64 addr = 0, be = 0;
    unsigned size = 0, waits = 0, flags = 0;
    std::array<unsigned, 16> data{};
};
struct NativeTransfer {
    U64 addr = 0;
    unsigned left = 0, done_wait = 0;
};
enum Coverage {
    ddr_stall = 1, ddr_delay = 2, read_ack_stall = 4, read_data_stall = 8,
    write_ack_stall = 16, write_data_stall = 32, write_done_stall = 64,
    partial_ddr_write = 128, partial_dma = 256,
};

std::string name;
std::ifstream script;
char op = 0, hold = '-', branch = '-';
U64 a = 0, b = 0, c = 0;
U64 now = 0, limit = 0, role_ticks = 0, ddr_ticks = 0, pcie_ticks = 0;
U64 ddr_reads = 0, ddr_writes = 0, pcie_reads = 0, pcie_writes = 0;
U64 pcie_read_bytes = 0, pcie_write_bytes = 0, mark = 0;
unsigned reset = 0, coverage = 0, expect_reg_read = 0;
unsigned ddr_inputs = 0, pci_inputs = 0;
U64 ddr_read_due = 0, ddr_read_addr = 0;
Mem ddr, host;
Request hold_ddr, hold_rd, hold_wr;
NativeTransfer rx, tx;
bool ended = false;

[[noreturn]] void fail(const std::string& msg) {
    std::cerr << "SHELL_ASSERT " << msg << " case=" << name << " event=" << now
              << " role_cycle=" << role_ticks << " op=" << op << " addr=0x" << std::hex << a
              << " value=0x" << b << " mask=0x" << c << std::dec << std::endl;
    std::exit(1);
}

uint8_t read_byte(const Mem& mem, U64 addr) {
    const auto at = mem.find(addr);
    return at != mem.end() ? at->second : (addr * 29 + 0xa5) & 255;
}

void read_wide(const Mem& mem, U64 addr, svBitVecVal* data, unsigned words) {
    for (unsigned w = 0; w < words; ++w) {
        data[w] = 0;
        for (unsigned lane = 0; lane < 4; ++lane)
            data[w] |= unsigned(read_byte(mem, addr + 4*w + lane)) << (lane * 8);
    }
}

unsigned byte_at(const svBitVecVal* data, unsigned i) {
    return (data[i / 4] >> ((i % 4) * 8)) & 255;
}

void memory_command(bool checked) {
    char bank;
    std::string bytes;
    U64 address;
    if (!(script >> bank >> address >> bytes) || (bank != 'h' && bank != 'd') || (bytes.size() % 2))
        fail("bad_memory_command");
    Mem& target = bank == 'h' ? host : ddr;
    for (size_t i = 0; i < bytes.size(); i += 2) {
        const auto value = std::stoul(bytes.substr(i, 2), nullptr, 16);
        const auto addr = address + i / 2;
        if (!checked) target[addr] = value;
        else if (read_byte(target, addr) != value)
            fail(std::string("memory_bytes_") + bank + " address=" + std::to_string(addr) +
                 " expected=" + std::to_string(value) + " got=" + std::to_string(read_byte(target, addr)));
    }
}

U64 accepted() { return ddr_reads + ddr_writes + pcie_reads + pcie_writes; }

void load() {
    while (script >> op) {
        switch (op) {
            case 'M': case 'C': memory_command(op == 'C'); break;
            case 'E': {
                char bank;
                if (!(script >> bank >> a >> b) || (bank != 'd' && bank != 'h') || !b)
                    fail("bad_encoded_readback");
                const auto& memory = bank == 'd' ? ddr : host;
                static const char digits[] = "0123456789abcdef";
                std::cout << "SHELL_ENCODE ";
                for (U64 i = 0; i < b; ++i) {
                    unsigned value = read_byte(memory, a + i);
                    std::cout << digits[value >> 4] << digits[value & 15];
                }
                std::cout << '\n';
                break;
            }
            case 'F': if (!(script >> hold)) fail("bad_hold"); break;
            case 'A': mark = accepted(); break;
            case 'N': if (accepted() != mark) fail("unexpected_native_traffic"); break;
            case 'T':
                if (!(script >> a) || (coverage & a) != a)
                    fail("missing_transport_coverage mask=" + std::to_string(coverage));
                break;
            case 'L':
                if (!(script >> a >> b) || pcie_read_bytes != a || pcie_write_bytes != b)
                    fail("native_padded_payload_bytes");
                break;
            case 'Z':
                if (!(script >> reset >> a) || (reset & ~7U) || !a) fail("bad_reset");
                if (reset & 2) { hold_ddr = {}; ddr_read_due = 0; }
                if (reset & 5) { hold_rd = {}; hold_wr = {}; rx = {}; tx = {}; }
                return;
            case 'W': case 'R':
                if (!(script >> a >> b)) fail("bad_register_command");
                return;
            case 'P':
                if (!(script >> a >> c >> b)) fail("bad_poll_command");
                return;
            case 'Y':
                if (!(script >> a)) fail("bad_cycle_command");
                return;
            case 'D':
                if (!(script >> a) || !a) fail("bad_delay");
                return;
            case 'B':
                if (!(script >> branch)) fail("bad_barrier");
                return;
            default: fail("unknown_scenario_command");
        }
    }
    if (!script.eof()) fail("scenario_read_failed");
    if (ddr_read_due || rx.left || tx.left || tx.done_wait || hold_ddr.waits || hold_rd.waits || hold_wr.waits)
        fail("native_traffic_not_retired");
    std::cout << "SHELL_PASS " << name << ' ' << role_ticks << ' ' << ddr_reads << ' ' << ddr_writes
              << ' ' << pcie_reads << ' ' << pcie_writes << ' ' << pcie_read_bytes
              << ' ' << pcie_write_bytes << ' ' << coverage << '\n';
    ended = true;
}

void request(Request& stall, unsigned flags, U64 addr, unsigned size, bool accepted,
             U64 be = 0, const svBitVecVal* data = nullptr) {
    if (stall.waits && (!flags || stall.flags != flags || stall.addr != addr || stall.size != size ||
        stall.be != be || (data && !std::equal(stall.data.begin(), stall.data.end(), data))))
        fail("stalled_native_request_changed");
    if (flags && !accepted) {
        stall.flags = flags;
        stall.addr = addr;
        stall.size = size;
        stall.be = be;
        if (data) std::copy(data, data + 16, stall.data.begin());
        ++stall.waits;
    } else {
        stall.waits = 0;
    }
}

bool barrier() {
    switch (branch) {
        case 'd': return hold_ddr.waits >= 3;
        case 'p': return ddr_read_due != 0;
        case 'r': return hold_rd.waits >= 3;
        case 'w': return hold_wr.waits >= 3;
        case 's': return tx.done_wait >= 3;
        default: fail("bad_barrier_domain");
    }
}
} // namespace

extern "C" void shell_init(const char* path, int* role, int* d, int* p) {
    script.open(path);
    if (!(script >> name >> *role >> *d >> *p >> limit) || std::min({*role, *d, *p}) < 10)
        throw std::runtime_error("invalid shell scenario header");
    load();
}

extern "C" void shell_drive(int rise, int* resets, int* reg, U64* reg_value,
                            int* ddr_input, svBitVecVal* ddr_data,
                            int* pci_input, svBitVecVal* pci_data) {
    if (++now > limit) fail("workload_event_guard");
    *resets = reset;
    *reg = 0;
    *reg_value = 0;
    if ((rise & 1) && !(reset & 1)) {
        if (op == 'W') { *reg = a | (2 << 18); *reg_value = b; }
        if (op == 'R' || op == 'P' || op == 'Y') *reg = a | (1 << 18);
    }
    *ddr_input = 0;
    *pci_input = 0;
    std::fill(ddr_data, ddr_data + 16, 0x7ab5d905U);
    std::fill(pci_data, pci_data + 8, 0x19bca64fU);
    if ((rise & 2) && !(reset & 2)) {
        ++ddr_ticks;
        if (hold != 'd' && ddr_ticks % 11 >= 6) *ddr_input |= 1;
        if (hold != 'p' && ddr_read_due && ddr_ticks >= ddr_read_due) {
            *ddr_input |= 2;
            read_wide(ddr, ddr_read_addr, ddr_data, 16);
        }
    }
    if ((rise & 4) && !(reset & 5)) {
        ++pcie_ticks;
        if (hold != 'r' && hold_rd.waits >= 4) *pci_input |= 1;
        if (rx.left && pcie_ticks % 7 >= 4) {
            *pci_input |= 2;
            read_wide(host, rx.addr, pci_data, 8);
        }
        if (hold != 'w' && hold_wr.waits >= 5) *pci_input |= 4;
        if (tx.left && pcie_ticks % 9 >= 5) *pci_input |= 8;
        if (hold != 's' && tx.done_wait >= 7) *pci_input |= 16;
    }
    expect_reg_read = (*reg >> 18) == 1;
    ddr_inputs = *ddr_input;
    pci_inputs = *pci_input;
}

extern "C" int shell_gate_rx(int flags) {
    if (flags & 4) pci_inputs &= ~2;
    return pci_inputs;
}

extern "C" void shell_sample(int rise, int dd_flags, int dd_addr, int burst, U64 mask,
                             const svBitVecVal* dd_data, int pci_flags, U64 rd_addr, int rd_size,
                             U64 wr_addr, int wr_size, const svBitVecVal* wr_data) {
    if ((rise & 2) && !(reset & 2)) {
        const bool ready = ddr_inputs & 1;
        const bool response = ddr_inputs & 2;
        const U64 addr = U64(dd_addr) * 64;
        if (dd_flags == 3 || (dd_flags && burst != 1)) fail("avalon_request_geometry");
        request(hold_ddr, dd_flags, addr, burst, ready, mask, dd_flags == 2 ? dd_data : nullptr);
        if (dd_flags && !ready) coverage |= ddr_stall;
        if (ddr_read_due && !response) coverage |= ddr_delay;
        if (response) ddr_read_due = 0;
        if (dd_flags && ready) {
            if (ddr_read_due) fail("overlapping_avalon_requests");
            if (dd_flags == 1) {
                if (mask != ~U64(0)) fail("avalon_read_byteenable");
                ++ddr_reads;
                ddr_read_addr = addr;
                ddr_read_due = ddr_ticks + 5 + dd_addr % 7;
            } else {
                if (!mask) fail("empty_avalon_write");
                ++ddr_writes;
                if (mask != ~U64(0)) coverage |= partial_ddr_write;
                for (unsigned i = 0; i < 64; ++i)
                    if ((mask >> i) & 1) ddr[addr + i] = byte_at(dd_data, i);
            }
        }
    }
    if ((rise & 4) && !(reset & 5)) {
        const bool r = pci_flags & 1, w = pci_flags & 2;
        const bool rd_ack = pci_inputs & 1, wr_ack = pci_inputs & 4;
        if ((r && w) || (rd_ack && !r) || (wr_ack && !w)) fail("native_ack_ownership");
        request(hold_rd, r, rd_addr, rd_size, rd_ack);
        request(hold_wr, w, wr_addr, wr_size, wr_ack);
        if (r && !rd_ack) coverage |= read_ack_stall;
        if (w && !wr_ack) coverage |= write_ack_stall;
        if (rx.left && !(pci_inputs & 2)) coverage |= read_data_stall;
        if (tx.left && !(pci_inputs & 8)) coverage |= write_data_stall;
        if (tx.done_wait && !(pci_inputs & 16)) coverage |= write_done_stall;
        auto start = [&](NativeTransfer& transfer, U64 addr, unsigned n, bool writing) {
            if (rx.left || tx.left || tx.done_wait || n < 4 || n > 128 || n % 4 || addr % 32 ||
                (addr & 4095) + n > 4096 || addr > std::numeric_limits<U64>::max() - n)
                fail("native_dma_geometry_or_overlap");
            transfer = {addr, n, 0};
            if (n % 32) coverage |= partial_dma;
            if (writing) {
                ++pcie_writes;
                pcie_write_bytes += n;
            } else {
                ++pcie_reads;
                pcie_read_bytes += n;
            }
        };
        if (rd_ack) start(rx, rd_addr, rd_size, false);
        if (wr_ack) start(tx, wr_addr, wr_size, true);
        if (pci_inputs & 2) {
            if (!rx.left || (pci_flags & 4)) fail("native_rx_ownership");
            const auto used = std::min(32U, rx.left);
            rx.addr += used;
            rx.left -= used;
        }
        if (pci_inputs & 8) {
            if (!tx.left) fail("native_tx_ownership");
            const auto used = std::min(32U, tx.left);
            for (unsigned i = 0; i < used; ++i) host[tx.addr + i] = byte_at(wr_data, i);
            tx.addr += used;
            tx.left -= used;
            if (!tx.left) tx.done_wait = 1;
        }
        if (pci_inputs & 16) tx.done_wait = 0;
        else if (tx.done_wait) ++tx.done_wait;
    }
}

extern "C" int shell_post(int rise, int valid, U64 value, int a_id, int r_id, int a_ver, int r_ver) {
    if (!(rise & 1)) return 0;
    ++role_ticks;
    if (valid != expect_reg_read) fail("softreg_response_edge");
    if (a_id != 0x2424d || r_id != a_id || a_ver != 0x20000 || r_ver != a_ver) fail("shell_role_identity");
    switch (op) {
        case 'R':
            if (value != b) fail("softreg_value observed=" + std::to_string(value));
            break;
        case 'P': if ((value & c) != b) return 0; break;
        case 'Y':
            if (!value) fail("zero_job_cycles");
            std::cout << "SHELL_CYCLES " << name << ' ' << value << '\n';
            break;
        case 'D': case 'Z':
            if (--a) return 0;
            reset = 0;
            break;
        case 'B': if (!barrier()) return 0; break;
        case 'W': break;
        default: fail("unprocessed_scenario_command");
    }
    load();
    return ended;
}
