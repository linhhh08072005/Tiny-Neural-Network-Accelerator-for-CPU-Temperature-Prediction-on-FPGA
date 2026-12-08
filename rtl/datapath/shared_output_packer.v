`timescale 1ns/1ps

// ============================================================
// One output packer shared by Conv1 and Conv2.
//
// Conv1:
//   - Receives two 8-bit outputs per pair.
//   - 8 pairs -> one 128-bit output line.
//
// Conv2:
//   - Receives one 8-bit output per filter.
//   - Filters 0..15  -> line_half=0.
//   - Filters 16..31 -> line_half=1.
// ============================================================
module shared_output_packer (
    input clk,
    input rst,
    input clear,

    input       mode_conv2,

    input       c1_valid,
    input [2:0] c1_pair_sel,
    input [7:0] c1_q0,
    input [7:0] c1_q1,

    input       c2_valid,
    input [5:0] c2_filter_sel,
    input [7:0] c2_q,

    output reg         line_valid,
    output reg         line_half,
    output reg [127:0] line_data
);
    reg [127:0] line0_buf;
    reg [127:0] line1_buf;
    reg [127:0] next_line0;
    reg [127:0] next_line1;

    always @(*) begin
        next_line0 = line0_buf;
        next_line1 = line1_buf;

        if (!mode_conv2 && c1_valid) begin
            next_line0[(c1_pair_sel*16) +: 8]     = c1_q0;
            next_line0[(c1_pair_sel*16 + 8) +: 8] = c1_q1;
        end

        if (mode_conv2 && c2_valid) begin
            if (c2_filter_sel < 6'd16)
                next_line0[c2_filter_sel*8 +: 8] = c2_q;
            else if (c2_filter_sel < 6'd32)
                next_line1[(c2_filter_sel-6'd16)*8 +: 8] = c2_q;
        end
    end

    always @(posedge clk) begin
        if (rst || clear) begin
            line0_buf <= 128'd0;
            line1_buf <= 128'd0;
            line_valid <= 1'b0;
            line_half <= 1'b0;
            line_data <= 128'd0;
        end else begin
            line_valid <= 1'b0;

            if (!mode_conv2 && c1_valid) begin
                line0_buf <= next_line0;
                if (c1_pair_sel == 3'd7) begin
                    line_data  <= next_line0;
                    line_half  <= 1'b0;
                    line_valid <= 1'b1;
                end
            end

            if (mode_conv2 && c2_valid) begin
                if (c2_filter_sel < 6'd16) begin
                    line0_buf <= next_line0;
                    if (c2_filter_sel == 6'd15) begin
                        line_data  <= next_line0;
                        line_half  <= 1'b0;
                        line_valid <= 1'b1;
                    end
                end else if (c2_filter_sel < 6'd32) begin
                    line1_buf <= next_line1;
                    if (c2_filter_sel == 6'd31) begin
                        line_data  <= next_line1;
                        line_half  <= 1'b1;
                        line_valid <= 1'b1;
                    end
                end
            end
        end
    end
endmodule
