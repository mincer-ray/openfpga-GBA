#!/usr/bin/env python3
"""Regenerate the launch script table inside edgba_bridge.sv.

Usage: gen_script.py path/to/edgba_bridge.sv [...]

Each step mirrors a call in krikzz/gba-pro-pub edio/source/everdrive.c.
"""
import sys

END, WAITSIG, CMODE, TX, TXTIL, TXGYR, ZEROS, FLUSH, RXSTAT, RXSTATANY, TITLE = range(11)
NAMES = ["END", "WAITSIG", "CMODE", "TX", "TXTIL", "TXGYR", "ZEROS", "FLUSH", "RXSTAT", "RXSTATANY", "TITLE"]

ROM_NAME = "pocketsensor.gba"
GAMEDATA = "edgba/gamedata/" + ROM_NAME
ROM_SIZE = 0x20000            # the diagnostic ROM is padded to exactly 128 KiB

prog = []                     # (bytes, comment)


def emit(data, comment):
    prog.append((list(data), comment))


def cmd(c):
    return [0x2B, 0xD4, c, c ^ 0xFF]


def tx(data, comment):
    data = list(data)
    while data:
        chunk, data = data[:255], data[255:]
        emit([TX, len(chunk)] + chunk, comment)


def tx_string(s):
    b = s.encode()
    return [len(b) & 0xFF, len(b) >> 8] + list(b)


def check_status(strict=True, comment="ed_check_status"):
    tx(cmd(0x10), comment)
    emit([RXSTAT if strict else RXSTATANY], comment + " (reply)")


def le32(v):
    return [(v >> s) & 0xFF for s in (0, 8, 16, 24)]


# At power-on the cart runs a boot ROM (BOOT1) that sends exactly this to make
# the MCU load menu.dat; from the menu or a game it reloads the menu.
tx(cmd(0x25) + [0x00], "ed_sys_rst_efu (CMD_RST_EFU, ack byte)")
# From the menu the old registers keep answering for ~13 ms, so first wait for
# the title to change, then for menu.dat (BOOT1 polls the title the same way).
# Arg: [7] wait for "EV" / for not "EV", [6:0] timeout in 64 ms steps.
emit([TITLE, 0x00 | 4], "wait for the reset to start (<= 256 ms)")
emit([TITLE, 0x80 | 79], "wait for menu.dat (<= 5 s)")
emit([WAITSIG], "wait for SYSSTAT signature, writing CMOD_MENU each try")
emit([CMODE, 0xAD], "ed_set_cmode(CMOD_MENU)")
tx(cmd(0x86) + [0x10], "ed_dev_rst_cfg")
emit([FLUSH], "ed_fifo_flush")
check_status()
tx(cmd(0x86) + [0x11], "ed_dev_stop")
check_status()
tx(cmd(0xD2) + tx_string(GAMEDATA), "ed_fs_dir_make (may already exist)")
check_status(strict=False)
tx(cmd(0x86) + [0x21, 0x00] + tx_string(ROM_NAME), "ed_dev_set_path(DEV_PATH_ROM)")
check_status()
tx(cmd(0x86) + [0x21, 0x01] + tx_string(GAMEDATA + "/bram.srm"), "ed_dev_set_path(DEV_PATH_BRM)")
check_status()
tx(cmd(0x86) + [0x21, 0x02] + tx_string(GAMEDATA + "/tstamp.rtc"), "ed_dev_set_path(DEV_PATH_RTC)")
check_status()
# DevCfg: rom_size, brm_size, rom_type, brm_type, rtc_en, til_en, gyr_en,
#         sol_en, sol_sens, til_flip, mode_b, reserved[5]
tx(cmd(0x86) + [0x20] + le32(ROM_SIZE), "ed_dev_set_cfg: rom_size")
emit([ZEROS, 16], "brm_size, rom_type, brm_type (off), rtc_en")
emit([TXTIL], "til_en")
emit([ZEROS, 3], "til_en upper bytes")
emit([TXGYR], "gyr_en")
emit([ZEROS, 7], "gyr_en upper bytes, sol_en")
tx(le32(2), "sol_sens (menu default)")
emit([ZEROS, 28], "til_flip, mode_b, reserved[5]")
check_status()
tx(cmd(0x86) + [0x12, 0x00], "ed_dev_start")
check_status()
emit([CMODE, 0xAA], "ed_set_cmode(CMOD_GAME)")
emit([END], "launched")

flat = [b for data, _ in prog for b in data]
cfg_len = 4 + 16 + 1 + 3 + 1 + 7 + 4 + 28
assert cfg_len == 64, cfg_len
if len(flat) > 512:
    sys.exit("script too long: %d" % len(flat))

out = []
addr = 0
for data, comment in prog:
    op = data[0]
    line = []
    for i, b in enumerate(data):
        line.append("script_mem[%d] = 8'h%02X;" % (addr + i, b))
    out.append("    // %s: %s" % (NAMES[op], comment))
    for i in range(0, len(line), 6):
        out.append("    " + " ".join(line[i:i + 6]))
    addr += len(data)

BEGIN = "    // BEGIN GENERATED (tools/edgba-sim/gen_script.py)\n"
END = "    // END GENERATED\n"
for path in sys.argv[1:]:
    src = open(path).read()
    head, rest = src.split(BEGIN)
    _, tail = rest.split(END)
    open(path, "w").write(head + BEGIN + "\n".join(out) + "\n" + END + tail)
    print("%s: %d script bytes" % (path, len(flat)))
