`timescale 1ns/1ps

// ============================================================
// Shared output packer for the two FC layers.
//
// FC1: 32 outputs -> two 128-bit lines
//   line_half = 0: outputs  0..15
//   line_half = 1: outputs 16..31
//
// FC2: 10 outputs -> one 128-bit line
//   bytes 0..9 contain outputs; bytes 10..15 are zero.
// ============================================================
module fc_output_packer (
    input clk,
    input rst,
    input clear,

    input       mode_fc2,
    input       in_valid,
    input [5:0] out_index,
    input [7:0] in_value,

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

        if (in_valid) begin
            if (out_index < 6'd16)
                next_line0[out_index*8 +: 8] = in_value;
            else if (out_index < 6'd32)
                next_line1[(out_index-6'd16)*8 +: 8] = in_value;
        end
    end

    always @(posedge clk) begin
        if (rst || clear) begin
            line0_buf  <= 128'd0;
            line1_buf  <= 128'd0;
            line_valid <= 1'b0;
            line_half  <= 1'b0;
            line_data  <= 128'd0;
        end else begin
            line_valid <= 1'b0;

            if (in_valid) begin
                line0_buf <= next_line0;
                line1_buf <= next_line1;

                if (mode_fc2) begin
                    if (out_index == 6'd9) begin
                        line_data  <= next_line0;
                        line_half  <= 1'b0;
                        line_valid <= 1'b1;
                    end
                end else begin
                    if (out_index == 6'd15) begin
                        line_data  <= next_line0;
                        line_half  <= 1'b0;
                        line_valid <= 1'b1;
                    end else if (out_index == 6'd31) begin
                        line_data  <= next_line1;
                        line_half  <= 1'b1;
                        line_valid <= 1'b1;
                    end
                end
            end
        end
    end
endmodule
