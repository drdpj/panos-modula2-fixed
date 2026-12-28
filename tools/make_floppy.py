"""make_floppy.py DISC1 PANDATA NEW: make disc 1 of Panos's installation discs with another PanData.

DISC1 is a .dsd image of Acorn's first floppy, "Startup and Utilities", and isn't changed. PANDATA is what link.py or
Build-cmd made. Panos starts from NEW, and installs itself from it. The other six discs don't have PanData, so
Acorn's go with it as they are.

Two things are different on NEW: PanData, and an Upgrade command, which puts it on a hard disc that has Panos.
DATE, in the environment, is what they are stamped with, as 2026-12-28. Without it, that is today."""

import pathlib
import sys

from dfs import MOST_FILES, SECTOR, SIDE, details, join, release_date, sectors, split

NAME = b'PanData$'
PANOS, OLD = 'adfs::0.$.PanosLib.PanosData', 'adfs::0.$.PanosLib.PanosOld'
UPGRADE = f'''\
$ .Help Puts this Panos on a hard disc that has Panos 1.40, and keeps the old one
$ copy {PANOS} {OLD} -exact -noabandon
$ copy dfs::0.PanData {PANOS} -exact -force
$ .
$ . Now press CTRL-BREAK, and start Panos again. To go back to the old one:
$ . copy {OLD} {PANOS} -exact -force
'''


def replace(side, data, date):
    """Puts the new PanData where the old one is."""
    last = side[0x105]  # eight for each file
    places = {i: side[0x107 + i] + (side[0x106 + i] & 3) * 256 for i in range(8, last + 1, 8)}
    ours = [i for i in places if bytes(c & 0x7F for c in side[i : i + 8]) == NAME]
    if not ours:
        sys.exit('There is no $.PanData on this disc: is it disc 1?')
    entry, place = ours[0], places[ours[0]]
    size = side[0x107] + (side[0x106] & 3) * 256
    end = min([p for p in places.values() if p > place], default=size)
    if len(data) > (end - place) * SECTOR:
        sys.exit(f'{len(data)} bytes is too much: there is room for {(end - place) * SECTOR}')
    side[0x100 + entry : 0x108 + entry] = details(len(data), place, date)
    padded = data + bytes(-len(data) % SECTOR)
    side[place * SECTOR : place * SECTOR + len(padded)] = padded


def add_last(side, name, data, date):
    """Puts a file after all the others. The catalogue has the last one first."""
    last = side[0x105]
    if last == MOST_FILES * 8:
        sys.exit('The catalogue is full')
    place = side[0x107 + 8] + (side[0x106 + 8] & 3) * 256
    length = side[0x104 + 8] + side[0x105 + 8] * 256 + (side[0x106 + 8] >> 4 & 3) * 65536
    place += -(-length // SECTOR)
    if place + sectors(data) > side[0x107] + (side[0x106] & 3) * 256:
        sys.exit(f'There is no room for {name}')
    side[16 : last + 16] = side[8 : last + 8]
    side[0x110 : 0x110 + last] = side[0x108 : 0x108 + last]
    side[8:16] = (name[2:].ljust(7) + name[0]).encode('ascii')
    side[0x108:0x110] = details(len(data), place, date)
    side[0x105] = last + 8
    side[place * SECTOR : (place + sectors(data)) * SECTOR] = data.ljust(sectors(data) * SECTOR, b'\0')


def main(disc, pandata, new):
    image = pathlib.Path(disc).read_bytes()
    if len(image) != 2 * SIDE:
        sys.exit(f'{disc}: not a .dsd of 80 tracks')
    sides = split(image)
    data = pathlib.Path(pandata).read_bytes()
    replace(sides[0], data, release_date())
    add_last(sides[0], 'E.Upgrade', UPGRADE.encode('ascii'), release_date())
    pathlib.Path(new).write_bytes(join(sides))
    print(f'{new}: PanData has {len(data)} bytes')


if __name__ == '__main__':
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
