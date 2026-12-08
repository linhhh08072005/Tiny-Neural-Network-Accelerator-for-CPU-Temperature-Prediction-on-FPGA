`timescale 1ns/1ps

// Stores four 128-bit source lines:
//   line0 = GAP [0..15]
//   line1 = GAP [16..31]
//   line2 = LAST[0..15]
//   line3 = LAST[16..31]
//
// FC1 vector_data is reordered to match the Python FPGA exporter:
//   byte 0  = GAP[0]
//   byte 1  = LAST[0]
//   byte 2  = GAP[1]
//   byte 3  = LAST[1]
//   ...
//   byte 62 = GAP[31]
//   byte 63 = LAST[31]
module fc_vector_buffer_64 (
    input  wire         clk,
    input  wire         rst,
    input  wire         clear,
    input  wire         mode_fc2,
    input  wire         load_valid,
    input  wire [2:0]   load_line_sel,
    input  wire [127:0] load_data,
    output wire [511:0] vector_data
);
    reg [127:0] line0, line1, line2, line3;
    wire [255:0] gap_vector  = {line1, line0};
    wire [255:0] last_vector = {line3, line2};

    // FC1 input uses the exported interleaved order:
    // GAP0, LAST0, GAP1, LAST1, ...
    wire [511:0] interleaved_vector;

    genvar g;
    generate
        for (g = 0; g < 32; g = g + 1) begin : GEN_INTERLEAVE
            assign interleaved_vector[(2*g)*8 +: 8]
                = gap_vector[g*8 +: 8];
            assign interleaved_vector[(2*g+1)*8 +: 8]
                = last_vector[g*8 +: 8];
        end
    endgenerate

    // FC2 reloads FC1 outputs from only two 128-bit lines:
    // line0 = FC1[0..15], line1 = FC1[16..31].
    // These values must be contiguous in bytes 0..31.
    assign vector_data = mode_fc2
                       ? {256'd0, line1, line0}
                       : interleaved_vector;

    always @(posedge clk) begin
        if (rst || clear) begin
            line0 <= 128'd0;
            line1 <= 128'd0;
            line2 <= 128'd0;
            line3 <= 128'd0;
        end else if (load_valid) begin
            case (load_line_sel)
                3'd0: line0 <= load_data;
                3'd1: line1 <= load_data;
                3'd2: line2 <= load_data;
                3'd3: line3 <= load_data;
                default: ;
            endcase
        end
    end
endmodule
