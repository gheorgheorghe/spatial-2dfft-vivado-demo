`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module: axis_mag2_power
// Description:
//   Pipelined complex power detector (P = I^2 + Q^2) with AXI4-Stream interfaces.
//   Input:  32-bit signed complex IQ ([31:16] = Q, [15:0] = I), per-column TLAST.
//   Output: 32-bit unsigned power (I^2 + Q^2), TLAST asserted at end of full
//           NxN heatmap frame (every FRAME_LEN beats, default 4096).
//////////////////////////////////////////////////////////////////////////////////

module axis_mag2_power #(
    parameter integer FRAME_LEN = 4096
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis, ASSOCIATED_RESET aresetn, FREQ_HZ 250000000" *)
    input  wire        aclk,

    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        aresetn,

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

    wire signed [15:0] i_in = s_axis_tdata[15:0];
    wire signed [15:0] q_in = s_axis_tdata[31:16];

    // Stage 1 registers (multipliers -> DSP48 friendly)
    reg [31:0] i_sq_s1;
    reg [31:0] q_sq_s1;
    reg        valid_s1;
    reg        frame_last_s1;
    reg [15:0] beat_cnt;

    wire pipe_en = !m_axis_tvalid || m_axis_tready;
    assign s_axis_tready = aresetn && pipe_en;

    wire signed [31:0] i_sq_comb = i_in * i_in;
    wire signed [31:0] q_sq_comb = q_in * q_in;

    always @(posedge aclk) begin
        if (!aresetn) begin
            i_sq_s1       <= 32'd0;
            q_sq_s1       <= 32'd0;
            valid_s1      <= 1'b0;
            frame_last_s1 <= 1'b0;
            beat_cnt      <= 16'd0;
            m_axis_tdata  <= 32'd0;
            m_axis_tvalid <= 1'b0;
            m_axis_tlast  <= 1'b0;
        end else if (pipe_en) begin
            // Stage 1: square I and Q
            valid_s1 <= s_axis_tvalid;
            if (s_axis_tvalid) begin
                i_sq_s1 <= i_sq_comb;
                q_sq_s1 <= q_sq_comb;
                if (beat_cnt == FRAME_LEN - 1) begin
                    beat_cnt      <= 16'd0;
                    frame_last_s1 <= 1'b1;
                end else begin
                    beat_cnt      <= beat_cnt + 16'd1;
                    frame_last_s1 <= 1'b0;
                end
            end else begin
                frame_last_s1 <= 1'b0;
            end

            // Stage 2: sum I^2 + Q^2 (max 2^31, never overflows 32-bit unsigned)
            m_axis_tvalid <= valid_s1;
            m_axis_tlast  <= frame_last_s1;
            if (valid_s1) begin
                m_axis_tdata <= i_sq_s1 + q_sq_s1;
            end
        end
    end

endmodule
