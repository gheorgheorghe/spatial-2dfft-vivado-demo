################################################################################
# Vivado 2024.2 Reproducible Build & Simulation Script
# Project : Streaming 2D Spatial FFT Phased-Array Angle-of-Arrival Heatmap Demo
# Pipeline: s_axis_iq -> axis_hann_window_64x64 -> xfft_row (64-pt) ->
#           axis_transpose_64x64 -> xfft_col (64-pt) -> axis_mag2_power -> m_axis_pwr
#
# Usage (no specific FPGA board required — works with any installed Xilinx part):
#   vivado -mode batch -source scripts/build_vivado_bd.tcl
#   vivado -mode batch -source scripts/build_vivado_bd.tcl -tclargs <part_name>
#   vivado -mode batch -source scripts/build_vivado_bd.tcl -tclargs auto sim_only
################################################################################

set script_dir [file dirname [file normalize [info script]]]
set proj_root  [file normalize "$script_dir/.."]
set vivado_dir "$proj_root/vivado"
set rtl_dir    "$proj_root/rtl"
set sim_dir    "$proj_root/sim"
set rep_dir    "$proj_root/reports"

set proj_name  "spatial_2dfft_demo"

# Optional CLI arguments:
#   argv[0]: FPGA part name or "auto" (default: auto-detect any installed part)
#   argv[1]: "sim_only", "synth_only", or "full" (default: full = xsim + synth_1 + routed impl_1)
set req_part "auto"
set run_mode "full"
if {[llength $argv] >= 1 && [lindex $argv 0] ne ""} { set req_part [lindex $argv 0] }
if {[llength $argv] >= 2 && [lindex $argv 1] ne ""} { set run_mode [lindex $argv 1] }

set target_part ""
if {$req_part ne "auto"} {
    if {[llength [get_parts -quiet $req_part]] > 0} {
        set target_part $req_part
    } else {
        puts "WARNING: Requested part '$req_part' not installed; falling back to auto-detect."
    }
}
if {$target_part eq ""} {
    set part_candidates [list \
        "xczu1cg-sbva484-1-e" \
        "xczu28dr-ffvg1517-2-e" \
        "xczu7ev-ffvc1156-2-e" \
        "xczu11eg-ffvb1517-1-e" \
        "xc7a100tcsg324-1" \
        "xc7k325tffg900-2" \
        "xc7z020clg400-1" \
    ]
    foreach p $part_candidates {
        if {[llength [get_parts -quiet $p]] > 0} {
            set target_part $p
            break
        }
    }
}
if {$target_part eq ""} {
    set all_parts [get_parts]
    if {[llength $all_parts] == 0} {
        error "No Xilinx FPGA device parts are installed in this Vivado installation."
    }
    set target_part [lindex $all_parts 0]
}
puts "INFO: Selected target FPGA part: $target_part (mode: $run_mode)"

file mkdir $vivado_dir
file mkdir $rep_dir

# Create fresh Vivado project
create_project -force $proj_name "$vivado_dir/$proj_name" -part $target_part

# Add synthesizable RTL modules
add_files -norecurse [list \
    "$rtl_dir/axis_hann_window_64x64.v" \
    "$rtl_dir/axis_transpose_64x64.v" \
    "$rtl_dir/axis_mag2_power.v" \
]

# Create IP Integrator Block Design
create_bd_design "spatial_2dfft_bd"

# External clock and active-low reset ports (250 MHz nominal fabric target)
set aclk [create_bd_port -dir I -type clk -freq_hz 250000000 aclk]
set aresetn [create_bd_port -dir I -type rst aresetn]
set_property CONFIG.POLARITY ACTIVE_LOW $aresetn

# External AXI4-Stream ports (IQ input, Power heatmap output)
set s_axis_iq  [create_bd_intf_port -mode Slave  -vlnv xilinx.com:interface:axis_rtl:1.0 s_axis_iq]
set m_axis_pwr [create_bd_intf_port -mode Master -vlnv xilinx.com:interface:axis_rtl:1.0 m_axis_pwr]
set_property -dict [list CONFIG.TDATA_NUM_BYTES {4} CONFIG.HAS_TLAST {1} CONFIG.HAS_TREADY {1}] $s_axis_iq
set_property CONFIG.ASSOCIATED_BUSIF {s_axis_iq:m_axis_pwr} $aclk

# Control & overflow status ports
set win_en    [create_bd_port -dir I win_en]
set row_ovflo [create_bd_port -dir O row_ovflo]
set col_ovflo [create_bd_port -dir O col_ovflo]

# 0. Streaming 2D Separable Hann Window (RTL Module Reference)
set hann_win_0 [create_bd_cell -type module -reference axis_hann_window_64x64 hann_win_0]

# 1. Row FFT: Xilinx Fast Fourier Transform IP v9.1 (64-pt Pipelined Streaming)
set xfft_row [create_bd_cell -type ip -vlnv xilinx.com:ip:xfft:9.1 xfft_row]
set_property -dict [list \
    CONFIG.transform_length {64} \
    CONFIG.implementation_options {pipelined_streaming_io} \
    CONFIG.data_format {fixed_point} \
    CONFIG.input_width {16} \
    CONFIG.phase_factor_width {16} \
    CONFIG.scaling_options {scaled} \
    CONFIG.rounding_modes {convergent_rounding} \
    CONFIG.output_ordering {natural_order} \
    CONFIG.aresetn {true} \
    CONFIG.throttle_scheme {nonrealtime} \
    CONFIG.xk_index {false} \
    CONFIG.ovflo {true} \
    CONFIG.number_of_stages_using_block_ram_for_data_and_phase_factors {0} \
] $xfft_row

# 2. Ping-Pong 64x64 BRAM Matrix Transpose (RTL Module Reference)
set transpose_0 [create_bd_cell -type module -reference axis_transpose_64x64 transpose_0]

# 3. Column FFT: Xilinx Fast Fourier Transform IP v9.1 (64-pt Pipelined Streaming)
set xfft_col [create_bd_cell -type ip -vlnv xilinx.com:ip:xfft:9.1 xfft_col]
set_property -dict [list \
    CONFIG.transform_length {64} \
    CONFIG.implementation_options {pipelined_streaming_io} \
    CONFIG.data_format {fixed_point} \
    CONFIG.input_width {16} \
    CONFIG.phase_factor_width {16} \
    CONFIG.scaling_options {scaled} \
    CONFIG.rounding_modes {convergent_rounding} \
    CONFIG.output_ordering {natural_order} \
    CONFIG.aresetn {true} \
    CONFIG.throttle_scheme {nonrealtime} \
    CONFIG.xk_index {false} \
    CONFIG.ovflo {true} \
    CONFIG.number_of_stages_using_block_ram_for_data_and_phase_factors {0} \
] $xfft_col

# 4. Pipelined I^2 + Q^2 Power Detector (RTL Module Reference)
set mag2_pwr_0 [create_bd_cell -type module -reference axis_mag2_power mag2_pwr_0]

# 5. Constant FFT Configuration Driver:
#    bit[0]   = FWD_INV = 1 (Forward FFT)
#    bit[6:1] = SCALE_SCH = 6'b01_01_01 (divide by 2 per stage = /8 per 1D FFT, /64 total)
#    8-bit value = 8'b0010_1011 = 0x2B = 43
set cfg_width [get_property CONFIG.s_axis_config_tdata_width $xfft_row]
if {$cfg_width eq ""} { set cfg_width 8 }
puts "INFO: xfft s_axis_config_tdata width = $cfg_width"

set cfg_data [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 fft_cfg_tdata]
set_property -dict [list CONFIG.CONST_WIDTH $cfg_width CONFIG.CONST_VAL {43}] $cfg_data

set cfg_valid [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 fft_cfg_tvalid]
set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {1}] $cfg_valid

# Connect AXI4-Stream Data Pipeline
connect_bd_intf_net $s_axis_iq [get_bd_intf_pins hann_win_0/s_axis]
connect_bd_intf_net [get_bd_intf_pins hann_win_0/m_axis]       [get_bd_intf_pins xfft_row/S_AXIS_DATA]
connect_bd_intf_net [get_bd_intf_pins xfft_row/M_AXIS_DATA]    [get_bd_intf_pins transpose_0/s_axis]
connect_bd_intf_net [get_bd_intf_pins transpose_0/m_axis]      [get_bd_intf_pins xfft_col/S_AXIS_DATA]
connect_bd_intf_net [get_bd_intf_pins xfft_col/M_AXIS_DATA]    [get_bd_intf_pins mag2_pwr_0/s_axis]
connect_bd_intf_net [get_bd_intf_pins mag2_pwr_0/m_axis]       $m_axis_pwr
connect_bd_net $win_en [get_bd_pins hann_win_0/win_en]

# Connect FFT config ports
connect_bd_net [get_bd_pins fft_cfg_tdata/dout]  [get_bd_pins xfft_row/s_axis_config_tdata]  [get_bd_pins xfft_col/s_axis_config_tdata]
connect_bd_net [get_bd_pins fft_cfg_tvalid/dout] [get_bd_pins xfft_row/s_axis_config_tvalid] [get_bd_pins xfft_col/s_axis_config_tvalid]

# Connect overflow monitoring flags (M_AXIS_STATUS[0] is OVFLO when ovflo=true, or event_fft_overflow)
# Note: in xfft v9.1, M_AXIS_STATUS[0] = OVFLO and m_axis_status_tready can be tied high
set stat_rdy [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 stat_tready_hi]
set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {1}] $stat_rdy
connect_bd_net [get_bd_pins stat_tready_hi/dout] [get_bd_pins xfft_row/m_axis_status_tready] [get_bd_pins xfft_col/m_axis_status_tready]

set slice_row_ovf [create_bd_cell -type ip -vlnv xilinx.com:ip:xlslice:1.0 slice_row_ovf]
set_property -dict [list CONFIG.DIN_WIDTH {8} CONFIG.DIN_FROM {0} CONFIG.DIN_TO {0}] $slice_row_ovf
connect_bd_net [get_bd_pins xfft_row/m_axis_status_tdata] [get_bd_pins slice_row_ovf/Din]
connect_bd_net [get_bd_pins slice_row_ovf/Dout] $row_ovflo

set slice_col_ovf [create_bd_cell -type ip -vlnv xilinx.com:ip:xlslice:1.0 slice_col_ovf]
set_property -dict [list CONFIG.DIN_WIDTH {8} CONFIG.DIN_FROM {0} CONFIG.DIN_TO {0}] $slice_col_ovf
connect_bd_net [get_bd_pins xfft_col/m_axis_status_tdata] [get_bd_pins slice_col_ovf/Din]
connect_bd_net [get_bd_pins slice_col_ovf/Dout] $col_ovflo

# Connect Clocks and Resets
connect_bd_net $aclk \
    [get_bd_pins hann_win_0/aclk] \
    [get_bd_pins xfft_row/aclk] \
    [get_bd_pins transpose_0/aclk] \
    [get_bd_pins xfft_col/aclk] \
    [get_bd_pins mag2_pwr_0/aclk]

connect_bd_net $aresetn \
    [get_bd_pins hann_win_0/aresetn] \
    [get_bd_pins xfft_row/aresetn] \
    [get_bd_pins transpose_0/aresetn] \
    [get_bd_pins xfft_col/aresetn] \
    [get_bd_pins mag2_pwr_0/aresetn]

# Validate, beautify, and save Block Design
regenerate_bd_layout
validate_bd_design
save_bd_design

# Add 250 MHz OOC timing constraint (4.0 ns period, board/pin-agnostic)
set xdc_file "$vivado_dir/timing.xdc"
set fp_xdc [open $xdc_file w]
puts $fp_xdc "create_clock -period 4.000 -name aclk \[get_ports aclk\]"
close $fp_xdc
add_files -fileset constrs_1 -norecurse $xdc_file
set_property USED_IN {synthesis implementation out_of_context} [get_files $xdc_file]

# Generate HDL wrapper and output products (including simulation models)
set bd_file [get_files spatial_2dfft_bd.bd]
generate_target all $bd_file
make_wrapper -files $bd_file -top
set wrapper_file "$vivado_dir/$proj_name/$proj_name.gen/sources_1/bd/spatial_2dfft_bd/hdl/spatial_2dfft_bd_wrapper.v"
add_files -norecurse $wrapper_file
set_property top spatial_2dfft_bd_wrapper [current_fileset]

# Prepare testbench with resolved absolute sim_dir path
set tb_src "$sim_dir/tb_spatial_2dfft.sv"
set tb_gen "$vivado_dir/tb_spatial_2dfft_resolved.sv"
set fp_in  [open $tb_src r]
set tb_txt [read $fp_in]
close $fp_in
set tb_txt [string map [list "SIM_DIR_PLACEHOLDER" $sim_dir] $tb_txt]
set fp_out [open $tb_gen w]
puts -nonewline $fp_out $tb_txt
close $fp_out

add_files -fileset sim_1 -norecurse $tb_gen
if {[file exists "$sim_dir/tb_spatial_2dfft.wcfg"]} {
    add_files -fileset sim_1 -norecurse "$sim_dir/tb_spatial_2dfft.wcfg"
}
set_property top tb_spatial_2dfft [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1

# Run Vivado xsim behavioral simulation
puts "INFO: Launching Vivado xsim behavioral simulation..."
launch_simulation
run all
close_sim

if {$run_mode ne "sim_only"} {
    # Configure Out-Of-Context (OOC) mode so synthesis + routed implementation run cleanly
    # on any Xilinx FPGA part with zero board-specific pin assignments.
    set_property -name {STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS} -value {-mode out_of_context} -objects [get_runs synth_1]

    puts "INFO: Running Vivado Synthesis (OOC, 250 MHz target)..."
    launch_runs synth_1 -jobs 4
    wait_on_run synth_1
    open_run synth_1 -name synth_1
    report_utilization -file "$rep_dir/utilization_synth.txt"
    report_timing_summary -file "$rep_dir/timing_synth.txt"
    close_design

    if {$run_mode eq "full"} {
        puts "INFO: Running Vivado Routed Implementation (opt_design / place_design / route_design)..."
        set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
        launch_runs impl_1 -jobs 4
        wait_on_run impl_1
        open_run impl_1 -name impl_1
        report_utilization -file "$rep_dir/utilization_impl.txt"
        report_timing_summary -file "$rep_dir/timing_impl.txt"
        set wns [get_property STATS.WNS [get_runs impl_1]]
        set whs [get_property STATS.WHS [get_runs impl_1]]
        puts "INFO: Post-Route Timing @ 250 MHz: WNS = $wns ns, WHS = $whs ns"
        if {$wns < 0.0 || $whs < 0.0} {
            error "ERROR: Routed timing failed (WNS=$wns ns, WHS=$whs ns)!"
        }
        close_design
        puts "INFO: Vivado build, xsim verification, synth_1, and routed impl_1 complete!"
    } else {
        puts "INFO: Vivado build, xsim verification, and synth_1 complete!"
    }
} else {
    puts "INFO: Vivado build and xsim verification complete (sim_only mode)!"
}
exit
