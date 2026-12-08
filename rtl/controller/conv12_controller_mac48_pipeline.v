`timescale 1ns/1ps

// ============================================================================
// Fixed-shape controller for the fully pipelined MAC48 accelerator:
//   Input 100x12
//   -> Conv1 98x16
//   -> MaxPool 49x16
//   -> Conv2 47x32
//   -> streaming GAP32 + LAST32 -> CONCAT64
//   -> FC1 64->32 + ReLU
//   -> FC2 32->10 signed linear
//
// The controller launches one MAC request and waits for rq_out_valid, which is
// the result after both the MAC48 and requant pipelines. Conv1 launches two
// requests for each parameter record: filter 0 then filter 1.
// ============================================================================
module conv12_controller_mac48_pipeline #(
    parameter C1_PARAM_BASE  = 32'h0000_0000,
    parameter C2_PARAM_BASE  = 32'h0000_0400,
    parameter FC1_PARAM_BASE = 32'h0000_1400,
    parameter FC2_PARAM_BASE = 32'h0000_2400,
    parameter PARAM_STRIDE   = 32'd128
)(
    input clk,
    input rst,
    input start,

    output reg        param_read,
    output reg [31:0] param_addr,
    input             param_rready,

    output reg        feature_read_req,
    output reg        feature_read_buf_sel,
    output reg [15:0] feature_read_line_idx,
    input             feature_read_valid,

    output reg         feature_write_req,
    output reg         feature_write_buf_sel,
    output reg [15:0]  feature_write_line_idx,
    output reg [127:0] feature_write_line_data,
    input              feature_write_done,

    output reg window_clear,
    output reg window_advance,
    output reg packer_clear,
    output reg pool_clear,
    output reg gap_clear,
    output reg gap_start_output,
    output reg last_clear,
    output reg last_start_output,

    output reg       fc_vector_clear,
    output reg       fc_vector_load,
    output reg [2:0] fc_vector_line_sel,
    output reg       fc_packer_clear,

    output reg [1:0] op_mode,
    output reg [2:0] c1_pair_sel,
    output reg [5:0] c2_filter_sel,
    output reg [5:0] fc_neuron_sel,

    output reg       mac_in_valid,
    output reg       mac_c1_filter_sel,
    output reg       mac_fc_pass,
    input            mac_fc1_partial_done,
    input            rq_out_valid,

    input             packed_line_valid,
    input             post_line_valid,
    input             post_line_half,
    input [127:0]     post_line_data,

    input             gap_out_valid,
    input             gap_out_half,
    input [127:0]     gap_out_data,

    input             last_out_valid,
    input             last_out_half,
    input [127:0]     last_out_data,

    input             fc_line_valid,
    input             fc_line_half,
    input [127:0]     fc_line_data,

    output reg done,
    output reg [7:0] debug_state
);
    localparam [1:0] MODE_C1  = 2'd0;
    localparam [1:0] MODE_C2  = 2'd1;
    localparam [1:0] MODE_FC1 = 2'd2;
    localparam [1:0] MODE_FC2 = 2'd3;

    localparam integer C1_OUT_LEN    = 98;
    localparam integer C2_OUT_LEN    = 47;
    localparam integer GAP_OUT_BASE  = 49;
    localparam integer LAST_OUT_BASE = 51;
    localparam integer FC1_OUT_COUNT = 32;
    localparam integer FC2_OUT_COUNT = 10;

    localparam S_IDLE             = 8'd0;

    localparam S_C1_CLEAR         = 8'd1;
    localparam S_C1_FILL_REQ      = 8'd2;
    localparam S_C1_FILL_WAIT     = 8'd3;
    localparam S_C1_PARAM_REQ     = 8'd4;
    localparam S_C1_PARAM_WAIT    = 8'd5;
    localparam S_C1_MAC0_REQ      = 8'd6;
    localparam S_C1_WAIT_RQ0      = 8'd7;
    localparam S_C1_MAC1_REQ      = 8'd8;
    localparam S_C1_WAIT_RQ1      = 8'd9;
    localparam S_C1_WAIT_PACK     = 8'd10;
    localparam S_C1_POOL_WAIT     = 8'd11;
    localparam S_C1_WRITE_REQ     = 8'd12;
    localparam S_C1_WRITE_WAIT    = 8'd13;
    localparam S_C1_ADV_REQ       = 8'd14;
    localparam S_C1_ADV_WAIT      = 8'd15;

    localparam S_C2_CLEAR         = 8'd20;
    localparam S_C2_FILL_REQ      = 8'd21;
    localparam S_C2_FILL_WAIT     = 8'd22;
    localparam S_C2_PARAM_REQ     = 8'd23;
    localparam S_C2_PARAM_WAIT    = 8'd24;
    localparam S_C2_MAC_REQ       = 8'd25;
    localparam S_C2_WAIT_RQ       = 8'd26;
    localparam S_C2_WAIT_PACK     = 8'd27;
    localparam S_C2_WRITE_REQ     = 8'd28;
    localparam S_C2_WRITE_WAIT    = 8'd29;
    localparam S_C2_ADV_REQ       = 8'd30;
    localparam S_C2_ADV_WAIT      = 8'd31;

    localparam S_GAP_START_OUT    = 8'd40;
    localparam S_GAP_WAIT_OUT     = 8'd41;
    localparam S_GAP_WRITE_REQ    = 8'd42;
    localparam S_GAP_WRITE_WAIT   = 8'd43;
    localparam S_LAST_START_OUT   = 8'd44;
    localparam S_LAST_WAIT_OUT    = 8'd45;
    localparam S_LAST_WRITE_REQ   = 8'd46;
    localparam S_LAST_WRITE_WAIT  = 8'd47;

    localparam S_FC1_CLEAR        = 8'd50;
    localparam S_FC1_LOAD_REQ     = 8'd51;
    localparam S_FC1_LOAD_WAIT    = 8'd52;
    localparam S_FC1_PARAM_REQ    = 8'd53;
    localparam S_FC1_PARAM_WAIT   = 8'd54;
    localparam S_FC1_MAC_REQ      = 8'd55;
    localparam S_FC1_WAIT_RQ      = 8'd56;
    localparam S_FC1_WAIT_PACK    = 8'd57;
    localparam S_FC1_WRITE_REQ    = 8'd58;
    localparam S_FC1_WRITE_WAIT   = 8'd59;
    localparam S_FC1_MAC1_REQ     = 8'd60;

    localparam S_FC2_CLEAR        = 8'd65;
    localparam S_FC2_LOAD_REQ     = 8'd66;
    localparam S_FC2_LOAD_WAIT    = 8'd67;
    localparam S_FC2_PARAM_REQ    = 8'd68;
    localparam S_FC2_PARAM_WAIT   = 8'd69;
    localparam S_FC2_MAC_REQ      = 8'd70;
    localparam S_FC2_WAIT_RQ      = 8'd71;
    localparam S_FC2_WAIT_PACK    = 8'd72;
    localparam S_FC2_WRITE_REQ    = 8'd73;
    localparam S_FC2_WRITE_WAIT   = 8'd74;

    localparam S_DONE             = 8'd90;

    reg [7:0] state;
    reg [7:0] loaded_samples;
    reg [7:0] t_idx;

    reg [127:0] pending_write_data;
    reg [15:0]  pending_write_line_idx;
    reg         pending_write_buf_sel;

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE;

            param_read <= 1'b0;
            param_addr <= 32'd0;

            feature_read_req <= 1'b0;
            feature_read_buf_sel <= 1'b0;
            feature_read_line_idx <= 16'd0;

            feature_write_req <= 1'b0;
            feature_write_buf_sel <= 1'b0;
            feature_write_line_idx <= 16'd0;
            feature_write_line_data <= 128'd0;

            window_clear <= 1'b0;
            window_advance <= 1'b0;
            packer_clear <= 1'b0;
            pool_clear <= 1'b0;
            gap_clear <= 1'b0;
            gap_start_output <= 1'b0;
            last_clear <= 1'b0;
            last_start_output <= 1'b0;

            fc_vector_clear <= 1'b0;
            fc_vector_load <= 1'b0;
            fc_vector_line_sel <= 3'd0;
            fc_packer_clear <= 1'b0;

            op_mode <= MODE_C1;
            c1_pair_sel <= 3'd0;
            c2_filter_sel <= 6'd0;
            fc_neuron_sel <= 6'd0;

            mac_in_valid <= 1'b0;
            mac_c1_filter_sel <= 1'b0;
            mac_fc_pass <= 1'b0;

            loaded_samples <= 8'd0;
            t_idx <= 8'd0;

            pending_write_data <= 128'd0;
            pending_write_line_idx <= 16'd0;
            pending_write_buf_sel <= 1'b0;

            done <= 1'b0;
            debug_state <= S_IDLE;
        end else begin
            // One-clock command pulses.
            param_read        <= 1'b0;
            feature_read_req  <= 1'b0;
            feature_write_req <= 1'b0;
            window_clear      <= 1'b0;
            window_advance    <= 1'b0;
            packer_clear      <= 1'b0;
            pool_clear        <= 1'b0;
            gap_clear         <= 1'b0;
            gap_start_output  <= 1'b0;
            last_clear         <= 1'b0;
            last_start_output  <= 1'b0;
            fc_vector_clear   <= 1'b0;
            fc_vector_load    <= 1'b0;
            fc_packer_clear   <= 1'b0;
            mac_in_valid      <= 1'b0;
            debug_state       <= state;

            case (state)
                S_IDLE: begin
                    done <= 1'b0;
                    op_mode <= MODE_C1;
                    t_idx <= 8'd0;
                    loaded_samples <= 8'd0;
                    c1_pair_sel <= 3'd0;
                    c2_filter_sel <= 6'd0;
                    fc_neuron_sel <= 6'd0;
                    mac_c1_filter_sel <= 1'b0;
                    if (start)
                        state <= S_C1_CLEAR;
                end

                // ---------------- Conv1 ----------------
                S_C1_CLEAR: begin
                    op_mode <= MODE_C1;
                    window_clear <= 1'b1;
                    packer_clear <= 1'b1;
                    pool_clear <= 1'b1;
                    loaded_samples <= 8'd0;
                    t_idx <= 8'd0;
                    c1_pair_sel <= 3'd0;
                    mac_c1_filter_sel <= 1'b0;
                    state <= S_C1_FILL_REQ;
                end

                S_C1_FILL_REQ: begin
                    feature_read_buf_sel <= 1'b0;
                    feature_read_line_idx <= {8'd0, loaded_samples};
                    feature_read_req <= 1'b1;
                    state <= S_C1_FILL_WAIT;
                end

                S_C1_FILL_WAIT: begin
                    if (feature_read_valid) begin
                        window_advance <= 1'b1;
                        if (loaded_samples == 8'd2) begin
                            c1_pair_sel <= 3'd0;
                            packer_clear <= 1'b1;
                            state <= S_C1_PARAM_REQ;
                        end else begin
                            loaded_samples <= loaded_samples + 1'b1;
                            state <= S_C1_FILL_REQ;
                        end
                    end
                end

                S_C1_PARAM_REQ: begin
                    op_mode <= MODE_C1;
                    param_addr <= C1_PARAM_BASE + (c1_pair_sel * PARAM_STRIDE);
                    param_read <= 1'b1;
                    state <= S_C1_PARAM_WAIT;
                end

                S_C1_PARAM_WAIT: begin
                    if (param_rready)
                        state <= S_C1_MAC0_REQ;
                end

                S_C1_MAC0_REQ: begin
                    op_mode <= MODE_C1;
                    mac_c1_filter_sel <= 1'b0;
                    mac_in_valid <= 1'b1;
                    state <= S_C1_WAIT_RQ0;
                end

                S_C1_WAIT_RQ0: begin
                    if (rq_out_valid)
                        state <= S_C1_MAC1_REQ;
                end

                S_C1_MAC1_REQ: begin
                    op_mode <= MODE_C1;
                    mac_c1_filter_sel <= 1'b1;
                    mac_in_valid <= 1'b1;
                    state <= S_C1_WAIT_RQ1;
                end

                S_C1_WAIT_RQ1: begin
                    if (rq_out_valid) begin
                        if (c1_pair_sel == 3'd7) begin
                            state <= S_C1_WAIT_PACK;
                        end else begin
                            c1_pair_sel <= c1_pair_sel + 1'b1;
                            state <= S_C1_PARAM_REQ;
                        end
                    end
                end

                S_C1_WAIT_PACK: begin
                    if (packed_line_valid) begin
                        if (t_idx[0] == 1'b0)
                            state <= S_C1_ADV_REQ;
                        else
                            state <= S_C1_POOL_WAIT;
                    end
                end

                S_C1_POOL_WAIT: begin
                    if (post_line_valid) begin
                        pending_write_data <= post_line_data;
                        pending_write_line_idx <= {9'd0, t_idx[7:1]};
                        pending_write_buf_sel <= 1'b1;
                        state <= S_C1_WRITE_REQ;
                    end
                end

                S_C1_WRITE_REQ: begin
                    feature_write_buf_sel <= pending_write_buf_sel;
                    feature_write_line_idx <= pending_write_line_idx;
                    feature_write_line_data <= pending_write_data;
                    feature_write_req <= 1'b1;
                    state <= S_C1_WRITE_WAIT;
                end

                S_C1_WRITE_WAIT: begin
                    if (feature_write_done) begin
                        if (t_idx == C1_OUT_LEN-1)
                            state <= S_C2_CLEAR;
                        else
                            state <= S_C1_ADV_REQ;
                    end
                end

                S_C1_ADV_REQ: begin
                    feature_read_buf_sel <= 1'b0;
                    feature_read_line_idx <= {8'd0, t_idx} + 16'd3;
                    feature_read_req <= 1'b1;
                    state <= S_C1_ADV_WAIT;
                end

                S_C1_ADV_WAIT: begin
                    if (feature_read_valid) begin
                        window_advance <= 1'b1;
                        t_idx <= t_idx + 1'b1;
                        c1_pair_sel <= 3'd0;
                        mac_c1_filter_sel <= 1'b0;
                        packer_clear <= 1'b1;
                        state <= S_C1_PARAM_REQ;
                    end
                end

                // ---------------- Conv2 ----------------
                S_C2_CLEAR: begin
                    op_mode <= MODE_C2;
                    window_clear <= 1'b1;
                    packer_clear <= 1'b1;
                    gap_clear <= 1'b1;
                    last_clear <= 1'b1;
                    loaded_samples <= 8'd0;
                    t_idx <= 8'd0;
                    c2_filter_sel <= 6'd0;
                    state <= S_C2_FILL_REQ;
                end

                S_C2_FILL_REQ: begin
                    feature_read_buf_sel <= 1'b1;
                    feature_read_line_idx <= {8'd0, loaded_samples};
                    feature_read_req <= 1'b1;
                    state <= S_C2_FILL_WAIT;
                end

                S_C2_FILL_WAIT: begin
                    if (feature_read_valid) begin
                        window_advance <= 1'b1;
                        if (loaded_samples == 8'd2) begin
                            c2_filter_sel <= 6'd0;
                            packer_clear <= 1'b1;
                            state <= S_C2_PARAM_REQ;
                        end else begin
                            loaded_samples <= loaded_samples + 1'b1;
                            state <= S_C2_FILL_REQ;
                        end
                    end
                end

                S_C2_PARAM_REQ: begin
                    op_mode <= MODE_C2;
                    param_addr <= C2_PARAM_BASE + (c2_filter_sel * PARAM_STRIDE);
                    param_read <= 1'b1;
                    state <= S_C2_PARAM_WAIT;
                end

                S_C2_PARAM_WAIT: begin
                    if (param_rready)
                        state <= S_C2_MAC_REQ;
                end

                S_C2_MAC_REQ: begin
                    op_mode <= MODE_C2;
                    mac_in_valid <= 1'b1;
                    state <= S_C2_WAIT_RQ;
                end

                S_C2_WAIT_RQ: begin
                    if (rq_out_valid) begin
                        if ((c2_filter_sel == 6'd15) ||
                            (c2_filter_sel == 6'd31)) begin
                            state <= S_C2_WAIT_PACK;
                        end else begin
                            c2_filter_sel <= c2_filter_sel + 1'b1;
                            state <= S_C2_PARAM_REQ;
                        end
                    end
                end

                // Conv2 output is consumed directly by the streaming
                // GAP and LAST blocks from packed_line_data. The complete
                // 47x32 Conv2 feature map is therefore not written to BRAM.
                //
                // Half 0 contains channels 0..15.
                // Half 1 contains channels 16..31.
                S_C2_WAIT_PACK: begin
                    if (post_line_valid) begin
                        if (c2_filter_sel == 6'd15) begin
                            // First packed half has already been accepted by
                            // GAP/LAST. Continue with filters 16..31.
                            c2_filter_sel <= 6'd16;
                            state <= S_C2_PARAM_REQ;
                        end else if (t_idx == C2_OUT_LEN-1) begin
                            // Final second half has already entered GAP/LAST.
                            // All 47 Conv2 positions are now accumulated.
                            state <= S_GAP_START_OUT;
                        end else begin
                            // Both halves for this temporal position have
                            // entered GAP/LAST. Advance the Conv2 window.
                            state <= S_C2_ADV_REQ;
                        end
                    end
                end

                // These legacy states are intentionally unreachable.
                // They are retained only to keep the existing state encoding
                // stable for debug_state and old waveform scripts.
                S_C2_WRITE_REQ: begin
                    state <= S_C2_WAIT_PACK;
                end

                S_C2_WRITE_WAIT: begin
                    state <= S_C2_WAIT_PACK;
                end

                S_C2_ADV_REQ: begin
                    feature_read_buf_sel <= 1'b1;
                    feature_read_line_idx <= {8'd0, t_idx} + 16'd3;
                    feature_read_req <= 1'b1;
                    state <= S_C2_ADV_WAIT;
                end

                S_C2_ADV_WAIT: begin
                    if (feature_read_valid) begin
                        window_advance <= 1'b1;
                        t_idx <= t_idx + 1'b1;
                        c2_filter_sel <= 6'd0;
                        packer_clear <= 1'b1;
                        state <= S_C2_PARAM_REQ;
                    end
                end

                // ---------------- GAP ----------------
                // GAP accumulation already occurred concurrently with every
                // Conv2 packed half. This state only starts division/output.
                S_GAP_START_OUT: begin
                    gap_start_output <= 1'b1;
                    state <= S_GAP_WAIT_OUT;
                end

                S_GAP_WAIT_OUT: begin
                    if (gap_out_valid) begin
                        pending_write_data <= gap_out_data;
                        pending_write_line_idx <= GAP_OUT_BASE
                                                + {15'd0, gap_out_half};
                        pending_write_buf_sel <= 1'b1;
                        state <= S_GAP_WRITE_REQ;
                    end
                end

                S_GAP_WRITE_REQ: begin
                    feature_write_buf_sel <= pending_write_buf_sel;
                    feature_write_line_idx <= pending_write_line_idx;
                    feature_write_line_data <= pending_write_data;
                    feature_write_req <= 1'b1;
                    state <= S_GAP_WRITE_WAIT;
                end

                S_GAP_WRITE_WAIT: begin
                    if (feature_write_done) begin
                        if (pending_write_line_idx == GAP_OUT_BASE + 1)
                            state <= S_LAST_START_OUT;
                        else
                            state <= S_GAP_WAIT_OUT;
                    end
                end

                // ---------------- LAST + CONCAT write ----------------
                S_LAST_START_OUT: begin
                    last_start_output <= 1'b1;
                    state <= S_LAST_WAIT_OUT;
                end

                S_LAST_WAIT_OUT: begin
                    if (last_out_valid) begin
                        pending_write_data <= last_out_data;
                        pending_write_line_idx <= LAST_OUT_BASE
                                                + {15'd0, last_out_half};
                        pending_write_buf_sel <= 1'b1;
                        state <= S_LAST_WRITE_REQ;
                    end
                end

                S_LAST_WRITE_REQ: begin
                    feature_write_buf_sel <= pending_write_buf_sel;
                    feature_write_line_idx <= pending_write_line_idx;
                    feature_write_line_data <= pending_write_data;
                    feature_write_req <= 1'b1;
                    state <= S_LAST_WRITE_WAIT;
                end

                S_LAST_WRITE_WAIT: begin
                    if (feature_write_done) begin
                        if (pending_write_line_idx == LAST_OUT_BASE + 1)
                            state <= S_FC1_CLEAR;
                        else
                            // Request the second LAST half only after the first
                            // half has safely completed its SRAM write.
                            state <= S_LAST_START_OUT;
                    end
                end

                // ---------------- FC1 ----------------
                S_FC1_CLEAR: begin
                    op_mode <= MODE_FC1;
                    fc_vector_clear <= 1'b1;
                    fc_packer_clear <= 1'b1;
                    loaded_samples <= 8'd0;
                    fc_neuron_sel <= 6'd0;
                    state <= S_FC1_LOAD_REQ;
                end

                S_FC1_LOAD_REQ: begin
                    feature_read_buf_sel <= 1'b1;
                    feature_read_line_idx <= GAP_OUT_BASE
                                           + {8'd0, loaded_samples};
                    feature_read_req <= 1'b1;
                    state <= S_FC1_LOAD_WAIT;
                end

                S_FC1_LOAD_WAIT: begin
                    if (feature_read_valid) begin
                        fc_vector_line_sel <= loaded_samples[2:0];
                        fc_vector_load <= 1'b1;
                        if (loaded_samples == 8'd3) begin
                            fc_neuron_sel <= 6'd0;
                            state <= S_FC1_PARAM_REQ;
                        end else begin
                            loaded_samples <= loaded_samples + 1'b1;
                            state <= S_FC1_LOAD_REQ;
                        end
                    end
                end

                S_FC1_PARAM_REQ: begin
                    op_mode <= MODE_FC1;
                    param_addr <= FC1_PARAM_BASE
                                + (fc_neuron_sel * PARAM_STRIDE);
                    param_read <= 1'b1;
                    state <= S_FC1_PARAM_WAIT;
                end

                S_FC1_PARAM_WAIT: begin
                    if (param_rready) begin
                        mac_fc_pass <= 1'b0;
                        state <= S_FC1_MAC_REQ;
                    end
                end

                S_FC1_MAC_REQ: begin
                    op_mode <= MODE_FC1;
                    mac_fc_pass <= 1'b0;
                    mac_in_valid <= 1'b1;
                    state <= S_FC1_MAC1_REQ;
                end

                S_FC1_MAC1_REQ: begin
                    if (mac_fc1_partial_done) begin
                        op_mode <= MODE_FC1;
                        mac_fc_pass <= 1'b1;
                        mac_in_valid <= 1'b1;
                        state <= S_FC1_WAIT_RQ;
                    end
                end

                S_FC1_WAIT_RQ: begin
                    if (rq_out_valid) begin
                        mac_fc_pass <= 1'b0;
                        if ((fc_neuron_sel == 6'd15) ||
                            (fc_neuron_sel == FC1_OUT_COUNT-1)) begin
                            state <= S_FC1_WAIT_PACK;
                        end else begin
                            fc_neuron_sel <= fc_neuron_sel + 1'b1;
                            state <= S_FC1_PARAM_REQ;
                        end
                    end
                end

                S_FC1_WAIT_PACK: begin
                    if (fc_line_valid) begin
                        pending_write_data <= fc_line_data;
                        pending_write_line_idx <= {15'd0, fc_line_half};
                        pending_write_buf_sel <= 1'b0;
                        state <= S_FC1_WRITE_REQ;
                    end
                end

                S_FC1_WRITE_REQ: begin
                    feature_write_buf_sel <= pending_write_buf_sel;
                    feature_write_line_idx <= pending_write_line_idx;
                    feature_write_line_data <= pending_write_data;
                    feature_write_req <= 1'b1;
                    state <= S_FC1_WRITE_WAIT;
                end

                S_FC1_WRITE_WAIT: begin
                    if (feature_write_done) begin
                        if (fc_neuron_sel == 6'd15) begin
                            fc_neuron_sel <= 6'd16;
                            state <= S_FC1_PARAM_REQ;
                        end else begin
                            state <= S_FC2_CLEAR;
                        end
                    end
                end

                // ---------------- FC2 ----------------
                S_FC2_CLEAR: begin
                    op_mode <= MODE_FC2;
                    fc_vector_clear <= 1'b1;
                    fc_packer_clear <= 1'b1;
                    loaded_samples <= 8'd0;
                    fc_neuron_sel <= 6'd0;
                    mac_fc_pass <= 1'b0;
                    state <= S_FC2_LOAD_REQ;
                end

                S_FC2_LOAD_REQ: begin
                    feature_read_buf_sel <= 1'b0;
                    feature_read_line_idx <= {8'd0, loaded_samples};
                    feature_read_req <= 1'b1;
                    state <= S_FC2_LOAD_WAIT;
                end

                S_FC2_LOAD_WAIT: begin
                    if (feature_read_valid) begin
                        fc_vector_line_sel <= loaded_samples[2:0];
                        fc_vector_load <= 1'b1;
                        if (loaded_samples == 8'd1) begin
                            fc_neuron_sel <= 6'd0;
                            state <= S_FC2_PARAM_REQ;
                        end else begin
                            loaded_samples <= loaded_samples + 1'b1;
                            state <= S_FC2_LOAD_REQ;
                        end
                    end
                end

                S_FC2_PARAM_REQ: begin
                    op_mode <= MODE_FC2;
                    param_addr <= FC2_PARAM_BASE
                                + (fc_neuron_sel * PARAM_STRIDE);
                    param_read <= 1'b1;
                    state <= S_FC2_PARAM_WAIT;
                end

                S_FC2_PARAM_WAIT: begin
                    if (param_rready)
                        state <= S_FC2_MAC_REQ;
                end

                S_FC2_MAC_REQ: begin
                    op_mode <= MODE_FC2;
                    mac_in_valid <= 1'b1;
                    state <= S_FC2_WAIT_RQ;
                end

                S_FC2_WAIT_RQ: begin
                    if (rq_out_valid) begin
                        if (fc_neuron_sel == FC2_OUT_COUNT-1) begin
                            state <= S_FC2_WAIT_PACK;
                        end else begin
                            fc_neuron_sel <= fc_neuron_sel + 1'b1;
                            state <= S_FC2_PARAM_REQ;
                        end
                    end
                end

                S_FC2_WAIT_PACK: begin
                    if (fc_line_valid) begin
                        pending_write_data <= fc_line_data;
                        pending_write_line_idx <= 16'd0;
                        pending_write_buf_sel <= 1'b1;
                        state <= S_FC2_WRITE_REQ;
                    end
                end

                S_FC2_WRITE_REQ: begin
                    feature_write_buf_sel <= pending_write_buf_sel;
                    feature_write_line_idx <= pending_write_line_idx;
                    feature_write_line_data <= pending_write_data;
                    feature_write_req <= 1'b1;
                    state <= S_FC2_WRITE_WAIT;
                end

                S_FC2_WRITE_WAIT: begin
                    if (feature_write_done)
                        state <= S_DONE;
                end

                S_DONE: begin
                    done <= 1'b1;
                    if (!start)
                        state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
