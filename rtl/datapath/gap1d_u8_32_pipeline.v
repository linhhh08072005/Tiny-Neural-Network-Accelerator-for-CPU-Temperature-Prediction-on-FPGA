`timescale 1ns/1ps

// ============================================================================
// Timing-optimized Global Average Pooling for 47 x 32 uint8 tensor.
//
// Exact constant division for the valid accumulator range:
//   round(sum / 47) == ((sum + 23) * 2789) >> 17
// for sum = 0..5969 (47 * 127), matching Python round_divide_signed.
//
// Pipeline:
//   S1: read channel accumulator
//   S2: add rounding offset 23 and multiply by reciprocal 2789
//   S3: shift right 17 bits to obtain exact floor(sum/47)
//   S4: pack result into one of two 128-bit output lines
//
// This removes the long combinational /47 divider that was the critical path.
// ============================================================================
module gap1d_u8_32_pipeline #(
    parameter integer POSITIONS = 47
)(
    input  wire         clk,
    input  wire         rst,
    input  wire         clear,

    input  wire         in_valid,
    input  wire         in_half,
    input  wire [127:0] in_data,

    input  wire         start_output,

    output reg          out_valid,
    output reg          out_half,
    output reg [127:0]  out_data,
    output reg          done
);

    localparam [11:0] RECIP_47 = 12'd2789;
    localparam integer RECIP_SHIFT = 17;

    reg [15:0] sum [0:31];

    reg        issue_active;
    reg [5:0]  issue_ch;

    // S1: accumulator read
    reg [15:0] sum_s1;
    reg [5:0]  ch_s1;
    reg        valid_s1;

    // S2: reciprocal multiplication
    (* use_dsp = "yes" *) reg [27:0] product_s2;
    reg [5:0]  ch_s2;
    reg        valid_s2;

    // S3: exact rounded quotient
    reg [7:0]  avg_s3;
    reg [5:0]  ch_s3;
    reg        valid_s3;

    reg [127:0] line0_buf;
    reg [127:0] line1_buf;
    reg [127:0] line0_next;
    reg [127:0] line1_next;

    integer i;

    initial begin
        if (POSITIONS != 47)
            $error("gap1d_u8_32_pipeline_80mhz requires POSITIONS=47");
    end

    always @(*) begin
        line0_next = line0_buf;
        line1_next = line1_buf;

        if (valid_s3) begin
            if (ch_s3 < 6'd16)
                line0_next[ch_s3*8 +: 8] = avg_s3;
            else
                line1_next[(ch_s3-6'd16)*8 +: 8] = avg_s3;
        end
    end

    always @(posedge clk) begin
        if (rst || clear) begin
            for (i = 0; i < 32; i = i + 1)
                sum[i] <= 16'd0;

            issue_active <= 1'b0;
            issue_ch     <= 6'd0;

            sum_s1   <= 16'd0;
            ch_s1    <= 6'd0;
            valid_s1 <= 1'b0;

            product_s2 <= 28'd0;
            ch_s2      <= 6'd0;
            valid_s2   <= 1'b0;

            avg_s3   <= 8'd0;
            ch_s3    <= 6'd0;
            valid_s3 <= 1'b0;

            line0_buf <= 128'd0;
            line1_buf <= 128'd0;

            out_valid <= 1'b0;
            out_half  <= 1'b0;
            out_data  <= 128'd0;
            done      <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            done      <= 1'b0;

            // Streaming accumulation of Conv2 ReLU output.
            if (in_valid) begin
                if (!in_half) begin
                    for (i = 0; i < 16; i = i + 1)
                        sum[i] <= sum[i] + in_data[i*8 +: 8];
                end else begin
                    for (i = 0; i < 16; i = i + 1)
                        sum[i+16] <= sum[i+16] + in_data[i*8 +: 8];
                end
            end

            // Start one-channel-per-cycle output issue.
            if (start_output) begin
                issue_active <= 1'b1;
                issue_ch     <= 6'd0;
                line0_buf    <= 128'd0;
                line1_buf    <= 128'd0;
            end else if (issue_active) begin
                if (issue_ch == 6'd31)
                    issue_active <= 1'b0;
                else
                    issue_ch <= issue_ch + 1'b1;
            end

            // S1: accumulator read.
            valid_s1 <= issue_active;
            if (issue_active) begin
                sum_s1 <= sum[issue_ch];
                ch_s1  <= issue_ch;
            end

            // S2: multiply by exact reciprocal constant.
            valid_s2 <= valid_s1;
            if (valid_s1) begin
                product_s2 <= (sum_s1 + 16'd23) * RECIP_47;
                ch_s2      <= ch_s1;
            end

            // S3: exact round-to-nearest sum/47 for unsigned sum 0..5969.
            valid_s3 <= valid_s2;
            if (valid_s2) begin
                avg_s3 <= product_s2 >> RECIP_SHIFT;
                ch_s3  <= ch_s2;
            end

            // S4: pack output byte.
            if (valid_s3) begin
                line0_buf <= line0_next;
                line1_buf <= line1_next;

                if (ch_s3 == 6'd15) begin
                    out_data  <= line0_next;
                    out_half  <= 1'b0;
                    out_valid <= 1'b1;
                end else if (ch_s3 == 6'd31) begin
                    out_data  <= line1_next;
                    out_half  <= 1'b1;
                    out_valid <= 1'b1;
                    done      <= 1'b1;
                end
            end
        end
    end

endmodule
