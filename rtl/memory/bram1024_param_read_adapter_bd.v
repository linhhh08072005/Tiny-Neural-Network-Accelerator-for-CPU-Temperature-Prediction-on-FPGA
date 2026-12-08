`timescale 1ns/1ps
module bram1024_param_read_adapter_bd #(parameter integer READ_WAIT_CYCLES = 0)(
 input wire clk,input wire rst,input wire acc_read,input wire [31:0] acc_addr,
 output reg [1023:0] acc_rdata,output reg acc_rready,output reg bram_en,
 output reg [31:0] bram_addr,input wire [127:0] bram_dout);
 localparam S_IDLE=2'd0,S_WAIT=2'd1,S_CAPTURE=2'd2;
 reg [1:0] state; reg [3:0] wait_count; reg [2:0] beat_idx; reg [31:0] base_byte_addr;
 always @(posedge clk) begin
  if(rst) begin state<=S_IDLE;wait_count<=0;beat_idx<=0;base_byte_addr<=0;acc_rdata<=0;acc_rready<=0;bram_en<=0;bram_addr<=0; end
  else begin acc_rready<=0;bram_en<=0;
   case(state)
    S_IDLE: if(acc_read) begin base_byte_addr<=acc_addr;beat_idx<=0;acc_rdata<=0;bram_en<=1;bram_addr<=acc_addr;wait_count<=READ_WAIT_CYCLES[3:0];state<=S_WAIT;end
    S_WAIT: if(wait_count!=0) wait_count<=wait_count-1'b1; else state<=S_CAPTURE;
    S_CAPTURE: begin acc_rdata[beat_idx*128 +: 128]<=bram_dout;
      if(beat_idx==3'd7) begin acc_rready<=1;state<=S_IDLE;end
      else begin beat_idx<=beat_idx+1'b1;bram_en<=1;bram_addr<=base_byte_addr+((beat_idx+1'b1)<<4);wait_count<=READ_WAIT_CYCLES[3:0];state<=S_WAIT;end
    end
    default: state<=S_IDLE;
   endcase
  end
 end
endmodule
