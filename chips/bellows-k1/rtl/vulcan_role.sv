module vulcan_role (
    input  wire         clk, reset,
    input  wire         reg_read, reg_write,
    input  wire [17:0]  reg_addr,
    input  wire [63:0]  reg_wdata,
    output logic [63:0] reg_rdata,
    output logic        reg_rvalid,
    output wire [31:0]  role_id, role_version, role_status,
    input  wire         ddr_clk, ddr_reset, amm_ready,
    output wire         amm_read, amm_write,
    output wire [25:0]  amm_address,
    input  wire [511:0] amm_readdata,
    output wire [511:0] amm_writedata,
    output wire [6:0]   amm_burstcount,
    output wire [63:0]  amm_byteenable,
    input  wire         amm_readdatavalid,
    output wire         dma_cmd_valid, dma_cmd_write,
    input  wire         dma_cmd_ready,
    output wire [63:0]  dma_cmd_addr,
    output wire [25:0]  dma_cmd_bytes,
    input  wire         dma_cpl_valid, dma_cpl_error, dma_abort,
    output wire         dma_cpl_ready,
    output wire         dma_tx_valid, dma_tx_last,
    input  wire         dma_tx_ready,
    output wire [127:0] dma_tx_data,
    output wire [15:0]  dma_tx_keep,
    input  wire         dma_rx_valid, dma_rx_last,
    output wire         dma_rx_ready,
    input  wire [127:0] dma_rx_data,
    input  wire [15:0]  dma_rx_keep
);
    typedef enum logic [4:0] {
        IDLE, VALIDATE, STAGE_PREP, STAGE_FETCH, STAGE_WAIT, STAGE_STORE,
        STAGE_REQ, STAGE_ACK, CORE_START, CORE_RUN,
        EGRESS_REQ, EGRESS_ACK, EGRESS_READ, EGRESS_CAPTURE, EGRESS_PREP,
        EGRESS_MERGE, MERGE_WAIT, EGRESS_SEND, EGRESS_WAIT, RETIRE, COMPLETE,
        WINDOW_LOAD, WINDOW_REQ, WINDOW_ACK, WINDOW_READ, WINDOW_CAPTURE
    } state_t;
    state_t state;
    typedef enum logic [2:0] {C_IDLE, C_READ, C_READ_ACK, C_WRITE, C_WRITE_ACK} core_ddr_t;
    core_ddr_t core_ddr;

    wire hold;
    bellows_k1_reset control_release (clk, reset, hold);
    logic [63:0] config_word [0:6];
    logic [63:0] job_word [0:6];
    wire [63:0] host_src = job_word[0];
    wire [63:0] input_size = job_word[1];
    wire [63:0] host_dst = job_word[2];
    wire [63:0] capacity = job_word[3];
    wire [63:0] ddr_src = job_word[4];
    wire [63:0] ddr_dst = job_word[5];
    wire [63:0] mode = job_word[6];
    logic resident, busy, done;
    logic [7:0] code, diagnostic;
    logic [31:0] consumed, produced;
    logic [63:0] core_cycles, job_cycles, ddr_beats, pcie_beats;
    logic [63:0] window_addr;
    logic [511:0] window_data;
    logic window_done, window_error, window_write;
    wire window_busy = state == WINDOW_LOAD || state == WINDOW_REQ || state == WINDOW_ACK ||
                       state == WINDOW_READ || state == WINDOW_CAPTURE;
    wire job_command = reg_write && reg_addr == 18'd3;
    wire window_command = reg_write && reg_addr == 18'd19;
    wire start_job = state == IDLE && job_command && (reg_wdata == 1 || reg_wdata == 8);
    wire clear = state == IDLE && job_command && reg_wdata == 4;
    wire window_addr_ok = window_addr[5:0] == 0 && window_addr < 64'h8000_0000;
    assign role_id = 32'h0002_424b;
    assign role_version = 32'h0001_0000;
    assign role_status = {16'd0, code, 6'd0, done, busy};

    genvar n;
    generate
        for (n = 0; n < 7; n = n + 1) begin : g_descriptor
            localparam logic [17:0] SLOT = n == 6 ? 18'd20 : 18'(5+n);
            always_ff @(posedge clk) begin
                if (hold || clear)
                    config_word[n] <= 0;
                else if (state == IDLE && reg_write && reg_addr == SLOT)
                    config_word[n] <= reg_wdata;
                if (!hold && start_job)
                    job_word[n] <= config_word[n];
            end
        end
    endgenerate

    always_ff @(posedge clk) begin
        if (hold) begin
            reg_rvalid <= 0;
            reg_rdata <= 0;
        end else begin
            reg_rvalid <= reg_read;
            if (reg_read) begin
                case (reg_addr)
                    18'd0: reg_rdata <= 64'h4245_4c4c_4f57_4b31;
                    18'd1: reg_rdata <= {32'b0, role_version};
                    18'd2: reg_rdata <= {32'b0, role_id};
                    18'd4: reg_rdata <= {32'b0, role_status};
                    18'd5: reg_rdata <= config_word[0];
                    18'd6: reg_rdata <= config_word[1];
                    18'd7: reg_rdata <= config_word[2];
                    18'd8: reg_rdata <= config_word[3];
                    18'd9: reg_rdata <= config_word[4];
                    18'd10: reg_rdata <= config_word[5];
                    18'd11: reg_rdata <= {32'b0, consumed};
                    18'd12: reg_rdata <= {32'b0, produced};
                    18'd13: reg_rdata <= core_cycles;
                    18'd14: reg_rdata <= ddr_beats;
                    18'd15: reg_rdata <= pcie_beats;
                    18'd16: reg_rdata <= {56'b0, diagnostic};
                    18'd17: reg_rdata <= job_cycles;
                    18'd18: reg_rdata <= window_addr;
                    18'd19: reg_rdata <= {61'b0, window_error, window_done, window_busy};
                    18'd20: reg_rdata <= config_word[6];
                    18'd24, 18'd25, 18'd26, 18'd27, 18'd28, 18'd29, 18'd30, 18'd31:
                        reg_rdata <= window_data[64*reg_addr[2:0]+:64];
                    default: reg_rdata <= 0;
                endcase
            end
        end
    end

    function automatic [26:0] ddr_rows(input [31:0] bytes);
        return {1'b0, bytes[31:6]} + {26'b0, |bytes[5:0]};
    endfunction

    function automatic logic host_range_ok(input [63:0] addr, input [31:0] bytes);
        logic [32:0] padded;
        padded = ({1'b0, bytes} + 33'd3) & 33'h1_ffff_fffc;
        return addr[4:0] == 0 && ({1'b0, addr} + {32'b0, padded}) <= {1'b0, 64'hffff_ffff_ffff_ffff};
    endfunction

    function automatic [5:0] chunk32(input [31:0] bytes);
        return bytes >= 32 ? 6'd32 : {1'b0, bytes[4:0]};
    endfunction

    function automatic [63:0] keep64(input [6:0] n);
        return 64'hffff_ffff_ffff_ffff >> (7'd64 - n);
    endfunction

    function automatic [6:0] bytes64(input [63:0] keep);
        logic [63:0] low;
        logic [5:0] n;
        low = keep;
        n[5] = low[31]; if (n[5]) low = low >> 32;
        n[4] = low[15]; if (n[4]) low = low >> 16;
        n[3] = low[7];  if (n[3]) low = low >> 8;
        n[2] = low[3];  if (n[2]) low = low >> 4;
        n[1] = low[1];  if (n[1]) low = low >> 2;
        n[0] = low[0];  if (n[0]) low = low >> 1;
        return {1'b0, n} + {6'b0, low[0]};
    endfunction

    wire [26:0] src_end = {1'b0, ddr_src[31:6]} + ddr_rows(input_size[31:0]);
    wire [26:0] dst_end = {1'b0, ddr_dst[31:6]} + ddr_rows(capacity[31:0]);
    wire descriptor_ok = mode <= 2 && input_size != 0 && capacity != 0 &&
        (mode == 2 || !input_size[0]) &&
        {input_size[63:32], capacity[63:32], ddr_src[63:32], ddr_dst[63:32]} == 0 &&
        ddr_src[5:0] == 0 && ddr_dst[5:0] == 0 &&
        src_end <= 27'd33554432 && dst_end <= 27'd33554432 &&
        (src_end <= {1'b0, ddr_dst[31:6]} || dst_end <= {1'b0, ddr_src[31:6]}) &&
        (resident || (host_range_ok(host_src, input_size[31:0]) && host_range_ok(host_dst, capacity[31:0])));

    wire online, ddr_ready, ddr_result;
    wire ddr_fault = !online;
    wire job_fault = ddr_fault || (!resident && dma_abort);
    logic ddr_req, ddr_write, ddr_load, ddr_read;
    logic [25:0] ddr_address;
    logic [3:0] ddr_count, active_count;
    logic [2:0] ddr_load_index, ddr_read_index;
    logic [511:0] ddr_load_data;
    logic [63:0] ddr_load_keep;
    wire [511:0] ddr_read_data;
    wire ddr_launch = ddr_req && ddr_ready;
    bellows_k1_ddr ddr (
        .clk(clk), .reset(reset), .online(online),
        .req_valid(ddr_req), .req_write(ddr_write), .req_ready(ddr_ready),
        .req_address(ddr_address), .req_beats(ddr_count), .rsp_valid(ddr_result),
        .wr_en(ddr_load), .wr_index(ddr_load_index), .wr_data(ddr_load_data), .wr_keep(ddr_load_keep),
        .rd_en(ddr_read), .rd_index(ddr_read_index), .rd_data(ddr_read_data),
        .ddr_clk(ddr_clk), .ddr_reset(ddr_reset), .amm_ready(amm_ready),
        .amm_read(amm_read), .amm_write(amm_write), .amm_address(amm_address),
        .amm_readdata(amm_readdata), .amm_writedata(amm_writedata),
        .amm_burstcount(amm_burstcount), .amm_byteenable(amm_byteenable),
        .amm_readdatavalid(amm_readdatavalid)
    );

    logic [63:0] dma_addr;
    logic [5:0] dma_size, logical_size;
    logic [255:0] dma_buffer, stage_lower;
    wire [255:0] dma_data;
    wire dma_idle, dma_start_ready, dma_result, dma_error;
    wire dma_start = state == STAGE_FETCH || state == EGRESS_MERGE || state == EGRESS_SEND;
    bellows_k1_dma dma (
        .clk(clk), .hold(hold), .cancel(ddr_fault), .idle(dma_idle),
        .start(dma_start), .start_ready(dma_start_ready), .start_write(state == EGRESS_SEND),
        .start_addr(dma_addr), .start_bytes(dma_size), .start_data(dma_buffer),
        .result(dma_result), .result_error(dma_error), .result_data(dma_data),
        .dma_cmd_valid(dma_cmd_valid), .dma_cmd_write(dma_cmd_write), .dma_cmd_ready(dma_cmd_ready),
        .dma_cmd_addr(dma_cmd_addr), .dma_cmd_bytes(dma_cmd_bytes),
        .dma_cpl_valid(dma_cpl_valid), .dma_cpl_error(dma_cpl_error), .dma_abort(dma_abort),
        .dma_cpl_ready(dma_cpl_ready), .dma_tx_valid(dma_tx_valid), .dma_tx_last(dma_tx_last),
        .dma_tx_ready(dma_tx_ready), .dma_tx_data(dma_tx_data), .dma_tx_keep(dma_tx_keep),
        .dma_rx_valid(dma_rx_valid), .dma_rx_last(dma_rx_last), .dma_rx_ready(dma_rx_ready),
        .dma_rx_data(dma_rx_data), .dma_rx_keep(dma_rx_keep)
    );

    logic [31:0] host_offset;
    logic [25:0] read_offset, write_offset;
    logic [3:0] read_rows, write_rows;
    logic [2:0] read_index;
    logic [511:0] egress_data;
    wire [31:0] stage_left = input_size[31:0] - host_offset;
    wire [31:0] egress_left = produced - host_offset;
    wire [5:0] stage_chunk = chunk32(stage_left);
    wire [5:0] egress_chunk = chunk32(egress_left);
    wire stage_last = stage_left <= {26'b0, logical_size};
    wire stage_row = state == STAGE_STORE && (host_offset[5] || stage_last);
    wire [31:0] stage_keep = 32'hffff_ffff >> (6'd32 - logical_size);
    wire [26:0] read_total = state == CORE_RUN ? ddr_rows(input_size[31:0]) : ddr_rows(produced);
    wire [26:0] read_left = read_total - {1'b0, read_offset};
    wire [3:0] read_burst = read_left >= 8 ? 4'd8 : read_left[3:0];

    logic core_finished, input_valid;
    logic [31:0] input_left;
    wire core_job_ready, core_s_ready, core_m_valid, core_result;
    wire [511:0] core_m_data;
    wire [63:0] core_m_keep;
    wire [7:0] core_code;
    wire [31:0] core_consumed, core_produced;
    wire core_reset = hold || (state != CORE_START && state != CORE_RUN);
    wire [6:0] input_chunk = input_left >= 64 ? 7'd64 : {1'b0, input_left[5:0]};
    wire core_s_valid = state == CORE_RUN && input_valid && !core_finished && !job_fault;
    wire core_take = core_s_valid && core_s_ready;
    logic out_pending;
    logic [511:0] out_piece, out_acc;
    logic [6:0] out_size;
    logic [5:0] out_fill;
    wire [7:0] out_next = {2'b0, out_fill} + {1'b0, out_size};
    wire [1023:0] out_merge = (1024'(out_piece) << (int'(out_fill) * 8)) | 1024'(out_acc);
    wire core_m_ready = state == CORE_RUN && !out_pending && write_rows < 8 && !job_fault;
    wire core_input_read = state == CORE_RUN && read_rows != 0 && !input_valid && !core_finished;
    wire core_append = state == CORE_RUN && out_pending && write_rows < 8;
    wire core_tail = state == CORE_RUN && core_finished && !out_pending && out_fill != 0 && write_rows < 8;
    wire core_store = (core_append && out_next >= 64) || core_tail;

    bellows_k1_stream codec (
        .clk(clk), .reset(core_reset), .job_valid(state == CORE_START && !job_fault), .job_ready(core_job_ready),
        .job_mode(mode[1:0]), .job_input_bytes(input_size[31:0]), .job_output_capacity(capacity[31:0]),
        .s_valid(core_s_valid), .s_last(input_left <= 64), .s_ready(core_s_ready), .s_data(ddr_read_data),
        .s_keep(keep64(input_chunk)), .m_valid(core_m_valid), .m_last(),
        .m_ready(core_m_ready), .m_data(core_m_data), .m_keep(core_m_keep),
        .result_valid(core_result), .result_ready(state == CORE_RUN && !job_fault),
        .result_status(core_code), .result_consumed(core_consumed), .result_produced(core_produced)
    );

    always_comb begin
        ddr_req = 0;
        ddr_write = 0;
        ddr_address = 0;
        ddr_count = 1;
        ddr_load = 0;
        ddr_load_index = write_rows[2:0];
        ddr_load_data = 0;
        ddr_load_keep = '1;
        ddr_read = 0;
        ddr_read_index = read_index;
        case (state)
            STAGE_STORE: if (stage_row) begin
                ddr_load = 1;
                ddr_load_data = host_offset[5] ? {dma_buffer, stage_lower} : {256'b0, dma_buffer};
                ddr_load_keep = host_offset[5] ? {stage_keep, 32'hffff_ffff} : {32'b0, stage_keep};
            end
            STAGE_REQ: begin
                ddr_req = 1;
                ddr_write = 1;
                ddr_address = ddr_src[31:6] + write_offset;
                ddr_count = write_rows;
            end
            CORE_RUN: begin
                ddr_read = core_input_read;
                ddr_load = core_store;
                ddr_load_data = core_tail ? out_acc : out_merge[511:0];
                ddr_load_keep = core_tail ? keep64({1'b0, out_fill}) : '1;
                case (core_ddr)
                    C_READ: begin
                        ddr_req = 1;
                        ddr_address = ddr_src[31:6] + read_offset;
                        ddr_count = read_burst;
                    end
                    C_WRITE: begin
                        ddr_req = 1;
                        ddr_write = 1;
                        ddr_address = ddr_dst[31:6] + write_offset;
                        ddr_count = write_rows;
                    end
                    default: ;
                endcase
            end
            EGRESS_REQ: begin
                ddr_req = 1;
                ddr_address = ddr_dst[31:6] + read_offset;
                ddr_count = read_burst;
            end
            EGRESS_READ: ddr_read = 1;
            WINDOW_LOAD: begin
                ddr_load = 1;
                ddr_load_index = 0;
                ddr_load_data = window_data;
            end
            WINDOW_REQ: begin
                ddr_req = 1;
                ddr_write = window_write;
                ddr_address = window_addr[31:6];
            end
            WINDOW_READ: begin
                ddr_read = 1;
                ddr_read_index = 0;
            end
            default: ;
        endcase
        if (hold || ddr_fault || (busy && job_fault)) begin
            ddr_req = 0;
            ddr_load = 0;
            ddr_read = 0;
        end
    end

    always_ff @(posedge clk) begin
        if (hold || clear) begin
            state <= IDLE;
            busy <= 0;
            done <= 0;
            code <= 0;
            diagnostic <= 0;
            consumed <= 0;
            produced <= 0;
            core_cycles <= 0;
            job_cycles <= 0;
            ddr_beats <= 0;
            pcie_beats <= 0;
            window_addr <= 0;
            window_data <= 0;
            window_done <= 0;
            window_error <= 0;
        end else begin
            if (job_command && !start_job)
                diagnostic <= state == IDLE ? 8'd2 : 8'd1;
            if (window_command && state != IDLE)
                diagnostic <= 1;
            if (state == IDLE && reg_write) begin
                if (reg_addr == 18'd18)
                    window_addr <= reg_wdata;
                if (reg_addr >= 18'd24 && reg_addr <= 18'd31)
                    window_data[64*reg_addr[2:0]+:64] <= reg_wdata;
            end
            if (busy) begin
                job_cycles <= job_cycles + 1'b1;
                if (ddr_result)
                    ddr_beats <= ddr_beats + {60'b0, active_count};
                if ((dma_tx_valid && dma_tx_ready) || (dma_rx_valid && dma_rx_ready))
                    pcie_beats <= pcie_beats + 1'b1;
            end
            if (ddr_launch)
                active_count <= ddr_count;

            if (window_busy && ddr_fault) begin
                window_done <= 1;
                window_error <= 1;
                state <= IDLE;
            end else if (busy && state != VALIDATE && state != RETIRE && state != COMPLETE && job_fault) begin
                code <= ddr_fault ? 8'd4 : 8'd5;
                state <= RETIRE;
            end else begin
                case (state)
                    IDLE: if (start_job) begin
                        busy <= 1;
                        done <= 0;
                        code <= 0;
                        diagnostic <= 0;
                        consumed <= 0;
                        produced <= 0;
                        core_cycles <= 0;
                        job_cycles <= 0;
                        ddr_beats <= 0;
                        pcie_beats <= 0;
                        resident <= reg_wdata[3];
                        state <= VALIDATE;
                    end else if (window_command) begin
                        window_error <= !online || !window_addr_ok || (reg_wdata != 1 && reg_wdata != 2);
                        window_done <= !online || !window_addr_ok || (reg_wdata != 1 && reg_wdata != 2);
                        if (online && window_addr_ok && (reg_wdata == 1 || reg_wdata == 2)) begin
                            window_write <= reg_wdata[1];
                            state <= reg_wdata[1] ? WINDOW_LOAD : WINDOW_REQ;
                        end
                    end
                    VALIDATE: begin
                        host_offset <= 0;
                        write_offset <= 0;
                        write_rows <= 0;
                        if (!descriptor_ok || job_fault) begin
                            code <= !descriptor_ok ? 8'd2 : ddr_fault ? 8'd4 : 8'd5;
                            state <= COMPLETE;
                        end else
                            state <= resident ? CORE_START : STAGE_PREP;
                    end
                    STAGE_PREP: begin
                        dma_addr <= host_src + {32'b0, host_offset};
                        logical_size <= stage_chunk;
                        dma_size <= (stage_chunk + 6'd3) & 6'h3c;
                        state <= STAGE_FETCH;
                    end
                    STAGE_FETCH: if (dma_start_ready)
                        state <= STAGE_WAIT;
                    STAGE_WAIT: if (dma_result) begin
                        if (dma_error) begin
                            code <= 5;
                            state <= RETIRE;
                        end else begin
                            dma_buffer <= dma_data;
                            state <= STAGE_STORE;
                        end
                    end
                    STAGE_STORE: begin
                        host_offset <= host_offset + {26'b0, logical_size};
                        if (stage_row) begin
                            write_rows <= write_rows + 1'b1;
                            state <= write_rows == 7 || stage_last ? STAGE_REQ : STAGE_PREP;
                        end else begin
                            stage_lower <= dma_buffer;
                            state <= STAGE_PREP;
                        end
                    end
                    STAGE_REQ: if (ddr_launch)
                        state <= STAGE_ACK;
                    STAGE_ACK: if (ddr_result) begin
                        write_offset <= write_offset + {22'b0, active_count};
                        write_rows <= 0;
                        state <= host_offset == input_size[31:0] ? CORE_START : STAGE_PREP;
                    end
                    CORE_START: if (core_job_ready) begin
                        read_offset <= 0;
                        write_offset <= 0;
                        read_rows <= 0;
                        write_rows <= 0;
                        input_left <= input_size[31:0];
                        input_valid <= 0;
                        core_finished <= 0;
                        core_ddr <= C_IDLE;
                        out_pending <= 0;
                        out_fill <= 0;
                        out_acc <= 0;
                        state <= CORE_RUN;
                    end
                    CORE_RUN: begin
                        if (!core_finished)
                            core_cycles <= core_cycles + 1'b1;
                        if (core_result) begin
                            code <= core_code;
                            consumed <= core_consumed;
                            produced <= core_produced;
                            core_finished <= 1;
                        end
                        if (core_input_read)
                            input_valid <= 1;
                        if (core_take) begin
                            input_valid <= 0;
                            input_left <= input_left - {25'b0, input_chunk};
                            read_rows <= read_rows - 1'b1;
                            read_index <= read_index + 1'b1;
                        end
                        if (core_m_valid && core_m_ready) begin
                            out_piece <= core_m_data;
                            out_size <= bytes64(core_m_keep);
                            out_pending <= 1;
                        end
                        if (core_append) begin
                            out_pending <= 0;
                            out_fill <= out_next[5:0];
                            out_acc <= out_next >= 64 ? out_merge[1023:512] : out_merge[511:0];
                        end
                        if (core_tail)
                            out_fill <= 0;
                        if (core_store)
                            write_rows <= write_rows + 1'b1;

                        case (core_ddr)
                            C_IDLE: if (write_rows == 8 ||
                                        (core_finished && !out_pending && out_fill == 0 && write_rows != 0))
                                core_ddr <= C_WRITE;
                            else if (!core_finished && !core_result && read_rows == 0 && input_left != 0)
                                core_ddr <= C_READ;
                            else if (core_finished && !out_pending && out_fill == 0 && write_rows == 0) begin
                                host_offset <= 0;
                                read_offset <= 0;
                                state <= resident || produced == 0 ? COMPLETE : EGRESS_REQ;
                            end
                            C_READ: if (ddr_launch)
                                core_ddr <= C_READ_ACK;
                            C_READ_ACK: if (ddr_result) begin
                                read_rows <= active_count;
                                read_index <= 0;
                                read_offset <= read_offset + {22'b0, active_count};
                                core_ddr <= C_IDLE;
                            end
                            C_WRITE: if (ddr_launch)
                                core_ddr <= C_WRITE_ACK;
                            C_WRITE_ACK: if (ddr_result) begin
                                write_rows <= 0;
                                write_offset <= write_offset + {22'b0, active_count};
                                core_ddr <= C_IDLE;
                            end
                            default: core_ddr <= C_IDLE;
                        endcase
                    end
                    EGRESS_REQ: if (ddr_launch)
                        state <= EGRESS_ACK;
                    EGRESS_ACK: if (ddr_result) begin
                        read_rows <= active_count;
                        read_index <= 0;
                        read_offset <= read_offset + {22'b0, active_count};
                        state <= EGRESS_READ;
                    end
                    EGRESS_READ: state <= EGRESS_CAPTURE;
                    EGRESS_CAPTURE: begin
                        egress_data <= ddr_read_data;
                        state <= EGRESS_PREP;
                    end
                    EGRESS_PREP: begin
                        dma_addr <= host_dst + {32'b0, host_offset};
                        logical_size <= egress_chunk;
                        dma_size <= (egress_chunk + 6'd3) & 6'h3c;
                        dma_buffer <= host_offset[5] ? egress_data[511:256] : egress_data[255:0];
                        state <= egress_chunk[1:0] == 0 ? EGRESS_SEND : EGRESS_MERGE;
                    end
                    EGRESS_MERGE: if (dma_start_ready)
                        state <= MERGE_WAIT;
                    MERGE_WAIT: if (dma_result) begin
                        if (dma_error) begin
                            code <= 5;
                            state <= RETIRE;
                        end else begin
                            for (int b = 0; b < 32; b++)
                                if (6'(b) >= logical_size)
                                    dma_buffer[8*b+:8] <= dma_data[8*b+:8];
                            state <= EGRESS_SEND;
                        end
                    end
                    EGRESS_SEND: if (dma_start_ready)
                        state <= EGRESS_WAIT;
                    EGRESS_WAIT: if (dma_result) begin
                        if (dma_error) begin
                            code <= 5;
                            state <= RETIRE;
                        end else begin
                            host_offset <= host_offset + {26'b0, logical_size};
                            if (egress_left <= {26'b0, logical_size})
                                state <= COMPLETE;
                            else if (host_offset[5]) begin
                                read_rows <= read_rows - 1'b1;
                                read_index <= read_index + 1'b1;
                                state <= read_rows == 1 ? EGRESS_REQ : EGRESS_READ;
                            end else
                                state <= EGRESS_PREP;
                        end
                    end
                    RETIRE: if (dma_idle && (ddr_ready || ddr_fault))
                        state <= COMPLETE;
                    COMPLETE: begin
                        busy <= 0;
                        done <= 1;
                        state <= IDLE;
                    end
                    WINDOW_LOAD: state <= WINDOW_REQ;
                    WINDOW_REQ: if (ddr_launch)
                        state <= WINDOW_ACK;
                    WINDOW_ACK: if (ddr_result) begin
                        if (window_write)
                            window_done <= 1;
                        state <= window_write ? IDLE : WINDOW_READ;
                    end
                    WINDOW_READ: state <= WINDOW_CAPTURE;
                    WINDOW_CAPTURE: begin
                        window_data <= ddr_read_data;
                        window_done <= 1;
                        state <= IDLE;
                    end
                    default: state <= IDLE;
                endcase
            end
        end
    end
endmodule

module bellows_k1_dma (
    input  wire         clk, hold, cancel,
    input  wire         start, start_write,
    output wire         start_ready, idle,
    input  wire [63:0]  start_addr,
    input  wire [5:0]   start_bytes,
    input  wire [255:0] start_data,
    output wire         result,
    output logic        result_error,
    output logic [255:0] result_data,
    output wire         dma_cmd_valid, dma_cmd_write,
    input  wire         dma_cmd_ready,
    output wire [63:0]  dma_cmd_addr,
    output wire [25:0]  dma_cmd_bytes,
    input  wire         dma_cpl_valid, dma_cpl_error, dma_abort,
    output wire         dma_cpl_ready,
    output wire         dma_tx_valid, dma_tx_last,
    input  wire         dma_tx_ready,
    output wire [127:0] dma_tx_data,
    output wire [15:0]  dma_tx_keep,
    input  wire         dma_rx_valid, dma_rx_last,
    output wire         dma_rx_ready,
    input  wire [127:0] dma_rx_data,
    input  wire [15:0]  dma_rx_keep
);
    typedef enum logic [1:0] {D_IDLE, D_COMMAND, D_ACTIVE, D_RESULT} state_t;
    state_t state;
    logic [63:0] addr;
    logic [5:0] length;
    logic [255:0] send_data;
    logic write, upper, stream_done, stream_error, cpl_seen;
    wire last = upper || length <= 16;
    wire [4:0] size = upper ? 5'(length - 6'd16) : length > 16 ? 5'd16 : length[4:0];
    wire [15:0] keep = 16'hffff >> (5'd16 - size);
    wire rx_fire = dma_rx_valid && dma_rx_ready;
    wire tx_fire = dma_tx_valid && dma_tx_ready;
    wire stream_end = (rx_fire && (dma_rx_last || last)) || (tx_fire && last);
    wire bad = rx_fire && (dma_rx_keep != keep || dma_rx_last != last);
    assign idle = state == D_IDLE;
    assign start_ready = !hold && !dma_abort && !cancel && idle;
    assign result = !hold && !dma_abort && state == D_RESULT;
    assign dma_cmd_valid = !hold && !dma_abort && !cancel && state == D_COMMAND;
    assign dma_cmd_write = write;
    assign dma_cmd_addr = addr;
    assign dma_cmd_bytes = {20'b0, length};
    assign dma_cpl_ready = 1;
    assign dma_tx_valid = !hold && !dma_abort && state == D_ACTIVE && write && !stream_done;
    assign dma_tx_last = dma_tx_valid && last;
    assign dma_tx_data = upper ? send_data[255:128] : send_data[127:0];
    assign dma_tx_keep = keep;
    assign dma_rx_ready = !hold && !dma_abort && state == D_ACTIVE && !write && !stream_done;

    always_ff @(posedge clk) begin
        if (hold || dma_abort)
            state <= D_IDLE;
        else begin
            case (state)
                D_IDLE: if (start && start_ready) begin
                    addr <= start_addr;
                    length <= start_bytes;
                    write <= start_write;
                    send_data <= start_data;
                    result_data <= 0;
                    stream_done <= 0;
                    stream_error <= 0;
                    upper <= 0;
                    cpl_seen <= 0;
                    state <= D_COMMAND;
                end
                D_COMMAND: if (cancel)
                    state <= D_IDLE;
                else if (dma_cmd_ready)
                    state <= D_ACTIVE;
                D_ACTIVE: begin
                    if (rx_fire)
                        result_data[128*upper+:128] <= dma_rx_data;
                    if (rx_fire || tx_fire)
                        upper <= 1;
                    if (stream_end)
                        stream_done <= 1;
                    if (bad)
                        stream_error <= 1;
                    if (dma_cpl_valid)
                        cpl_seen <= 1;
                    if (dma_cpl_valid && dma_cpl_error) begin
                        result_error <= 1;
                        state <= D_RESULT;
                    end else if ((cpl_seen || dma_cpl_valid) && (stream_done || stream_end)) begin
                        result_error <= stream_error || bad;
                        state <= D_RESULT;
                    end
                end
                D_RESULT: state <= D_IDLE;
                default: state <= D_IDLE;
            endcase
        end
    end
endmodule
