`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module: axis_hann_window_64x64
// Description:
//   Streaming 2D separable Hann window & aperture zero-padder for a 16x16 active
//   planar array embedded inside a 64x64 AXI4-Stream frame (4096 beats/frame).
//
//   - Input:  32-bit signed complex IQ ([31:16] = Q1.15 Q, [15:0] = Q1.15 I),
//             row-major 64x64 frame with per-row TLAST (every 64 beats).
//   - Stage 1: Separable 1D Hann LUT lookup w2d(r, c) = round(w1d(r)*w1d(c)/2^15)
//              for r < 16 and c < 16; forces 0 outside the 16x16 aperture.
//              When win_en == 0, bypasses the taper (unity weight inside 16x16).
//   - Stage 2: Pipelined DSP48 complex-by-real scaling (Q1.15 * Q0.15 -> Q1.15)
//              with round-to-nearest. Zero bubbles, full AXI4-Stream backpressure.
//////////////////////////////////////////////////////////////////////////////////

module axis_hann_window_64x64 #(
    parameter integer LOG2_N      = 6,  // 64x64 padded FFT grid
    parameter integer ACTIVE_DIM  = 16  // 16x16 active phased array
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis, ASSOCIATED_RESET aresetn, FREQ_HZ 250000000" *)
    input  wire        aclk,

    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        aresetn,

    // 1 = apply 2D Hann taper; 0 = rectangular (unity) over 16x16 active aperture
    input  wire        win_en,

    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TDATA" *)
    input  wire [31:0] s_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TVALID" *)
    input  wire        s_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TREADY" *)
    output wire        s_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TLAST" *)
    input  wire        s_axis_tlast,

    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TDATA" *)
    output reg  [31:0] m_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TVALID" *)
    output reg         m_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TREADY" *)
    input  wire        m_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TLAST" *)
    output reg         m_axis_tlast
);

    localparam integer N_DIM   = (1 << LOG2_N);
    localparam integer MAX_IDX = N_DIM - 1;

    // 16-point 1D Hann window in unsigned Q0.15: round(0.5*(1 - cos(2*pi*k/15))*32767)
    function [15:0] hann16;
        input [3:0] k;
        begin
            case (k)
                4'd0:    hann16 = 16'd0;
                4'd1:    hann16 = 16'd1416;
                4'd2:    hann16 = 16'd5421;
                4'd3:    hann16 = 16'd11320;
                4'd4:    hann16 = 16'd18096;
                4'd5:    hann16 = 16'd24575;
                4'd6:    hann16 = 16'd29639;
                4'd7:    hann16 = 16'd32409;
                4'd8:    hann16 = 16'd32409;
                4'd9:    hann16 = 16'd29639;
                4'd10:   hann16 = 16'd24575;
                4'd11:   hann16 = 16'd18096;
                4'd12:   hann16 = 16'd11320;
                4'd13:   hann16 = 16'd5421;
                4'd14:   hann16 = 16'd1416;
                4'd15:   hann16 = 16'd0;
                default: hann16 = 16'd0;
            endcase
        end
    endfunction

    reg [LOG2_N-1:0] row_cnt;
    reg [LOG2_N-1:0] col_cnt;

    wire pipe_en = !m_axis_tvalid || m_axis_tready;
    assign s_axis_tready = aresetn && pipe_en;
    wire in_fire = s_axis_tvalid && s_axis_tready;

    // Separable 2D Hann coefficient computation (combinational -> registered in Stage 1)
    wire in_aperture = (row_cnt < ACTIVE_DIM[LOG2_N-1:0]) && (col_cnt < ACTIVE_DIM[LOG2_N-1:0]);
    wire [15:0] wy = hann16(row_cnt[3:0]);
    wire [15:0] wx = hann16(col_cnt[3:0]);
    wire [31:0] w_prod = wy * wx;
    wire [31:0] w_rnd  = (w_prod + 32'd16384) >> 15;
    wire [15:0] w_eff  = !in_aperture ? 16'd0 : (win_en ? w_rnd[15:0] : 16'd32767);

    // Stage 1 pipeline registers
    reg signed [15:0] i_s1;
    reg signed [15:0] q_s1;
    reg        [15:0] w_s1;
    reg               valid_s1;
    reg               tlast_s1;

    // Stage 2: DSP48 signed Q1.15 * unsigned Q0.15 -> signed Q1.15 with round-to-nearest
    wire signed [16:0] w_s1_signed = {1'b0, w_s1};
    wire signed [32:0] i_mul = i_s1 * w_s1_signed;
    wire signed [32:0] q_mul = q_s1 * w_s1_signed;
    wire signed [32:0] i_rnd = i_mul + 33'sd16384;
    wire signed [32:0] q_rnd = q_mul + 33'sd16384;
    wire [15:0] i_out = i_rnd[30:15];
    wire [15:0] q_out = q_rnd[30:15];

    always @(posedge aclk) begin
        if (!aresetn) begin
            row_cnt       <= {LOG2_N{1'b0}};
            col_cnt       <= {LOG2_N{1'b0}};
            i_s1          <= 16'sd0;
            q_s1          <= 16'sd0;
            w_s1          <= 16'd0;
            valid_s1      <= 1'b0;
            tlast_s1      <= 1'b0;
            m_axis_tdata  <= 32'd0;
            m_axis_tvalid <= 1'b0;
            m_axis_tlast  <= 1'b0;
        end else if (pipe_en) begin
            // Row/column trackers advance strictly on valid input handshakes
            if (in_fire) begin
                if (col_cnt == MAX_IDX[LOG2_N-1:0]) begin
                    col_cnt <= {LOG2_N{1'b0}};
                    if (row_cnt == MAX_IDX[LOG2_N-1:0]) begin
                        row_cnt <= {LOG2_N{1'b0}};
                    end else begin
                        row_cnt <= row_cnt + 1'b1;
                    end
                end else begin
                    col_cnt <= col_cnt + 1'b1;
                end
            end

            // Stage 1 capture
            valid_s1 <= s_axis_tvalid;
            tlast_s1 <= s_axis_tlast;
            if (s_axis_tvalid) begin
                i_s1 <= s_axis_tdata[15:0];
                q_s1 <= s_axis_tdata[31:16];
                w_s1 <= w_eff;
            end

            // Stage 2 output register
            m_axis_tvalid <= valid_s1;
            m_axis_tlast  <= tlast_s1;
            if (valid_s1) begin
                m_axis_tdata <= {q_out, i_out};
            end
        end
    end

endmodule
