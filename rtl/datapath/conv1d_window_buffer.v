`timescale 1ns/1ps

// ============================================================
// Generic Conv1D sliding window buffer, K=3 style.
// One sample = all channels at one timestep.
// Output window layout:
//   window_out[(k*CH + ch)*DW +: DW]
//   k=0 oldest, k=1 middle, k=2 newest
// ============================================================
module conv1d_window_buffer #(
    parameter K  = 3,
    parameter CH = 12,
    parameter DW = 8
)(
    input clk,
    input rst,
    input clear,

    input                  advance,
    input  [CH*DW-1:0]      sample_in,

    output [K*CH*DW-1:0]    window_out
);

    // This implementation supports K=3, which matches your model.
    reg [CH*DW-1:0] row0; // newest
    reg [CH*DW-1:0] row1;
    reg [CH*DW-1:0] row2; // oldest

    always @(posedge clk) begin
        if (rst || clear) begin
            row0 <= {CH*DW{1'b0}};
            row1 <= {CH*DW{1'b0}};
            row2 <= {CH*DW{1'b0}};
        end
        else if (advance) begin
            row2 <= row1;
            row1 <= row0;
            row0 <= sample_in;
        end
    end

    genvar ch;
    generate
        for (ch = 0; ch < CH; ch = ch + 1) begin : PACK_WINDOW
            assign window_out[(0*CH + ch)*DW +: DW] = row2[ch*DW +: DW];
            assign window_out[(1*CH + ch)*DW +: DW] = row1[ch*DW +: DW];
            assign window_out[(2*CH + ch)*DW +: DW] = row0[ch*DW +: DW];
        end
    endgenerate

endmodule
