`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Testbench: tb_spatial_2dfft
// Drives 3 quarter-wavelength planar array IQ scenarios through the Vivado
// spatial_2dfft_bd_wrapper (Row xfft:9.1 -> Ping-Pong BRAM Transpose ->
// Col xfft:9.1 -> Pipelined I^2+Q^2 Power Detector) and dumps the 64x64 power
// heatmaps to hex files for Python bit-accurate comparison.
//////////////////////////////////////////////////////////////////////////////////

module tb_spatial_2dfft;

    localparam integer N_FFT      = 64;
    localparam integer FRAME_SIZE = N_FFT * N_FFT; // 4096
    localparam integer NUM_FRAMES = 4;

    reg         aclk    = 1'b0;
    reg         aresetn = 1'b0;

    reg  [31:0] s_axis_iq_tdata  = 32'd0;
    reg         s_axis_iq_tvalid = 1'b0;
    wire        s_axis_iq_tready;
    reg         s_axis_iq_tlast  = 1'b0;

    wire [31:0] m_axis_pwr_tdata;
    wire        m_axis_pwr_tvalid;
    reg         m_axis_pwr_tready = 1'b1;
    wire        m_axis_pwr_tlast;

    wire        row_ovflo;
    wire        col_ovflo;

    // 100 MHz clock (10 ns period)
    always #5 aclk = ~aclk;

    // DUT: Vivado IP Integrator Block Design Wrapper (with on-FPGA 2D Hann window enabled)
    spatial_2dfft_bd_wrapper dut (
        .aclk              (aclk),
        .aresetn           (aresetn),
        .win_en            (1'b1),
        .s_axis_iq_tdata   (s_axis_iq_tdata),
        .s_axis_iq_tvalid  (s_axis_iq_tvalid),
        .s_axis_iq_tready  (s_axis_iq_tready),
        .s_axis_iq_tlast   (s_axis_iq_tlast),
        .m_axis_pwr_tdata  (m_axis_pwr_tdata),
        .m_axis_pwr_tvalid (m_axis_pwr_tvalid),
        .m_axis_pwr_tready (m_axis_pwr_tready),
        .m_axis_pwr_tlast  (m_axis_pwr_tlast),
        .row_ovflo         (row_ovflo),
        .col_ovflo         (col_ovflo)
    );

    reg [31:0] stim_mem [0:NUM_FRAMES-1][0:FRAME_SIZE-1];
    reg [31:0] out_mem  [0:NUM_FRAMES-1][0:FRAME_SIZE-1];

    integer ovflo_row_cnt = 0;
    integer ovflo_col_cnt = 0;
    integer rx_frame      = 0;
    integer rx_idx        = 0;
    integer tlast_ok_cnt  = 0;

    // Monitor overflow flags
    always @(posedge aclk) begin
        if (aresetn) begin
            if (row_ovflo) ovflo_row_cnt <= ovflo_row_cnt + 1;
            if (col_ovflo) ovflo_col_cnt <= ovflo_col_cnt + 1;
        end
    end

    // Periodic downstream backpressure to verify lossless AXI4-Stream flow control
    integer cyc_cnt = 0;
    always @(posedge aclk) begin
        if (!aresetn) begin
            cyc_cnt           <= 0;
            m_axis_pwr_tready <= 1'b0;
        end else begin
            cyc_cnt <= cyc_cnt + 1;
            // Apply occasional backpressure stalls (1 in every 17 cycles)
            m_axis_pwr_tready <= ((cyc_cnt % 17) != 0);
        end
    end

    // Capture output power heatmap frames
    always @(posedge aclk) begin
        if (aresetn && m_axis_pwr_tvalid && m_axis_pwr_tready) begin
            if (rx_frame < NUM_FRAMES) begin
                out_mem[rx_frame][rx_idx] <= m_axis_pwr_tdata;
                if (rx_idx == FRAME_SIZE - 1) begin
                    if (m_axis_pwr_tlast) tlast_ok_cnt <= tlast_ok_cnt + 1;
                    $display("[%0t] Captured Frame %0d complete (4096 bins, TLAST=%0b)",
                             $time, rx_frame, m_axis_pwr_tlast);
                    rx_idx   <= 0;
                    rx_frame <= rx_frame + 1;
                end else begin
                    rx_idx <= rx_idx + 1;
                end
            end
        end
    end

    task automatic send_frame(input integer f_idx);
        integer i;
        begin
            $display("[%0t] Streaming Frame %0d (4096 IQ samples)...", $time, f_idx);
            i = 0;
            while (i < FRAME_SIZE) begin
                @(negedge aclk);
                s_axis_iq_tvalid = 1'b1;
                s_axis_iq_tdata  = stim_mem[f_idx][i];
                s_axis_iq_tlast  = ((i % N_FFT) == (N_FFT - 1));
                @(posedge aclk);
                if (s_axis_iq_tready) begin
                    i = i + 1;
                end
            end
            @(negedge aclk);
            s_axis_iq_tvalid = 1'b0;
            s_axis_iq_tlast  = 1'b0;
        end
    endtask

    integer f, k, fd;
    string fname;

    initial begin
        $readmemh("SIM_DIR_PLACEHOLDER/stim_s0.hex", stim_mem[0]);
        $readmemh("SIM_DIR_PLACEHOLDER/stim_s1.hex", stim_mem[1]);
        $readmemh("SIM_DIR_PLACEHOLDER/stim_s2.hex", stim_mem[2]);
        $readmemh("SIM_DIR_PLACEHOLDER/stim_s3.hex", stim_mem[3]);

        // Hold reset for 20 cycles (Xilinx xfft requires >= 2 cycles active-low)
        repeat (20) @(posedge aclk);
        aresetn = 1'b1;
        repeat (10) @(posedge aclk);

        // Stream all 4 scenarios back-to-back (tests ping-pong transpose!)
        send_frame(0);
        send_frame(1);
        send_frame(2);
        send_frame(3);

        // Wait for all 3 output frames to drain
        wait (rx_frame == NUM_FRAMES);
        repeat (20) @(posedge aclk);

        // Write captured outputs to hex files
        for (f = 0; f < NUM_FRAMES; f = f + 1) begin
            $sformat(fname, "SIM_DIR_PLACEHOLDER/sim_out_s%0d.hex", f);
            fd = $fopen(fname, "w");
            for (k = 0; k < FRAME_SIZE; k = k + 1) begin
                $fwrite(fd, "%08x\n", out_mem[f][k]);
            end
            $fclose(fd);
        end

        $display("========================================================");
        $display("SIMULATION SUMMARY:");
        $display("  Frames captured : %0d / %0d", rx_frame, NUM_FRAMES);
        $display("  Frame TLAST OK  : %0d / %0d", tlast_ok_cnt, NUM_FRAMES);
        $display("  Row FFT ovflo   : %0d", ovflo_row_cnt);
        $display("  Col FFT ovflo   : %0d", ovflo_col_cnt);
        $display("========================================================");
        if (rx_frame == NUM_FRAMES && tlast_ok_cnt == NUM_FRAMES &&
            ovflo_row_cnt == 0 && ovflo_col_cnt == 0) begin
            $display("PASS: All 4 2D FFT frames completed with zero overflow.");
        end else begin
            $display("FAIL: Check counts/overflows above.");
        end
        $finish;
    end

endmodule
