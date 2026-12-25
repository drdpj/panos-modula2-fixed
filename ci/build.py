"""build.py FOLDER: compile, assemble and link all of Panos, with nothing but what is in this repository.

GitHub runs it for each pull request, merged with main. Acorn's compiler, assembler and linker run in Panos in C
(https://github.com/drdpj/panos), as Acorn's own Panos can't be here. RUN_TOOL is that, and ACORNDW is
AcornDiskWrangler's program. It shows that the source can be built, and not that it is right: for that there are the
tests in Beebium. What it makes stays in FOLDER."""

import os
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent.parent
FOLDER = pathlib.Path(sys.argv[1]).resolve()
FOLDER.mkdir(parents=True, exist_ok=True)
DISC = FOLDER / 'empty.dat'
SECTORS = 126720  # as on the disc that Panos was compared with
os.environ.update(M2_QUICK='1', M2_BUILD=str(FOLDER), M2_DISC=str(DISC))
sys.path.insert(0, str(HERE / 'tools'))
import link  # noqa: E402
import m2  # noqa: E402


def checksum(sector):
    """What ADFS puts in the last byte of each sector of the map."""
    total = 255
    for byte in reversed(sector[:255]):
        total = (total & 255) + (total >> 8) + byte
    return total & 255


def empty_disc():
    """An ADFS hard disc with nothing on it: the map of its free space, and the root directory."""
    first = 7  # the map has two sectors, and the root five
    space, sizes = bytearray(256), bytearray(256)
    space[0:3] = first.to_bytes(3, 'little')
    space[252:255] = SECTORS.to_bytes(3, 'little')
    sizes[0:3] = (SECTORS - first).to_bytes(3, 'little')
    sizes[254] = 3  # how many bytes of the lists are used
    space[255], sizes[255] = checksum(space), checksum(sizes)
    root = bytearray(5 * 256)
    root[1:5] = root[0x4FB:0x4FF] = b'Hugo'
    root[0x4CC:0x4CE] = root[0x4D9:0x4DB] = b'$\r'  # its name and its title
    root[0x4D6] = 2  # the root is its own parent
    return bytes(space + sizes + root).ljust(SECTORS * 256, b'\0')


def make_disc():
    """A hard disc that has only the compiler and the assembler, where m2.py looks for them."""
    DISC.write_bytes(empty_disc())
    for tool, folder in (('m2c', '$.M2.New._rif'), ('Asm32', '$.PanosLib._rif')):
        m2.disc('mkdir', DISC, folder, '-p')
        m2.disc('put', DISC, HERE / 'acorn' / tool, folder)


if __name__ == '__main__':
    make_disc()
    if m2.main([]):
        sys.exit('Some modules have mistakes')
    link.link(m2.with_definitions())
    print(f'Panos has {link.IMAGE.stat().st_size} bytes')
