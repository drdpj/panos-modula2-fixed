"""programs.py [GROUP...]: run Acorn's own programs on Acorn's Panos 1.40 and on ours, and compare.

They were all compiled for Acorn's Panos, so they must do the same on both: write the same, and make the same files.
Each group of commands has a machine of its own, in Beebium. What it needs is the same as for run.py."""

import concurrent.futures
import difflib
import pathlib
import re
import sys
import tempfile

import run

DEMOS = '.swd adfs::0.$.PanosDemos'
GROUPS = {  # commands, and the files that they make
    'c': (
        [DEMOS, 'cc cerat', 'link cerat c,pas'],
        ['$.PanosDemos._aof.cerat', '$.PanosDemos._rif.cerat'],
    ),
    'pascal': ([DEMOS, 'pascal perat', 'link perat pas'], ['$.PanosDemos._rif.perat']),
    'assembler': ([DEMOS, 'asm32 aerat', 'link aerat'], ['$.PanosDemos._rif.aerat']),
    'fortran': ([DEMOS, 'f77 ferat', 'link ferat f77'], ['$.PanosDemos._rif.ferat']),
    'files': (
        [
            'create fred-txt',
            'copy hi-cmd two-cmd',
            'copy *-cmd *-txt',
            'rename two-txt three-txt',
            'rename *-txt *-old',
            'show hi-old',
            'catalogue',
            'access hi-old',
            'delete three-old -noconfirm',
            'delete none-old -noconfirm',
            'catalogue *-old',
            'hi',
        ],
        ['$.t._old.hi', '$.t._cmd.two'],
    ),
    'store': (
        [
            'copy hi-cmd store:one',
            'copy store:one store:two',
            'show store:two',
            'rename store:two store:three',
            'catalogue store:',
            'copy adfs::0.$.PanosDemos.perat-rif store:perat-rif',
            'copy faults-rif store:faults-rif',
            'store:faults 0',
            'delete store:one -noconfirm',
            'delete store:none -noconfirm',
            'copy store:perat-rif back-rif',
        ],
        ['$.t._rif.back'],
    ),
    'commands': (
        [
            '.obey hi',
            '.obey -name fred hi',
            '.obey none',
            '.run faults 0',
            '.run -name fred faults 0',
            '.run faults',
            '.run none',
            '.obey',
            'show var cli$resultcode',
        ],
        [],
    ),
    'strings': (
        [
            'set var fred "hello there"',
            'show var fred',
            'set var alias$say ".echo said"',
            'say it',
            'show var *',
            'delete var fred',
            'show errors',
            '.pwd',
            'no_such_program',
            'show var cli$resultcode',
        ],
        [],
    ),
}  # fmt: skip
CHANGES = re.compile(r'\d\d:\d\d(:\d\d)?(\.\d\d)?')  # the time
TIME_IN_FILE = re.compile(rb'\d\d:\d\d:\d\d')  # the C compiler puts it in an object file


def without_stray_zero(program):
    """Takes out the instruction of Acorn's C library that writes a zero at a length that it never set. It can end
    Acorn's Panos, and ours is safe from it (#109). The second place that has it is right, as the length is set."""
    load = bytes.fromhex('D7C16C')  # MOVD -20(FP), R7
    store = bytes.fromhex('5CE0C7BEDC')  # MOVQB 0, -292(FP)[R7:B]
    if program.count(load + store) != 2:
        sys.exit('The C library is another one')
    return program.replace(load + store, load + b'\xa2' * len(store), 1)


def work(panos, group):
    """Returns what each command wrote, and the files."""
    given, files = GROUPS[group]
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        folder = pathlib.Path(temporary)
        image = folder / 'disc.dat'
        run.start(image, panos)
        (folder / 'hi').write_bytes(b'$ .echo hello\n')
        run.m2.disc('put', image, folder / 'hi', run.FOLDER + '._cmd')
        (folder / 'faults').write_bytes(without_stray_zero(run.PROGRAM.read_bytes()))
        run.m2.disc('put', image, folder / 'faults', run.FOLDER + '._rif')
        said = run.commands(image, *given)
        made = {}
        for file in files:
            run.m2.disc('get', image, file, temporary, '--replace')
            content = (folder / file.rpartition('.')[2]).read_bytes()
            made[file] = TIME_IN_FILE.sub(b'(time)', content)
        return [CHANGES.sub('(time)', text) for text in said], made


def compare(group, theirs, ours):
    """Writes how the two differ. Returns how many commands and files do."""
    bad = 0
    for command, a, b in zip(GROUPS[group][0], theirs[0], ours[0]):
        if a != b:
            bad += 1
            print(f'{group}: {command}')
            both = a.splitlines(), b.splitlines()
            print(*difflib.unified_diff(*both, "Acorn's", 'ours', lineterm='', n=0), sep='\n')
    for file, content in theirs[1].items():
        if content != ours[1][file]:
            bad += 1
            print(f'{group}: {file} differs: {len(content)} bytes, ours {len(ours[1][file])}')
    empty = sum(not text for text in theirs[0])
    print(f'{group}: {len(theirs[0])} commands ({empty} wrote nothing) and {len(theirs[1])} files, {bad} differ')
    return bad


def main(groups):
    run.ordinary_machine()
    run.acorn_panos.SECONDS = 200
    run.build()
    bad = 0
    with concurrent.futures.ThreadPoolExecutor(run.MACHINES) as pool:
        both = {
            g: [pool.submit(work, p, g) for p in (run.ACORNS, run.OURS)] for g in groups or GROUPS
        }
        for group, (theirs, ours) in both.items():
            bad += compare(group, theirs.result(), ours.result())
    return bad


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
