module bellows_k1_stream (
    input  wire         clk, reset,
    input  wire         job_valid,
    output wire         job_ready,
    input  wire [1:0]   job_mode,
    input  wire [31:0]  job_input_bytes, job_output_capacity,
    input  wire         s_valid, s_last,
    output wire         s_ready,
    input  wire [511:0] s_data,
    input  wire [63:0]  s_keep,
    output wire         m_valid, m_last,
    input  wire         m_ready,
    output logic [511:0] m_data,
    output logic [63:0] m_keep,
    output wire         result_valid,
    input  wire         result_ready,
    output logic [7:0]  result_status,
    output logic [31:0] result_consumed, result_produced
);
    typedef enum logic [4:0] {
        IDLE, FRAME_START, HEADER, HEADER_CHECK, RAW_LOAD,
        ENC_READ, ENC_LANES, ENC_PLANES, ENC_RUN, ENC_PIECE, ENC_APPEND, ENC_FINISH,
        DEC_BASE, DEC_TAG, DEC_LITERAL, DEC_CHECK, DEC_PLANES, DEC_LANES,
        FRAME_CHECK, OUT_READ, OUT_PREP, OUT_SEND, RESULT
    } state_t;
    state_t state;
    logic decode, fp16, raw;
    logic [31:0] capacity, parse_left, rx_left;
    logic [10:0] raw_bytes, raw_left, payload_bytes, payload_left;
    logic [9:0] words, words_left;
    logic [4:0] group_index;
    logic [3:0] load_row, out_row;
    logic [10:0] out_left;
    logic [95:0] header, out_prefix;

    function automatic [63:0] keep64(input [6:0] n);
        return 64'hffff_ffff_ffff_ffff >> (7'd64 - n);
    endfunction

    // Two input beats let one unpadded frame end anywhere in the next beat.
    logic [511:0] ingress [0:1];
    logic head, tail, ingress_bad, aligned_valid;
    logic [1:0] queued;
    logic [5:0] head_pos;
    logic [511:0] aligned;
    logic [7:0] aligned_count;
    logic [6:0] need;
    wire [7:0] available = {queued, 6'b0} - {2'b0, head_pos};
    wire [6:0] rx_size = rx_left >= 64 ? 7'd64 : {1'b0, rx_left[5:0]};
    wire receive = s_valid && s_ready;
    wire receive_ok = s_keep == keep64(rx_size) && s_last == (rx_left <= 64);
    wire push = receive && receive_ok;
    wire taking = need != 0 && aligned_valid && aligned_count >= {1'b0, need} &&
                  parse_left >= {25'b0, need};
    wire [7:0] advance = {2'b0, head_pos} + {1'b0, need};
    wire pop = taking && (advance >= 64 || parse_left == {25'b0, need});
    wire input_short = need != 0 && (parse_left < {25'b0, need} ||
                       (ingress_bad && available < {1'b0, need}));
    wire job_fire = job_valid && job_ready;
    assign job_ready = !reset && state == IDLE;
    assign s_ready = !reset && state != IDLE && state != RESULT &&
                     !ingress_bad && rx_left != 0 && queued != 2;
    assign m_valid = !reset && state == OUT_SEND;
    assign m_last = m_valid && out_left <= 64;
    assign result_valid = !reset && state == RESULT;

    always_ff @(posedge clk) begin
        if (reset || job_fire) begin
            head <= 0;
            tail <= 0;
            head_pos <= 0;
            queued <= 0;
            aligned_valid <= 0;
            ingress_bad <= 0;
            rx_left <= job_input_bytes;
            parse_left <= job_input_bytes;
        end else begin
            if (receive && !receive_ok)
                ingress_bad <= 1;
            if (push) begin
                ingress[tail] <= s_data;
                tail <= !tail;
                rx_left <= rx_left - {25'b0, rx_size};
            end
            if (taking) begin
                parse_left <= parse_left - {25'b0, need};
                head_pos <= pop && parse_left == {25'b0, need} ? 6'd0 : advance[5:0];
                if (pop)
                    head <= !head;
            end
            case ({push, pop})
                2'b10: queued <= queued + 1'b1;
                2'b01: queued <= queued - 1'b1;
                default: ;
            endcase
            if (taking || push)
                aligned_valid <= 0;
            else if (!aligned_valid && queued != 0)
                aligned_valid <= 1;
        end
        if (!aligned_valid && queued != 0) begin
            aligned <= 512'({ingress[!head], ingress[head]} >> (int'(head_pos) * 8));
            aligned_count <= available;
        end
    end

    wire [15:0] header_words = header[63:48];
    wire [15:0] header_bytes = header[79:64];
    wire [10:0] header_groups = (header_words[9:0] + 11'd15) >> 4;
    wire header_ok = header[39:0] == 40'h01_46314b42 &&
        header[47:42] == 0 && header[95:80] == 0 &&
        header_words != 0 && header_words <= 512 &&
        {16'b0, header_bytes} <= parse_left &&
        (header[41] ? header_bytes == (header_words << 1) :
         header_bytes >= (16'(header_groups) << 1) &&
         header_bytes <= (16'(header_groups) << 5) + (16'(header_groups) << 1));

    logic [255:0] enc_lanes, enc_planes, dec_planes, dec_lanes;
    wire [511:0] raw_q, pack_q;
    wire [255:0] encode_group = group_index[0] ? raw_q[511:256] : raw_q[255:0];
    wire [7:0] enc_base = fp16 ? {3'b0, encode_group[14:10]} : encode_group[14:7];
    wire [4:0] lane_count = words_left >= 16 ? 5'd16 : words_left[4:0];
    wire [15:0] lanes_mask = 16'hffff >> (5'd16 - lane_count);
    wire [255:0] enc_delta, transposed, inverse, reconstructed;
    logic [7:0] base;
    genvar lane, plane;
    generate
        for (lane = 0; lane < 16; lane = lane + 1) begin : g_lane
            wire [15:0] word_in = encode_group[16*lane+:16];
            wire [7:0] bf_delta = word_in[14:7] - enc_base;
            wire [4:0] fp_delta = word_in[14:10] - enc_base[4:0];
            assign enc_delta[16*lane+:16] = !lanes_mask[lane] ? 16'd0 :
                fp16 ? {word_in[9:0], fp_delta, word_in[15]} :
                       {word_in[6:0], bf_delta, word_in[15]};

            for (plane = 0; plane < 16; plane = plane + 1) begin : g_plane
                assign transposed[16*plane+lane] = enc_lanes[16*lane+plane];
                assign inverse[16*lane+plane] = dec_planes[16*plane+lane];
            end
            wire [15:0] lane_in = dec_lanes[16*lane+:16];
            wire [7:0] bf_exp = lane_in[8:1] + base;
            wire [4:0] fp_exp = lane_in[5:1] + base[4:0];
            assign reconstructed[16*lane+:16] = !lanes_mask[lane] ? 16'd0 :
                fp16 ? {lane_in[0], fp_exp, lane_in[15:6]} :
                       {lane_in[0], bf_exp, lane_in[15:9]};
        end
    endgenerate

    logic [4:0] planes_left, run_count;
    logic include_base;
    wire [15:0] plane_nonzero;
    genvar p;
    generate
        for (p = 0; p < 16; p = p + 1) begin : g_nonzero
            assign plane_nonzero[p] = |enc_planes[16*p+:16];
        end
    endgenerate
    wire literal = plane_nonzero[0];
    function automatic [4:0] first_set(input [15:0] bits);
        logic [7:0] octet;
        logic [3:0] nibble;
        logic [1:0] pair;
        logic [3:0] i;
        i[3] = bits[7:0] == 0;
        octet = i[3] ? bits[15:8] : bits[7:0];
        i[2] = octet[3:0] == 0;
        nibble = i[2] ? octet[7:4] : octet[3:0];
        i[1] = nibble[1:0] == 0;
        pair = i[1] ? nibble[3:2] : nibble[1:0];
        i[0] = !pair[0];
        return bits == 0 ? 5'd16 : {1'b0, i};
    endfunction
    wire [4:0] transition = first_set(plane_nonzero ^ {16{literal}});
    wire [15:0] run_mask = literal ? 16'hffff >> (5'd16 - run_count) : 16'b0;
    wire [255:0] run_data;
    generate
        for (p = 0; p < 16; p = p + 1) begin : g_run
            assign run_data[16*p+:16] = run_mask[p] ? enc_planes[16*p+:16] : 16'b0;
        end
    endgenerate
    wire [7:0] tag = {literal, 3'b0, run_count[3:0] - 4'd1};
    logic [271:0] piece;
    logic [5:0] piece_bytes;
    logic [511:0] pack_acc;
    wire [5:0] pack_fill = payload_bytes[5:0];
    wire [11:0] pack_next = {1'b0, payload_bytes} + {6'b0, piece_bytes};
    wire [6:0] fill_next = {1'b0, pack_fill} + {1'b0, piece_bytes};
    wire [783:0] pack_merged = (784'(piece) << (int'(pack_fill) * 8)) | 784'(pack_acc);
    wire pack_full = state == ENC_APPEND && pack_next < {1'b0, raw_bytes} && fill_next >= 64;
    wire pack_flush = state == ENC_FINISH && pack_fill != 0;

    logic [4:0] plane_index, dec_run;
    logic prev_valid, prev_literal;
    wire [4:0] tag_count = {1'b0, aligned[3:0]} + 5'd1;
    wire [5:0] tag_end = {1'b0, plane_index} + {1'b0, tag_count};
    wire [4:0] literal_end = plane_index + dec_run;
    logic [255:0] literal_data;
    wire [15:0] literal_bad;
    generate
        for (p = 0; p < 16; p = p + 1) begin : g_literal_check
            wire [15:0] mask = literal_data[16*p+:16];
            wire [5:0] plane = {1'b0, plane_index} + 6'(p);
            assign literal_bad[p] = 5'(p) < dec_run &&
                (mask == 0 || (mask & ~lanes_mask) != 0 ||
                 (plane != 0 && plane <= (fp16 ? 6'd5 : 6'd8) && mask[0]));
        end
    endgenerate

    wire [6:0] raw_chunk = raw_left >= 64 ? 7'd64 : {1'b0, raw_left[5:0]};
    wire [6:0] out_chunk = out_left >= 64 ? 7'd64 : {1'b0, out_left[5:0]};
    always_comb begin
        case (state)
            HEADER: need = 12;
            RAW_LOAD: need = raw_chunk;
            DEC_BASE, DEC_TAG: need = payload_left != 0 ? 7'd1 : 7'd0;
            DEC_LITERAL: need = {1'b0, dec_run, 1'b0};
            default: need = 0;
        endcase
    end

    wire raw_load = !reset && state == RAW_LOAD && taking;
    wire raw_group = !reset && state == DEC_LANES;
    wire [7:0] raw_we = raw_load ? 8'hff :
                       raw_group ? (group_index[0] ? 8'hf0 : 8'h0f) : 8'h00;
    wire [3:0] raw_wa = raw_load ? load_row : group_index[4:1];
    wire [511:0] raw_wd = raw_load ? aligned : {reconstructed, reconstructed};
    wire raw_re = state == ENC_READ || (state == OUT_READ && (decode || raw));
    wire [3:0] raw_ra = state == ENC_READ ? group_index[4:1] : out_row;
    wire [511:0] pack_wd = pack_full ? pack_merged[511:0] : pack_acc;
    wire [511:0] out_payload = decode || raw ? raw_q : pack_q;
    wire [511:0] out_word = decode ? out_payload : {out_payload[415:0], out_prefix};
    wire [63:0] out_keep = keep64(out_chunk);
    genvar bank;
    generate
        for (bank = 0; bank < 8; bank = bank + 1) begin : g_bank
            (* ramstyle = "M20K, no_rw_check" *) logic [63:0] raw_ram [0:15];
            (* ramstyle = "M20K, no_rw_check" *) logic [63:0] pack_ram [0:15];
            logic [63:0] raw_data, pack_data;
            always_ff @(posedge clk) begin
                if (raw_we[bank])
                    raw_ram[raw_wa] <= raw_wd[64*bank+:64];
                if (raw_re)
                    raw_data <= raw_ram[raw_ra];
                if (!reset && (pack_full || pack_flush))
                    pack_ram[payload_bytes[9:6]] <= pack_wd[64*bank+:64];
                if (state == OUT_READ && !decode && !raw)
                    pack_data <= pack_ram[out_row];
            end
            assign raw_q[64*bank+:64] = raw_data;
            assign pack_q[64*bank+:64] = pack_data;
        end
    endgenerate

    wire [10:0] frame_out = decode ? raw_bytes : payload_bytes + 11'd12;
    wire [10:0] frame_in = decode ? payload_bytes + 11'd12 : raw_bytes;
    wire [10:0] encode_bytes = parse_left >= 1024 ? 11'd1024 : {1'b0, parse_left[9:0]};
    wire [31:0] capacity_left = capacity - result_produced;
    wire group_last = words_left <= 16;
    always_ff @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
            result_status <= 0;
            result_consumed <= 0;
            result_produced <= 0;
        end else if (input_short && state != IDLE && state != RESULT) begin
            result_status <= 1;
            state <= RESULT;
        end else begin
            case (state)
                IDLE: if (job_fire) begin
                    result_consumed <= 0;
                    result_produced <= 0;
                    result_status <= 0;
                    capacity <= job_output_capacity;
                    decode <= job_mode == 2;
                    fp16 <= job_mode == 1;
                    if (job_mode == 3 || job_input_bytes == 0 || job_output_capacity == 0 ||
                        (job_mode != 2 && job_input_bytes[0])) begin
                        result_status <= 2;
                        state <= RESULT;
                    end else
                        state <= FRAME_START;
                end
                FRAME_START: begin
                    group_index <= 0;
                    load_row <= 0;
                    if (decode)
                        state <= HEADER;
                    else begin
                        words <= encode_bytes[10:1];
                        words_left <= encode_bytes[10:1];
                        raw_bytes <= encode_bytes;
                        raw_left <= encode_bytes;
                        raw <= 0;
                        pack_acc <= 0;
                        payload_bytes <= 0;
                        state <= RAW_LOAD;
                    end
                end
                HEADER: if (taking) begin
                    header <= aligned[95:0];
                    state <= HEADER_CHECK;
                end
                HEADER_CHECK: if (!header_ok) begin
                    result_status <= 1;
                    state <= RESULT;
                end else begin
                    fp16 <= header[40];
                    raw <= header[41];
                    words <= header_words[9:0];
                    words_left <= header_words[9:0];
                    raw_bytes <= {header_words[9:0], 1'b0};
                    raw_left <= {header_words[9:0], 1'b0};
                    payload_bytes <= header_bytes[10:0];
                    payload_left <= header_bytes[10:0];
                    state <= header[41] ? RAW_LOAD : DEC_BASE;
                end
                RAW_LOAD: if (taking) begin
                    load_row <= load_row + 1'b1;
                    raw_left <= raw_left - {4'b0, raw_chunk};
                    if (raw_left <= 64)
                        state <= decode ? FRAME_CHECK : ENC_READ;
                end
                ENC_READ: state <= ENC_LANES;
                ENC_LANES: begin
                    base <= enc_base;
                    enc_lanes <= enc_delta;
                    state <= ENC_PLANES;
                end
                ENC_PLANES: begin
                    enc_planes <= transposed;
                    planes_left <= 16;
                    include_base <= 1;
                    state <= ENC_RUN;
                end
                ENC_RUN: begin
                    run_count <= transition < planes_left ? transition : planes_left;
                    state <= ENC_PIECE;
                end
                ENC_PIECE: begin
                    piece <= include_base ? {run_data, tag, base} : {8'b0, run_data, tag};
                    piece_bytes <= 6'd1 + {5'b0, include_base} +
                                   (literal ? {run_count, 1'b0} : 6'b0);
                    include_base <= 0;
                    planes_left <= planes_left - run_count;
                    enc_planes <= enc_planes >> (int'(run_count) * 16);
                    state <= ENC_APPEND;
                end
                ENC_APPEND: if (pack_next >= {1'b0, raw_bytes}) begin
                    raw <= 1;
                    payload_bytes <= raw_bytes;
                    state <= FRAME_CHECK;
                end else begin
                    payload_bytes <= pack_next[10:0];
                    pack_acc <= fill_next >= 64 ? {240'b0, pack_merged[783:512]} : pack_merged[511:0];
                    if (planes_left != 0)
                        state <= ENC_RUN;
                    else if (group_last)
                        state <= ENC_FINISH;
                    else begin
                        words_left <= words_left - 10'd16;
                        group_index <= group_index + 1'b1;
                        state <= group_index[0] ? ENC_READ : ENC_LANES;
                    end
                end
                ENC_FINISH: state <= FRAME_CHECK;
                DEC_BASE: if (payload_left == 0 || (taking && fp16 && aligned[7:5] != 0)) begin
                    result_status <= 1;
                    state <= RESULT;
                end else if (taking) begin
                    base <= aligned[7:0];
                    payload_left <= payload_left - 1'b1;
                    plane_index <= 0;
                    prev_valid <= 0;
                    dec_planes <= 0;
                    state <= DEC_TAG;
                end
                DEC_TAG: if (payload_left == 0 || (taking &&
                    (aligned[6:4] != 0 || tag_end > 16 ||
                     (prev_valid && prev_literal == aligned[7]) ||
                     (aligned[7] && payload_left <= {5'b0, tag_count, 1'b0})))) begin
                    result_status <= 1;
                    state <= RESULT;
                end else if (taking) begin
                    payload_left <= payload_left - 1'b1;
                    prev_valid <= 1;
                    prev_literal <= aligned[7];
                    if (aligned[7]) begin
                        dec_run <= tag_count;
                        state <= DEC_LITERAL;
                    end else begin
                        plane_index <= tag_end[4:0];
                        if (tag_end == 16)
                            state <= DEC_PLANES;
                    end
                end
                DEC_LITERAL: if (taking) begin
                    for (int p = 0; p < 16; p++)
                        literal_data[16*p+:16] <= 5'(p) < dec_run ? aligned[16*p+:16] : 16'b0;
                    payload_left <= payload_left - {5'b0, dec_run, 1'b0};
                    state <= DEC_CHECK;
                end
                DEC_CHECK: if (|literal_bad) begin
                    result_status <= 1;
                    state <= RESULT;
                end else begin
                    dec_planes <= dec_planes | (literal_data << (int'(plane_index) * 16));
                    plane_index <= literal_end;
                    state <= literal_end == 16 ? DEC_PLANES : DEC_TAG;
                end
                DEC_PLANES: begin
                    dec_lanes <= inverse;
                    state <= DEC_LANES;
                end
                DEC_LANES: if (group_last) begin
                    if (payload_left != 0) begin
                        result_status <= 1;
                        state <= RESULT;
                    end else
                        state <= FRAME_CHECK;
                end else begin
                    words_left <= words_left - 10'd16;
                    group_index <= group_index + 1'b1;
                    state <= DEC_BASE;
                end
                FRAME_CHECK: if (capacity_left < {21'b0, frame_out}) begin
                    result_status <= 3;
                    state <= RESULT;
                end else begin
                    out_left <= frame_out;
                    out_row <= 0;
                    out_prefix <= {16'b0, 5'b0, payload_bytes, 6'b0, words,
                                   6'b0, raw, fp16, 8'd1, 32'h46314b42};
                    state <= OUT_READ;
                end
                OUT_READ: state <= OUT_PREP;
                OUT_PREP: begin
                    for (int b = 0; b < 64; b++)
                        m_data[8*b+:8] <= out_keep[b] ? out_word[8*b+:8] : 8'b0;
                    m_keep <= out_keep;
                    out_prefix <= out_payload[511:416];
                    state <= OUT_SEND;
                end
                OUT_SEND: if (m_ready) begin
                    if (m_last) begin
                        result_consumed <= result_consumed + {21'b0, frame_in};
                        result_produced <= result_produced + {21'b0, frame_out};
                        state <= parse_left == 0 ? RESULT : FRAME_START;
                    end else begin
                        out_left <= out_left - 11'd64;
                        out_row <= out_row + 1'b1;
                        state <= OUT_READ;
                    end
                end
                RESULT: if (result_ready)
                    state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
