`timescale 1ns/1ps

// ============================================================
// Feature reader for ping-pong buffers A/B.
// It reads one 128-bit line from selected buffer.
// buf_sel: 0 => Buffer A, 1 => Buffer B
// line_idx is converted to byte address line_idx * 16.
// ============================================================
module feature_reader_128 (
    input clk,
    input rst,

    input        req,
    input        buf_sel,
    input  [15:0] line_idx,

    output reg        valid,
    output reg [127:0] line_data,

    output reg        bufA_read,
    output reg [31:0] bufA_raddr,
    input      [127:0] bufA_rdata,
    input              bufA_rready,

    output reg        bufB_read,
    output reg [31:0] bufB_raddr,
    input      [127:0] bufB_rdata,
    input              bufB_rready
);

    localparam S_IDLE = 2'd0;
    localparam S_WAIT = 2'd1;

    reg [1:0] state;
    reg sel_latched;

    wire [31:0] byte_addr = {12'd0, line_idx, 4'b0000};

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;
            valid <= 1'b0;
            line_data <= 128'd0;
            bufA_read <= 1'b0;
            bufB_read <= 1'b0;
            bufA_raddr <= 32'd0;
            bufB_raddr <= 32'd0;
            sel_latched <= 1'b0;
        end
        else begin
            valid <= 1'b0;
            bufA_read <= 1'b0;
            bufB_read <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (req) begin
                        sel_latched <= buf_sel;
                        if (buf_sel == 1'b0) begin
                            bufA_raddr <= byte_addr;
                            bufA_read <= 1'b1;
                        end
                        else begin
                            bufB_raddr <= byte_addr;
                            bufB_read <= 1'b1;
                        end
                        state <= S_WAIT;
                    end
                end

                S_WAIT: begin
                    if (sel_latched == 1'b0) begin
                        if (bufA_rready) begin
                            line_data <= bufA_rdata;
                            valid <= 1'b1;
                            state <= S_IDLE;
                        end
                    end
                    else begin
                        if (bufB_rready) begin
                            line_data <= bufB_rdata;
                            valid <= 1'b1;
                            state <= S_IDLE;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
