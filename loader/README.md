# Combined core loader

`loader.bin` is a Chip32 program. It reads the game code and loads the full
bitstream (RTC, link cable) for everything except the EverDrive sensor games,
which get the sensor bitstream. Then it loads the ROM, BIOS, save and RTC file
in the same order as APF.

- Assemble: [bass](https://github.com/ARM9/bass/tree/devel) with
  `chip32.vm.arch` from [bass-chip32](https://github.com/open-fpga/bass-chip32):
  `bass loader.asm`
- Test: apply `chip32-sim.patch` to
  [openfpga-chip32-sim](https://github.com/agg23/openfpga-chip32-sim), run
  `cargo build --bin loader-test`, then
  `./test_loader.py path/to/target/debug/loader-test`
- Package: `scripts/build.sh` builds both bitstreams and copies the loader

A new sensor game has to be added here and in `cart_quirks.sv`; the test
compares the two lists.
