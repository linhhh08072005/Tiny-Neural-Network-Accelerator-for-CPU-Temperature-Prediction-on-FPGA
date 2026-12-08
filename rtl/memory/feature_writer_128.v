`timescale 1ns/1ps

// ============================================================
// Feature writer for ping-pong buffers A/B.
// It writes one 128-bit line to selected buffer.
// buf_sel: 0 => Buffer A, 1 => Buffer B
// line_idx is converted to byte address line_idx * 16.
// ============================================================
module feature_writer_128 (
    input clk,
    input rst,

    input        req,
    input        buf_sel,
    input  [15:0] line_idx,
    input  [127:0] line_data,

    output reg done,

    output reg        bufA_write,
    output reg [31:0] bufA_waddr,
    output reg [127:0] bufA_wdata,
    output reg [3:0]  bufA_wstrb,
    input             bufA_wready,

    output reg        bufB_write,
    output reg [31:0] bufB_waddr,
    output reg [127:0] bufB_wdata,
    output reg [3:0]  bufB_wstrb,
    input             bufB_wready
);

    localparam S_IDLE = 2'd0;
    localparam S_WAIT = 2'd1;

    reg [1:0] state;
    reg sel_latched;

    wire [31:0] byte_addr = {12'd0, line_idx, 4'b0000};

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;
            done <= 1'b0;
            bufA_write <= 1'b0;
            bufB_write <= 1'b0;
            bufA_waddr <= 32'd0;
            bufB_waddr <= 32'd0;
            bufA_wdata <= 128'd0;
            bufB_wdata <= 128'd0;
            bufA_wstrb <= 4'b1111;
            bufB_wstrb <= 4'b1111;
            sel_latched <= 1'b0;
        end
        else begin
            done <= 1'b0;
            bufA_write <= 1'b0;
            bufB_write <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (req) begin
                        sel_latched <= buf_sel;
                        if (buf_sel == 1'b0) begin
                            bufA_waddr <= byte_addr;
                            bufA_wdata <= line_data;
                            bufA_wstrb <= 4'b1111;
                            bufA_write <= 1'b1;
                        end
                        else begin
                            bufB_waddr <= byte_addr;
                            bufB_wdata <= line_data;
                            bufB_wstrb <= 4'b1111;
                            bufB_write <= 1'b1;
                        end
                        state <= S_WAIT;
                    end
                end

                S_WAIT: begin
                    if (sel_latched == 1'b0) begin
                        if (bufA_wready) begin
                            done <= 1'b1;
                            state <= S_IDLE;
                        end
                    end
                    else begin
                        if (bufB_wready) begin
                            done <= 1'b1;
                            state <= S_IDLE;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
