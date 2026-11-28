`timescale 1ns/1ps

module k1_tb;
    bit clk = 0;
    always #5 clk = ~clk;
    bit reset = 1;
    bit job_valid, s_valid, s_last, m_ready, result_ready;
    bit [1:0] job_mode;
    bit [31:0] job_input_bytes, job_output_capacity;
    bit [511:0] s_data;
    bit [63:0] s_keep;
    wire job_ready, s_ready, m_valid, m_last, result_valid;
    wire [511:0] m_data;
    wire [63:0] m_keep;
    wire [7:0] result_status;
    wire [31:0] result_consumed, result_produced;
    bellows_k1_stream dut (.*);

    int cycle, output_stalls, result_stalls, bytes_since_last;
    bit held_output, held_result, active;
    logic [576:0] saved_output;
    logic [71:0] saved_result;
    always @(posedge clk) begin
        cycle++;
        if (!reset) begin
            if (held_output && (!m_valid || saved_output !== {m_last, m_keep, m_data}))
                $fatal(1, "output changed under backpressure");
            if (held_result && (!result_valid || saved_result !== {result_status, result_consumed, result_produced}))
                $fatal(1, "result changed under backpressure");
            if (!active && (m_valid || result_valid))
                $fatal(1, "activity outside a job");
            held_output = m_valid && !m_ready;
            held_result = result_valid && !result_ready;
            if (held_output) begin
                saved_output = {m_last, m_keep, m_data};
                output_stalls++;
            end
            if (held_result) begin
                saved_result = {result_status, result_consumed, result_produced};
                result_stalls++;
            end
            if (m_valid && m_ready) begin
                if (m_keep == 0 || (m_keep & (m_keep + 1)) != 0 || (!m_last && !(&m_keep)))
                    $fatal(1, "invalid output byte mask or partial non-final beat");
                $write("BEAT %0d ", m_last);
                for (int i = 0; i < 64; i++)
                    if (m_keep[i]) begin
                        $write("%02x", m_data[8*i+:8]);
                        bytes_since_last++;
                    end
                $write("\n");
                if (m_last) bytes_since_last = 0;
            end
        end
        if (cycle > 20000) $fatal(1, "core watchdog");
    end

    initial begin
        int fd, count, n, cap, mode, first_cycle;
        string path, id, row;
        logic [255:0] data;
        if (!$value$plusargs("cases=%s", path)) $fatal(1, "missing +cases");
        fd = $fopen(path, "r");
        if (!fd || !$fgets(row, fd) || $sscanf(row, "%d", count) != 1 || count <= 0)
            $fatal(1, "invalid case count");
        repeat (4) @(negedge clk);
        reset = 0;
        for (int c = 0; c < count; c++) begin
            if (!$fgets(row, fd) || $sscanf(row, "%s %d %d %d %h", id, mode, n, cap, data) != 5 ||
                n < 1 || n > 32 || mode < 0 || mode > 2)
                $fatal(1, "invalid case row %0d", c);
            $display("CASE %s", id);
            output_stalls = 0;
            result_stalls = 0;
            bytes_since_last = 0;
            active = 1;
            job_mode = 2'(mode);
            job_input_bytes = 32'(n);
            job_output_capacity = 32'(cap);
            job_valid = 1;
            first_cycle = cycle;
            do @(posedge clk); while (!job_ready);
            @(negedge clk);
            job_valid = 0;
            repeat (3) @(negedge clk);
            if (s_ready) begin
                s_data = {256'hfeed_face_a5a5, data};
                s_keep = 64'hffff_ffff_ffff_ffff >> (64-n);
                s_last = 1;
                s_valid = 1;
                do @(posedge clk); while (!s_ready);
                @(negedge clk);
                s_valid = 0;
            end
            wait (m_valid || result_valid);
            if (m_valid) begin
                repeat (4) @(negedge clk);
                m_ready = 1;
            end
            wait (result_valid);
            repeat (4) @(negedge clk);
            if (bytes_since_last != 0 || (result_produced != 0 && output_stalls < 3) || result_stalls < 3)
                $fatal(1, "incomplete frame or missing stall coverage");
            $display("RESULT %0d %0d %0d %0d %0d %0d", result_status, result_consumed,
                     result_produced, cycle-first_cycle, output_stalls, result_stalls);
            result_ready = 1;
            @(negedge clk);
            result_ready = 0;
            m_ready = 0;
            active = 0;
            repeat (2) @(negedge clk);
        end
        if ($fgets(row, fd)) $fatal(1, "extra case row");
        $fclose(fd);
        $display("CORE_DONE %0d", count);
        $finish;
    end
endmodule
