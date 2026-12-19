# APF reads core/core_constraints.sdc relative to the Quartus project.
# Load the core's constraints once, after APF creates the PLL clocks.
read_sdc "../core/core_constraints.sdc"
