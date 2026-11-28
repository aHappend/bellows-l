`timescale 1ns/1ps
module tb_softshell;
    logic clk_100 = 0, ammA_clk = 0, pcieA_clk = 0;
    always #5 clk_100 = !clk_100;
    initial begin #1; forever #7 ammA_clk = !ammA_clk; end
    initial begin #3; forever #11 pcieA_clk = !pcieA_clk; end

    logic rst_100 = 1, ammA_rst = 1, pcieA_rst = 1;
    logic aslregA_read_in = 0, aslregA_write_in = 0;
    logic [17:0] aslregA_addr_in = 0;
    logic [63:0] aslregA_wrdata_in = 0;
    wire [63:0] aslregA_rddata_out;
    wire aslregA_rdvalid_out;
    wire [31:0] role_id_out, role_version_out, role_status_out;
    wire ammA_read_out, ammA_write_out;
    wire [25:0] ammA_address_out;
    wire [511:0] ammA_writedata_out;
    wire [6:0] ammA_burstcount_out;
    wire [63:0] ammA_byteenable_out;
    logic [511:0] ammA_readdata_in = 0;
    logic ammA_readdatavalid_in = 0;
    logic [2:0] ddr_phase = 0;
    bit hold_ddr_ready = 0;
    wire ammA_ready_in = !ammA_rst && !hold_ddr_ready && ddr_phase == 5;

    wire pcieA_rdreq_out, pcieA_wrreq_out, pcieA_rddata_afull_out;
    wire [25:0] pcieA_rdbytes_out, pcieA_wrbytes_out;
    wire [63:0] pcieA_rdaddr_out, pcieA_wraddr_out;
    wire [255:0] pcieA_wrdata_out;
    logic pcieA_rdack_in = 0, pcieA_rddata_wren_in = 0;
    logic pcieA_wrack_in = 0, pcieA_wrdata_rden_in = 0, pcieA_wrdone_in = 0;
    logic [255:0] pcieA_rddata_in = 0;
    wire [2:0] pcieB_enables;
    wire [1:0] ammB_enables;
    SoftShell dut (
        .pcie_refclk(1'b0), .pcie_pinrst_n(!pcieA_rst), .nic_refclk(1'b0), .tor_refclk(1'b0),
        .clk_100, .rst_100, .role_id_out, .role_version_out, .role_status_out,
        .asl_id_out(), .asl_version_out(), .asl_status_out(),
        .aslregA_read_in, .aslregA_write_in, .aslregA_addr_in, .aslregA_wrdata_in,
        .aslregA_rddata_out, .aslregA_rdvalid_out,
        .aslregB_read_in(1'b0), .aslregB_write_in(1'b0), .aslregB_addr_in('0), .aslregB_wrdata_in('0),
        .aslregB_rddata_out(), .aslregB_rdvalid_out(),
        .shellreg_read_out(), .shellreg_write_out(), .shellreg_addr_out(), .shellreg_wrdata_out(),
        .shellreg_rddata_in('0), .shellreg_rdvalid_in(1'b0),
        .use_asl_network_out(), .asl_network_active_in(1'b0),
        .nic_clk(1'b0), .nic_rst(1'b1), .tor_clk(1'b0), .tor_rst(1'b1), .nic_rx_in('0), .tor_rx_in('0),
        .nic_rx_valid_in(1'b0), .nic_rx_error_in(1'b0), .nic_rx_fcs_error_in(1'b0), .nic_rx_fcs_valid_in(1'b0),
        .tor_rx_valid_in(1'b0), .tor_rx_error_in(1'b0), .tor_rx_fcs_error_in(1'b0), .tor_rx_fcs_valid_in(1'b0),
        .nic_tx_out(), .tor_tx_out(), .nic_tx_valid_out(), .tor_tx_valid_out(),
        .nic_tx_ready_in(1'b0), .tor_tx_ready_in(1'b0),
        .ammA_clk, .ammA_rst, .ammA_ready_in, .ammA_read_out, .ammA_write_out,
        .ammA_address_out, .ammA_readdata_in, .ammA_writedata_out, .ammA_burstcount_out,
        .ammA_byteenable_out, .ammA_readdatavalid_in,
        .pcieA_clk, .pcieA_rst, .pcieA_rdreq_out, .pcieA_rdack_in,
        .pcieA_rdbytes_out, .pcieA_rdaddr_out, .pcieA_rddata_in, .pcieA_rddata_wren_in,
        .pcieA_rddata_afull_out, .pcieA_wrreq_out, .pcieA_wrack_in,
        .pcieA_wrbytes_out, .pcieA_wraddr_out, .pcieA_wrdata_out, .pcieA_wrdata_rden_in,
        .pcieA_wrdone_in, .pcieB_rdreq_out(pcieB_enables[0]),
        .pcieB_wrreq_out(pcieB_enables[1]), .pcieB_intreq_out(pcieB_enables[2]),
        .pcieA_intreq_out(), .pcieA_intmsi_out(), .pcieA_intack_in(1'b0), .pcieA_intmax_in('0),
        .pcieA_intaux_out(), .pcieA_intaux_read_in(1'b0),
        .pcieB_clk(1'b0), .pcieB_rst(1'b1), .pcieB_intmsi_out(), .pcieB_intack_in(1'b0), .pcieB_intmax_in('0),
        .pcieB_intaux_out(), .pcieB_intaux_read_in(1'b0),
        .pcieB_wrack_in(1'b0), .pcieB_wrbytes_out(), .pcieB_wraddr_out(), .pcieB_wrdata_out(),
        .pcieB_wrdata_rden_in(1'b0), .pcieB_wrdone_in(1'b0), .pcieB_rdack_in(1'b0),
        .pcieB_rdbytes_out(), .pcieB_rdaddr_out(), .pcieB_rddata_in('0), .pcieB_rddata_wren_in(1'b0),
        .pcieB_rddata_afull_out(), .ammB_clk(1'b0), .ammB_rst(1'b1), .ammB_ready_in(1'b0),
        .ammB_read_out(ammB_enables[0]), .ammB_write_out(ammB_enables[1]),
        .ammB_address_out(), .ammB_readdata_in('0), .ammB_writedata_out(), .ammB_burstcount_out(),
        .ammB_byteenable_out(), .ammB_readdatavalid_in(1'b0)
    );

    localparam int HOST_IN = 'h0fe0, HOST_OUT = 'h1fe0;
    localparam int DDR_IN = 'h00000, DDR_OUT = 'h20000, DDR_HIGH = 'h7fffffc0;
    localparam int DDR_SIZE = 'h40000;
    byte unsigned host_memory [0:65535], ddr_memory [0:DDR_SIZE+63];
    byte unsigned compressed[], decoded[];
    string label_name;
    int total, out_len, mode, kind, seed, err;
    bit hold_ddr_data = 0, hold_pcie_data = 0, hold_pcie_done = 0;
    int activity = 0;
    bit check_job = 0, check_dma = 0;
    int input_base = DDR_IN, output_base = DDR_OUT;
    int staged_bytes, stored_bytes, input_reads, egress_reads;
    int ddr_total = 0, ddr_stalls = 0, ddr_responses = 0;
    int native_rd = 0, native_wr = 0, native_done = 0, native_rdbytes = 0, native_wrbytes = 0;
    int role_cmds = 0, role_frames = 0, role_cpls = 0, native_req_stalls = 0, done_wait = 0;
    int expected_rx, expected_tx, seen_rx, seen_tx;
    int role_addr, role_bytes, role_moved;
    bit role_write, role_active, role_completed;

    function automatic int min(input int a, b);
        return a < b ? a : b;
    endfunction

    function automatic int ceildiv(input int value, unit_bytes);
        return (value + unit_bytes - 1) / unit_bytes;
    endfunction

    function automatic int memory_index(input int byte_address);
        if (byte_address == DDR_HIGH) return DDR_SIZE;
        if (byte_address >= 0 && byte_address <= DDR_SIZE-64) return byte_address;
        $fatal(1, "DDR escaped test apertures: %08x", byte_address);
        return 0;
    endfunction

    logic [610:0] previous_ddr;
    bit stalled_ddr;
    wire [610:0] ddr_command = {ammA_read_out, ammA_write_out, ammA_address_out,
        ammA_burstcount_out, ammA_byteenable_out, ammA_writedata_out};
    int response_delay = 0, response_index;
    always @(posedge ammA_clk or posedge ammA_rst) begin
        int address, index, first, count;
        logic [63:0] expected_mask;
        if (ammA_rst) begin
            stalled_ddr <= 0;
            response_delay <= 0;
            ammA_readdatavalid_in <= 0;
        end else begin
            ddr_phase <= ddr_phase + 1'b1;
            ammA_readdatavalid_in <= 0;
            if (activity == 0) ammA_readdata_in <= {64{8'hda}};
            if (stalled_ddr && ddr_command !== previous_ddr)
                $fatal(1, "DDR command changed under backpressure: %s", label_name);
            stalled_ddr <= (ammA_read_out || ammA_write_out) && !ammA_ready_in;
            previous_ddr <= ddr_command;
            if ((ammA_read_out || ammA_write_out) && !ammA_ready_in) ddr_stalls <= ddr_stalls + 1;
            if (ammA_ready_in && (ammA_read_out || ammA_write_out)) begin
                address = int'(ammA_address_out) * 64;
                index = memory_index(address);
                if (response_delay != 0 || (ammA_read_out && ammA_write_out) ||
                    ammA_burstcount_out != 1 || ammA_address_out[25])
                    $fatal(1, "DDR geometry or outstanding credit: %s", label_name);
                ddr_total <= ddr_total + 1;
                if (ammA_read_out) begin
                    if (ammA_byteenable_out !== '1) $fatal(1, "DDR read mask");
                    if (check_job) begin
                        if (address == input_base + input_reads*64 && input_reads < ceildiv(total,64) &&
                            (!check_dma || staged_bytes == total))
                            input_reads <= input_reads + 1;
                        else if (check_dma && address == output_base + egress_reads*64 &&
                                 egress_reads < ceildiv(out_len,64) && stored_bytes == out_len)
                            egress_reads <= egress_reads + 1;
                        else $fatal(1, "DDR read sequence %s: %08x", label_name, address);
                    end
                    response_index <= index;
                    response_delay <= 5 + int'(ddr_phase);
                end else begin
                    if (check_job) begin
                        if (check_dma && staged_bytes < total && address == input_base + (staged_bytes/64)*64) begin
                            first = staged_bytes % 64;
                            count = min(32, total - staged_bytes);
                            expected_mask = (64'hffff_ffff_ffff_ffff >> (64-count)) << first;
                            for (int i = 0; i < count; i++)
                                if (ammA_writedata_out[8*(first+i) +: 8] !== compressed[staged_bytes+i])
                                    $fatal(1, "DDR ingress payload %s: source byte %0d", label_name, staged_bytes+i);
                            staged_bytes <= staged_bytes + count;
                        end else if (stored_bytes < out_len && address == output_base + stored_bytes) begin
                            count = min(64, out_len - stored_bytes);
                            expected_mask = 64'hffff_ffff_ffff_ffff >> (64-count);
                            for (int i = 0; i < count; i++)
                                if (ammA_writedata_out[8*i +: 8] !== decoded[stored_bytes+i])
                                    $fatal(1, "DDR decoded payload %s: output byte %0d", label_name, stored_bytes+i);
                            stored_bytes <= stored_bytes + count;
                        end else $fatal(1, "unexpected DDR write %s: %08x", label_name, address);
                        if (ammA_byteenable_out !== expected_mask)
                            $fatal(1, "DDR write mask %s: %016x expected %016x",
                                label_name, ammA_byteenable_out, expected_mask);
                    end
                    for (int i = 0; i < 64; i++)
                        if (ammA_byteenable_out[i]) ddr_memory[index+i] <= ammA_writedata_out[8*i +: 8];
                end
            end else if (response_delay != 0 && !hold_ddr_data) begin
                response_delay <= response_delay - 1;
                if (response_delay == 1) begin
                    for (int i = 0; i < 64; i++) ammA_readdata_in[8*i +: 8] <= ddr_memory[response_index+i];
                    ammA_readdatavalid_in <= 1;
                    ddr_responses <= ddr_responses + 1;
                end
            end
        end
    end

    typedef enum int {WAIT_REQ, WAIT_ACK, WAIT_DATA, WAIT_DONE} phase_t;
    phase_t rp = WAIT_REQ, wp = WAIT_REQ;
    int nr_addr, nr_bytes, nw_addr, nw_bytes, rd_wait, wr_wait;
    logic [255:0] stalled_write;
    bit stalled_write_valid = 0;

    task automatic native_geometry(input logic [63:0] addr, input logic [25:0] count);
        if (addr[4:0] != 0 || count[1:0] != 0 || count < 4 || count > 32 ||
            int'(addr[11:0])+int'(count) > 4096 || addr >= 65536 || addr + 64'(count) > 65536)
            $fatal(1, "Native PCIe chunk geometry addr=%h bytes=%0d", addr, count);
    endtask

    always @(negedge pcieA_clk or posedge pcieA_rst) begin
        pcieA_rdack_in = 0; pcieA_rddata_wren_in = 0; pcieA_wrack_in = 0;
        pcieA_wrdata_rden_in = 0; pcieA_wrdone_in = 0;
        if (pcieA_rst || rst_100) begin
            rp = WAIT_REQ; wp = WAIT_REQ;
            stalled_write_valid = 0;
        end else begin
            case (rp)
                WAIT_REQ: if (pcieA_rdreq_out) begin
                    native_geometry(pcieA_rdaddr_out, pcieA_rdbytes_out);
                    nr_addr = int'(pcieA_rdaddr_out); nr_bytes = int'(pcieA_rdbytes_out);
                    rd_wait = 8; rp = WAIT_ACK;
                end
                WAIT_ACK: begin
                    if (!pcieA_rdreq_out || int'(pcieA_rdaddr_out) != nr_addr ||
                        int'(pcieA_rdbytes_out) != nr_bytes) $fatal(1, "Native read not held until ack");
                    if (rd_wait != 0) begin
                        rd_wait--; native_req_stalls++;
                    end else begin
                        pcieA_rdack_in = 1; rp = WAIT_DATA; rd_wait = 13;
                    end
                end
                WAIT_DATA: if (!hold_pcie_data && !pcieA_rddata_afull_out) begin
                    if (rd_wait != 0) rd_wait--;
                    else begin
                        for (int i = 0; i < 32; i++) pcieA_rddata_in[8*i +: 8] = host_memory[nr_addr+i];
                        pcieA_rddata_wren_in = 1; rp = WAIT_REQ;
                    end
                end
                default: $fatal(1, "Bad native read model phase");
            endcase
            case (wp)
                WAIT_REQ: if (pcieA_wrreq_out) begin
                    native_geometry(pcieA_wraddr_out, pcieA_wrbytes_out);
                    nw_addr = int'(pcieA_wraddr_out); nw_bytes = int'(pcieA_wrbytes_out);
                    wr_wait = 7; wp = WAIT_ACK;
                end
                WAIT_ACK: begin
                    if (!pcieA_wrreq_out || int'(pcieA_wraddr_out) != nw_addr ||
                        int'(pcieA_wrbytes_out) != nw_bytes) $fatal(1, "Native write not held until ack");
                    if (wr_wait != 0) begin
                        wr_wait--; native_req_stalls++;
                    end else begin
                        pcieA_wrack_in = 1; wp = WAIT_DATA; wr_wait = 15;
                    end
                end
                WAIT_DATA: begin
                    if (stalled_write_valid && pcieA_wrdata_out !== stalled_write)
                        $fatal(1, "Native PCIe transmit payload changed while stalled");
                    stalled_write = pcieA_wrdata_out;
                    stalled_write_valid = wr_wait != 0;
                    if (wr_wait != 0) wr_wait--;
                    else begin
                        pcieA_wrdata_rden_in = 1; wp = WAIT_DONE; wr_wait = 11;
                    end
                end
                WAIT_DONE: begin
                    if (role_status_out[1] || !role_status_out[0])
                        $fatal(1, "Job retired before native write completion");
                    done_wait++;
                    if (!hold_pcie_done) begin
                        if (wr_wait != 0) wr_wait--;
                        else begin
                            pcieA_wrdone_in = 1; wp = WAIT_REQ;
                        end
                    end
                end
                default: $fatal(1, "Bad native write model phase");
            endcase
        end
    end

    always @(posedge pcieA_clk) begin
        if (!pcieA_rst && !rst_100) begin
            if (pcieA_rdack_in) begin
                if (!pcieA_rdreq_out || nr_addr != role_addr || nr_bytes != role_bytes || role_write)
                    $fatal(1, "Native read command differs from role command");
                native_rd <= native_rd + 1;
                native_rdbytes <= native_rdbytes + nr_bytes;
            end
            if (pcieA_wrack_in) begin
                if (!pcieA_wrreq_out || nw_addr != role_addr || nw_bytes != role_bytes || !role_write)
                    $fatal(1, "Native write command differs from role command");
                native_wr <= native_wr + 1;
            end
            if (pcieA_rddata_wren_in && pcieA_rddata_afull_out) $fatal(1, "Native RX overflow");
            if (pcieA_wrdata_rden_in) begin
                for (int i = 0; i < nw_bytes; i++) begin
                    if (check_dma && (nw_addr-HOST_OUT+i < out_len)
                        && pcieA_wrdata_out[8*i +: 8] !== decoded[nw_addr-HOST_OUT+i])
                        $fatal(1, "Native write data mismatch");
                    host_memory[nw_addr+i] = pcieA_wrdata_out[8*i +: 8];
                end
                native_wrbytes <= native_wrbytes + nw_bytes;
            end
            if (pcieA_wrdone_in) native_done <= native_done + 1;
        end
    end

    int role_in_chunks, role_out_chunks;
    bit merge_seen;
    always @(posedge clk_100) begin
        int n, expected_addr, wanted;
        logic [15:0] keep;
        if (pcieB_enables != 0 || ammB_enables != 0) $fatal(1, "Transport used wrong channel");
        if (dut.role_abort && !dut.cpl_ready) $fatal(1, "Completion not drained during DMA abort");
        if (rst_100 || dut.role_abort) begin
            role_active <= 0; role_completed <= 0;
        end else begin
            if (dut.cmd_valid && dut.cmd_ready) begin
                if (role_active) $fatal(1, "New role command before stream and completion retired");
                role_addr <= int'(dut.cmd_addr); role_bytes <= int'(dut.cmd_bytes);
                role_write <= dut.cmd_write; role_moved <= 0;
                role_active <= 1; role_completed <= 0; role_cmds <= role_cmds + 1;
                if (check_dma) begin
                    if (role_in_chunks*32 < total) begin
                        expected_addr = HOST_IN + role_in_chunks*32;
                        wanted = min(32, total - role_in_chunks*32);
                        if (dut.cmd_write) $fatal(1, "Write before input staged");
                        role_in_chunks <= role_in_chunks + 1;
                        expected_rx <= expected_rx + ceildiv(ceildiv(wanted,4)*4,16);
                    end else begin
                        expected_addr = HOST_OUT + role_out_chunks*32;
                        wanted = min(32, out_len - role_out_chunks*32);
                        if (wanted <= 0) $fatal(1, "DMA issued extra command");
                        if (wanted%4 != 0 && !merge_seen) begin
                            if (dut.cmd_write) $fatal(1, "Missing partial-DWORD read/merge");
                            merge_seen <= 1;
                            expected_rx <= expected_rx + ceildiv(ceildiv(wanted,4)*4,16);
                        end else begin
                            if (!dut.cmd_write) $fatal(1, "Unexpected output read request");
                            role_out_chunks <= role_out_chunks + 1;
                            expected_tx <= expected_tx + ceildiv(ceildiv(wanted,4)*4,16);
                        end
                    end
                    if (dut.cmd_addr !== 64'(expected_addr) || dut.cmd_bytes !== 26'(ceildiv(wanted,4)*4))
                        $fatal(1, "Role DMA command %s addr=%h bytes=%0d expected %h/%0d", label_name,
                            dut.cmd_addr, dut.cmd_bytes, expected_addr, ceildiv(wanted,4)*4);
                end
            end
            if ((dut.rx_valid && dut.rx_ready) || (dut.tx_valid && dut.tx_ready)) begin
                if (!role_active || role_moved >= role_bytes ||
                    (dut.tx_valid && dut.tx_ready) != role_write) $fatal(1, "Unexpected DMA frame beat");
                n = min(16, role_bytes-role_moved);
                keep = 16'hffff >> (16-n);
                if (role_write) begin
                    if (dut.tx_keep !== keep || dut.tx_last != (role_moved+n == role_bytes))
                        $fatal(1, "Incorrect TX keep/last");
                    seen_tx <= seen_tx + 1;
                    if (check_dma)
                        for (int i = 0; i < n; i++) begin
                            wanted = role_addr - HOST_OUT + role_moved + i;
                            if (dut.tx_data[8*i +: 8] !== (wanted < out_len ? decoded[wanted] : 8'h96))
                                $fatal(1, "TX prefix/tail mismatch at %0d", wanted);
                        end
                end else begin
                    if (dut.rx_keep !== keep || dut.rx_last != (role_moved+n == role_bytes))
                        $fatal(1, "Incorrect RX keep/last");
                    seen_rx <= seen_rx + 1;
                    for (int i = 0; i < n; i++)
                        if (dut.rx_data[8*i +: 8] !== host_memory[role_addr+role_moved+i])
                            $fatal(1, "RX data mismatch");
                end
                role_moved <= role_moved+n;
                role_frames <= role_frames + 1;
            end
            if (dut.cpl_valid && dut.cpl_ready) begin
                if (!role_active || role_completed || dut.cpl_error) $fatal(1, "Unexpected DMA completion");
                role_completed <= 1; role_cpls <= role_cpls + 1;
            end
            if (role_active && role_completed && role_moved == role_bytes) role_active <= 0;
        end
    end

    task automatic csr_write(input logic [17:0] word, input logic [63:0] data);
        @(negedge clk_100);
        aslregA_addr_in = word; aslregA_wrdata_in = data; aslregA_write_in = 1;
        @(negedge clk_100);
        if (aslregA_rdvalid_out) $fatal(1, "SoftReg write returned read response");
        aslregA_write_in = 0;
    endtask

    task automatic csr_read(input logic [17:0] word, output logic [63:0] data);
        @(negedge clk_100);
        if (aslregA_rdvalid_out) $fatal(1, "Unsolicited SoftReg response");
        aslregA_addr_in = word; aslregA_read_in = 1;
        #1;
        if (aslregA_rdvalid_out) $fatal(1, "SoftReg response was combinational");
        @(negedge clk_100);
        if (!aslregA_rdvalid_out) $fatal(1, "Absent registered response for %h", word);
        data = aslregA_rddata_out;
        aslregA_read_in = 0;
    endtask

    task automatic csr_expect(input logic [17:0] word, input logic [63:0] want);
        logic [63:0] got;
        csr_read(word, got);
        if (got !== want) $fatal(1, "%s CSR %h: got %h expected %h", label_name, word, got, want);
    endtask

    task automatic wait_done(input logic [17:0] word, input logic [63:0] want);
        logic [63:0] got;
        for (int poll = 0; poll < 400000; poll++) begin
            csr_read(word, got);
            if (got[1:0] == 2) begin
                if (got !== want) $fatal(1, "%s completion word=%0d actual=%h expected=%h", label_name, word, got, want);
                return;
            end
        end
        $fatal(1, "TIMEOUT %s polling SoftReg %0d", label_name, word);
    endtask

    task automatic descriptors(input logic [63:0] source, count, destination, capacity, ddr_in, ddr_out);
        csr_write(5, source); csr_write(6, count); csr_write(7, destination);
        csr_write(8, capacity); csr_write(9, ddr_in); csr_write(10, ddr_out);
    endtask

    task automatic window_transfer(input bit write);
        logic [63:0] data;
        int count, base;
        count = write ? total : out_len;
        base = write ? input_base : output_base;
        for (int offset = 0; offset < count; offset += 64) begin
            csr_write(18, 64'(base)+64'(offset));
            if (write) begin
                for (int i = 0; i < 8; i++) begin
                    data = {8{8'he3}};
                    for (int j = 0; j < 8; j++)
                        if (offset+8*i+j < total) data[8*j +: 8] = compressed[offset+8*i+j];
                    csr_write(18'(24+i), data);
                end
            end
            csr_write(19, write ? 2 : 1);
            wait_done(19, 2);
            if (!write)
                for (int i = 0; i < 8; i++) begin
                    csr_read(18'(24+i), data);
                    for (int j = 0; j < 8; j++)
                        if (data[8*j +: 8] !==
                            (offset+8*i+j < out_len ? decoded[offset+8*i+j] : 8'hc7))
                            $fatal(1, "%s MMIO readback or sentinel at output %0d", label_name, offset+8*i+j);
                end
        end
    endtask

    time activity_start;
    logic [511:0] previous_ddr_wr, previous_ddr_rd;
    logic [7:0] previous_core_byte;
    logic [5:0] previous_status;

    task automatic begin_activity;
        activity = $fopen("bellows_power.vcd", "w");
        if (activity == 0) $fatal(1, "Cannot open activity output");
        activity_start = $time;
        $fwrite(activity, "$timescale 1 ns $end\n$scope module Shell $end\n$scope module SoftShell $end\n");
        $fwrite(activity, "$var wire 1 a clk_100 $end\n$var wire 1 b ammA_clk $end\n$var wire 1 c pcieA_clk $end\n");
        $fwrite(activity, "$var wire 1 d ammA_read_out $end\n$var wire 1 e ammA_write_out $end\n");
        $fwrite(activity, "$var wire 1 f ammA_readdatavalid_in $end\n$var wire 512 g ammA_writedata_out [511:0] $end\n");
        $fwrite(activity, "$var wire 512 h ammA_readdata_in [511:0] $end\n$var wire 32 i role_status_out [31:0] $end\n");
        $fwrite(activity, "$scope module role $end\n$scope module bellows $end\n");
        $fwrite(activity, "$var wire 8 j core_m_data [7:0] $end\n$var wire 1 k core_m_valid $end\n");
        $fwrite(activity, "$upscope $end\n$upscope $end\n$upscope $end\n$upscope $end\n");
        $fwrite(activity, "$enddefinitions $end\n#0\n$dumpvars\n%ba\n%bb\n%bc\n%bd\n%be\n%bf\n",
            clk_100, ammA_clk, pcieA_clk, ammA_read_out, ammA_write_out, ammA_readdatavalid_in);
        previous_ddr_wr = ammA_writedata_out; previous_ddr_rd = ammA_readdata_in;
        previous_status = role_status_out[5:0]; previous_core_byte = dut.role.bellows.core_m_data;
        $fwrite(activity, "b%b g\nb%b h\nb%b i\nb%b j\n%bk\n$end\n", previous_ddr_wr, previous_ddr_rd,
            role_status_out, previous_core_byte, dut.role.bellows.core_m_valid);
    endtask

    // Sample the real shell/role ports after each clock transition has settled.
    always @(clk_100 or ammA_clk or pcieA_clk) begin
        #1ps;
        if (activity != 0) begin
            $fwrite(activity, "#%0d\n%ba\n%bb\n%bc\n%bd\n%be\n%bf\n%bk\n", $time-activity_start,
                clk_100, ammA_clk, pcieA_clk, ammA_read_out, ammA_write_out, ammA_readdatavalid_in,
                dut.role.bellows.core_m_valid);
            if (ammA_writedata_out !== previous_ddr_wr) begin
                $fwrite(activity, "b%b g\n", ammA_writedata_out);
                previous_ddr_wr = ammA_writedata_out;
            end
            if (ammA_readdata_in !== previous_ddr_rd) begin
                $fwrite(activity, "b%b h\n", ammA_readdata_in);
                previous_ddr_rd = ammA_readdata_in;
            end
            if (role_status_out[5:0] !== previous_status) begin
                $fwrite(activity, "b%b i\n", role_status_out);
                previous_status = role_status_out[5:0];
            end
            if (dut.role.bellows.core_m_data !== previous_core_byte) begin
                $fwrite(activity, "b%b j\n", dut.role.bellows.core_m_data);
                previous_core_byte = dut.role.bellows.core_m_data;
            end
        end
    end

    task automatic exercise_row;
        int dma_base, read_base, written_base, done_base, ddr_base, cpl_base, expected_pcie, job_ddr;
        logic [63:0] core_cycles_observed, job_cycles_observed, consumed_observed;
        bit dma, capacity_case, busy_case;
        dma = kind == 1;
        capacity_case = kind == 3;
        busy_case = kind == 4;
        input_base = kind == 5 ? DDR_HIGH : DDR_IN;
        output_base = DDR_OUT;
        if (kind == 2 && activity == 0) begin_activity();
        for (int i = 0; i < 64*ceildiv(out_len+1,64); i++) ddr_memory[output_base+i] = 8'hc7;
        if (dma) begin
            for (int i = 0; i < 128; i++) begin
                host_memory[HOST_IN+i] = i < total ? compressed[i] : 8'h5c;
                host_memory[HOST_OUT+i] = 8'h96;
            end
            for (int i = 0; i < 64*ceildiv(total+1,64); i++) ddr_memory[input_base+i] = 8'he3;
        end else window_transfer(1);
        ddr_base = ddr_total;
        dma_base = role_cmds; cpl_base = role_cpls; done_base = native_done;
        read_base = native_rdbytes; written_base = native_wrbytes;
        staged_bytes = 0; stored_bytes = 0; input_reads = 0; egress_reads = 0;
        role_in_chunks = 0; role_out_chunks = 0; expected_rx = 0; expected_tx = 0;
        seen_rx = 0; seen_tx = 0; merge_seen = 0;
        descriptors(dma ? 64'(HOST_IN) : '1, 64'(total), dma ? 64'(HOST_OUT) : '1,
                    out_len > 0 ? 64'(out_len) : 64'd1, 64'(input_base), 64'(output_base));
        check_job = 1; check_dma = dma;
        if (busy_case) hold_ddr_data = 1;
        if (dma) hold_pcie_done = 1;
        csr_write(3, dma ? 1 : 8);
        if (dma) begin
            for (int wait_cycles = 0; wp != WAIT_DONE && wait_cycles < 2000; wait_cycles++)
                @(negedge clk_100);
            if (wp != WAIT_DONE) $fatal(1, "TIMEOUT native write payload before completion hold");
            csr_expect(4, 1);
            repeat (36) @(negedge clk_100);
            if (wp != WAIT_DONE || native_done != done_base)
                $fatal(1, "Native completion hold not observed");
            csr_expect(4, 1);
            hold_pcie_done = 0;
        end
        if (busy_case) begin
            csr_expect(4, 1);
            csr_write(6, 8);
            csr_expect(6, 64'(total));
            csr_write(19, 1);
            csr_expect(19, 6);
            csr_write(3, 8);
            csr_expect(4, 33);
            csr_expect(16, 1);
            hold_ddr_data = 0;
        end
        wait_done(4, 64'(2 + 4*err + ((busy_case || capacity_case) ? 32 : 0)));
        check_job = 0; check_dma = 0;
        job_ddr = ddr_total-ddr_base;
        csr_read(11, consumed_observed); csr_expect(12, 64'(out_len));
        if (consumed_observed !== (capacity_case ? 64'd4 : 64'(total)))
            $fatal(1, "Consumed logical bytes differ: %s", label_name);
        csr_read(13, core_cycles_observed); csr_read(17, job_cycles_observed);
        if (core_cycles_observed == 0 || job_cycles_observed < core_cycles_observed)
            $fatal(1, "Role cycles absent: %s", label_name);
        csr_expect(14, 64'(job_ddr));
        expected_pcie = dma ? ceildiv(total,32)+ceildiv(out_len,32)+int'(out_len%4 != 0) : 0;
        csr_expect(15, 64'(expected_pcie));
        csr_expect(16, capacity_case ? 3 : busy_case ? 1 : 0);
        if (input_reads != ceildiv(total,64) || stored_bytes != out_len ||
            role_cmds-dma_base != expected_pcie || role_cpls-cpl_base != expected_pcie)
            $fatal(1, "Exact transport work not observed: %s", label_name);
        if (dma) begin
            if (staged_bytes != total || egress_reads != ceildiv(out_len,64) ||
                native_done-done_base != ceildiv(out_len,32) ||
                native_rdbytes-read_base != ceildiv(total,4)*4 + ((out_len%4 != 0) ? ceildiv(out_len%32,4)*4 : 0) ||
                native_wrbytes-written_base != ceildiv(out_len,4)*4 ||
                seen_rx != expected_rx || seen_tx != expected_tx)
                $fatal(1, "Physical/native and role frame counts differ: %s", label_name);
            for (int i = 0; i < 128; i++)
                if (host_memory[HOST_OUT+i] !== (i < out_len ? decoded[i] : 8'h96))
                    $fatal(1, "Host memory byte/tail mismatch at %0d", i);
            if (ddr_memory[input_base+total] !== 8'he3) $fatal(1, "Fetched padding reached DDR");
        end else begin
            if (native_rdbytes != read_base || native_wrbytes != written_base || native_done != done_base)
                $fatal(1, "Resident job used host DMA");
            window_transfer(0);
        end
        $display("PASS_CASE %s %0d %0d %0d %0d", label_name, total, out_len, err, job_cycles_observed);
        $display("TELEMETRY %s %0d %0d %0d %0d", label_name, consumed_observed, core_cycles_observed,
            job_ddr, expected_pcie);
    endtask

    task automatic invalid_job(input logic [63:0] source, count, cap, first, second, cmd);
        int ddr_before, pcie_before;
        ddr_before = ddr_total; pcie_before = role_cmds;
        descriptors(source, count, 64'(HOST_OUT), cap, first, second);
        csr_write(3, cmd);
        if (cmd == 9) begin
            csr_expect(4, 32);
        end else wait_done(4, 34);
        csr_expect(16, 2);
        csr_expect(11, 0); csr_expect(12, 0); csr_expect(14, 0); csr_expect(15, 0);
        if (ddr_total != ddr_before || role_cmds != pcie_before)
            $fatal(1, "Invalid descriptor issued traffic");
        csr_write(3, 2);
    endtask

    task automatic reset_epochs;
        int baseline, sent;
        string saved_name;
        saved_name = label_name;
        label_name = "native_reset_epochs";
        csr_read(4, dummy_csr);
        if (dummy_csr[1:0] != 2) $fatal(1, "Missing sticky completion for idle resets");
        ammA_rst = 1; pcieA_rst = 1;
        repeat (12) @(negedge clk_100);
        csr_expect(4, dummy_csr);
        csr_expect(0, 64'h42454c4c4f574c31);
        ammA_rst = 0; pcieA_rst = 0;
        repeat (40) @(negedge clk_100);
        csr_write(3, 2);

        descriptors(0, 1, 0, 1, 0, 64'(DDR_OUT));
        hold_ddr_data = 1; baseline = ddr_total;
        csr_write(3, 8);
        repeat (100) @(negedge clk_100);
        if (ddr_total != baseline+1 || response_delay == 0) $fatal(1, "Active DDR reset precondition");
        csr_expect(4, 1);
        ammA_rst = 1;
        repeat (14) @(negedge clk_100);
        csr_expect(4, 0); csr_expect(6, 1);
        hold_ddr_data = 0; ammA_rst = 0;
        repeat (40) @(negedge clk_100);
        if (ddr_total != baseline+1) $fatal(1, "Old DDR work entered new epoch");

        descriptors(64'(HOST_IN), 16, 64'(HOST_OUT), 16, 0, 64'(DDR_OUT));
        hold_pcie_data = 1; baseline = native_rd; sent = ddr_total;
        csr_write(3, 1);
        repeat (100) @(negedge clk_100);
        if (native_rd != baseline+1 || rp != WAIT_DATA) $fatal(1, "Active PCIe reset precondition");
        csr_expect(4, 1);
        pcieA_rst = 1;
        repeat (16) @(negedge clk_100);
        csr_expect(4, 0); csr_expect(6, 16);
        hold_pcie_data = 0; pcieA_rst = 0;
        repeat (50) @(negedge clk_100);
        if (native_rd != baseline+1 || ddr_total != sent) $fatal(1, "Old DMA work entered new epoch");
        $display("RESET_COVERAGE 4");
        label_name = saved_name;
    endtask

    task automatic role_reset_ddr(input bit stall_command);
        localparam int OLD_WORD = DDR_SIZE-128, NEW_WORD = DDR_SIZE-64;
        int commands_before, responses_before;
        logic [63:0] data;
        @(negedge ammA_clk);
        for (int i = 0; i < 64; i++) begin
            ddr_memory[OLD_WORD+i] = 8'(i);
            ddr_memory[NEW_WORD+i] = 8'('h80+i);
        end
        commands_before = ddr_total;
        responses_before = ddr_responses;
        hold_ddr_ready = stall_command;
        hold_ddr_data = 1;
        csr_write(18, 64'(OLD_WORD));
        csr_write(19, 1);
        for (int cycles = 0; cycles < 100; cycles++) begin
            @(negedge ammA_clk);
            if (stall_command ? ammA_read_out : response_delay != 0) break;
        end
        if (stall_command ? (!ammA_read_out || ammA_ready_in || ddr_total != commands_before)
                          : (ddr_total != commands_before+1 || response_delay == 0))
            $fatal(1, "%s: did not reach the required Avalon read phase", label_name);
        csr_expect(19, 1);
        #1 rst_100 = 1;
        repeat (12) @(negedge clk_100);
        #1 rst_100 = 0;
        repeat (20) @(negedge clk_100);
        csr_expect(19, 0);
        csr_write(18, 64'(NEW_WORD));
        csr_write(19, 1);
        csr_expect(19, 6);

        @(negedge ammA_clk);
        hold_ddr_ready = 0;
        for (int cycles = 0; ddr_total == commands_before && cycles < 16; cycles++)
            @(negedge ammA_clk);
        if (ddr_total != commands_before+1 || response_index != OLD_WORD || response_delay == 0 ||
            ddr_responses != responses_before)
            $fatal(1, "%s: reset lost or duplicated the pending Avalon read", label_name);
        hold_ddr_data = 0;
        repeat (40) @(negedge clk_100);
        if (ddr_total != commands_before+1 || ddr_responses != responses_before+1)
            $fatal(1, "%s: old response did not drain exactly once", label_name);
        csr_expect(19, 6);
        for (int i = 0; i < 8; i++) csr_expect(18'(24+i), 0);

        csr_write(19, 1);
        wait_done(19, 2);
        for (int i = 0; i < 8; i++) begin
            for (int j = 0; j < 8; j++) data[8*j +: 8] = 8'('h80+8*i+j);
            csr_expect(18'(24+i), data);
        end
        if (ddr_total != commands_before+2 || ddr_responses != responses_before+2)
            $fatal(1, "%s: clean epoch did not issue exactly one fresh read", label_name);
    endtask

    logic [63:0] dummy_csr;
    initial begin
        int fd, parsed, data;
        string fixture, case_name;
        if (!$value$plusargs("vectors=%s", fixture)) $fatal(1, "Missing integration fixture");
        fd = $fopen(fixture, "r");
        if (fd == 0) $fatal(1, "Cannot open integration fixture");
        label_name = "identity";
        @(negedge clk_100);
        aslregA_read_in = 1;
        @(negedge clk_100);
        if (aslregA_rdvalid_out) $fatal(1, "SoftReg response during reset");
        aslregA_read_in = 0;
        #7 rst_100 = 0;
        #12 pcieA_rst = 0;
        #9 ammA_rst = 0;
        repeat (35) @(negedge clk_100);
        csr_expect(0, 64'h42454c4c4f574c31); csr_expect(1, 64'h00020000); csr_expect(2, 64'h0002424c);
        if (role_id_out != 32'h0002424c || role_version_out != 32'h00020000) $fatal(1, "Shell identity ports");
        csr_expect(63, 64'h8926fc9c4e6256d9);
        csr_expect(18'h20000, 64'h8926fc9c4e6256d9);
        csr_expect(18'h20001, 65536); csr_expect(18'h20002, 64); csr_expect(18'h20003, 128);
        csr_expect(18'h10004, 0);
        label_name = "invalid_geometry";
        invalid_job(64'(HOST_IN), 0, 1, 0, 64'(DDR_OUT), 1);
        invalid_job(64'(HOST_IN)+1, 4, 1, 0, 64'(DDR_OUT), 1);
        invalid_job(64'hffff_ffff_ffff_ffe0, 31, 1, 0, 64'(DDR_OUT), 1);
        invalid_job(64'(HOST_IN), 65, 1, 0, 64, 8);
        invalid_job(64'(HOST_IN), 65, 1, 64'(DDR_HIGH), 64'(DDR_OUT), 8);
        invalid_job(64'(HOST_IN), 64, 1, 1, 64'(DDR_OUT), 8);
        invalid_job(64'(HOST_IN), 4, 1, 0, 64'(DDR_OUT), 9);
        csr_write(18, 64'h80000000); csr_write(19, 1); wait_done(19, 6);
        csr_write(18, 0); csr_write(19, 3); wait_done(19, 6);
        if (ddr_total != 0 || native_rd != 0 || native_wr != 0) $fatal(1, "Invalid window issued traffic");
        $display("INVALID_COVERAGE 9");
        parsed = $fscanf(fd, "%s %d %d %d %d %d %d", label_name, kind, mode, seed, total, out_len, err);
        while (parsed == 7) begin
            if (kind == 6) begin
                if (activity != 0) begin
                    $fclose(activity); activity = 0;
                end
                reset_epochs();
                case_name = label_name;
                label_name = "role_reset_during_stalled_ddr_read";
                role_reset_ddr(1);
                label_name = "role_reset_awaiting_ddr_read_valid";
                role_reset_ddr(0);
                $display("ROLE_DDR_RESET_COVERAGE 2");
                label_name = case_name;
                kind = 0;
            end
            compressed = new[total];
            decoded = new[out_len];
            foreach (compressed[i]) begin
                if ($fscanf(fd, "%h", data) != 1) $fatal(1, "Incomplete compressed fixture");
                compressed[i] = 8'(data);
            end
            foreach (decoded[i]) begin
                if ($fscanf(fd, "%h", data) != 1) $fatal(1, "Incomplete expected fixture");
                decoded[i] = 8'(data);
            end
            exercise_row();
            parsed = $fscanf(fd, "%s %d %d %d %d %d %d", label_name, kind, mode, seed, total, out_len, err);
        end
        if (!$feof(fd)) $fatal(1, "Invalid integration fixture");
        $fclose(fd);
        if (activity != 0) $fclose(activity);
        $display("INTEGRATION_COVERAGE %0d %0d %0d %0d %0d",
            ddr_stalls, ddr_responses, native_req_stalls, done_wait, role_frames);
        $finish;
    end
endmodule
