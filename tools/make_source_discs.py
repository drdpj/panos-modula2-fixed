"""make_source_discs.py FOLDER: put the source, and what builds it, on four DFS floppies, and on two ADFS ones.

Each has an Install command, which copies it to an ADFS hard disc that has Panos. After all of a set, the hard disc has
what make_disc.py puts there, and `.obey adfs::0.$.P14.Build` builds Panos.

The DFS discs (.dsd) are for any machine. ADFS 1.40, which Acorn supplied for a hard disc with a 32016, can't read
floppies. The ADFS discs (.adl) are for a machine with another ADFS, such as 1.30 with the Pandora of
https://github.com/drdpj/pandora-adfs-fix.

A name on a DFS disc has 7 letters, so Install gives each file its own name again. The compiler is larger than a side:
it is in two parts, which `copy` joins. DATE, in the environment, is what those files are stamped with. ACORNDW says
where AcornDiskWrangler is, which makes the ADFS discs."""

import pathlib
import sys
import tempfile

from dfs import CATALOGUE, MOST_FILES, SECTORS, join, make_side, release_date, sectors
from m2 import FOLDER, HERE, IN_LIBRARY, LIBRARY, SHORT, disc

DISCS = 4
KEPT = 24  # sectors on the first side of each, for Install and ReadMe
ADFS_DISCS = 2
ADFS_ROOM = 2560 - 7 - 12 * 5 - 10  # sectors on one, without the map, twelve directories, Install and ReadMe
HARD, FLOPPY = 'adfs::0.', 'adfs::4.'

README = f"""The source of Panos 1.40 in Modula-2 and 32016 assembler, with fixes

{DISCS} DFS discs or {ADFS_DISCS} ADFS discs, with Acorn's Modula-2 compiler, assembler and
linker. They need Panos on an ADFS hard disc, and a 32016 with 2 MB of memory
or more: the largest modules don't compile in 1 MB.

Start Panos from the hard disc. Put each disc in drive 0, in turn, and type:

  dfs::0.Install            for a DFS disc
  {FLOPPY}$.Install        for an ADFS disc

Then build Panos:

  .obey adfs::0.$.P14.Build

That makes adfs::0.$.P14.PanData-rif. To start from it, copy it to
adfs::0.$.PanosLib.PanosData, on a copy of the hard disc.

Panos, the compiler, the assembler and the linker are Acorn's work.
https://github.com/drdpj/panos-modula2-fixed has the rest.
"""


def contents():
    """The files in order, each with its name on the floppy, its contents, and its place on the hard disc."""
    compiler = (HERE / 'acorn' / 'm2c').read_bytes()
    middle = len(compiler) // 2
    yield 'R.m2c1', compiler[:middle], f'{FOLDER}.m2c-rif'
    yield 'R.m2c2', compiler[middle:], f'{FOLDER}.m2c-rif'
    for tool in ('Asm32', 'Link'):
        yield f'R.{tool}', (HERE / 'acorn' / tool).read_bytes(), f'{FOLDER}.{tool}-rif'
    yield 'E.Build', (HERE / 'Build-cmd').read_bytes(), f'{FOLDER}.Build-cmd'
    yield 'K.PanData', (HERE / 'PanData-lnk').read_bytes(), f'{FOLDER}.PanData-lnk'
    for part in ('def', 'asm', 'mod'):
        for path in sorted((HERE / part).glob(f'*.{part}')):
            folder = LIBRARY if path.stem in IN_LIBRARY else FOLDER
            name = f'{part[0].upper()}.{path.stem[:7]}'
            yield name, path.read_bytes(), f'{folder}.{path.stem[:SHORT]}-{part}'


def install(number, discs, command, copies):
    """The command file that copies a disc."""
    lines = [
        f'.Help Copies the source of Panos to the hard disc: disc {number} of {discs}',
        '.Set Program$Abandon True',
        *(f'create {HARD}{folder} -dir -noabandon' for folder in (FOLDER, LIBRARY)),
        *copies,
        '.Delete Program$Abandon',
        f'. Now change to disc {number + 1}, and type {command} again'
        if number < discs
        else f'. That is all of it. To build Panos: .obey {HARD}{FOLDER}.Build',
    ]
    return ''.join(f'$ {line}\n' for line in lines).encode('latin1')


def share_out():
    """Which files go on each side: the first that has room. Install and ReadMe go on the first of each disc, later."""
    sides = [{} for _ in range(2 * DISCS)]
    room = [SECTORS - CATALOGUE - KEPT, SECTORS - CATALOGUE] * DISCS
    places = {}
    for name, data, place in contents():
        size = sectors(data)
        for at, side in enumerate(sides):
            if size <= room[at] and len(side) < MOST_FILES - 2:
                break
        else:
            sys.exit(f'{DISCS} discs are too few')
        if name.lower() in (n.lower() for n in side):
            sys.exit(f'Two files on a side would be {name}')
        side[name] = data
        places[at, name] = place
        room[at] -= size
    return sides, places


def dfs_copies(files):
    """Two files with the same place are joined, and -exact keeps the dates of the others."""
    from_floppy = {}
    for path, place in files:
        from_floppy.setdefault(place, []).append(path)
    for place, paths in from_floppy.items():
        yield f'copy {",".join(paths)} {HARD}{place} -force' + ' -exact' * (len(paths) == 1)


def make_dfs(folder):
    sides, places = share_out()
    for number in range(1, DISCS + 1):
        first = 2 * (number - 1)
        copies = [
            (f'dfs::{2 * (at - first)}.{name}', places[at, name])
            for at in (first, first + 1)
            for name in sides[at]
        ]
        texts = {
            'E.Install': install(number, DISCS, 'dfs::0.Install', dfs_copies(copies)),
            '$.ReadMe': README.encode('ascii'),
        }
        if sum(map(sectors, texts.values())) > KEPT:
            sys.exit(f'Install of disc {number} is too large')
        made = [
            make_side(f'Source {number}', files, release_date())
            for files in ({**texts, **sides[first]}, sides[first + 1])
        ]
        image = folder / f'panos-1.4-source-dfs-{number}.dsd'
        image.write_bytes(join(made))
        print(f'{image}: {len(copies)} files')


def make_adfs(folder):
    """The files have the same places on these as on the hard disc."""
    files = {}
    for _, data, place in contents():
        files[place] = files.get(place, b'') + data
    discs, room = [{} for _ in range(ADFS_DISCS)], [ADFS_ROOM] * ADFS_DISCS
    for place, data in files.items():
        size = sectors(data)
        at = next((at for at, left in enumerate(room) if size <= left), None)
        if at is None:
            sys.exit(f'{ADFS_DISCS} ADFS discs are too few')
        discs[at][place] = data
        room[at] -= size
    for number, files in enumerate(discs, 1):
        copies, folders = [], {}
        for place, data in files.items():
            parent, name = place.rsplit('.', 1)
            name, extension = name.rsplit('-', 1)
            if (parent, extension) not in folders:
                copies.append(f'copy {FLOPPY}{parent}.*-{extension} {HARD}{parent} -force')
            # Panos looks for NAME-mod in the directory _mod
            folders.setdefault((parent, extension), {})[name] = data
        texts = {'Install': install(number, ADFS_DISCS, f'{FLOPPY}$.Install', copies)}
        image = folder / f'panos-1.4-source-adfs-{number}.adl'
        disc('new', image, '--format=adfs-l', f'--title=Source {number}', '--replace')
        put_adfs(image, '$', {'ReadMe': README.encode('ascii')})
        put_adfs(image, '$._cmd', texts)
        for (parent, extension), named in folders.items():
            put_adfs(image, f'{parent}._{extension}', named)
        print(f'{image}: {len(files)} files')


def put_adfs(image, folder, files):
    if folder != '$':
        disc('mkdir', image, folder, '-p')
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        for name, data in files.items():
            (pathlib.Path(temporary) / name).write_bytes(data)
        disc('put', image, *(pathlib.Path(temporary) / name for name in files), folder)


def main(folder):
    folder = pathlib.Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    make_dfs(folder)
    make_adfs(folder)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
