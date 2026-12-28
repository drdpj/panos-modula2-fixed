"""DFS floppies of 80 tracks with two sides, as .dsd images."""

import datetime
import os

SECTOR = 256
TRACK = 10 * SECTOR
SIDE = 80 * TRACK
SECTORS = SIDE // SECTOR
CATALOGUE = 2  # sectors
MOST_FILES = 31


def split(image):
    """The two sides of a .dsd, which has a track of each in turn."""
    return [
        bytearray().join(image[at + side * TRACK :][:TRACK] for at in range(0, 2 * SIDE, 2 * TRACK))
        for side in (0, 1)
    ]


def join(sides):
    return b''.join(bytes(side[at : at + TRACK]) for at in range(0, SIDE, TRACK) for side in sides)


def sectors(data):
    return -(-len(data) // SECTOR)


def release_date():
    """What files are stamped with: DATE, in the environment, as 2026-12-28, or today."""
    date = os.environ.get('DATE')
    return datetime.date.fromisoformat(date) if date else datetime.date.today()


def stamp(date):
    """The load and execution addresses that Panos keeps a date in, which on a DFS disc have 18 bits each. A date is in
    hundredths of a second since 1900: the lowest 6 bits are lost, and a 2 above the highest says that it is a date."""
    time = (date - datetime.date(1900, 1, 1)).days * 24 * 60 * 60 * 100
    return 0x20000 + (time >> 24), time >> 6 & 0x3FFFF


def details(length, place, date):
    """The eight bytes for a file in the second sector of the catalogue."""
    load, execution = stamp(date)
    low = b''.join((n & 0xFFFF).to_bytes(2, 'little') for n in (load, execution, length))
    high = (execution >> 16) << 6 | (length >> 16) << 4 | (load >> 16) << 2 | place >> 8
    return low + bytes([high, place & 0xFF])


def make_side(title, files, date):
    """A side with these files, each named by its directory's letter and up to seven more, as 'M.Convert'."""
    if len(files) > MOST_FILES:
        raise SystemExit(f'{title}: {len(files)} files, and a side has at most {MOST_FILES}')
    names, places, content = b'', b'', b''
    for name, data in files.items():
        place = CATALOGUE + len(content) // SECTOR
        entry = name[2:].ljust(7) + name[0]
        # the catalogue has the last file on the disc first
        names = entry.encode('ascii') + names
        places = details(len(data), place, date) + places
        content += data.ljust(sectors(data) * SECTOR, b'\0')
    if CATALOGUE + len(content) // SECTOR > SECTORS:
        raise SystemExit(f'{title}: the files are too large for a side')
    title = title.encode('ascii').ljust(12, b'\0')
    first = title[:8] + names
    second = title[8:] + bytes([0, len(files) * 8, SECTORS >> 8, SECTORS & 0xFF]) + places
    return (first.ljust(SECTOR, b'\0') + second.ljust(SECTOR, b'\0') + content).ljust(SIDE, b'\0')
