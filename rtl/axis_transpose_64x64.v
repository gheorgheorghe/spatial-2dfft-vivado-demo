`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module: axis_transpose_64x64
// Description:
//   Double-buffered (ping-pong) 64x64 streaming matrix transpose with AXI4-Stream
//   interfaces for a 2D spatial FFT pipeline (Row FFT -> Transpose -> Col FFT).
//
//   - Accepts 64 rows x 64 frequency bins (4096 beats/frame) in row-major order.
//   - Emits 64 columns x 64 elements (4096 beats/frame) in column-major order.
//   - Asserts m_axis_tlast on beat 63 of every column (64-pt framing for xfft_col).
//   - Uses a single 8192x32 simple dual-port BRAM (two 4096-word banks).
//////////////////////////////////////////////////////////////////////////////////

module axis_transpose_64x64 #(
    parameter integer DATA_WIDTH = 32,
    parameter integer LOG2_N     = 6   // 2^6 = 64
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axis:m_axis, ASSOCIATED_RESET aresetn, FREQ_HZ 250000000" *)
    input  wire                  aclk,

    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire                  aresetn,

    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TDATA" *)
    input  wire [DATA_WIDTH-1:0] s_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TVALID" *)
    input  wire                  s_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TREADY" *)
    output wire                  s_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 s_axis TLAST" *)
    input  wire                  s_axis_tlast,

    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TDATA" *)
    output reg  [DATA_WIDTH-1:0] m_axis_tdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TVALID" *)
    output reg                   m_axis_tvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TREADY" *)
    input  wire                  m_axis_tready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:axis:1.0 m_axis TLAST" *)
    output reg                   m_axis_tlast
);

    localparam integer N_DIM     = (1 << LOG2_N);
    localparam integer MAX_IDX   = N_DIM - 1;
    localparam integer MEM_DEPTH = (1 << (2 * LOG2_N + 1)); // 2 ping-pong banks

    // Simple Dual-Port Block RAM: Port A = Write, Port B = Read
    (* ram_style = "block" *)
    reg [DATA_WIDTH-1:0] mem [0:MEM_DEPTH-1];

    // Ping-pong bank status (bit 0 = bank 0 full, bit 1 = bank 1 full)
    reg [1:0] bank_full;

    // Write-side state (row-major: col increments fastest)
    reg              wr_bank;
    reg [LOG2_N-1:0] wr_row;
    reg [LOG2_N-1:0] wr_col;

    // Read-side state (column-major: row increments fastest)
    reg              rd_bank;
    reg [LOG2_N-1:0] rd_row;
    reg [LOG2_N-1:0] rd_col;

    // Handshake wires
    assign s_axis_tready = aresetn && !bank_full[wr_bank];

    wire wr_fire       = s_axis_tvalid && s_axis_tready;
    wire wr_frame_done = wr_fire && (wr_row == MAX_IDX[LOG2_N-1:0]) && (wr_col == MAX_IDX[LOG2_N-1:0]);

    wire can_advance   = !m_axis_tvalid || m_axis_tready;
    wire rd_has_data   = bank_full[rd_bank];
    wire rd_fire       = rd_has_data && can_advance;
    wire rd_frame_done = rd_fire && (rd_row == MAX_IDX[LOG2_N-1:0]) && (rd_col == MAX_IDX[LOG2_N-1:0]);

    wire [2*LOG2_N:0] wr_addr = {wr_bank, wr_row, wr_col};
    wire [2*LOG2_N:0] rd_addr = {rd_bank, rd_row, rd_col};

    // Port A: Synchronous write (no reset on RAM array for BRAM inference)
    always @(posedge aclk) begin
        if (wr_fire) begin
            mem[wr_addr] <= s_axis_tdata;
        end
    end

    // Port B: Synchronous read with AXI-Stream backpressure hold
    always @(posedge aclk) begin
        if (rd_fire) begin
            m_axis_tdata <= mem[rd_addr];
        end
    end

    // Control FSM
    always @(posedge aclk) begin
        if (!aresetn) begin
            bank_full     <= 2'b00;
            wr_bank       <= 1'b0;
            wr_row        <= {LOG2_N{1'b0}};
            wr_col        <= {LOG2_N{1'b0}};
            rd_bank       <= 1'b0;
            rd_row        <= {LOG2_N{1'b0}};
            rd_col        <= {LOG2_N{1'b0}};
            m_axis_tvalid <= 1'b0;
            m_axis_tlast  <= 1'b0;
        end else begin
            // Write address counters (row-major)
            if (wr_fire) begin
                if (wr_col == MAX_IDX[LOG2_N-1:0]) begin
                    wr_col <= {LOG2_N{1'b0}};
                    if (wr_row == MAX_IDX[LOG2_N-1:0]) begin
                        wr_row  <= {LOG2_N{1'b0}};
                        wr_bank <= ~wr_bank;
                    end else begin
                        wr_row <= wr_row + 1'b1;
                    end
                end else begin
                    wr_col <= wr_col + 1'b1;
                end
            end

            // Read address counters (column-major) and output valid/last
            if (can_advance) begin
                if (rd_has_data) begin
                    m_axis_tvalid <= 1'b1;
                    m_axis_tlast  <= (rd_row == MAX_IDX[LOG2_N-1:0]);
                    if (rd_row == MAX_IDX[LOG2_N-1:0]) begin
                        rd_row <= {LOG2_N{1'b0}};
                        if (rd_col == MAX_IDX[LOG2_N-1:0]) begin
                            rd_col  <= {LOG2_N{1'b0}};
                            rd_bank <= ~rd_bank;
                        end else begin
                            rd_col <= rd_col + 1'b1;
                        end
                    end else begin
                        rd_row <= rd_row + 1'b1;
                    end
                end else begin
                    m_axis_tvalid <= 1'b0;
                    m_axis_tlast  <= 1'b0;
                end
            end

            // Bank full flag updates (wr_bank != rd_bank is guaranteed whenever both fire)
            if (wr_frame_done) begin
                bank_full[wr_bank] <= 1'b1;
            end
            if (rd_frame_done) begin
                bank_full[rd_bank] <= 1'b0;
            end
        end
    end

endmodule
