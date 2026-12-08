`timescale 1ns/1ps

// ============================================================================
// Pipelined signed-symmetric requantizer matching the Python exporter.
//
// Python reference:
//   rounded = sign(product) *
//             ((abs(product) + 2^(shift-1)) >> shift)
//
// Therefore ties are rounded away from zero.
//
// Equation:
//   product = acc * scale_mult
//   scaled  = round_divide_signed(product, 2^scale_shift)
//
// linear_signed = 0: ReLU and clamp to 0..127
// linear_signed = 1: clamp to signed int8 range -127..127
//
// Pipeline:
//   S0: register request
//   S1: signed 32x32 multiply
//   S2: absolute value + rounding half; low 0..7 shift
//   S3: remaining shift in multiples of 8; restore sign
//   S4: clamp and register output
// ============================================================================
module shared_requant_s8_pipeline (
    input  wire                 clk,
    input  wire                 rst,

    input  wire                 in_valid,
    input  wire signed [31:0]   acc,
    input  wire signed [31:0]   scale_mult,
    input  wire [5:0]           scale_shift,
    input  wire                 linear_signed,
    input  wire [1:0]           in_mode,
    input  wire                 in_c1_filter_sel,

    output wire                 out_valid,
    output wire [7:0]           y,
    output wire [1:0]           out_mode,
    output wire                 out_c1_filter_sel
);
    reg signed [31:0] acc_s0;
    reg signed [31:0] mult_s0;
    reg [5:0] shift_s0;
    reg linear_s0;
    reg [1:0] mode_s0;
    reg c1_sel_s0;

    (* use_dsp = "yes" *) reg signed [63:0] product_s1;
    reg [5:0] shift_s1;
    reg linear_s1;
    reg [1:0] mode_s1;
    reg c1_sel_s1;

    reg [64:0] rounded_mag_lo_s2;
    reg [2:0] shift_hi_s2;
    reg product_negative_s2;
    reg linear_s2;
    reg [1:0] mode_s2;
    reg c1_sel_s2;

    reg signed [64:0] scaled_s3;
    reg linear_s3;
    reg [1:0] mode_s3;
    reg c1_sel_s3;

    reg [7:0] y_s4;
    reg [1:0] mode_s4;
    reg c1_sel_s4;

    reg valid_s0;
    reg valid_s1;
    reg valid_s2;
    reg valid_s3;
    reg valid_s4;

    reg [64:0] magnitude_with_round;
    reg [64:0] absolute_product;
    reg [64:0] rounding_half;

    always @(*) begin
        if (product_s1 < 0)
            absolute_product = {1'b0, (~product_s1 + 64'd1)};
        else
            absolute_product = {1'b0, product_s1};

        if (shift_s1 == 0)
            rounding_half = 65'd0;
        else
            rounding_half = (65'd1 << (shift_s1 - 1'b1));

        magnitude_with_round = absolute_product + rounding_half;
    end

    always @(posedge clk) begin
        // S0
        acc_s0    <= acc;
        mult_s0   <= scale_mult;
        shift_s0  <= scale_shift;
        linear_s0 <= linear_signed;
        mode_s0   <= in_mode;
        c1_sel_s0 <= in_c1_filter_sel;

        // S1
        product_s1 <= acc_s0 * mult_s0;
        shift_s1   <= shift_s0;
        linear_s1  <= linear_s0;
        mode_s1    <= mode_s0;
        c1_sel_s1  <= c1_sel_s0;

        // S2: add half for nearest rounding, then shift by 0..7.
        rounded_mag_lo_s2 <=
            magnitude_with_round >> shift_s1[2:0];
        shift_hi_s2         <= shift_s1[5:3];
        product_negative_s2 <= product_s1[63];
        linear_s2           <= linear_s1;
        mode_s2             <= mode_s1;
        c1_sel_s2           <= c1_sel_s1;

        // S3: shift by 0,8,16,...,56 and restore sign.
        if (product_negative_s2)
            scaled_s3 <= -$signed(
                rounded_mag_lo_s2 >> {shift_hi_s2, 3'b000}
            );
        else
            scaled_s3 <= $signed(
                rounded_mag_lo_s2 >> {shift_hi_s2, 3'b000}
            );

        linear_s3 <= linear_s2;
        mode_s3   <= mode_s2;
        c1_sel_s3 <= c1_sel_s2;

        // S4: Python uses symmetric signed range -127..127.
        if (linear_s3) begin
            if (scaled_s3 < -65'sd127)
                y_s4 <= 8'h81; // -127
            else if (scaled_s3 > 65'sd127)
                y_s4 <= 8'h7F;
            else
                y_s4 <= scaled_s3[7:0];
        end else begin
            if (scaled_s3 <= 0)
                y_s4 <= 8'd0;
            else if (scaled_s3 > 65'sd127)
                y_s4 <= 8'd127;
            else
                y_s4 <= scaled_s3[7:0];
        end

        mode_s4   <= mode_s3;
        c1_sel_s4 <= c1_sel_s3;
    end

    always @(posedge clk) begin
        if (rst) begin
            valid_s0 <= 1'b0;
            valid_s1 <= 1'b0;
            valid_s2 <= 1'b0;
            valid_s3 <= 1'b0;
            valid_s4 <= 1'b0;
        end else begin
            valid_s0 <= in_valid;
            valid_s1 <= valid_s0;
            valid_s2 <= valid_s1;
            valid_s3 <= valid_s2;
            valid_s4 <= valid_s3;
        end
    end

    assign out_valid         = valid_s4;
    assign y                 = y_s4;
    assign out_mode          = mode_s4;
    assign out_c1_filter_sel = c1_sel_s4;

endmodule
