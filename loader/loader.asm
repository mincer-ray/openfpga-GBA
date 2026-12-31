// Chooses the bitstream for the game, then loads its files the way APF would.
//
//   core 0  full build: RTC and link cable
//   core 1  sensor build: EverDrive GBA PRO tilt/gyro, no RTC, no link cable
//
// The sensor build is picked by the first three letters of the game code (the
// fourth is the region) and must list the same games as cart_quirks.sv.
architecture chip32.vm
output "loader.bin", create

constant rom_slot  = 1
constant bios_slot = 4
constant save_slot = 10
constant rtc_slot  = 11

constant core_full   = 0
constant core_sensor = 1

constant code_offset = 0xAC      // game code in the cartridge header
constant host_init   = 0x4002    // all slots loaded, continue the boot

constant code = 0x1000           // 4 bytes, past the program

jp error                         // 0x0 error vector
jp start                         // 0x2 start vector

macro align(size) {
  while (pc() % {size}) {
    db 0
  }
}

// Sensor build when the game code starts with these three letters.
macro sensor_game(a, b, c) {
  cmp r4,#{a}
  jp nz,+
  cmp r5,#{b}
  jp nz,+
  cmp r6,#{c}
  jp z,sensor
  +;
}

start:
ld r7,#core_full
ld r1,#rom_slot
// Play Cartridge leaves the ROM slot empty. Do not open it then: the Pocket
// would show the file browser again and refuse a second Play Cartridge.
queryslot r1
jp nz,no_rom
open r1,r2
jp nz,no_rom

ld r3,#code_offset
seek r3
jp nz,header_done                // too short for a header
ld r3,#code
ld r8,#4
read r3,r8
jp nz,header_done
ld.b r4,(code)
ld.b r5,(code + 1)
ld.b r6,(code + 2)
sensor_game(0x4B, 0x59, 0x47)    // KYG  Yoshi's Universal Gravitation / Topsy-Turvy
sensor_game(0x4B, 0x48, 0x50)    // KHP  Koro Koro Puzzle Happy Panechu!
sensor_game(0x52, 0x5A, 0x57)    // RZW  WarioWare: Twisted!
sensor_game(0x58, 0x45, 0x44)    // XED  sensor diagnostic ROM
jp header_done
sensor:
ld r7,#core_sensor
header_done:
close

core r7
ld r1,#rom_slot
ld r14,#rom_message
loadf r1
jp nz,fail
jp load_rest

no_rom:
core r7

load_rest:
ld r1,#bios_slot
ld r14,#bios_message
call load_optional
// A save that exists but does not load must stop the boot. The core would
// start blank and overwrite it on exit.
ld r1,#save_slot
ld r14,#save_message
call load_optional
ld r1,#rtc_slot
ld r14,#rtc_message
call load_optional

ld r0,#host_init
host r0,r0
exit 0

// Load slot r1 if it has a file. A missing file is fine, a failed load is not.
load_optional:
queryslot r1
ret nz
loadf r1
jp nz,fail
ret

error:
ld r14,#error_message
fail:
printf r14
exit 1

rom_message:
db "Could not load the ROM",10,0
bios_message:
db "Could not load gba_bios.bin",10,0
save_message:
db "Could not load the save. Not started,",10,"so it is not overwritten.",10,0
rtc_message:
db "Could not load the .rtc file",10,0
error_message:
db "Loader error",10,0
align(2)
