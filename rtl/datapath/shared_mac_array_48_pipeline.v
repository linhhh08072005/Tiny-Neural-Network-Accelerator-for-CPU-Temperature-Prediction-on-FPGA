`timescale 1ns/1ps

// ============================================================================
// 48-lane pipelined signed int8 MAC array
//
// Supported modes:
//   0: Conv1, one 3x12 filter per request (36 lanes used)
//   1: Conv2, one 3x16 filter per request (48 lanes used)
//   2: FC1, current model uses 32 lanes
//   3: FC2, current model uses 32 lanes
//
// Conv1 note:
//   One parameter record contains a pair of filters. The controller launches
//   the block twice, with c1_filter_sel=0 then c1_filter_sel=1.
//
// Pipeline:
//   S0: register selected activations, weights, bias and metadata
//   S1: 48 signed 8x8 multiplications
//   S2: 48 -> 24 sums
//   S3: 24 -> 12 sums
//   S4: 12 -> 6 sums
//   S5: 6  -> 3 sums
//   S6: two parallel additions
//   S7: final addition
//
// Latency: 8 clocks from in_valid to out_valid.
// Datapath registers intentionally have no reset or clock enable. Only valid
// bits are reset. This keeps reset fanout and control-set count low.
// ============================================================================
module shared_mac_array_48_pipeline (
    input  wire                 clk,
    input  wire                 rst,

    input  wire                 in_valid,
    input  wire [1:0]           op_mode,
    input  wire                 c1_filter_sel,
    input  wire                 fc_pass,

    input  wire [383:0]         window_3x16,

    input  wire [287:0]         c1_weight0,
    input  wire [287:0]         c1_weight1,
    input  wire signed [31:0]   c1_bias0,
    input  wire signed [31:0]   c1_bias1,

    input  wire [383:0]         c2_weight,
    input  wire signed [31:0]   c2_bias,

    input  wire [511:0]         fc_vector,
    input  wire [511:0]         fc_weight,
    input  wire signed [31:0]   fc_bias,

    output wire                 out_valid,
    output wire [1:0]           out_mode,
    output wire                 out_c1_filter_sel,
    output wire                 out_fc_pass,
    output wire signed [31:0]   acc_out
);
    localparam [1:0] MODE_C1  = 2'd0;
    localparam [1:0] MODE_C2  = 2'd1;
    localparam [1:0] MODE_FC1 = 2'd2;
    localparam [1:0] MODE_FC2 = 2'd3;

    wire signed [7:0] selected_act    [0:47];
    wire signed [7:0] selected_weight [0:47];
    wire signed [31:0] selected_bias;
    wire [383:0] fc_vector_pass =
        fc_pass ? {256'd0, fc_vector[511:384]} : fc_vector[383:0];
    wire [383:0] fc_weight_pass =
        fc_pass ? {256'd0, fc_weight[511:384]} : fc_weight[383:0];

    genvar g;
    generate
        for (g = 0; g < 48; g = g + 1) begin : GEN_INPUT_SELECT
            if (g < 36) begin : GEN_C1_LANE
                localparam integer C1_TAP = g / 12;
                localparam integer C1_CH  = g % 12;

                wire signed [7:0] c1_act;
                wire signed [7:0] c1_w;

                assign c1_act = $signed(
                    window_3x16[((C1_TAP*16 + C1_CH)*8) +: 8]
                );
                assign c1_w = c1_filter_sel
                              ? $signed(c1_weight1[g*8 +: 8])
                              : $signed(c1_weight0[g*8 +: 8]);

                assign selected_act[g] =
                    (op_mode == MODE_C1) ? c1_act :
                    (op_mode == MODE_C2) ? $signed(window_3x16[g*8 +: 8]) :
                    ((op_mode == MODE_FC1) || (op_mode == MODE_FC2))
                                           ? $signed(fc_vector_pass[g*8 +: 8]) :
                                             8'sd0;

                assign selected_weight[g] =
                    (op_mode == MODE_C1) ? c1_w :
                    (op_mode == MODE_C2) ? $signed(c2_weight[g*8 +: 8]) :
                    ((op_mode == MODE_FC1) || (op_mode == MODE_FC2))
                                           ? $signed(fc_weight_pass[g*8 +: 8]) :
                                             8'sd0;
            end else begin : GEN_NON_C1_LANE
                assign selected_act[g] =
                    (op_mode == MODE_C2) ? $signed(window_3x16[g*8 +: 8]) :
                    ((op_mode == MODE_FC1) || (op_mode == MODE_FC2))
                                           ? $signed(fc_vector_pass[g*8 +: 8]) :
                                             8'sd0;

                assign selected_weight[g] =
                    (op_mode == MODE_C2) ? $signed(c2_weight[g*8 +: 8]) :
                    ((op_mode == MODE_FC1) || (op_mode == MODE_FC2))
                                           ? $signed(fc_weight_pass[g*8 +: 8]) :
                                             8'sd0;
            end
        end
    endgenerate

    assign selected_bias =
        (op_mode == MODE_C1) ? (c1_filter_sel ? c1_bias1 : c1_bias0) :
        (op_mode == MODE_C2) ? c2_bias :
        (op_mode == MODE_FC1) ? (fc_pass ? fc_bias : 32'sd0) :
                               fc_bias;

    reg signed [7:0] act_s0    [0:47];
    reg signed [7:0] weight_s0 [0:47];
    reg signed [31:0] bias_s0;
    reg [1:0] mode_s0;
    reg c1_sel_s0;
    reg fc_pass_s0;

    (* use_dsp = "yes" *) reg signed [15:0] product_s1 [0:47];
    reg signed [31:0] bias_s1;
    reg [1:0] mode_s1;
    reg c1_sel_s1;
    reg fc_pass_s1;

    reg signed [31:0] sum_s2 [0:23];
    reg signed [31:0] bias_s2;
    reg [1:0] mode_s2;
    reg c1_sel_s2;
    reg fc_pass_s2;

    reg signed [31:0] sum_s3 [0:11];
    reg signed [31:0] bias_s3;
    reg [1:0] mode_s3;
    reg c1_sel_s3;
    reg fc_pass_s3;

    reg signed [31:0] sum_s4 [0:5];
    reg signed [31:0] bias_s4;
    reg [1:0] mode_s4;
    reg c1_sel_s4;
    reg fc_pass_s4;

    reg signed [31:0] sum_s5 [0:2];
    reg signed [31:0] bias_s5;
    reg [1:0] mode_s5;
    reg c1_sel_s5;
    reg fc_pass_s5;

    reg signed [31:0] sum_ab_s6;
    reg signed [31:0] sum_c_bias_s6;
    reg [1:0] mode_s6;
    reg c1_sel_s6;
    reg fc_pass_s6;

    reg signed [31:0] acc_s7;
    reg [1:0] mode_s7;
    reg c1_sel_s7;
    reg fc_pass_s7;

    reg valid_s0;
    reg valid_s1;
    reg valid_s2;
    reg valid_s3;
    reg valid_s4;
    reg valid_s5;
    reg valid_s6;
    reg valid_s7;

    integer i;

    always @(posedge clk) begin
        // S0: input register bank.
        for (i = 0; i < 48; i = i + 1) begin
            act_s0[i]    <= selected_act[i];
            weight_s0[i] <= selected_weight[i];
        end
        bias_s0   <= selected_bias;
        mode_s0   <= op_mode;
        c1_sel_s0 <= c1_filter_sel;
        fc_pass_s0 <= fc_pass;

        // S1: multiplier output registers.
        for (i = 0; i < 48; i = i + 1)
            product_s1[i] <= act_s0[i] * weight_s0[i];
        bias_s1   <= bias_s0;
        mode_s1   <= mode_s0;
        c1_sel_s1 <= c1_sel_s0;
        fc_pass_s1 <= fc_pass_s0;

        // S2: 48 -> 24.
        for (i = 0; i < 24; i = i + 1) begin
            sum_s2[i] <= {{16{product_s1[2*i][15]}}, product_s1[2*i]} +
                         {{16{product_s1[2*i+1][15]}}, product_s1[2*i+1]};
        end
        bias_s2   <= bias_s1;
        mode_s2   <= mode_s1;
        c1_sel_s2 <= c1_sel_s1;
        fc_pass_s2 <= fc_pass_s1;

        // S3: 24 -> 12.
        for (i = 0; i < 12; i = i + 1)
            sum_s3[i] <= sum_s2[2*i] + sum_s2[2*i+1];
        bias_s3   <= bias_s2;
        mode_s3   <= mode_s2;
        c1_sel_s3 <= c1_sel_s2;
        fc_pass_s3 <= fc_pass_s2;

        // S4: 12 -> 6.
        for (i = 0; i < 6; i = i + 1)
            sum_s4[i] <= sum_s3[2*i] + sum_s3[2*i+1];
        bias_s4   <= bias_s3;
        mode_s4   <= mode_s3;
        c1_sel_s4 <= c1_sel_s3;
        fc_pass_s4 <= fc_pass_s3;

        // S5: 6 -> 3.
        for (i = 0; i < 3; i = i + 1)
            sum_s5[i] <= sum_s4[2*i] + sum_s4[2*i+1];
        bias_s5   <= bias_s4;
        mode_s5   <= mode_s4;
        c1_sel_s5 <= c1_sel_s4;
        fc_pass_s5 <= fc_pass_s4;

        // S6: two additions in parallel.
        sum_ab_s6     <= sum_s5[0] + sum_s5[1];
        sum_c_bias_s6 <= sum_s5[2] + bias_s5;
        mode_s6       <= mode_s5;
        c1_sel_s6     <= c1_sel_s5;
        fc_pass_s6     <= fc_pass_s5;

        // S7: final accumulator.
        acc_s7    <= sum_ab_s6 + sum_c_bias_s6;
        mode_s7   <= mode_s6;
        c1_sel_s7 <= c1_sel_s6;
        fc_pass_s7 <= fc_pass_s6;
    end

    always @(posedge clk) begin
        if (rst) begin
            valid_s0 <= 1'b0;
            valid_s1 <= 1'b0;
            valid_s2 <= 1'b0;
            valid_s3 <= 1'b0;
            valid_s4 <= 1'b0;
            valid_s5 <= 1'b0;
            valid_s6 <= 1'b0;
            valid_s7 <= 1'b0;
        end else begin
            valid_s0 <= in_valid;
            valid_s1 <= valid_s0;
            valid_s2 <= valid_s1;
            valid_s3 <= valid_s2;
            valid_s4 <= valid_s3;
            valid_s5 <= valid_s4;
            valid_s6 <= valid_s5;
            valid_s7 <= valid_s6;
        end
    end

    assign out_valid         = valid_s7;
    assign out_mode          = mode_s7;
    assign out_c1_filter_sel = c1_sel_s7;
    assign out_fc_pass       = fc_pass_s7;
    assign acc_out           = acc_s7;

endmodule
