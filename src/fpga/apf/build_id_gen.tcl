# ================================================================================
# (c) 2011 Altera Corporation. All rights reserved.
# Altera products are protected under numerous U.S. and foreign patents, maskwork
# rights, copyrights and other intellectual property laws.
# 
# This reference design file, and your use thereof, is subject to and governed
# by the terms and conditions of the applicable Altera Reference Design License
# Agreement (either as signed by you, agreed by you upon download or as a
# "click-through" agreement upon installation andor found at www.altera.com).
# By using this reference design file, you indicate your acceptance of such terms
# and conditions between you and Altera Corporation.  In the event that you do
# not agree with such terms and conditions, you may not use the reference design
# file and please promptly destroy any copies you have made.
# 
# This reference design file is being provided on an "as-is" basis and as an
# accommodation and therefore all warranties, representations or guarantees of
# any kind (whether express, implied or statutory) including, without limitation,
# warranties of merchantability, non-infringement, or fitness for a particular
# purpose, are specifically disclaimed.  By making this reference design file
# available, Altera expressly does not recommend, suggest or require that this
# reference design file be used in combination with any other product not
# provided by Altera.
# ================================================================================
#
# Adapted from the Altera build ID script by Jeff Wiencrot and the
# Analogue APF datatable generator. Runs as a Quartus pre-flow script.
#
# mf_datatable reads ./apf/build_id.mif relative to the project directory.
# Store the date and time as packed decimal and zero all other unused words.

proc generateBuildID_MIF {} {
    set now [clock seconds]
    set buildDate [clock format $now -format %Y%m%d]
    set buildTime [clock format $now -format %H%M%S]
    set buildUnique [format "%08x" [expr {int(rand() * 4294967295)}]]

    file mkdir apf
    set path [file join apf build_id.mif]
    set output [open $path w]
    puts $output {DEPTH = 256;
WIDTH = 32;
ADDRESS_RADIX = HEX;
DATA_RADIX = HEX;

CONTENT BEGIN
    [000..0DF] : 00000000;}
    puts $output "    0E0 : $buildDate;"
    puts $output "    0E1 : 00$buildTime;"
    puts $output "    0E2 : $buildUnique;"
    puts $output {    [0E3..0FF] : 00000000;
END;}
    close $output
    post_message "APF core build date/time generated: [file normalize $path]"
}

generateBuildID_MIF
