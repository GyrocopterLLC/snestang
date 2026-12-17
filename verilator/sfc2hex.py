#!/usr/bin/env python3
"""Convert a SNES ROM (.sfc/.smc) into the hex format test_loader.v reads.

Layout of the output (one byte per line, hex):
  bytes 0..63    the 64-byte internal header ($xFC0-$xFFF: title, map mode,
                 type, sizes, checksum, vectors), parsed by smc_parser.v
  bytes 64..511  zero padding
  bytes 512..    the ROM image (copier header removed)

Prints the "+rom=... +romsize=..." arguments for the simulator.

With --srm, also converts a battery save to 16-bit little-endian words for
sdram_sim.v's +sram= preload.
"""
import argparse
import sys


def header_score(rom, off):
    if off + 64 > len(rom):
        return -1
    h = rom[off:off + 64]
    score = 0
    mapmode = h[0x15]
    chk = h[0x1E] | (h[0x1F] << 8)
    cmp_ = h[0x1C] | (h[0x1D] << 8)
    if chk ^ cmp_ == 0xFFFF:
        score += 8
    mm = mapmode & 0xEF                 # ignore the FastROM bit
    if off == 0x7FC0 and mm in (0x20, 0x22, 0x23):
        score += 2
    if off in (0xFFC0, 0x40FFC0) and mm in (0x21, 0x25):
        score += 2
    if all(0x20 <= c < 0x7F for c in h[0:21]):
        score += 2
    reset = h[0x3C] | (h[0x3D] << 8)
    if reset >= 0x8000:
        score += 1
    return score


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('rom')
    ap.add_argument('out')
    ap.add_argument('--srm', help='battery save (.srm) to convert')
    ap.add_argument('--srm-out', help='output file for the converted save')
    a = ap.parse_args()

    rom = open(a.rom, 'rb').read()
    if len(rom) % 1024 == 512:          # copier header
        rom = rom[512:]
    cands = [0x7FC0, 0xFFC0, 0x40FFC0]
    best = max(cands, key=lambda o: header_score(rom, o))
    hdr = rom[best:best + 64]
    title = hdr[0:21].decode('ascii', 'replace').rstrip()
    print(f'{a.rom}: {len(rom)} bytes, header at ${best:06X}, map mode ${hdr[0x15]:02X}, '
          f'type ${hdr[0x16]:02X}, title "{title}"', file=sys.stderr)

    data = hdr + bytes(512 - 64) + rom
    with open(a.out, 'w') as f:
        f.write('\n'.join(f'{b:02x}' for b in data))
        f.write('\n')
    print(f'+rom={a.out} +romsize={len(data)}')

    if a.srm:
        srm = open(a.srm, 'rb').read()
        if len(srm) % 2:
            srm += b'\0'
        out = a.srm_out or a.out.rsplit('.', 1)[0] + '_sram.hex'
        with open(out, 'w') as f:
            f.write('\n'.join(f'{srm[i] | (srm[i + 1] << 8):04x}' for i in range(0, len(srm), 2)))
            f.write('\n')
        print(f'+sram={out}')


if __name__ == '__main__':
    main()
