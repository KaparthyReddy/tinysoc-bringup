# fpga/arty_a7/program.tcl : load the bitstream into the Arty A7 (volatile, lost at power-off)
#   cd fpga/arty_a7 && vivado -mode batch -source program.tcl
set here [file normalize [file dirname [info script]]]
open_hw_manager
connect_hw_server
open_hw_target
set dev [lindex [get_hw_devices xc7a35t_0] 0]
current_hw_device $dev
set_property PROGRAM.FILE $here/out/soc_fpga_top.bit $dev
program_hw_devices $dev
close_hw_manager
