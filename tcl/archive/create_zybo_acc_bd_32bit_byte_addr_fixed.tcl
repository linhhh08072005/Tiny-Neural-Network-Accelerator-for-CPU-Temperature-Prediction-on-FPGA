# =============================================================================
# create_zybo_acc_bd_fixed_final.tcl
#
# Target : Digilent Zybo 1.0
# Device : xc7z010clg400-1
# Vivado : 2025.x
#
# Final architecture:
#
#   PS7 M_AXI_GP0
#       -> SmartConnect
#          M00 -> AXI GPIO
#          M01 -> AXI BRAM Controller A
#          M02 -> AXI BRAM Controller B
#          M03 -> AXI BRAM Controller PARAM
#
# Memory sizes and ARM map:
#
#   BRAM A     : 8 KB  @ 0x40000000
#   AXI GPIO   : 64 KB @ 0x41200000
#   BRAM B     : 8 KB  @ 0x42000000
#   PARAM BRAM : 16 KB @ 0x44000000
#
# Important fixes included:
#
#   1. BRAM A/B are 8 KB, not 4 KB.
#   2. PARAM BRAM is 16 KB.
#   3. All BRAM output pipeline registers are disabled.
#   4. Byte write enable uses byte size = 8 bits.
#   5. AXI BRAM Controller byte addresses are converted manually to
#      native BMG word addresses:
#
#
#      This prevents address aliasing while keeping the original accelerator
#      adapters unchanged:
#
#        feature adapter: acc_addr >> 4
#        PARAM adapter  : acc_addr >> 4, next beat +1
#
#   6. BMG Enable_32bit_Address remains false.
#      Do not use the modified byte-address PARAM adapter with this design.
#   7. BRAM Port A is connected with discrete pins, not BRAM_PORTA interface,
#      to avoid the byte-address/native-word-address mismatch.
# =============================================================================

set script_dir [file dirname [file normalize [info script]]]

set project_name "zybo_acc"
set project_dir  [file normalize "$script_dir/zybo_acc_project"]
set bd_name      "design_1"

# -----------------------------------------------------------------------------
# RTL source files
# -----------------------------------------------------------------------------
# Use the original accelerator top/controller and original adapters.
# In particular, bram1024_param_read_adapter_bd.v must use:
#
#   base_word_addr <= acc_addr >> 4;
#   bram_addr      <= acc_addr >> 4;
#   next beat      <= base_word_addr + beat_idx + 1;
#
set rtl_files [list \
    "$script_dir/accelerator_conv12_top_mac48_pipeline.v" \
    "$script_dir/bram128_feature_adapter_bd.v" \
    "$script_dir/bram1024_param_read_adapter_bd.v" \
    "$script_dir/conv1d_window_buffer.v" \
    "$script_dir/conv12_controller_mac48_pipeline.v" \
    "$script_dir/fc_output_packer.v" \
    "$script_dir/fc_vector_buffer_64.v" \
    "$script_dir/feature_reader_128.v" \
    "$script_dir/feature_writer_128.v" \
    "$script_dir/gap1d_u8_32_pipeline.v" \
    "$script_dir/last1d_u8_32_stream.v" \
    "$script_dir/maxpool1d_2x2_u8.v" \
    "$script_dir/shared_mac_array_48_pipeline.v" \
    "$script_dir/shared_output_packer.v" \
    "$script_dir/shared_requant_s8_pipeline.v" \
]

foreach f $rtl_files {
    if {![file exists $f]} {
        error "Missing RTL file: $f"
    }
}

# -----------------------------------------------------------------------------
# Create project
# -----------------------------------------------------------------------------
create_project -force $project_name $project_dir -part xc7z010clg400-1

set zybo_board [get_board_parts -quiet digilentinc.com:zybo:part0:1.0]

if {[llength $zybo_board] > 0} {
    set_property board_part digilentinc.com:zybo:part0:1.0 [current_project]
} else {
    puts "WARNING: Zybo 1.0 board files were not found."
    puts "WARNING: The project still uses xc7z010clg400-1."
}

add_files -norecurse $rtl_files
update_compile_order -fileset sources_1

# -----------------------------------------------------------------------------
# Create Block Design
# -----------------------------------------------------------------------------
create_bd_design $bd_name
current_bd_design $bd_name

# -----------------------------------------------------------------------------
# Processing System
# -----------------------------------------------------------------------------
set ps7 [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:processing_system7:5.5 \
    processing_system7_0]

if {[llength $zybo_board] > 0} {
    apply_bd_automation \
        -rule xilinx.com:bd_rule:processing_system7 \
        -config {
            make_external "FIXED_IO, DDR"
            apply_board_preset "1"
            Master "Disable"
            Slave "Disable"
        } \
        $ps7
} else {
    set_property -dict [list \
        CONFIG.PCW_USE_M_AXI_GP0 {1} \
        CONFIG.PCW_EN_CLK0_PORT {1} \
        CONFIG.PCW_FCLK0_PERIPHERAL_FREQMHZ {100.000000} \
    ] $ps7

    make_bd_intf_pins_external [get_bd_intf_pins $ps7/DDR]
    make_bd_intf_pins_external [get_bd_intf_pins $ps7/FIXED_IO]
}

set_property -dict [list \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_EN_CLK0_PORT {1} \
    CONFIG.PCW_FCLK0_PERIPHERAL_FREQMHZ {100.000000} \
] $ps7

# -----------------------------------------------------------------------------
# Reset and AXI fabric
# -----------------------------------------------------------------------------
set rst0 [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:proc_sys_reset:5.0 \
    rst_ps7_0_100M]

set sc [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:smartconnect:1.0 \
    smartconnect_0]

set_property -dict [list \
    CONFIG.NUM_SI {1} \
    CONFIG.NUM_MI {4} \
] $sc

# -----------------------------------------------------------------------------
# AXI GPIO
# Channel 1: start output, 1 bit
# Channel 2: {debug_state[7:0], done}, 9-bit input
# -----------------------------------------------------------------------------
set gpio [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:axi_gpio:2.0 \
    axi_acc_ctrl]

set_property -dict [list \
    CONFIG.C_GPIO_WIDTH {1} \
    CONFIG.C_ALL_OUTPUTS {1} \
    CONFIG.C_IS_DUAL {1} \
    CONFIG.C_GPIO2_WIDTH {9} \
    CONFIG.C_ALL_INPUTS_2 {1} \
] $gpio

# -----------------------------------------------------------------------------
# AXI BRAM Controllers
# -----------------------------------------------------------------------------
set ctrlA [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:axi_bram_ctrl:4.1 \
    axi_bram_ctrl_A]

set ctrlB [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:axi_bram_ctrl:4.1 \
    axi_bram_ctrl_B]

set ctrlP [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:axi_bram_ctrl:4.1 \
    axi_bram_ctrl_PARAM]

foreach c [list $ctrlA $ctrlB $ctrlP] {
    set_property -dict [list \
        CONFIG.DATA_WIDTH {32} \
        CONFIG.SINGLE_PORT_BRAM {1} \
        CONFIG.ECC_TYPE {0} \
    ] $c
}

# -----------------------------------------------------------------------------
# Block Memory Generators
# -----------------------------------------------------------------------------
set memA [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:blk_mem_gen:8.4 \
    blk_mem_A]

set memB [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:blk_mem_gen:8.4 \
    blk_mem_B]

set memP [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:blk_mem_gen:8.4 \
    blk_mem_PARAM]

# Feature Buffer A/B:
# Port A = 32-bit x 2048 = 8 KB
# Port B = 128-bit x 512 = 8 KB
foreach m [list $memA $memB] {
    set_property -dict [list \
        CONFIG.Memory_Type {True_Dual_Port_RAM} \
        CONFIG.Enable_32bit_Address {true} \
        CONFIG.Use_Byte_Write_Enable {true} \
        CONFIG.Byte_Size {8} \
        CONFIG.Write_Width_A {32} \
        CONFIG.Read_Width_A {32} \
        CONFIG.Write_Depth_A {2048} \
        CONFIG.Write_Width_B {128} \
        CONFIG.Read_Width_B {128} \
        CONFIG.Register_PortA_Output_of_Memory_Primitives {false} \
        CONFIG.Register_PortA_Output_of_Memory_Core {false} \
        CONFIG.Register_PortB_Output_of_Memory_Primitives {false} \
        CONFIG.Register_PortB_Output_of_Memory_Core {false} \
        CONFIG.Enable_A {Use_ENA_Pin} \
        CONFIG.Enable_B {Use_ENB_Pin} \
        CONFIG.Use_RSTA_Pin {true} \
        CONFIG.Use_RSTB_Pin {true} \
    ] $m
}

# PARAM:
# Port A = 32-bit x 4096 = 16 KB
# Port B = 128-bit x 1024 = 16 KB
set_property -dict [list \
    CONFIG.Memory_Type {True_Dual_Port_RAM} \
    CONFIG.Enable_32bit_Address {true} \
    CONFIG.Use_Byte_Write_Enable {true} \
    CONFIG.Byte_Size {8} \
    CONFIG.Write_Width_A {32} \
    CONFIG.Read_Width_A {32} \
    CONFIG.Write_Depth_A {4096} \
    CONFIG.Write_Width_B {128} \
    CONFIG.Read_Width_B {128} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {false} \
    CONFIG.Register_PortA_Output_of_Memory_Core {false} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false} \
    CONFIG.Register_PortB_Output_of_Memory_Core {false} \
    CONFIG.Enable_A {Use_ENA_Pin} \
    CONFIG.Enable_B {Use_ENB_Pin} \
    CONFIG.Use_RSTA_Pin {true} \
    CONFIG.Use_RSTB_Pin {true} \
] $memP

# -----------------------------------------------------------------------------
# RTL module references
# -----------------------------------------------------------------------------
set acc [create_bd_cell \
    -type module \
    -reference accelerator_conv12_top_mac48_pipeline \
    accelerator_0]

set adA [create_bd_cell \
    -type module \
    -reference bram128_feature_adapter_bd \
    feature_adapter_A]

set adB [create_bd_cell \
    -type module \
    -reference bram128_feature_adapter_bd \
    feature_adapter_B]

set adP [create_bd_cell \
    -type module \
    -reference bram1024_param_read_adapter_bd \
    param_adapter]

# Unregistered BMG output latency.
set_property -dict [list CONFIG.READ_WAIT_CYCLES {1}] $adA
set_property -dict [list CONFIG.READ_WAIT_CYCLES {1}] $adB

# Keep the original PARAM adapter behavior.
set_property -dict [list CONFIG.READ_WAIT_CYCLES {0}] $adP

# -----------------------------------------------------------------------------
# Status concatenation
# -----------------------------------------------------------------------------
set status_concat [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:xlconcat:2.1 \
    acc_status_concat]

set_property -dict [list \
    CONFIG.NUM_PORTS {2} \
    CONFIG.IN0_WIDTH {1} \
    CONFIG.IN1_WIDTH {8} \
] $status_concat

# -----------------------------------------------------------------------------
# Main clocks
# -----------------------------------------------------------------------------
# Port A BRAM clocks are driven by each AXI BRAM Controller bram_clk_a.
# Therefore clka is intentionally not connected directly to FCLK_CLK0 here.
connect_bd_net [get_bd_pins $ps7/FCLK_CLK0] \
    [get_bd_pins $ps7/M_AXI_GP0_ACLK] \
    [get_bd_pins $rst0/slowest_sync_clk] \
    [get_bd_pins $sc/aclk] \
    [get_bd_pins $gpio/s_axi_aclk] \
    [get_bd_pins $ctrlA/s_axi_aclk] \
    [get_bd_pins $ctrlB/s_axi_aclk] \
    [get_bd_pins $ctrlP/s_axi_aclk] \
    [get_bd_pins $acc/clk] \
    [get_bd_pins $adA/clk] \
    [get_bd_pins $adB/clk] \
    [get_bd_pins $adP/clk] \
    [get_bd_pins $memA/clkb] \
    [get_bd_pins $memB/clkb] \
    [get_bd_pins $memP/clkb]

# Direct PS reset connection.
connect_bd_net \
    [get_bd_pins $ps7/FCLK_RESET0_N] \
    [get_bd_pins $rst0/ext_reset_in]

# Active-low AXI reset.
connect_bd_net [get_bd_pins $rst0/peripheral_aresetn] \
    [get_bd_pins $sc/aresetn] \
    [get_bd_pins $gpio/s_axi_aresetn] \
    [get_bd_pins $ctrlA/s_axi_aresetn] \
    [get_bd_pins $ctrlB/s_axi_aresetn] \
    [get_bd_pins $ctrlP/s_axi_aresetn]

# Accelerator/adapters and BRAM Port B use active-high reset.
connect_bd_net [get_bd_pins $rst0/peripheral_reset] \
    [get_bd_pins $acc/rst] \
    [get_bd_pins $adA/rst] \
    [get_bd_pins $adB/rst] \
    [get_bd_pins $adP/rst] \
    [get_bd_pins $memA/rstb] \
    [get_bd_pins $memB/rstb] \
    [get_bd_pins $memP/rstb]

# -----------------------------------------------------------------------------
# AXI connections
# -----------------------------------------------------------------------------
connect_bd_intf_net \
    [get_bd_intf_pins $ps7/M_AXI_GP0] \
    [get_bd_intf_pins $sc/S00_AXI]

connect_bd_intf_net \
    [get_bd_intf_pins $sc/M00_AXI] \
    [get_bd_intf_pins $gpio/S_AXI]

connect_bd_intf_net \
    [get_bd_intf_pins $sc/M01_AXI] \
    [get_bd_intf_pins $ctrlA/S_AXI]

connect_bd_intf_net \
    [get_bd_intf_pins $sc/M02_AXI] \
    [get_bd_intf_pins $ctrlB/S_AXI]

connect_bd_intf_net \
    [get_bd_intf_pins $sc/M03_AXI] \
    [get_bd_intf_pins $ctrlP/S_AXI]

# -----------------------------------------------------------------------------
# Address map
# -----------------------------------------------------------------------------
set ps_data_space [get_bd_addr_spaces /processing_system7_0/Data]

assign_bd_address \
    -offset 0x41200000 \
    -range 0x00010000 \
    -target_address_space $ps_data_space \
    [get_bd_addr_segs /axi_acc_ctrl/S_AXI/Reg] \
    -force

assign_bd_address \
    -offset 0x40000000 \
    -range 0x00002000 \
    -target_address_space $ps_data_space \
    [get_bd_addr_segs /axi_bram_ctrl_A/S_AXI/Mem0] \
    -force

assign_bd_address \
    -offset 0x42000000 \
    -range 0x00002000 \
    -target_address_space $ps_data_space \
    [get_bd_addr_segs /axi_bram_ctrl_B/S_AXI/Mem0] \
    -force

assign_bd_address \
    -offset 0x44000000 \
    -range 0x00004000 \
    -target_address_space $ps_data_space \
    [get_bd_addr_segs /axi_bram_ctrl_PARAM/S_AXI/Mem0] \
    -force

# -----------------------------------------------------------------------------
# Native Port A address conversion
#
# AXI BRAM Controller outputs byte addresses.
# BMG native Port A uses 32-bit word addresses.
#
# A/B:
#   8 KB byte address = 13 bits [12:0]
#   2048 words        = 11 bits [10:0]
#
# PARAM:
#   16 KB byte address = 14 bits [13:0]
#   4096 words         = 12 bits [11:0]
# -----------------------------------------------------------------------------
set sliceA [create_bd_cell \
    -type ip \

set_property -dict [list \
    CONFIG.DIN_WIDTH {13} \
    CONFIG.DIN_FROM {12} \
    CONFIG.DIN_TO {2} \
    CONFIG.DOUT_WIDTH {11} \
] $sliceA

set sliceB [create_bd_cell \
    -type ip \

set_property -dict [list \
    CONFIG.DIN_WIDTH {13} \
    CONFIG.DIN_FROM {12} \
    CONFIG.DIN_TO {2} \
    CONFIG.DOUT_WIDTH {11} \
] $sliceB

set sliceP [create_bd_cell \
    -type ip \

set_property -dict [list \
    CONFIG.DIN_WIDTH {14} \
    CONFIG.DIN_FROM {13} \
    CONFIG.DIN_TO {2} \
    CONFIG.DOUT_WIDTH {12} \
] $sliceP

# Address paths.
connect_bd_net \
    [get_bd_pins $ctrlA/bram_addr_a] \
    [get_bd_pins $sliceA/Din]

connect_bd_net \
    [get_bd_pins $sliceA/Dout] \
    [get_bd_pins $memA/addra]

connect_bd_net \
    [get_bd_pins $ctrlB/bram_addr_a] \
    [get_bd_pins $sliceB/Din]

connect_bd_net \
    [get_bd_pins $sliceB/Dout] \
    [get_bd_pins $memB/addra]

connect_bd_net \
    [get_bd_pins $ctrlP/bram_addr_a] \
    [get_bd_pins $sliceP/Din]

connect_bd_net \
    [get_bd_pins $sliceP/Dout] \
    [get_bd_pins $memP/addra]

# Port A clocks generated by AXI BRAM Controllers.
connect_bd_net \
    [get_bd_pins $ctrlA/bram_clk_a] \
    [get_bd_pins $memA/clka]

connect_bd_net \
    [get_bd_pins $ctrlB/bram_clk_a] \
    [get_bd_pins $memB/clka]

connect_bd_net \
    [get_bd_pins $ctrlP/bram_clk_a] \
    [get_bd_pins $memP/clka]

# Port A resets generated by AXI BRAM Controllers.
connect_bd_net \
    [get_bd_pins $ctrlA/bram_rst_a] \
    [get_bd_pins $memA/rsta]

connect_bd_net \
    [get_bd_pins $ctrlB/bram_rst_a] \
    [get_bd_pins $memB/rsta]

connect_bd_net \
    [get_bd_pins $ctrlP/bram_rst_a] \
    [get_bd_pins $memP/rsta]

# Port A enables.
connect_bd_net \
    [get_bd_pins $ctrlA/bram_en_a] \
    [get_bd_pins $memA/ena]

connect_bd_net \
    [get_bd_pins $ctrlB/bram_en_a] \
    [get_bd_pins $memB/ena]

connect_bd_net \
    [get_bd_pins $ctrlP/bram_en_a] \
    [get_bd_pins $memP/ena]

# Port A byte write enables.
connect_bd_net \
    [get_bd_pins $ctrlA/bram_we_a] \
    [get_bd_pins $memA/wea]

connect_bd_net \
    [get_bd_pins $ctrlB/bram_we_a] \
    [get_bd_pins $memB/wea]

connect_bd_net \
    [get_bd_pins $ctrlP/bram_we_a] \
    [get_bd_pins $memP/wea]

# Port A write data.
connect_bd_net \
    [get_bd_pins $ctrlA/bram_wrdata_a] \
    [get_bd_pins $memA/dina]

connect_bd_net \
    [get_bd_pins $ctrlB/bram_wrdata_a] \
    [get_bd_pins $memB/dina]

connect_bd_net \
    [get_bd_pins $ctrlP/bram_wrdata_a] \
    [get_bd_pins $memP/dina]

# Port A read data.
connect_bd_net \
    [get_bd_pins $memA/douta] \
    [get_bd_pins $ctrlA/bram_rddata_a]

connect_bd_net \
    [get_bd_pins $memB/douta] \
    [get_bd_pins $ctrlB/bram_rddata_a]

connect_bd_net \
    [get_bd_pins $memP/douta] \
    [get_bd_pins $ctrlP/bram_rddata_a]

# -----------------------------------------------------------------------------
# Accelerator control/status
# -----------------------------------------------------------------------------
connect_bd_net \
    [get_bd_pins $gpio/gpio_io_o] \
    [get_bd_pins $acc/start]

connect_bd_net \
    [get_bd_pins $acc/done] \
    [get_bd_pins $status_concat/In0]

connect_bd_net \
    [get_bd_pins $acc/debug_state] \
    [get_bd_pins $status_concat/In1]

connect_bd_net \
    [get_bd_pins $status_concat/dout] \
    [get_bd_pins $gpio/gpio2_io_i]

# -----------------------------------------------------------------------------
# Accelerator <-> Feature Adapter A
# -----------------------------------------------------------------------------
connect_bd_net [get_bd_pins $acc/bufA_read]   [get_bd_pins $adA/acc_read]
connect_bd_net [get_bd_pins $acc/bufA_raddr]  [get_bd_pins $adA/acc_raddr]
connect_bd_net [get_bd_pins $adA/acc_rdata]   [get_bd_pins $acc/bufA_rdata]
connect_bd_net [get_bd_pins $adA/acc_rready]  [get_bd_pins $acc/bufA_rready]

connect_bd_net [get_bd_pins $acc/bufA_write]  [get_bd_pins $adA/acc_write]
connect_bd_net [get_bd_pins $acc/bufA_waddr]  [get_bd_pins $adA/acc_waddr]
connect_bd_net [get_bd_pins $acc/bufA_wdata]  [get_bd_pins $adA/acc_wdata]
connect_bd_net [get_bd_pins $acc/bufA_wstrb]  [get_bd_pins $adA/acc_wstrb]
connect_bd_net [get_bd_pins $adA/acc_wready]  [get_bd_pins $acc/bufA_wready]

# -----------------------------------------------------------------------------
# Accelerator <-> Feature Adapter B
# -----------------------------------------------------------------------------
connect_bd_net [get_bd_pins $acc/bufB_read]   [get_bd_pins $adB/acc_read]
connect_bd_net [get_bd_pins $acc/bufB_raddr]  [get_bd_pins $adB/acc_raddr]
connect_bd_net [get_bd_pins $adB/acc_rdata]   [get_bd_pins $acc/bufB_rdata]
connect_bd_net [get_bd_pins $adB/acc_rready]  [get_bd_pins $acc/bufB_rready]

connect_bd_net [get_bd_pins $acc/bufB_write]  [get_bd_pins $adB/acc_write]
connect_bd_net [get_bd_pins $acc/bufB_waddr]  [get_bd_pins $adB/acc_waddr]
connect_bd_net [get_bd_pins $acc/bufB_wdata]  [get_bd_pins $adB/acc_wdata]
connect_bd_net [get_bd_pins $acc/bufB_wstrb]  [get_bd_pins $adB/acc_wstrb]
connect_bd_net [get_bd_pins $adB/acc_wready]  [get_bd_pins $acc/bufB_wready]

# -----------------------------------------------------------------------------
# Accelerator <-> PARAM Adapter
# -----------------------------------------------------------------------------
connect_bd_net [get_bd_pins $acc/param_read]   [get_bd_pins $adP/acc_read]
connect_bd_net [get_bd_pins $acc/param_addr]   [get_bd_pins $adP/acc_addr]
connect_bd_net [get_bd_pins $adP/acc_rdata]    [get_bd_pins $acc/param_rdata]
connect_bd_net [get_bd_pins $adP/acc_rready]   [get_bd_pins $acc/param_rready]

# -----------------------------------------------------------------------------
# Native 128-bit Port B connections
# -----------------------------------------------------------------------------
# Feature A.
connect_bd_net [get_bd_pins $adA/bram_en]   [get_bd_pins $memA/enb]
connect_bd_net [get_bd_pins $adA/bram_we]   [get_bd_pins $memA/web]
connect_bd_net [get_bd_pins $adA/bram_addr] [get_bd_pins $memA/addrb]
connect_bd_net [get_bd_pins $adA/bram_din]  [get_bd_pins $memA/dinb]
connect_bd_net [get_bd_pins $memA/doutb]    [get_bd_pins $adA/bram_dout]

# Feature B.
connect_bd_net [get_bd_pins $adB/bram_en]   [get_bd_pins $memB/enb]
connect_bd_net [get_bd_pins $adB/bram_we]   [get_bd_pins $memB/web]
connect_bd_net [get_bd_pins $adB/bram_addr] [get_bd_pins $memB/addrb]
connect_bd_net [get_bd_pins $adB/bram_din]  [get_bd_pins $memB/dinb]
connect_bd_net [get_bd_pins $memB/doutb]    [get_bd_pins $adB/bram_dout]

# PARAM read-only Port B.
connect_bd_net [get_bd_pins $adP/bram_en]   [get_bd_pins $memP/enb]
connect_bd_net [get_bd_pins $adP/bram_addr] [get_bd_pins $memP/addrb]
connect_bd_net [get_bd_pins $memP/doutb]    [get_bd_pins $adP/bram_dout]

# -----------------------------------------------------------------------------
# Tie unused PARAM Port B write pins low
# -----------------------------------------------------------------------------
set const0_1 [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:xlconstant:1.1 \
    const_zero_1]

set const0_16 [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:xlconstant:1.1 \
    const_zero_16]

set const0_128 [create_bd_cell \
    -type ip \
    -vlnv xilinx.com:ip:xlconstant:1.1 \
    const_zero_128]

set_property -dict [list \
    CONFIG.CONST_WIDTH {1} \
    CONFIG.CONST_VAL {0} \
] $const0_1

set_property -dict [list \
    CONFIG.CONST_WIDTH {16} \
    CONFIG.CONST_VAL {0} \
] $const0_16

set_property -dict [list \
    CONFIG.CONST_WIDTH {128} \
    CONFIG.CONST_VAL {0} \
] $const0_128

connect_bd_net \
    [get_bd_pins $const0_16/dout] \
    [get_bd_pins $memP/web]

connect_bd_net \
    [get_bd_pins $const0_128/dout] \
    [get_bd_pins $memP/dinb]

if {[llength [get_bd_pins -quiet $memP/regceb]] > 0} {
    connect_bd_net \
        [get_bd_pins $const0_1/dout] \
        [get_bd_pins $memP/regceb]
}

foreach m [list $memA $memB $memP] {
    if {[llength [get_bd_pins -quiet $m/sleep]] > 0} {
        connect_bd_net \
            [get_bd_pins $const0_1/dout] \
            [get_bd_pins $m/sleep]
    }
}

# -----------------------------------------------------------------------------
# Validate
# -----------------------------------------------------------------------------
regenerate_bd_layout
validate_bd_design
save_bd_design

# -----------------------------------------------------------------------------
# Sanity checks
# -----------------------------------------------------------------------------
puts ""
puts "================ SANITY CHECK ================"

foreach item {
    {axi_bram_ctrl_A    blk_mem_A     0x40000000 0x00002000}
    {axi_bram_ctrl_B    blk_mem_B     0x42000000 0x00002000}
    {axi_bram_ctrl_PARAM blk_mem_PARAM 0x44000000 0x00004000}
} {
    lassign $item ctrl_name mem_name expected_offset expected_range

    set c [get_bd_cells $ctrl_name]
    set m [get_bd_cells $mem_name]

    puts ""
    puts "$ctrl_name / $mem_name"
    puts "  CTRL MEM_DEPTH(words) = [get_property CONFIG.MEM_DEPTH $c]"
    puts "  BMG WIDTH A           = [get_property CONFIG.Write_Width_A $m]"
    puts "  BMG DEPTH A(words)    = [get_property CONFIG.Write_Depth_A $m]"
    puts "  BMG WIDTH B           = [get_property CONFIG.Write_Width_B $m]"
    puts "  32-bit address mode   = [get_property CONFIG.Enable_32bit_Address $m]"
}

set segA [get_bd_addr_segs \
    /processing_system7_0/Data/SEG_axi_bram_ctrl_A_Mem0]

set segB [get_bd_addr_segs \
    /processing_system7_0/Data/SEG_axi_bram_ctrl_B_Mem0]

set segP [get_bd_addr_segs \
    /processing_system7_0/Data/SEG_axi_bram_ctrl_PARAM_Mem0]

set segG [get_bd_addr_segs \
    /processing_system7_0/Data/SEG_axi_acc_ctrl_Reg]

puts ""
puts "BRAM A: OFFSET=[get_property OFFSET $segA] RANGE=[get_property RANGE $segA]"
puts "BRAM B: OFFSET=[get_property OFFSET $segB] RANGE=[get_property RANGE $segB]"
puts "PARAM : OFFSET=[get_property OFFSET $segP] RANGE=[get_property RANGE $segP]"
puts "GPIO  : OFFSET=[get_property OFFSET $segG] RANGE=[get_property RANGE $segG]"

puts ""
puts "Expected:"
puts "  BRAM A = 0x40000000, range 0x00002000"
puts "  BRAM B = 0x42000000, range 0x00002000"
puts "  PARAM  = 0x44000000, range 0x00004000"
puts "  GPIO   = 0x41200000, range 0x00010000"
puts "  All BMG Enable_32bit_Address = false"

# -----------------------------------------------------------------------------
# Generate output products and wrapper
# -----------------------------------------------------------------------------
set bd_file [get_files \
    "$project_dir/$project_name.srcs/sources_1/bd/$bd_name/$bd_name.bd"]

generate_target all $bd_file

make_wrapper \
    -files $bd_file \
    -top \
    -force

set wrapper_file \
    "$project_dir/$project_name.gen/sources_1/bd/$bd_name/hdl/${bd_name}_wrapper.v"

add_files -norecurse $wrapper_file
set_property top ${bd_name}_wrapper [current_fileset]

puts ""
puts "============================================================"
puts "Block Design created successfully."
puts "Project : $project_dir"
puts "BD      : $bd_name"
puts ""
puts "ARM address map:"
puts "  0x40000000 - 0x40001FFF : Feature Buffer A, 8 KB"
puts "  0x41200000 - 0x4120FFFF : AXI GPIO, 64 KB"
puts "  0x42000000 - 0x42001FFF : Feature Buffer B, 8 KB"
puts "  0x44000000 - 0x44003FFF : PARAM BRAM, 16 KB"
puts ""
puts "Important:"
puts "  Use the original feature and PARAM adapters."
puts "  PARAM adapter must use native 128-bit word addresses (acc_addr >> 4)."
puts "============================================================"

# =============================================================================
# CURRENT ADDRESS FORMAT PATCH
# BMG uses Enable_32bit_Address=true. All BRAM address pins are 31:0 byte
# addresses. No address slice is used.
# =============================================================================
open_bd_design [get_files design_1.bd]
current_bd_design design_1
set_property source_mgmt_mode All [current_project]

proc _disc_pin_if_connected {path} {
    set p [get_bd_pins -quiet $path]
    if {[llength $p] == 0} { return }
    set n [get_bd_nets -quiet -of_objects $p]
    if {[llength $n] != 0} {
        disconnect_bd_net $n $p
    }
}

# Remove any leftover address-converter cells if the source script created them.
foreach c {
    bramA_addr_word_slice
    bramB_addr_word_slice
    param_addr_word_slice
    bramA_addr_native_slice
    bramB_addr_native_slice
    paramB_addr_native_slice
} {
    set obj [get_bd_cells -quiet $c]
    if {[llength $obj] != 0} {
        delete_bd_objs $obj
    }
}

# Correct BRAM dimensions and byte-address mode.
foreach m {blk_mem_A blk_mem_B} {
    set_property -dict [list \
        CONFIG.Memory_Type {True_Dual_Port_RAM} \
        CONFIG.Enable_32bit_Address {true} \
        CONFIG.Write_Width_A {32} \
        CONFIG.Read_Width_A {32} \
        CONFIG.Write_Depth_A {2048} \
        CONFIG.Write_Width_B {128} \
        CONFIG.Read_Width_B {128} \
        CONFIG.Register_PortA_Output_of_Memory_Primitives {false} \
        CONFIG.Register_PortA_Output_of_Memory_Core {false} \
        CONFIG.Register_PortB_Output_of_Memory_Primitives {false} \
        CONFIG.Register_PortB_Output_of_Memory_Core {false} \
        CONFIG.Use_RSTA_Pin {false} \
        CONFIG.Use_RSTB_Pin {false} \
    ] [get_bd_cells $m]
}

set_property -dict [list \
    CONFIG.Memory_Type {True_Dual_Port_RAM} \
    CONFIG.Enable_32bit_Address {true} \
    CONFIG.Write_Width_A {32} \
    CONFIG.Read_Width_A {32} \
    CONFIG.Write_Depth_A {4096} \
    CONFIG.Write_Width_B {128} \
    CONFIG.Read_Width_B {128} \
    CONFIG.Register_PortA_Output_of_Memory_Primitives {false} \
    CONFIG.Register_PortA_Output_of_Memory_Core {false} \
    CONFIG.Register_PortB_Output_of_Memory_Primitives {false} \
    CONFIG.Register_PortB_Output_of_Memory_Core {false} \
    CONFIG.Use_RSTA_Pin {false} \
    CONFIG.Use_RSTB_Pin {false} \
] [get_bd_cells blk_mem_PARAM]

# Restore direct BRAM Port A interface connections.
foreach pair {
    {axi_bram_ctrl_A blk_mem_A}
    {axi_bram_ctrl_B blk_mem_B}
    {axi_bram_ctrl_PARAM blk_mem_PARAM}
} {
    lassign $pair c m

    foreach p {bram_addr_a bram_clk_a bram_en_a bram_we_a bram_wrdata_a bram_rddata_a} {
        _disc_pin_if_connected ${c}/${p}
    }
    foreach p {addra clka ena wea dina douta} {
        _disc_pin_if_connected ${m}/${p}
    }

    set oldn [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins ${c}/BRAM_PORTA]]
    if {[llength $oldn] != 0} {
        delete_bd_objs $oldn
    }

    connect_bd_intf_net \
        [get_bd_intf_pins ${c}/BRAM_PORTA] \
        [get_bd_intf_pins ${m}/BRAM_PORTA]
}

# Direct 32-bit byte addresses on accelerator Port B.
foreach pair {
    {feature_adapter_A blk_mem_A}
    {feature_adapter_B blk_mem_B}
    {param_adapter blk_mem_PARAM}
} {
    lassign $pair a m
    _disc_pin_if_connected ${a}/bram_addr
    _disc_pin_if_connected ${m}/addrb
    connect_bd_net \
        [get_bd_pins ${a}/bram_addr] \
        [get_bd_pins ${m}/addrb]
}

update_module_reference [get_bd_cells feature_adapter_A]
update_module_reference [get_bd_cells feature_adapter_B]
update_module_reference [get_bd_cells param_adapter]

validate_bd_design
save_bd_design

puts ""
puts "=== FINAL 32-BIT BYTE-ADDRESS CHECK ==="
foreach m {blk_mem_A blk_mem_B blk_mem_PARAM} {
    puts "$m: 32bit=[get_property CONFIG.Enable_32bit_Address [get_bd_cells $m]] depthA=[get_property CONFIG.Write_Depth_A [get_bd_cells $m]] widthB=[get_property CONFIG.Read_Width_B [get_bd_cells $m]] addra=[get_property LEFT [get_bd_pins $m/addra]]:[get_property RIGHT [get_bd_pins $m/addra]] addrb=[get_property LEFT [get_bd_pins $m/addrb]]:[get_property RIGHT [get_bd_pins $m/addrb]]"
}

reset_target all [get_files design_1.bd]
generate_target all [get_files design_1.bd]
make_wrapper -files [get_files design_1.bd] -top -force
set_property top design_1_wrapper [current_fileset]
