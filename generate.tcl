package require ::quartus::project
package require ::quartus::flow

set base_dir [pwd]

project_open -revision ap_core src/fpga/build/gba_pocket.qpf
execute_flow -compile
project_close

# project_open changes cwd to the project directory; restore it
cd $base_dir

# Run custom STA report for detailed timing path analysis.
post_message "Running custom STA report..."
qexec "quartus_sta -t scripts/sta_custom_report.tcl"
post_message "Custom STA completed successfully."
