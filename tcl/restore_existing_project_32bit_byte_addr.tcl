open_bd_design [get_files design_1.bd]
current_bd_design design_1
set_property source_mgmt_mode All [current_project]
foreach c {bramA_addr_word_slice bramB_addr_word_slice param_addr_word_slice bramA_addr_native_slice bramB_addr_native_slice paramB_addr_native_slice} {set o [get_bd_cells -quiet $c]; if {[llength $o]} {delete_bd_objs $o}}
foreach m {blk_mem_A blk_mem_B} {set_property -dict [list CONFIG.Memory_Type {True_Dual_Port_RAM} CONFIG.Enable_32bit_Address {true} CONFIG.Write_Width_A {32} CONFIG.Read_Width_A {32} CONFIG.Write_Depth_A {2048} CONFIG.Write_Width_B {128} CONFIG.Read_Width_B {128} CONFIG.Register_PortA_Output_of_Memory_Primitives {false} CONFIG.Register_PortA_Output_of_Memory_Core {false} CONFIG.Register_PortB_Output_of_Memory_Primitives {false} CONFIG.Register_PortB_Output_of_Memory_Core {false} CONFIG.Use_RSTA_Pin {false} CONFIG.Use_RSTB_Pin {false}] [get_bd_cells $m]}
set_property -dict [list CONFIG.Memory_Type {True_Dual_Port_RAM} CONFIG.Enable_32bit_Address {true} CONFIG.Write_Width_A {32} CONFIG.Read_Width_A {32} CONFIG.Write_Depth_A {4096} CONFIG.Write_Width_B {128} CONFIG.Read_Width_B {128} CONFIG.Register_PortA_Output_of_Memory_Primitives {false} CONFIG.Register_PortA_Output_of_Memory_Core {false} CONFIG.Register_PortB_Output_of_Memory_Primitives {false} CONFIG.Register_PortB_Output_of_Memory_Core {false} CONFIG.Use_RSTA_Pin {false} CONFIG.Use_RSTB_Pin {false}] [get_bd_cells blk_mem_PARAM]
proc disc_pin {path} {set p [get_bd_pins -quiet $path]; if {![llength $p]} {return}; set n [get_bd_nets -quiet -of_objects $p]; if {[llength $n]} {disconnect_bd_net $n $p}}
foreach pair {{axi_bram_ctrl_A blk_mem_A} {axi_bram_ctrl_B blk_mem_B} {axi_bram_ctrl_PARAM blk_mem_PARAM}} {lassign $pair c m; foreach p {bram_addr_a bram_clk_a bram_en_a bram_we_a bram_wrdata_a bram_rddata_a} {disc_pin ${c}/${p}}; foreach p {addra clka ena wea dina douta} {disc_pin ${m}/${p}}; set inet [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins ${c}/BRAM_PORTA]]; if {[llength $inet]} {delete_bd_objs $inet}; connect_bd_intf_net [get_bd_intf_pins ${c}/BRAM_PORTA] [get_bd_intf_pins ${m}/BRAM_PORTA]}
foreach pair {{feature_adapter_A blk_mem_A} {feature_adapter_B blk_mem_B} {param_adapter blk_mem_PARAM}} {lassign $pair a m; disc_pin ${m}/addrb; disc_pin ${a}/bram_addr; connect_bd_net [get_bd_pins ${a}/bram_addr] [get_bd_pins ${m}/addrb]}
update_module_reference [get_bd_cells feature_adapter_A]
update_module_reference [get_bd_cells feature_adapter_B]
update_module_reference [get_bd_cells param_adapter]
validate_bd_design
save_bd_design
foreach m {blk_mem_A blk_mem_B blk_mem_PARAM} {puts "$m: 32bit=[get_property CONFIG.Enable_32bit_Address [get_bd_cells $m]] depthA=[get_property CONFIG.Write_Depth_A [get_bd_cells $m]] widthB=[get_property CONFIG.Read_Width_B [get_bd_cells $m]] addra=[get_property LEFT [get_bd_pins $m/addra]]:[get_property RIGHT [get_bd_pins $m/addra]] addrb=[get_property LEFT [get_bd_pins $m/addrb]]:[get_property RIGHT [get_bd_pins $m/addrb]]"}
reset_target all [get_files design_1.bd]
generate_target all [get_files design_1.bd]
make_wrapper -files [get_files design_1.bd] -top -force
set_property top design_1_wrapper [current_fileset]
