`timescale 1ns/1ps

import ShellTypes::*;

module softshell_tb;
    bit clk, dclk, pclk;
    always #5 clk = !clk;
    always #3 dclk = !dclk;
    always #7 pclk = !pclk;
    bit rst = 1, drst = 1, prst = 1;
    bit reg_read, reg_write;
    bit [17:0] reg_addr;
    bit [63:0] reg_wdata;
    wire [63:0] reg_rdata;
    wire reg_rvalid;
    wire [31:0] role_id, role_version;

    wire amm_read, amm_write;
    bit amm_ready, amm_valid;
    wire [AVL_ADDR_WIDTH-1:0] amm_address;
    wire [AVL_SIZE-1:0] burst;
    wire [AVL_BE_WIDTH-1:0] amm_mask;
    wire [AVL_DATA_WIDTH-1:0] amm_wdata;
    bit [AVL_DATA_WIDTH-1:0] amm_rdata;

    wire rdreq, wrreq, rx_full;
    bit rdack, wrack, rx_push, tx_take, wrdone;
    wire [63:0] rdaddr, wraddr;
    wire [25:0] rdbytes, wrbytes;
    bit [255:0] rx_data;
    wire [255:0] tx_data;

    SoftShell shell (
        .pcie_refclk(pclk), .pcie_pinrst_n(!prst), .nic_refclk(clk), .tor_refclk(clk),
        .clk_100(clk), .rst_100(rst), .role_id_out(role_id), .role_version_out(role_version),
        .aslregA_read_in(reg_read), .aslregA_write_in(reg_write), .aslregA_addr_in(reg_addr),
        .aslregA_wrdata_in(reg_wdata), .aslregA_rddata_out(reg_rdata), .aslregA_rdvalid_out(reg_rvalid),
        .aslregB_read_in(1'b0), .aslregB_write_in(1'b0), .aslregB_addr_in('0), .aslregB_wrdata_in('0),
        .shellreg_rddata_in('0), .shellreg_rdvalid_in(1'b0), .asl_network_active_in(1'b0),
        .nic_clk(clk), .nic_rst(rst), .tor_clk(clk), .tor_rst(rst), .nic_rx_in('0), .tor_rx_in('0),
        .nic_rx_valid_in(1'b0), .nic_rx_error_in(1'b0), .nic_rx_fcs_error_in(1'b0), .nic_rx_fcs_valid_in(1'b0),
        .tor_rx_valid_in(1'b0), .tor_rx_error_in(1'b0), .tor_rx_fcs_error_in(1'b0), .tor_rx_fcs_valid_in(1'b0),
        .nic_tx_ready_in(1'b1), .tor_tx_ready_in(1'b1),
        .ammA_clk(dclk), .ammA_rst(drst), .ammA_ready_in(amm_ready),
        .ammA_read_out(amm_read), .ammA_write_out(amm_write), .ammA_address_out(amm_address),
        .ammA_burstcount_out(burst), .ammA_byteenable_out(amm_mask), .ammA_writedata_out(amm_wdata),
        .ammA_readdata_in(amm_rdata), .ammA_readdatavalid_in(amm_valid),
        .ammB_clk(dclk), .ammB_rst(drst), .ammB_ready_in(1'b0),
        .ammB_readdata_in('0), .ammB_readdatavalid_in(1'b0),
        .pcieA_clk(pclk), .pcieA_rst(prst), .pcieB_clk(pclk), .pcieB_rst(prst),
        .pcieA_intack_in(1'b0), .pcieB_intack_in(1'b0), .pcieA_intmax_in('0), .pcieB_intmax_in('0),
        .pcieA_intaux_read_in(1'b0), .pcieB_intaux_read_in(1'b0),
        .pcieA_rdreq_out(rdreq), .pcieA_rdack_in(rdack), .pcieA_rdaddr_out(rdaddr), .pcieA_rdbytes_out(rdbytes),
        .pcieA_rddata_in(rx_data), .pcieA_rddata_wren_in(rx_push), .pcieA_rddata_afull_out(rx_full),
        .pcieA_wrreq_out(wrreq), .pcieA_wrack_in(wrack), .pcieA_wraddr_out(wraddr), .pcieA_wrbytes_out(wrbytes),
        .pcieA_wrdata_out(tx_data), .pcieA_wrdata_rden_in(tx_take), .pcieA_wrdone_in(wrdone),
        .pcieB_rdack_in(1'b0), .pcieB_rddata_in('0), .pcieB_rddata_wren_in(1'b0),
        .pcieB_wrack_in(1'b0), .pcieB_wrdata_rden_in(1'b0), .pcieB_wrdone_in(1'b0)
    );

    localparam int DDR_A = 'h10000, DDR_B = 'h20000, HOST_A = 'h1fe0, HOST_B = 'h11fe0;
    localparam logic [255:0] CANCELED_RX = {32{8'hce}};
    // BK1F with one 16-lane zero group.
    localparam logic [111:0] RECOVERY_FRAME = 112'h0f00000000020010000146314b42;
    localparam int RECOVERY_LEN = $bits(RECOVERY_FRAME)/8, RECOVERY_CAP = 64, RECOVERY_GUARD = 64;
    byte unsigned ddr [0:'h3ffff];
    byte unsigned host [0:'h21fff];
    int dcycles, pcycles, cycles, read_stalls, write_stalls, read_bursts, write_bursts, read_gaps;
    int pc_reads, pc_writes, pc_delayed_done, pc_coincident_done, pc_aborts, pc_4k;
    int rd_base, rd_left, rd_delay, wr_base, wr_count, wr_index;
    bit rd_pause, ddr_stalled, same_write;
    logic [26+7+64+512-1:0] saved_w;
    logic [26+7-1:0] saved_r;

    always @(negedge dclk) begin
        amm_ready = !drst && dcycles % 7 >= 3;
        amm_valid = !drst && rd_left > 0 && rd_delay == 0 && dcycles % 5 >= 2 && !rd_pause;
        if (amm_valid)
            for (int i = 0; i < 64; i++) amm_rdata[8*i+:8] = ddr[rd_base+i];
    end

    always @(posedge dclk) begin
        dcycles++;
        if (drst) begin
            rd_left = 0;
            wr_count = 0;
            ddr_stalled = 0;
        end else begin
            if (ddr_stalled) begin
                if (same_write && (!amm_write || {amm_address, burst, amm_mask, amm_wdata} !== saved_w))
                    $fatal(1, "DDR write changed while stalled");
                if (!same_write && (!amm_read || {amm_address, burst} !== saved_r))
                    $fatal(1, "DDR read changed while stalled");
            end
            ddr_stalled = (amm_read || amm_write) && !amm_ready;
            same_write = amm_write;
            saved_w = {amm_address, burst, amm_mask, amm_wdata};
            saved_r = {amm_address, burst};
            if (amm_read && !amm_ready) read_stalls++;
            if (amm_write && !amm_ready) write_stalls++;
            if (rd_left > 0 && !amm_valid) read_gaps++;
            if (rd_delay > 0) rd_delay--;
            if (amm_read && amm_ready) begin
                if (rd_left != 0 || wr_count != 0 || amm_write || burst == 0 || burst > 8 ||
                    int'(amm_address)*64 + int'(burst)*64 > $size(ddr) || !(&amm_mask))
                    $fatal(1, "invalid, overlapping, or prematurely reissued DDR read");
                rd_base = int'(amm_address)*64;
                rd_left = int'(burst);
                rd_delay = 4;
                if (burst > 1) read_bursts++;
            end
            if (amm_valid) begin
                rd_left--;
                rd_base += 64;
            end
            if (amm_write && amm_ready) begin
                if (rd_left != 0 || burst == 0 || burst > 8 || amm_mask == 0)
                    $fatal(1, "invalid or overlapping DDR write");
                if (wr_count == 0) begin
                    wr_base = int'(amm_address)*64;
                    wr_count = int'(burst);
                    wr_index = 0;
                    if (wr_base + wr_count*64 > $size(ddr)) $fatal(1, "DDR write outside model");
                    if (burst > 1) write_bursts++;
                end
                if (int'(amm_address)*64 != wr_base || int'(burst) != wr_count)
                    $fatal(1, "DDR burst header changed");
                for (int i = 0; i < 64; i++)
                    if (amm_mask[i]) ddr[wr_base+wr_index*64+i] = amm_wdata[8*i+:8];
                wr_index++;
                if (wr_index == wr_count) wr_count = 0;
            end
        end
    end

    int p_read_addr, p_read_size, p_write_addr, p_write_size, p_done_wait;
    bit rx_prepared, inject, inject_before_rx_push, injection_sent;
    bit pcie_quiet;
    bit native_rd_held, native_wr_held;
    logic [89:0] native_rd_header, native_wr_header;

    task automatic native_check(input logic [63:0] address, input logic [25:0] length);
        if (address[4:0] != 0 || length < 4 || length > 128 || length[1:0] != 0 ||
            {1'b0, address[11:0]} + 13'(length) > 4096 ||
            address + 64'(length) > 64'($size(host)))
            $fatal(1, "bad PCIe native geometry addr=%h bytes=%0d", address, length);
        if ({1'b0, address[11:0]} + 13'(length) == 4096) pc_4k++;
    endtask

    always @(negedge pclk) begin
        pcycles++;
        rdack = 0;
        wrack = 0;
        rx_push = 0;
        tx_take = 0;
        wrdone = 0;
        if (prst || rst || pcie_quiet) begin
            p_read_size = 0;
            p_write_size = 0;
            p_done_wait = 0;
            rx_prepared = 0;
            native_rd_held = 0;
            native_wr_held = 0;
        end else begin
            if (native_rd_held && (!rdreq || {rdaddr, rdbytes} !== native_rd_header))
                $fatal(1, "PCIe read command changed before acknowledgement");
            if (native_wr_held && (!wrreq || {wraddr, wrbytes} !== native_wr_header))
                $fatal(1, "PCIe write command changed before acknowledgement");
            if (p_read_size > 0) begin
                bit abort_before_push;
                abort_before_push = inject && inject_before_rx_push && !injection_sent && p_read_size <= 32;
                if (abort_before_push || (rx_prepared && !rx_full && pcycles % 3 != 0)) begin
                    // The early duplicate ACK cancels the beat; normal pushes use prepared data.
                    rx_push = !abort_before_push;
                    rx_prepared = 0;
                    if (rx_push) p_read_addr += 32;
                    p_read_size = (p_read_size > 32) ? p_read_size - 32 : 0;
                    if (inject && !injection_sent && p_read_size == 0) begin
                        rdack = 1;
                        injection_sent = 1;
                        pc_aborts++;
                    end
                end else if (!rx_prepared) begin
                    for (int i = 0; i < 32; i++) rx_data[8*i+:8] = i < p_read_size ? host[p_read_addr+i] : 8'hce;
                    rx_prepared = 1;
                end
            end else if (rdreq && pcycles % 7 == 0) begin
                native_check(rdaddr, rdbytes);
                rdack = 1;
                pc_reads++;
                p_read_addr = int'(rdaddr);
                p_read_size = int'(rdbytes);
            end
            if (p_done_wait > 0) begin
                p_done_wait--;
                if (p_done_wait == 0) begin
                    wrdone = 1;
                    pc_delayed_done++;
                end
            end
            if (p_write_size > 0 && pcycles % 4 == 0) begin
                tx_take = 1;
                for (int i = 0; i < 32; i++)
                    if (i < p_write_size) host[p_write_addr+i] = tx_data[8*i+:8];
                p_write_addr += 32;
                p_write_size = p_write_size > 32 ? p_write_size - 32 : 0;
                if (p_write_size == 0) begin
                    if (pc_writes % 2 == 0) begin
                        wrdone = 1;
                        pc_coincident_done++;
                    end else p_done_wait = 5;
                end
            end else if (wrreq && pcycles % 5 == 0 && p_write_size == 0 && p_done_wait == 0) begin
                native_check(wraddr, wrbytes);
                wrack = 1;
                pc_writes++;
                p_write_addr = int'(wraddr);
                p_write_size = int'(wrbytes);
            end
            native_rd_held = rdreq && !rdack;
            native_wr_held = wrreq && !wrack;
            native_rd_header = {rdaddr, rdbytes};
            native_wr_header = {wraddr, wrbytes};
        end
    end

    always @(posedge clk) begin
        cycles++;
        if (cycles > 2000000) $fatal(1, "shell watchdog");
    end

    task automatic reset_domains(input bit role_reset, ddr_reset, pcie_reset, rx_queued = 0);
        bit pcie_only;
        int settle_cycles;
        string witness, rx_state;
        pcie_only = pcie_reset && !role_reset && !ddr_reset;
        settle_cycles = pcie_reset ? 24 : 16;
        witness = rx_queued ? "DMA_RESET" : "DMA_RESET_CLEAN";
        rx_state = rx_queued ? "queued" : "empty";
        // Let the native model clear its strobes before asserting reset.
        @(posedge pclk);
        pcie_quiet = 1;
        @(negedge pclk);
        @(negedge clk); #1ps;
        if (pcie_only) begin
            $display("%s %s t=%0t resets=%b%b%b rx_empty=%b rx_upper=%b rx_ready=%b rx_front=%h",
                     witness, rx_state, $time, rst, drst, prst, shell.pcie_a_dma.rx_empty, shell.pcie_a_dma.rx_upper,
                     shell.rx_ready, shell.pcie_a_dma.rx_front);
            if ({rst, drst, prst, shell.pcie_a_dma.reset, shell.pcie_a_dma.rx_upper, shell.rx_ready} !== 6'b0 ||
                shell.pcie_a_dma.rx_empty !== !rx_queued ||
                (rx_queued && shell.pcie_a_dma.rx_front !== {1'b1, 6'd32, CANCELED_RX}))
                $fatal(1, "PCIe-only reset did not start with the required RX state: canceled word queued=%b", rx_queued);
        end
        if (role_reset) rst = 1;
        if (ddr_reset) drst = 1;
        if (pcie_reset) prst = 1;
        repeat (16) @(negedge clk);
        #1ps;
        if (pcie_only) begin
            $display("%s asserted t=%0t resets=%b%b%b reset=%b hold=%b%b rx_empty=%b cmd_empty=%b",
                     witness, $time, rst, drst, prst, shell.pcie_a_dma.reset,
                     shell.pcie_a_dma.role_hold, shell.pcie_a_dma.pcie_hold,
                     shell.pcie_a_dma.rx_empty, shell.pcie_a_dma.cmd_empty);
            if ({rst, drst, prst, shell.pcie_a_dma.reset,
                 shell.pcie_a_dma.role_hold, shell.pcie_a_dma.pcie_hold} !== 6'b001111)
                $fatal(1, "PCIe-only reset did not reach both DMA clock domains");
        end
        if (role_reset) rst = 0;
        if (ddr_reset) drst = 0;
        if (pcie_reset) prst = 0;
        repeat (settle_cycles) begin
            @(negedge clk); #1ps;
            if (pcie_only && ({shell.rx_valid, shell.cpl_valid} !== 2'b00 ||
                (shell.pcie_a_dma.role_hold === 1'b0 &&
                 {shell.pcie_a_dma.rx_empty, shell.pcie_a_dma.cpl_empty} !== 2'b11)))
                $fatal(1, "stale PCIe response after reset: RX valid=%b completion valid=%b RX empty=%b completion empty=%b",
                       shell.rx_valid, shell.cpl_valid, shell.pcie_a_dma.rx_empty, shell.pcie_a_dma.cpl_empty);
        end
        if (pcie_only) begin
            if ({shell.pcie_a_dma.reset, shell.pcie_a_dma.role_hold, shell.pcie_a_dma.pcie_hold, shell.role_abort}
                !== 4'b0000)
                $fatal(1, "PCIe DMA did not leave reset");
            $display("%s released t=%0t quiet_role_cycles=%0d rx_empty=%b cpl_empty=%b rx_valid=%b cpl_valid=%b",
                     witness, $time, settle_cycles, shell.pcie_a_dma.rx_empty, shell.pcie_a_dma.cpl_empty,
                     shell.rx_valid, shell.cpl_valid);
        end
        pcie_quiet = 0;
    endtask

    task automatic wr(input int slot, input logic [63:0] value);
        @(negedge clk);
        reg_addr = 18'(slot);
        reg_wdata = value;
        reg_write = 1;
        @(negedge clk);
        reg_write = 0;
    endtask

    task automatic rd(input int slot, output logic [63:0] value);
        @(negedge clk);
        reg_addr = 18'(slot);
        reg_read = 1;
        @(negedge clk);
        if (!reg_rvalid) $fatal(1, "missing next-edge SoftReg read response at slot %0d", slot);
        value = reg_rdata;
        reg_read = 0;
    endtask

    task automatic poll(input int slot, output logic [63:0] value);
        int deadline;
        deadline = cycles + 150000;
        do begin
            rd(slot, value);
            if (cycles >= deadline) begin
                $display("FAULT_CONTEXT role=%0d dma=%0d native=%0d abort=%b outstanding=%b read_pending=%b rdr=%0d",
                         shell.role.state, shell.role.dma.state, shell.pcie_a_dma.state, shell.role_abort,
                         shell.pcie_a_dma.outstanding, shell.pcie_a_dma.read_pending, p_read_size);
                $display("FAULT_CONTEXT cmd_valid/ready=%b%b cpl_valid/ready/error=%b%b%b rx_valid/ready=%b%b rx_empty=%b read_bytes=%0d",
                         shell.cmd_valid, shell.cmd_ready, shell.cpl_valid, shell.cpl_ready, shell.cpl_error,
                         shell.rx_valid, shell.rx_ready, shell.pcie_a_dma.rx_empty, pc_reads);
                $fatal(1, "SoftReg poll slot=%0d last=%h", slot, value);
            end
        end while (!value[1] || value[0]);
    endtask

    task automatic arm(input int resident, mode, n, cap, ds, dd, hs, hd);
        wr(5, 64'(hs));
        wr(6, 64'(n));
        wr(7, 64'(hd));
        wr(8, 64'(cap));
        wr(9, 64'(ds));
        wr(10, 64'(dd));
        wr(20, 64'(mode));
        wr(3, resident != 0 ? 8 : 1);
    endtask

    task automatic identity;
        logic [63:0] datum;
        rd(0, datum);
        if (datum != 64'h42454c4c4f574b31 || role_id != 32'h2424b || role_version != 32'h10000)
            $fatal(1, "bad SoftReg/build identity");
        rd(1, datum);
        if (datum != 'h10000) $fatal(1, "bad version register");
        rd(2, datum);
        if (datum != 'h2424b) $fatal(1, "bad role ID register");
    endtask

    task automatic window;
        logic [63:0] datum;
        wr(18, 'h8000);
        for (int i = 0; i < 8; i++) wr(24+i, 64'h0123456789abcdef ^ 64'(i));
        wr(19, 2);
        poll(19, datum);
        if (datum != 2) $fatal(1, "window write failed");
        for (int i = 0; i < 8; i++) wr(24+i, 0);
        wr(19, 1);
        poll(19, datum);
        if (datum != 2) $fatal(1, "window read failed");
        for (int i = 0; i < 8; i++) begin
            rd(24+i, datum);
            if (datum != (64'h0123456789abcdef ^ 64'(i))) $fatal(1, "window data mismatch");
        end
        wr(18, 'h8001);
        wr(19, 1);
        rd(19, datum);
        if (datum != 6) $fatal(1, "unaligned window was not rejected");
    endtask

    task automatic dma_abort_recovery(input bit before_rx_push);
        int before_abort, pr0, pw0;
        logic [63:0] status, consumed, produced;
        logic [111:0] recovery_host, recovery_ddr;
        string witness;
        witness = before_rx_push ? "DMA_RESET_CLEAN" : "DMA_RESET";
        if (shell.pcie_a_dma.rx_empty !== 1'b1)
            $fatal(1, "RX FIFO was not empty before arming the DMA abort");
        for (int i = 0; i < 32; i++) host[HOST_A+i] = CANCELED_RX[8*i+:8];
        before_abort = pc_aborts;
        inject_before_rx_push = before_rx_push;
        injection_sent = 0;
        inject = 1;
        arm(0, 1, 32, 64, DDR_A, DDR_B, HOST_A, HOST_B);
        $display("FAULT DMA_ABORT_ARMED before_rx_push=%b", before_rx_push);
        poll(4, status);
        rd(11, consumed); rd(12, produced);
        if (status[15:8] !== 8'd5 || consumed !== 64'd0 || produced !== 64'd0 || pc_aborts != before_abort+1)
            $fatal(1, "DMA abort race not retired cleanly: status=%h consumed=%0d produced=%0d",
                   status, consumed, produced);
        $display("%s retired status=%0d consumed=%0d produced=%0d duplicate_acks=%0d",
                 witness, status[15:8], consumed, produced, pc_aborts-before_abort);
        inject = 0;
        reset_domains(.role_reset(0), .ddr_reset(0), .pcie_reset(1), .rx_queued(!before_rx_push));
        for (int i = 0; i < 32; i++) host[HOST_A+i] = 0;
        for (int i = -RECOVERY_GUARD; i < RECOVERY_CAP + RECOVERY_GUARD; i++) begin
            host[HOST_B+i] = 'ha5;
            ddr[DDR_B+i] = 'ha5;
        end
        pr0 = pc_reads; pw0 = pc_writes;
        arm(0, 0, 32, RECOVERY_CAP, DDR_A, DDR_B, HOST_A, HOST_B);
        poll(4, status);
        rd(11, consumed); rd(12, produced);
        // Recovery reads the source and the destination tail before its padded write.
        if (status[15:8] !== 8'd0 || consumed !== 64'd32 || produced !== 64'(RECOVERY_LEN) ||
            pc_reads != pr0+2 || pc_writes != pw0+1)
            $fatal(1, "DMA did not recover after PCIe reset: status=%h consumed=%0d produced=%0d reads=%0d writes=%0d",
                   status, consumed, produced, pc_reads-pr0, pc_writes-pw0);
        for (int i = -RECOVERY_GUARD; i < RECOVERY_CAP + RECOVERY_GUARD; i++) begin
            if (i >= 0 && i < RECOVERY_LEN) begin
                recovery_host[8*i+:8] = host[HOST_B+i];
                recovery_ddr[8*i+:8] = ddr[DDR_B+i];
            end else if (host[HOST_B+i] !== 8'ha5 || ddr[DDR_B+i] !== 8'ha5)
                $fatal(1, "post-reset DMA/DDR guard changed at byte %0d: host=%h DDR=%h",
                       i, host[HOST_B+i], ddr[DDR_B+i]);
        end
        if (recovery_host !== RECOVERY_FRAME || recovery_ddr !== RECOVERY_FRAME)
            $fatal(1, "post-reset DMA/DDR frame differs: host=%h DDR=%h expected=%h",
                   recovery_host, recovery_ddr, RECOVERY_FRAME);
        $display("%s recovered status=%0d consumed=%0d produced=%0d reads=%0d writes=%0d host_le=%h ddr_le=%h guards_per_destination=%0d",
                 witness, status[15:8], consumed, produced, pc_reads-pr0, pc_writes-pw0, recovery_host, recovery_ddr,
                 RECOVERY_CAP + 2*RECOVERY_GUARD - RECOVERY_LEN);
    endtask

    initial begin
        int meta, payload, output_fd, count, got, transport, mode, n, cap, span, chained;
        int ds, dd, hs, hd, prev_len, prev_transport, prev_dd, prev_hd, rb0, wb0, pr0, pw0;
        int drain_returns;
        logic [63:0] status, consumed, produced, core_cycles, job_cycles, ddr_beats, pcie_beats, diag;
        string id, text, meta_path, payload_path;
        if (!$value$plusargs("cases=%s", meta_path) || !$value$plusargs("payload=%s", payload_path))
            $fatal(1, "missing cases or payload");
        meta = $fopen(meta_path, "r");
        payload = $fopen(payload_path, "rb");
        output_fd = $fopen("shell-readbacks.bin", "wb");
        if (!meta || !payload || !output_fd || !$fgets(text, meta) || $sscanf(text, "%d", count) != 1 || count <= 0)
            $fatal(1, "invalid case inputs");
        reset_domains(.role_reset(1), .ddr_reset(1), .pcie_reset(1));
        identity();
        window();
        for (int c = 0; c < count; c++) begin
            if (!$fgets(text, meta) || $sscanf(text, "%s %d %d %d %d %d %d",
                id, transport, mode, n, cap, span, chained) != 7 || n < 0 || n > 32768 || span <= cap || span > 32768)
                $fatal(1, "invalid job row %0d", c);
            ds = DDR_A; dd = DDR_B; hs = HOST_A; hd = HOST_B;
            if (chained != 0) begin
                if (prev_transport != transport || n != prev_len || n == 0) $fatal(1, "incorrect chained length");
                ds = prev_dd; dd = ds == DDR_A ? DDR_B : DDR_A;
                hs = prev_hd; hd = hs == HOST_A ? HOST_B : HOST_A;
            end else begin
                for (int i = 0; i < ((n+63)/64)*64; i++) begin
                    got = i < n ? $fgetc(payload) : 'hc7;
                    if (got < 0) $fatal(1, "truncated case payload");
                    if (transport == 0) ddr[ds+i] = 8'(got);
                    else host[hs+i] = 8'(got);
                end
            end
            for (int i = -64; i < span+64; i++) begin
                ddr[dd+i] = 'ha5;
                host[hd+i] = 'ha5;
            end
            rb0 = read_bursts; wb0 = write_bursts; pr0 = pc_reads; pw0 = pc_writes;
            arm(transport == 0 ? 1 : 0, mode, n, cap, ds, dd, hs, hd);
            if (c == 0) begin
                rd(4, status);
                if (!status[0]) $fatal(1, "first job not busy");
                wr(3, 5);
                wr(3, 8);
                wr(8, 1);
            end
            poll(4, status);
            rd(11, consumed);
            rd(12, produced);
            rd(13, core_cycles);
            rd(14, ddr_beats);
            rd(15, pcie_beats);
            rd(16, diag);
            rd(17, job_cycles);
            if (c == 0 && diag == 0) $fatal(1, "conflicting/busy command not diagnosed");
            if (transport == 0 && (pc_reads != pr0 || pc_writes != pw0 || pcie_beats != 0))
                $fatal(1, "resident job used PCIe DMA");
            for (int i = -64; i < 0; i++) begin
                if (ddr[dd+i] != 'ha5 || host[hd+i] != 'ha5 ||
                    ddr[dd+span+64+i] != 'ha5 || host[hd+span+64+i] != 'ha5)
                    $fatal(1, "outer destination guard changed: %s", id);
            end
            for (int i = 0; i < span; i++) $fwrite(output_fd, "%c", transport == 0 ? ddr[dd+i] : host[hd+i]);
            for (int i = 0; i < span; i++) $fwrite(output_fd, "%c", ddr[dd+i]);
            $display("JOB %s %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                id, status[15:8], consumed, produced, core_cycles, job_cycles, ddr_beats, pcie_beats,
                read_bursts-rb0, write_bursts-wb0, pc_reads-pr0, pc_writes-pw0);
            prev_len = int'(produced); prev_transport = transport; prev_dd = dd; prev_hd = hd;
        end
        if ($fgets(text, meta) || $fgetc(payload) != -1) $fatal(1, "extra case input");
        $fclose(meta); $fclose(payload); $fclose(output_fd);

        // A role reset must keep already accepted native reads from the next epoch.
        rd_pause = 1;
        arm(1, 0, 1024, 1100, DDR_A, DDR_B, HOST_A, HOST_B);
        $display("FAULT DDR_RESET_ARMED");
        do @(negedge clk); while (rd_left <= 1);
        @(negedge clk);
        drain_returns = rd_left;
        $display("FAULT DDR_RESET_PENDING %0d", drain_returns);
        reset_domains(.role_reset(1), .ddr_reset(0), .pcie_reset(0));
        rd(4, status);
        if (status != 0) $fatal(1, "stale job status after role reset");
        rd(19, status);
        if (status != 0) $fatal(1, "stale window status after role reset");
        arm(1, 0, 1024, 1100, DDR_A, DDR_B, HOST_A, HOST_B);
        poll(4, status);
        if (status[15:8] != 4 || rd_left != drain_returns)
            $fatal(1, "role reused a mailbox before canceled DDR burst drained");
        @(negedge dclk);
        rd_pause = 0;
        do @(negedge clk); while (rd_left != 0);
        repeat (24) @(negedge clk);
        identity();
        window();
        $display("FAULT DDR_RESET_RECOVERED");

        // Isolate the abort from the FIFO reset, then still require reset with unread data.
        dma_abort_recovery(.before_rx_push(1));
        dma_abort_recovery(.before_rx_push(0));
        if (read_stalls == 0 || write_stalls == 0 || read_gaps == 0 || read_bursts == 0 || write_bursts == 0 ||
            pc_reads == 0 || pc_writes == 0 || pc_delayed_done == 0 || pc_coincident_done == 0 ||
            pc_4k == 0 || drain_returns < 2)
            $fatal(1, "missing DDR/PCIe stress coverage");
        $display("SHELL_DONE %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d",
                 count, read_stalls, write_stalls, read_gaps, read_bursts, write_bursts, pc_reads, pc_writes,
                 pc_delayed_done, pc_coincident_done, pc_4k, drain_returns);
        $finish;
    end
endmodule
