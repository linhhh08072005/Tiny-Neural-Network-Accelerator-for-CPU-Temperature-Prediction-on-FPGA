`timescale 1ns/1ps

// ============================================================
// MaxPool1D, pool_size=2, stride=2.
//
// One input line contains all channels of one Conv1 timestep.
// For this design:
//   CH = 16, DW = 8, input line = 128 bits.
//
// Operation:
//   first valid line  -> stored internally
//   second valid line -> channel-wise max(first, second)
//                        and out_valid pulses for one clock
//
// Input/output values are unsigned because they come after ReLU.
// ============================================================
module maxpool1d_2x2_u8 #(
    parameter integer CH = 16,
    parameter integer DW = 8
)(
    input  wire                 clk,
    input  wire                 rst,
    input  wire                 clear,

    input  wire                 in_valid,
    input  wire [CH*DW-1:0]     in_data,

    output reg                  out_valid,
    output reg  [CH*DW-1:0]     out_data
);
    reg [CH*DW-1:0] first_line;
    reg             have_first;
    integer i;

    always @(posedge clk) begin
        if (rst || clear) begin
            first_line <= {CH*DW{1'b0}};
            have_first <= 1'b0;
            out_valid  <= 1'b0;
            out_data   <= {CH*DW{1'b0}};
        end else begin
            out_valid <= 1'b0;

            if (in_valid) begin
                if (!have_first) begin
                    first_line <= in_data;
                    have_first <= 1'b1;
                end else begin
                    for (i = 0; i < CH; i = i + 1) begin
                        if (first_line[i*DW +: DW] >= in_data[i*DW +: DW])
                            out_data[i*DW +: DW] <= first_line[i*DW +: DW];
                        else
                            out_data[i*DW +: DW] <= in_data[i*DW +: DW];
                    end
                    have_first <= 1'b0;
                    out_valid  <= 1'b1;
                end
            end
        end
    end
endmodule
