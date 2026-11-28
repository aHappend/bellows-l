module bellows_k1_ddr (
    input  wire         clk, reset,
    output wire         online,
    input  wire         req_valid, req_write,
    output wire         req_ready,
    input  wire [25:0]  req_address,
    input  wire [3:0]   req_beats,
    input  wire         wr_en, rd_en,
    input  wire [2:0]   wr_index, rd_index,
    input  wire [511:0] wr_data,
    input  wire [63:0]  wr_keep,
    output logic [511:0] rd_data,
    output wire         rsp_valid,
    input  wire         ddr_clk, ddr_reset, amm_ready,
    output wire         amm_read, amm_write,
    output wire [25:0]  amm_address,
    input  wire [511:0] amm_readdata,
    output wire [511:0] amm_writedata,
    output wire [6:0]   amm_burstcount,
    output wire [63:0]  amm_byteenable,
    input  wire         amm_readdatavalid
);
    wire flush = reset || ddr_reset;
    wire role_hold, mailbox_hold, native_hold;
    bellows_k1_reset role_release (clk, flush, role_hold);
    bellows_k1_reset mailbox_release (ddr_clk, flush, mailbox_hold);
    bellows_k1_reset native_release (ddr_clk, ddr_reset, native_hold);

    logic req_toggle /* synthesis preserve dont_replicate */;
    logic ack_toggle /* synthesis preserve dont_replicate */;
    logic native_up /* synthesis preserve dont_replicate */;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
    logic [1:0] req_sync /* synthesis preserve dont_replicate */;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
    logic [1:0] ack_sync /* synthesis preserve dont_replicate */;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
    logic [1:0] up_sync /* synthesis preserve dont_replicate */;
    logic pending;
    wire launch = req_valid && req_ready;
    assign online = !role_hold && up_sync[1];
    assign req_ready = online && !pending;
    assign rsp_valid = online && pending && ack_sync[1] == req_toggle;

    always_ff @(posedge clk or posedge role_hold) begin
        if (role_hold) begin
            ack_sync <= 0;
            up_sync <= 0;
            pending <= 0;
            req_toggle <= 0;
        end else begin
            ack_sync <= {ack_sync[0], ack_toggle};
            up_sync <= {up_sync[0], native_up};
            if (launch) begin
                pending <= 1;
                req_toggle <= !req_toggle;
            end else if (rsp_valid)
                pending <= 0;
        end
    end

    typedef enum logic [2:0] {
        N_IDLE, N_HEADER, N_READ, N_RETURN, N_WRITE_LOAD, N_WRITE, N_ACK
    } native_state_t;
    native_state_t state;
    logic [3:0] burst_beats;
    logic [2:0] index;
    logic [25:0] address;
    logic [30:0] native_header;
    logic [575:0] native_payload;
    wire take = native_up && state == N_IDLE && req_sync[1] != ack_toggle;
    wire write_fire = amm_write && amm_ready;
    wire read_fire = amm_read && amm_ready;
    wire read_beat = amm_readdatavalid && (read_fire || state == N_RETURN) && !native_hold;
    wire last_beat = {1'b0, index} + 4'd1 == burst_beats;
    wire load_payload = state == N_WRITE_LOAD || (write_fire && !last_beat);
    wire [2:0] load_index = state == N_WRITE_LOAD ? 3'd0 : index + 3'd1;

    assign amm_read = !native_hold && state == N_READ;
    assign amm_write = !native_hold && state == N_WRITE;
    assign amm_address = address;
    assign amm_burstcount = {3'b0, burst_beats};
    assign amm_writedata = native_payload[511:0];
    assign amm_byteenable = amm_write ? native_payload[575:512] : 64'hffff_ffff_ffff_ffff;

    // The request owns all eight slots until acknowledgement; reset retires the
    // in-flight native burst before exposing those slots to the next role epoch.
    (* ramstyle = "M20K, no_rw_check" *) logic [30:0] command [0:1];
    (* ramstyle = "M20K, no_rw_check" *) logic [575:0] to_ddr [0:7];
    (* ramstyle = "M20K, no_rw_check" *) logic [511:0] from_ddr [0:7];
    always_ff @(posedge clk) begin
        if (launch)
            command[!req_toggle] <= {req_write, req_beats, req_address};
        if (online && wr_en)
            to_ddr[wr_index] <= {wr_keep, wr_data};
        if (online && rd_en)
            rd_data <= from_ddr[rd_index];
    end
    always_ff @(posedge ddr_clk) begin
        if (take)
            native_header <= command[req_sync[1]];
        if (load_payload)
            native_payload <= to_ddr[load_index];
        if (read_beat)
            from_ddr[index] <= amm_readdata;
    end

    always_ff @(posedge ddr_clk or posedge mailbox_hold) begin
        if (mailbox_hold) begin
            req_sync <= 0;
            ack_toggle <= 0;
            native_up <= 0;
        end else begin
            req_sync <= {req_sync[0], req_toggle};
            if (!native_hold && state == N_IDLE)
                native_up <= 1;
            if (native_up && state == N_ACK)
                ack_toggle <= req_sync[1];
        end
    end

    always_ff @(posedge ddr_clk) begin
        if (native_hold) begin
            state <= N_IDLE;
            index <= 0;
        end else begin
            case (state)
                N_IDLE: if (take)
                    state <= N_HEADER;
                N_HEADER: begin
                    {burst_beats, address} <= native_header[29:0];
                    index <= 0;
                    state <= native_header[30] ? N_WRITE_LOAD : N_READ;
                end
                N_READ, N_RETURN: begin
                    if (read_fire)
                        state <= N_RETURN;
                    if (read_beat) begin
                        index <= index + 1'b1;
                        if (last_beat)
                            state <= N_ACK;
                    end
                end
                N_WRITE_LOAD: state <= N_WRITE;
                N_WRITE: if (write_fire) begin
                    index <= index + 1'b1;
                    if (last_beat)
                        state <= N_ACK;
                end
                N_ACK: state <= N_IDLE;
                default: state <= N_IDLE;
            endcase
        end
    end
endmodule

module bellows_k1_reset (
    input  wire clk, reset,
    output wire hold
);
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
    logic [2:0] release_pipe = '1;
    always_ff @(posedge clk or posedge reset)
        if (reset)
            release_pipe <= '1;
        else
            release_pipe <= {release_pipe[1:0], 1'b0};
    assign hold = release_pipe[2];
endmodule
