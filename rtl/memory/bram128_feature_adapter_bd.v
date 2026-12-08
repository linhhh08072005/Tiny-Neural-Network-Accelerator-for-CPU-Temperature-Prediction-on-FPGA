`timescale 1ns/1ps
module bram128_feature_adapter_bd #(parameter integer READ_WAIT_CYCLES = 1)(
 input wire clk,input wire rst,input wire acc_read,input wire [31:0] acc_raddr,
 output reg [127:0] acc_rdata,output reg acc_rready,input wire acc_write,
 input wire [31:0] acc_waddr,input wire [127:0] acc_wdata,input wire [3:0] acc_wstrb,
 output reg acc_wready,output reg bram_en,output reg [15:0] bram_we,
 output reg [31:0] bram_addr,output reg [127:0] bram_din,input wire [127:0] bram_dout);
 localparam S_IDLE=3'd0,S_READ_WAIT=3'd1,S_READ_CAP=3'd2,S_WRITE_ACK=3'd3;
 reg [2:0] state; reg [3:0] wait_count;
 function [15:0] expand_wstrb; input [3:0] s; begin expand_wstrb={{4{s[3]}},{4{s[2]}},{4{s[1]}},{4{s[0]}}}; end endfunction
 always @(posedge clk) begin
  if(rst) begin state<=S_IDLE;wait_count<=0;acc_rdata<=0;acc_rready<=0;acc_wready<=0;bram_en<=0;bram_we<=0;bram_addr<=0;bram_din<=0; end
  else begin acc_rready<=0;acc_wready<=0;bram_en<=0;bram_we<=0;
   case(state)
    S_IDLE: if(acc_write) begin bram_en<=1;bram_we<=expand_wstrb(acc_wstrb);bram_addr<=acc_waddr;bram_din<=acc_wdata;state<=S_WRITE_ACK;end
            else if(acc_read) begin bram_en<=1;bram_addr<=acc_raddr;wait_count<=READ_WAIT_CYCLES[3:0];state<=S_READ_WAIT;end
    S_READ_WAIT: if(wait_count!=0) wait_count<=wait_count-1'b1; else state<=S_READ_CAP;
    S_READ_CAP: begin acc_rdata<=bram_dout;acc_rready<=1;state<=S_IDLE;end
    S_WRITE_ACK: begin acc_wready<=1;state<=S_IDLE;end
    default: state<=S_IDLE;
   endcase
  end
 end
endmodule
