# fpga/arty_a7/build.tcl : non-project Vivado flow for the Arty A7-35T
#
#   make fw                       (from the repo root; builds build/fw/bootrom.hex)
#   cd fpga/arty_a7
#   vivado -mode batch -source build.tcl
#
# Outputs go to fpga/arty_a7/out/ : soc_fpga_top.bit, utilization and timing reports.
# Program the board with:  vivado -mode batch -source program.tcl   (or Hardware Manager)

set part  xc7a35ticsg324-1L
set top   soc_fpga_top
set here  [file normalize [file dirname [info script]]]
set root  [file normalize $here/../..]
set out   $here/out

file mkdir $out

set hex $root/build/fw/bootrom.hex
if {![file exists $hex]} {
    error "boot ROM image missing: run `make fw` in $root first"
}
file copy -force $hex $out/bootrom.hex

set rtl [concat \
    [list $root/rtl/pkg/soc_pkg.sv $root/rtl/pkg/rv32_pkg.sv] \
    [glob $root/rtl/core/*.sv]   [glob $root/rtl/bus/*.sv]   [glob $root/rtl/mem/*.sv] \
    [glob $root/rtl/periph/*.sv] [glob $root/rtl/dma/*.sv]   [glob $root/rtl/iommu/*.sv] \
    [list $root/rtl/soc_top.sv $here/soc_fpga_top.sv]]

read_verilog -sv $rtl
read_xdc $here/arty_a7.xdc
read_mem $out/bootrom.hex

# $readmemh("bootrom.hex") in bootrom.sv resolves relative to the run directory
cd $out

synth_design -top $top -part $part -flatten_hierarchy rebuilt
write_checkpoint -force $out/post_synth.dcp
report_utilization -file $out/utilization_synth.rpt

opt_design
place_design
phys_opt_design
route_design

write_checkpoint -force $out/post_route.dcp
report_utilization    -file $out/utilization.rpt
report_timing_summary -file $out/timing.rpt -warn_on_violation
report_clock_utilization -file $out/clocks.rpt

write_bitstream -force $out/$top.bit
puts "Bitstream: $out/$top.bit"
