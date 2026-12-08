
// ========================================================================
// Updated dataflow
//
// Conv2 -> Requant -> ReLU -> shared_output_packer
//                     |-> GAP (stream)
//                     |-> LAST (stream)
//
// GAP/LAST outputs are written to Buffer B for FC1.
// The full Conv2 feature map is no longer written to BRAM.
// ========================================================================

`timescale 1ns/1ps

// ============================================================================
// Full fixed-shape accelerator with a pipelined 48-lane shared MAC:
//   Input 100x12
//   -> Conv1 98x16
//   -> MaxPool1D 49x16
//   -> Conv2 47x32
//   -> streaming GAP32 + LAST32 -> CONCAT64
//   -> FC1 64->32 + ReLU
//   -> FC2 32->10 signed linear int8
//
// External memory/control interface is unchanged from the Z7-10 fit design.
// ARM/AXI uses BRAM Port A through 32-bit AXI BRAM controllers; the
// accelerator uses native 128-bit Port B through the adapters.
// ============================================================================
module accelerator_conv12_top_mac48_pipeline (
    input clk,
    input rst,
    input start,

    output          param_read,
    output [31:0]   param_addr,
    input  [1023:0] param_rdata,
    input           param_rready,

    output          bufA_read,
    output [31:0]   bufA_raddr,
    input  [127:0]  bufA_rdata,
    input           bufA_rready,
    output          bufA_write,
    output [31:0]   bufA_waddr,
    output [127:0]  bufA_wdata,
    output [3:0]    bufA_wstrb,
    input           bufA_wready,

    output          bufB_read,
    output [31:0]   bufB_raddr,
    input  [127:0]  bufB_rdata,
    input           bufB_rready,
    output          bufB_write,
    output [31:0]   bufB_waddr,
    output [127:0]  bufB_wdata,
    output [3:0]    bufB_wstrb,
    input           bufB_wready,

    output done,
    output [7:0] debug_state
);
    localparam [1:0] MODE_C1  = 2'd0;
    localparam [1:0] MODE_C2  = 2'd1;
    localparam [1:0] MODE_FC1 = 2'd2;
    localparam [1:0] MODE_FC2 = 2'd3;

    // ------------------------------------------------------------------------
    // Feature BRAM request/ready adapters.
    // ------------------------------------------------------------------------
    wire feature_read_req;
    wire feature_read_buf_sel;
    wire [15:0] feature_read_line_idx;
    wire feature_read_valid;
    wire [127:0] feature_read_line_data;

    wire feature_write_req;
    wire feature_write_buf_sel;
    wire [15:0] feature_write_line_idx;
    wire [127:0] feature_write_line_data;
    wire feature_write_done;

    feature_reader_128 u_feature_reader (
        .clk(clk), .rst(rst),
        .req(feature_read_req),
        .buf_sel(feature_read_buf_sel),
        .line_idx(feature_read_line_idx),
        .valid(feature_read_valid),
        .line_data(feature_read_line_data),
        .bufA_read(bufA_read), .bufA_raddr(bufA_raddr),
        .bufA_rdata(bufA_rdata), .bufA_rready(bufA_rready),
        .bufB_read(bufB_read), .bufB_raddr(bufB_raddr),
        .bufB_rdata(bufB_rdata), .bufB_rready(bufB_rready)
    );

    feature_writer_128 u_feature_writer (
        .clk(clk), .rst(rst),
        .req(feature_write_req),
        .buf_sel(feature_write_buf_sel),
        .line_idx(feature_write_line_idx),
        .line_data(feature_write_line_data),
        .done(feature_write_done),
        .bufA_write(bufA_write), .bufA_waddr(bufA_waddr),
        .bufA_wdata(bufA_wdata), .bufA_wstrb(bufA_wstrb),
        .bufA_wready(bufA_wready),
        .bufB_write(bufB_write), .bufB_waddr(bufB_waddr),
        .bufB_wdata(bufB_wdata), .bufB_wstrb(bufB_wstrb),
        .bufB_wready(bufB_wready)
    );

    // ------------------------------------------------------------------------
    // Controller mode and shared Conv window.
    // ------------------------------------------------------------------------
    wire [1:0] op_mode;
    wire mode_c1  = (op_mode == MODE_C1);
    wire mode_c2  = (op_mode == MODE_C2);
    wire mode_fc2 = (op_mode == MODE_FC2);

    wire window_clear;
    wire window_advance;
    wire [127:0] window_sample_in;
    wire [383:0] window_3x16;

    assign window_sample_in = mode_c2
                            ? feature_read_line_data
                            : {32'd0, feature_read_line_data[95:0]};

    conv1d_window_buffer #(.K(3), .CH(16), .DW(8)) u_shared_window (
        .clk(clk), .rst(rst), .clear(window_clear),
        .advance(window_advance),
        .sample_in(window_sample_in),
        .window_out(window_3x16)
    );

    // ------------------------------------------------------------------------
    // FC vector buffer: Python order GAP[ch], LAST[ch], interleaved.
    // ------------------------------------------------------------------------
    wire fc_vector_clear;
    wire fc_vector_load;
    wire [2:0] fc_vector_line_sel;
    wire [511:0] fc_vector_data;

    fc_vector_buffer_64 u_fc_vector_buffer (
        .clk(clk), .rst(rst), .clear(fc_vector_clear),
        .mode_fc2(mode_fc2),
        .load_valid(fc_vector_load),
        .load_line_sel(fc_vector_line_sel),
        .load_data(feature_read_line_data),
        .vector_data(fc_vector_data)
    );

    // ------------------------------------------------------------------------
    // Parameter record decode. Record layout remains unchanged.
    // ------------------------------------------------------------------------
    wire [287:0] c1_weight0 = param_rdata[287:0];
    wire [287:0] c1_weight1 = param_rdata[575:288];
    wire signed [31:0] c1_bias0 = param_rdata[607:576];
    wire signed [31:0] c1_bias1 = param_rdata[639:608];
    wire signed [31:0] c1_scale0 = param_rdata[671:640];
    wire signed [31:0] c1_scale1 = param_rdata[703:672];
    wire [5:0] c1_shift0 = param_rdata[709:704];
    wire [5:0] c1_shift1 = param_rdata[715:710];

    wire [383:0] c2_weight = param_rdata[383:0];
    wire signed [31:0] c2_bias = param_rdata[415:384];
    wire signed [31:0] c2_scale = param_rdata[447:416];
    wire [5:0] c2_shift = param_rdata[453:448];

    // FC1 uses 64 int8 weights from the low 64 bytes of each record.
    // FC2 uses only the low 32 bytes; upper bytes are ignored.
    wire [511:0] fc_weight = param_rdata[511:0];
    wire signed [31:0] fc_bias = param_rdata[607:576];
    wire signed [31:0] fc_scale = param_rdata[639:608];
    wire [5:0] fc_shift = param_rdata[645:640];

    // ------------------------------------------------------------------------
    // Pipelined MAC48.
    // ------------------------------------------------------------------------
    wire mac_in_valid;
    wire mac_c1_filter_sel;
    wire mac_fc_pass;
    wire mac_out_valid;
    wire [1:0] mac_out_mode;
    wire mac_out_c1_filter_sel;
    wire mac_out_fc_pass;
    wire signed [31:0] mac_acc_out;

    shared_mac_array_48_pipeline u_shared_mac48 (
        .clk(clk),
        .rst(rst),
        .in_valid(mac_in_valid),
        .op_mode(op_mode),
        .c1_filter_sel(mac_c1_filter_sel),
        .fc_pass(mac_fc_pass),
        .window_3x16(window_3x16),
        .c1_weight0(c1_weight0),
        .c1_weight1(c1_weight1),
        .c1_bias0(c1_bias0),
        .c1_bias1(c1_bias1),
        .c2_weight(c2_weight),
        .c2_bias(c2_bias),
        .fc_vector(fc_vector_data),
        .fc_weight(fc_weight),
        .fc_bias(fc_bias),
        .out_valid(mac_out_valid),
        .out_mode(mac_out_mode),
        .out_c1_filter_sel(mac_out_c1_filter_sel),
        .out_fc_pass(mac_out_fc_pass),
        .acc_out(mac_acc_out)
    );

    // ------------------------------------------------------------------------
    // Requant parameters selected using registered MAC metadata.
    // PARAM data remains stable until the controller requests the next record.
    // ------------------------------------------------------------------------
    reg signed [31:0] rq_scale_mult;
    reg [5:0] rq_scale_shift;
    reg rq_linear_signed;

    always @(*) begin
        rq_scale_mult = fc_scale;
        rq_scale_shift = fc_shift;
        rq_linear_signed = (mac_out_mode == MODE_FC2);

        case (mac_out_mode)
            MODE_C1: begin
                if (mac_out_c1_filter_sel) begin
                    rq_scale_mult = c1_scale1;
                    rq_scale_shift = c1_shift1;
                end else begin
                    rq_scale_mult = c1_scale0;
                    rq_scale_shift = c1_shift0;
                end
                rq_linear_signed = 1'b0;
            end
            MODE_C2: begin
                rq_scale_mult = c2_scale;
                rq_scale_shift = c2_shift;
                rq_linear_signed = 1'b0;
            end
            MODE_FC1: begin
                rq_scale_mult = fc_scale;
                rq_scale_shift = fc_shift;
                rq_linear_signed = 1'b0;
            end
            default: begin
                rq_scale_mult = fc_scale;
                rq_scale_shift = fc_shift;
                rq_linear_signed = 1'b1;
            end
        endcase
    end

    wire rq_out_valid;
    wire [7:0] rq_y;
    wire [1:0] rq_out_mode;
    wire rq_out_c1_filter_sel;

    // FC1 reuses MAC48 in two passes: 48 lanes, then 16 lanes.
    // Pass 0 is held; pass 1 is added before the single requant/ReLU.
    reg signed [31:0] fc1_partial_hold;
    reg mac_fc1_partial_done;
    always @(posedge clk) begin
        if (rst) begin
            fc1_partial_hold <= 32'sd0;
            mac_fc1_partial_done <= 1'b0;
        end else begin
            mac_fc1_partial_done <= 1'b0;
            if (mac_out_valid && (mac_out_mode == MODE_FC1) &&
                !mac_out_fc_pass) begin
                fc1_partial_hold <= mac_acc_out;
                mac_fc1_partial_done <= 1'b1;
            end
        end
    end

    wire rq_mac_valid = mac_out_valid &&
                        !((mac_out_mode == MODE_FC1) && !mac_out_fc_pass);
    wire signed [31:0] rq_mac_acc =
        ((mac_out_mode == MODE_FC1) && mac_out_fc_pass)
        ? (fc1_partial_hold + mac_acc_out)
        : mac_acc_out;

    shared_requant_s8_pipeline u_shared_requant_pipeline (
        .clk(clk),
        .rst(rst),
        .in_valid(rq_mac_valid),
        .acc(rq_mac_acc),
        .scale_mult(rq_scale_mult),
        .scale_shift(rq_scale_shift),
        .linear_signed(rq_linear_signed),
        .in_mode(mac_out_mode),
        .in_c1_filter_sel(mac_out_c1_filter_sel),
        .out_valid(rq_out_valid),
        .y(rq_y),
        .out_mode(rq_out_mode),
        .out_c1_filter_sel(rq_out_c1_filter_sel)
    );

    // First Conv1 output of a pair is saved. Second output commits the pair.
    reg [7:0] c1_q0_hold;
    always @(posedge clk) begin
        if (rst)
            c1_q0_hold <= 8'd0;
        else if (rq_out_valid && (rq_out_mode == MODE_C1) &&
                 !rq_out_c1_filter_sel)
            c1_q0_hold <= rq_y;
    end

    wire c1_pack_valid = rq_out_valid &&
                         (rq_out_mode == MODE_C1) &&
                         rq_out_c1_filter_sel;
    wire c2_pack_valid = rq_out_valid && (rq_out_mode == MODE_C2);
    wire fc_pack_valid = rq_out_valid &&
                         ((rq_out_mode == MODE_FC1) ||
                          (rq_out_mode == MODE_FC2));

    // ------------------------------------------------------------------------
    // Conv output packing, MaxPool and GAP.
    // ------------------------------------------------------------------------
    wire packer_clear;
    wire [2:0] c1_pair_sel;
    wire [5:0] c2_filter_sel;
    wire packed_line_valid;
    wire packed_line_half;
    wire [127:0] packed_line_data;

    shared_output_packer u_shared_packer (
        .clk(clk), .rst(rst), .clear(packer_clear),
        .mode_conv2(mode_c2),
        .c1_valid(c1_pack_valid),
        .c1_pair_sel(c1_pair_sel),
        .c1_q0(c1_q0_hold),
        .c1_q1(rq_y),
        .c2_valid(c2_pack_valid),
        .c2_filter_sel(c2_filter_sel),
        .c2_q(rq_y),
        .line_valid(packed_line_valid),
        .line_half(packed_line_half),
        .line_data(packed_line_data)
    );

    wire pool_clear;
    wire pool_out_valid;
    wire [127:0] pool_out_data;

    maxpool1d_2x2_u8 #(.CH(16), .DW(8)) u_maxpool1d (
        .clk(clk), .rst(rst), .clear(pool_clear),
        .in_valid(mode_c1 && packed_line_valid),
        .in_data(packed_line_data),
        .out_valid(pool_out_valid),
        .out_data(pool_out_data)
    );

    wire post_line_valid = mode_c1 ? pool_out_valid : packed_line_valid;
    wire post_line_half = mode_c1 ? 1'b0 : packed_line_half;
    wire [127:0] post_line_data = mode_c1 ? pool_out_data
                                         : packed_line_data;

    wire gap_clear;
    wire gap_start_output;
    wire gap_out_valid;
    wire gap_out_half;
    wire [127:0] gap_out_data;
    wire gap_done_unused;

    // Conv2 packed output fans out directly to GAP and LAST.
    // The full Conv2 feature map is not required in feature BRAM.
    gap1d_u8_32_pipeline #(.POSITIONS(47)) u_gap1d (
        .clk(clk), .rst(rst), .clear(gap_clear),
        .in_valid(mode_c2 && packed_line_valid),
        .in_half(packed_line_half),
        .in_data(packed_line_data),
        .start_output(gap_start_output),
        .out_valid(gap_out_valid),
        .out_half(gap_out_half),
        .out_data(gap_out_data),
        .done(gap_done_unused)
    );

    wire last_clear;
    wire last_start_output;
    wire last_out_valid;
    wire last_out_half;
    wire [127:0] last_out_data;
    wire last_done_unused;

    last1d_u8_32_stream u_last1d (
        .clk(clk), .rst(rst), .clear(last_clear),
        .in_valid(mode_c2 && packed_line_valid),
        .in_half(packed_line_half),
        .in_data(packed_line_data),
        .start_output(last_start_output),
        .out_valid(last_out_valid),
        .out_half(last_out_half),
        .out_data(last_out_data),
        .done(last_done_unused)
    );

    // ------------------------------------------------------------------------
    // FC output packer.
    // ------------------------------------------------------------------------
    wire fc_packer_clear;
    wire [5:0] fc_neuron_sel;
    wire fc_line_valid;
    wire fc_line_half;
    wire [127:0] fc_line_data;

    fc_output_packer u_fc_output_packer (
        .clk(clk), .rst(rst), .clear(fc_packer_clear),
        .mode_fc2(mode_fc2),
        .in_valid(fc_pack_valid),
        .out_index(fc_neuron_sel),
        .in_value(rq_y),
        .line_valid(fc_line_valid),
        .line_half(fc_line_half),
        .line_data(fc_line_data)
    );

    // ------------------------------------------------------------------------
    // Controller.
    // ------------------------------------------------------------------------
    conv12_controller_mac48_pipeline u_controller (
        .clk(clk), .rst(rst), .start(start),
        .param_read(param_read), .param_addr(param_addr),
        .param_rready(param_rready),

        .feature_read_req(feature_read_req),
        .feature_read_buf_sel(feature_read_buf_sel),
        .feature_read_line_idx(feature_read_line_idx),
        .feature_read_valid(feature_read_valid),

        .feature_write_req(feature_write_req),
        .feature_write_buf_sel(feature_write_buf_sel),
        .feature_write_line_idx(feature_write_line_idx),
        .feature_write_line_data(feature_write_line_data),
        .feature_write_done(feature_write_done),

        .window_clear(window_clear),
        .window_advance(window_advance),
        .packer_clear(packer_clear),
        .pool_clear(pool_clear),
        .gap_clear(gap_clear),
        .gap_start_output(gap_start_output),
        .last_clear(last_clear),
        .last_start_output(last_start_output),

        .fc_vector_clear(fc_vector_clear),
        .fc_vector_load(fc_vector_load),
        .fc_vector_line_sel(fc_vector_line_sel),
        .fc_packer_clear(fc_packer_clear),

        .op_mode(op_mode),
        .c1_pair_sel(c1_pair_sel),
        .c2_filter_sel(c2_filter_sel),
        .fc_neuron_sel(fc_neuron_sel),

        .mac_in_valid(mac_in_valid),
        .mac_c1_filter_sel(mac_c1_filter_sel),
        .mac_fc_pass(mac_fc_pass),
        .mac_fc1_partial_done(mac_fc1_partial_done),
        .rq_out_valid(rq_out_valid),

        .packed_line_valid(packed_line_valid),
        .post_line_valid(post_line_valid),
        .post_line_half(post_line_half),
        .post_line_data(post_line_data),

        .gap_out_valid(gap_out_valid),
        .gap_out_half(gap_out_half),
        .gap_out_data(gap_out_data),

        .last_out_valid(last_out_valid),
        .last_out_half(last_out_half),
        .last_out_data(last_out_data),

        .fc_line_valid(fc_line_valid),
        .fc_line_half(fc_line_half),
        .fc_line_data(fc_line_data),

        .done(done),
        .debug_state(debug_state)
    );

endmodule
