"""run.py [CASE...]: try the faults that are fixed, on Acorn's Panos 1.40 and on ours, both in Beebium.

faults.c does the cases, and is compiled and linked by Acorn's compiler and linker, in Acorn's Panos. Each case then
has a machine of its own that has just been started, as some of them stop or damage Acorn's Panos. It is an ordinary
one, with 1 MB. EXPECTED says what ours should write. What Acorn's writes is shown beside it, as it should differ.

HARD_DISC is an image of a hard disc with Panos 1.40, which isn't changed. PANDATA is Acorn's PanData, and ours is the
one that link.py made. The rest is as for m2.py."""

import concurrent.futures
import os
import pathlib
import shutil
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'tools'))
import acorn_panos  # noqa: E402
import m2  # noqa: E402

TOP = HERE.parent.parent
HARD_DISC = os.environ.get('HARD_DISC', str(TOP / 'decompile/discs/panos-1.40.dat'))
ACORNS = os.environ.get('PANDATA', str(TOP / 'build/PanData14'))
OURS = m2.PLACE / 'PanData'
PROGRAM = m2.PLACE / 'faults-rif'
FOLDER = '$.t'
MACHINES = int(os.environ.get('MACHINES', 6))  # that run at once
LINES = 8  # to show of what a case wrote: a Panic can write hundreds
NO_CHANGE = '0 changed after'
LOW = '0 changed at the start of memory'
SCREENS = 'few calls 1, all counted 1'
QUEUE_TOLD = 'called 16, told 1, all accounted for 1'  # one of the queue's 16 places says that some are lost
TOO_LONG = ['+++ User string result buffer is too small', '+++ Detected by module Parameter']
OBEYED = ['$ .echo hello', 'hello', "[[[ End of command file 'adfs::0.$.t.hi-cmd' ]]]"]
VERSION = 1000  # not a fault: what Panos calls itself
EXPECTED = {
    VERSION: ['1.4f1'],
    62: ['top 0', 'apart 1', 'second 0', 'third 0'],
    44: ['all 1', 'same stream twice 0, then F0303E06'],
    35: ['read F0303E09, 0 bytes, 0 changed', 'again 9 bytes, xx'],
    32: [
        'read a, flushed 0, at 1, then b',
        'written, flushed 0, at 701, then z',
        'again 0, at 703',
        'at the end 0, at 3000, end 1',
        'file 3000 bytes, 2 different',
        'xXzY',
    ],
    232: ['flushed 0, at 10', 'file 100 bytes, 1 different', 'jXl'],
    33: [
        'moved 0, at 3000, end 1',
        'read F0303E09',
        '0 not written, at 3600',
        'back 0, at 26, end 0, a',
        'file 3600 bytes, 0 different',
    ],
    133: ['moved 0, at 5000, end 1', 'file 5000 bytes, 0 different'],
    34: [
        'at 100: 0, 200 left',
        'at 300: 0, 0 left',
        'at 900: 0, 0 left',
        'at 299: 0, 1 left',
        'at 2900: 0, 100 left',
        'at 5000: 0, 0 left',
    ],
    36: [
        'adfs::0.$.t.one output: read F0303E05, 0, written 0, 10',
        'adfs::0.$.t.one input: written F0303E05, 0, read F0303E09, 30',
        'store:one output: read F0303E05, 0, written 0, 10',
        'store:one input: written F0303E05, 0, read F0303E09, 30',
        'vdu: read F0303E05, 0',
    ],
    136: ['read 0, 10', 'none: read F0303E02, 0, written F0303E02, 0'],
    12: [
        'a/3: x: taken, lost 0',
        'a[one]: two: taken, lost 0',
        'a,b/l: one -b two three: taken, lost 0',
        'a/r: -a two three: taken, lost 0',
        'a/n: -noa: taken, lost 0',
        'a/e-c: store:one: taken, lost 0',
    ],
    16: [
        'abc/z: x: refused, lost 0',
        'a[one/3: x: refused, lost 0',
        'a/e-c[store:none: x: refused, lost 0',
        'a: one two: refused, lost 0',
        'a: one,two: refused, lost 0',
    ],
    15: [f'some fail 1, some work 1, 0 lost some, {LOW}'],
    9: [
        'Abc/k,Abd/k,A/k: -a one: a=one',
        'Abc/k,A/k,Abd/k: -a one: a=one',
        'Abc/k,Abd/k,B: -a one: error 37 (a)',
    ],
    10: ['error 4 (nobody), error 2 ()'],
    11: ['empty 0, length 0, 0 changed', 'other refused 1, 0 changed', 'room 0, length 1, x'],
    17: [
        'a/3: x,: error 38 ()',
        'a/3,b/k: x,-b y: error 38 ()',
        "a: x y: error 24 (y)",
        'a,b/k: - x: error 30 ()',
    ],
    20: [
        'a/l,by/k: stand-by me: a=stand-by me',
        'a/l,by/k: stand -by me: a=stand b=me',
        'a/l,by/k: -a stand -other -by me: a=stand -other b=me',
        "a/l,by/k: 'stand'  -by me: a=stand b=me",
    ],
    1133: [
        "a/l: I don't know: a=I don't know",
        "a/l: a 12\" disc: a=a 12\" disc",
        "a/l: the dogs': a=the dogs'",
        "a/l,b/k: don't -b x: a=don't b=x",
        "a/l: don't \\' know: a=don't \\' know",
        "a/l: I don't know what isn't: a=I don't know what isn't",
        "a/l,b/k: Don't -b x isn't: a=Don't -b x isn't",
        "a/l,b/k: say 'one -b two' now -b x: a=say 'one -b two' now b=x",
        "a/l: 'it isn: error 19 ()",
        "a/l: say 'one two: error 19 ()",
        'done 1133',
        "$ .echo you said it isn't here",
        "you said it isn't here",
        "[[[ End of command file '@.say-cmd' ]]]",
    ],
    57: ['printer 1', '+++ Fatal event: Escape', '+++ Detected by module Event', 'soon 1', 'done 157'],
    45: ['error: none, the next one is it 0', 'control: none, the next one is it 0'],
    46: [
        'input F0303E05, kept 1',
        'output F0303E05, kept 1',
        'update F0303E05, kept 1',
        'error F0303E02, kept 1',
        'none F0303E02, none again 1',
    ],
    47: [
        'control: 0, names of 15, 0 not set, 0 odd',
        'output: 0, names of 15, 0 not set, 0 odd',
        'tt: 0, names of 15, 0 not set, 0 odd',
        'null: 0, names of 15, 0 not set, 0 odd',
        'adfs: 0, names of 10, 0 not set, 0 odd',
        'control: 0, names of 10, 0 not set, 0 odd',
    ],
    66: ['open 80F0FE16', 'closed 0'],
    70: [f'open 2, {NO_CHANGE} the buffer', 'no room 80F0FE12', f'closed 1, av, {NO_CHANGE}'],
    170: [f'long 1, 0 wrong, {NO_CHANGE}'],
    79: [f'*-a xyz-a *-b: 0, 5, xyz-b, {NO_CHANGE}'] * 2,
    80: [f'abc* abc xy*: 0, 2, xy, {NO_CHANGE}', f'abc* abcd xy*: 0, 3, xyd, {NO_CHANGE}'],
    81: [f'*-? ab-c *+?: 0, 4, ab+c, {NO_CHANGE}'],
    48: ['255 0', '600 F0404E04'],
    37: ['set 1', 'same name 1'],
    31: ['none 0', 'three 0, four 1'],
    59: ['$ .echo hello', 'hello', "[[[ End of command file 'adfs::0.$.t.hi-cmd' ]]]"],
    75: [f'file 0, null 1, {LOW}'],
    175: [f'some fail 1, some work 1, 0 wrong, {LOW}'],
    275: [f'some fail 1, some work 1, 0 wrong, {LOW}'],
    28: [f'files 1, some fail 1, some work 1, 0 wrong, {LOW}'],
    128: [f'files 1, some fail 1, some work 1, 0 wrong, {LOW}'],
    74: [
        f'all 80303E09, 15 bytes, az, {NO_CHANGE}',
        'more 80303E09, 0 bytes',
        'part 0, 4 bytes, jz',
    ],
    72: ['16 letters 0', 'back 0', '17 letters 80F0FE13', 'still there 0'],
    5: ['off 0, read 80303E17, off 0'],
    27: ['ended 80808E03, lost the room of 0 files'] * 2,
    30: ['*-txt 3', '*-TXT 3', '*-Mod 1', '*-xt 0'],
    38: [
        '10: 0, 10 of k, 0 wrong',
        '256: 80909E03, 10 of k, 0 wrong',
        '255: 0, 255 of v, 0 wrong',
        '10: 0, 10 of k, 0 wrong',
        'full 80909E03',
        '100: 80909E03, 10 of k, 0 wrong',
        '9: 0, 9 of j, 0 wrong',
        '10: 0, 10 of k, 0 wrong',
    ],
    49: [
        'mine.Plain: 0, itself',
        'mine.XPlain: 0, the one that signals',
        'mine.Xray: 0, itself',
        'mine.Xtwo: 0, itself',
        'mine.XXtwo: 0, the one that signals',
        'mine.XAlone: 80A04E02, (XAlone), not called',
    ],
    4: ['nothing 0', 'with a word 0', 'word', 'something 0'],
    7: [
        '6 in 10: 0, 5, -1234',
        '5 in 10: 0, 5, -1234',
        '6 in 16: 0, 6, -16_FF',
        '5 in 16: 80110E01',
        '4 in 10: 80110E01',
    ],
    23: ['dumped 0', 'full 80C0CEC6'],
    25: ['nfs 0', 'time 2026-12-23 12:34'],
    225: ['nfs 0', 'time 1986-12-23 12:34'],
    26: [
        "File name ':0.$.t.50%off' is illegal",
        "File name ':0.$.t.%off%' is illegal",
        'File not found: adfs::0.$.t.plain',
        "Bad device name '<unknown>'",
    ],
    41: ['action 80808E01', 'action 80808E01', 'address 80808E05', 'right 0, taken 0, stopped 0'],
    42: ['80808E01, lost 0'],
    43: ['nfs 0', '0, 2026-12-23 00:00:00.00', '0, 1994-12-23 00:00:00.00'],
    55: ['nfs 0', 'station 0', 'name 0', 'refused 80C0CEA9', 'Not there'],
    60: ['', 'Store failure!', 'Module Table:'],
    77: [
        '1986-02-00 11:23:12.14: 80606E02',
        '00 Feb 86 11:23:12: 80606E02',
        '1986-02-01 11:23:12.14: 3F 4060188E, 1986-02-01 11:23:12.14, 01 Feb 86 11:23:12',
        '31 Jan 86 11:23:12: 3F 3FDC4280, 1986-01-31 11:23:12.00, 31 Jan 86 11:23:12',
    ],
    29: [
        'adfs::0.$.t.src, : 3 one-mod plain two-def',
        'adfs::0.$.t.src-, : 3 one-mod plain two-def',
        'adfs::0.$.t.src-, -mod: 1 one-mod',
        'adfs::0.$.t.none-, : 80F0FE09',
        'store:src-, -mod: 1 one-mod',
        'store:-, : 80F0FE0B',
    ],
    67: [
        'store:dir: locked 1, renamed 0, deleted 0',
        'adfs::0.$.t.dir: locked 1, renamed 0, deleted 0',
    ],
    1: [*OBEYED, 'ended with 0', *OBEYED, '0, ended with 0', 'ended with 80A0CEC2', '80A0CEC2, ended with 0'],
    39: ['+++ Cannot resume program', '+++ Detected by module Exception', 'alive'],
    139: ['went on'],
    82: [
        '4 of -mod: 2 files, 0 bytes left on the stack',
        '4 of -def: 1 files, 0 bytes left on the stack',
        '4 of -models: 2 files, 0 bytes left on the stack',
    ],
    83: [f'{i}: the same, 0 bytes left on the stack' for i in range(3)],
    129: ['written 80F0FE06, closed 0', 'deleted 0'],
    51: ['mine.Plain: 0, right 1', 'mine.Value: 0, 1234'],
    52: ['mine.Value: 0, 1234', 'mine.Value: 80A04E00, (), 77', 'mine.Value: 80A04E00, (), 77'],
    53: ["mine.Value: 80A04E02, (None), didn't run"],
    64: ['16 letters 80F0FE13, lost 0'],
    124: [
        'store:short store:abcdefghijklmnop: 0',
        'write 80F0FE13',
        'store:abcdefghijklmnop: 0, 5 bytes',
    ],
    65: [
        'new 80F0FE17, made 80F0FE17, old 80F0FE17',
        'store:new: 80F0FE03',
        'store:made: 80F0FE03',
        'store:old: 0, 5 bytes',
        'store:9: 0, 1 bytes',
    ],
    68: ['file 0, directory 0, again 80F0FE14'],
    69: [
        'store:dir.^.one: 0, 5 bytes',
        'store:$.dir.^.one: 0, 5 bytes',
        'store:$.dir.sub.^.two: 0, 7 bytes',
        'store:$.dir.sub.^.^.one: 0, 5 bytes',
        'store:$.^.one: 0, 5 bytes',
        'store:&.dir.^.one: 0, 5 bytes',
    ],
    71: [
        'store:dir store:Dir.new: 80F0FE21',
        'store:$.dir store:dir.sub.new: 80F0FE21',
        'store:dir.two: 0, 7 bytes',
        'store:dir store:dirs: 0',
        'store:dirs.two: 0, 7 bytes',
    ],
    73: [
        'at 100: 0, 0 left',
        'read 80303E09, written 0',
        'store:gap: 0, 102 bytes',
        '0 wrong, then xy',
        'at 40000: 0, 0 left',
        'read 80303E09, written 0',
        'store:gap: 0, 40002 bytes',
        '0 wrong, then xy',
        'store:gap: 0, 40002 bytes',
    ],
    58: ['done 0', 'came back 0'],
    24: ['first 80F0FE24', 'again 80F0FE24'],
    108: ['bad name 220, other 0'],
    109: ['as C does: 1', 'others: 1234 1234'],
    40: ['0 0 0 0 1 0 2 0 0 0 0 2'] * 2 + ['done 140', '0 0 0 0 1 0 2 0 0 0 0 2'],
    85: ['other 1, lost 0', 'then other 1, lost 0'],
    86: ['came 1, from before the handler 0', 'after it 1'],
    186: ['handler 1', '+++ Fatal event: Escape', '+++ Detected by module Event', 'alive'],
    115: [SCREENS] * 2,
    215: ['came 1', SCREENS],
    315: [SCREENS],
    87: ['called 17, told 0, all accounted for 0'],
    187: [QUEUE_TOLD] * 2,
    287: ['called 17, told 0, all accounted for 0', QUEUE_TOLD],
    387: [QUEUE_TOLD],
    3: [*TOO_LONG, *TOO_LONG, 'alive'],
    78: [
        '1910-01-01 00:00:00.00: 7 58B8D800, 1910-01-01 00:00:00.00, 01 Jan 10 00:00:00',
        '1986-02-17 11:23:12.14: 3F 489D788E, 1986-02-17 11:23:12.14, 17 Feb 86 11:23:12',
        '1999-12-31 23:59:59.99: 49 7947C7FF, 1999-12-31 23:59:59.99, 31 Dec 99 23:59:59',
        '2000-01-01 00:00:00.00: 49 7947C800, 2000-01-01 00:00:00.00, 01 Jan 00 00:00:00',
        '2000-02-29 12:00:00.00: 49 97EC0500, 2000-02-29 12:00:00.00, 29 Feb 00 12:00:00',
        '2026-12-23 12:34:56.78: 5D 4BB0640E, 2026-12-23 12:34:56.78, 23 Dec 26 12:34:56',
        '2099-12-31 23:59:59.99: 92 F31365FF, 2099-12-31 23:59:59.99, 31 Dec 99 23:59:59',
    ],
    178: [
        '1909-12-31 23:59:59.99: 80606E02',
        '1826-12-23 12:34:56.78: 80606E02',
        '2001-02-29 12:00:00.00: 80606E02',
        '2100-01-01 00:00:00.00: 80606E02',
        '29 Feb 01 12:00:00: 80606E02',
    ],
    278: [
        '01 Jan 80 00:00:00: 3A C7524200, 1980-01-01 00:00:00.00, 01 Jan 80 00:00:00',
        '31 Dec 99 23:59:59: 49 7947C79C, 1999-12-31 23:59:59.00, 31 Dec 99 23:59:59',
        '29 Feb 00 12:00:00: 49 97EC0500, 2000-02-29 12:00:00.00, 29 Feb 00 12:00:00',
        '23 Dec 26 12:34:56: 5D 4BB063C0, 2026-12-23 12:34:56.00, 23 Dec 26 12:34:56',
        '31 Dec 79 23:59:59: 84 411DDF9C, 2079-12-31 23:59:59.00, 31 Dec 79 23:59:59',
    ],
    54: ['today 0, 2026-12-23'],
    154: ['today 0, 1999-12-23'],
    254: ['today 0, 2000-02-29'],
    378: ['set 0', 'then 0, 2000-01-01', 'date 0, 01 Jan 00'],
}
LONG = 'a' * 130
TYPED = {VERSION: ['.echo <sys$version>'], 3: [f'.obey {LONG}', f'.run {LONG}', '.echo alive'], 186: ['faults 186', '.echo alive'], 39: ['faults 39', '.echo alive'], 57: ['faults 57', 'faults 157'],
         60: ['.debug vdu:', 'faults 60'],
         1133: ['faults 1133', "say it isn't here"]}  # at the prompt
ONLY_FIRST = {60}  # it goes on with the whole heap, so only the lines before that are compared

MASTERS = {  # for a case that needs a Master: what its clock says
    54: '2026-12-23T12:34',
    154: '1999-12-23T12:34',
    254: '2000-02-29T12:34',
}


def start(image, panos):
    """Makes a disc that starts this Panos."""
    shutil.copy(HARD_DISC, image)
    with tempfile.TemporaryDirectory() as temporary:
        path = pathlib.Path(temporary) / 'PanosData'
        shutil.copy(panos, path)
        m2.disc('put', image, path, '$.PanosLib', '--replace')
    for part in ('', '._c', '._aof', '._rif', '._cmd'):
        m2.disc('mkdir', image, FOLDER + part)


def commands(image, *given, clock=None):
    first = [f'.swd adfs::0.{FOLDER}']
    if not clock:
        first.insert(0, 'set date 17-Feb-86 11:00')
    return acorn_panos.run(image, first + list(given), clock)[len(first) :]


def ordinary_machine():
    """One with 1 MB, as Acorn sold for a BBC Micro."""
    acorn_panos.BOARD = acorn_panos.ORDINARY_BOARD


def build():
    """Compiles faults.c, if it has changed."""
    source = HERE / 'faults.c'
    if PROGRAM.exists() and PROGRAM.stat().st_mtime > source.stat().st_mtime:
        return
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        folder = pathlib.Path(temporary)
        image = folder / 'disc.dat'
        start(image, ACORNS)
        shutil.copy(source, folder / 'faults')
        m2.disc('put', image, folder / 'faults', FOLDER + '._c')
        said = commands(image, 'cc faults', 'link faults c,pas')
        print('\n'.join(said))
        m2.disc('get', image, FOLDER + '._rif.faults', temporary, '--replace')
        shutil.copy(folder / 'faults', PROGRAM)


def without_stray_zero(program):
    """Takes out the instruction of Acorn's C library that writes a zero at a length that it never set. It can end
    Acorn's Panos, and ours is safe from it (#109). The second place that has it is right, as the length is set."""
    load = bytes.fromhex('D7C16C')  # MOVD -20(FP), R7
    store = bytes.fromhex('5CE0C7BEDC')  # MOVQB 0, -292(FP)[R7:B]
    if program.count(load + store) != 2:
        sys.exit('The C library is another one')
    return program.replace(load + store, load + b'\xa2' * len(store), 1)


def try_case(panos, case):
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        folder = pathlib.Path(temporary)
        image = folder / 'disc.dat'
        start(image, panos)
        program = PROGRAM.read_bytes()
        if panos == ACORNS and case != 109:
            program = without_stray_zero(program)
        (folder / 'faults').write_bytes(program)
        (folder / 'hi').write_bytes(b'$ .echo hello\n')
        m2.disc('put', image, folder / 'faults', FOLDER + '._rif')
        m2.disc('put', image, folder / 'hi', FOLDER + '._cmd')
        if case == 1133:  # issue 133
            (folder / 'say').write_bytes(b'$ .echo you said <arguments>\n')
            m2.disc('put', image, folder / 'say', FOLDER + '._cmd')
        typed = TYPED.get(case, [f'faults {case}'])
        return '\n'.join(commands(image, *typed, clock=MASTERS.get(case)))


def main(cases):
    acorn_panos.SECONDS = 400  # faults.c takes about three minutes to compile
    build()  # with 4 MB, as the compiler fails on it with 1
    ordinary_machine()
    acorn_panos.SECONDS = 60
    cases = [int(c) for c in cases] or list(EXPECTED)
    bad = 0
    with concurrent.futures.ThreadPoolExecutor(MACHINES) as pool:
        both = {c: [pool.submit(try_case, p, c) for p in (ACORNS, OURS)] for c in cases}
        for case, (theirs, ours) in both.items():
            theirs, ours = theirs.result(), ours.result()
            last = [] if case in TYPED else [f'done {case}']
            theirs, ours = ([l.strip() for l in text.splitlines()] for text in (theirs, ours))
            expected = EXPECTED.get(case, []) + last
            good = (ours[: len(expected)] if case in ONLY_FIRST else ours) == expected
            bad += not good
            print(f"== {case}: {'right' if good else 'WRONG'}")
            for name, text in (("Acorn's", theirs), ('ours', ours)):
                lines = text[:LINES] or ['(nothing)']
                print(f'{name:>8}: ' + ('\n' + ' ' * 10).join(lines))
    return bad


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
