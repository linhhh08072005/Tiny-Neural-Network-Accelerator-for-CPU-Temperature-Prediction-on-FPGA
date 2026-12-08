`timescale 1ns/1ps

// Captures the latest complete 32-channel Conv2 ReLU position.
//
// Output protocol:
//   Each start_output pulse returns exactly ONE 128-bit half.
//   First pulse  -> LAST[0..15],  out_half=0
//   Second pulse -> LAST[16..31], out_half=1, done=1
//
// This request/response protocol prevents the controller from missing the
// second half while it is busy writing the first half to SRAM.
module last1d_u8_32_stream (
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

    reg [127:0] last0;
    reg [127:0] last1;
    reg         next_half;

    always @(posedge clk) begin
        if (rst || clear) begin
            last0     <= 128'd0;
            last1     <= 128'd0;
            next_half <= 1'b0;
            out_valid <= 1'b0;
            out_half  <= 1'b0;
            out_data  <= 128'd0;
            done      <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            done      <= 1'b0;

            // Overwrite with every Conv2 output position. At the end of Conv2,
            // these registers therefore contain the final time position.
            if (in_valid) begin
                if (in_half)
                    last1 <= in_data;
                else
                    last0 <= in_data;
            end

            // Emit one half per request.
            if (start_output) begin
                out_valid <= 1'b1;
                out_half  <= next_half;

                if (!next_half) begin
                    out_data  <= last0;
                    next_half <= 1'b1;
                end else begin
                    out_data  <= last1;
                    next_half <= 1'b0;
                    done      <= 1'b1;
                end
            end
        end
    end

endmodule
