"""Compile modules with Acorn's Modula-2 compiler, in Acorn's own Panos.

m2.py MODULE...   compiles mod/MODULE.mod, or assembles asm/MODULE.asm, and leaves its object file in
                  OUT/MODULE.aof
m2.py             does that with every module

Each module is compiled on a Panos that has just been started, in Beebium (see acorn_panos.py), and on
a copy of a hard disc that has the compiler, with newer_compiler.py's changes. Nothing is changed but OUT.

With M2_QUICK=1, the compiler runs in our own Panos instead, for quick tries. The files are kept apart."""

import concurrent.futures
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

import acorn_panos
import quick_panos

HERE = pathlib.Path(__file__).resolve().parent.parent
BUILD = pathlib.Path(os.environ.get('M2_BUILD', HERE.parent / 'build' / 'm2fixed'))
QUICK = bool(os.environ.get('M2_QUICK'))
PLACE = BUILD / ('quick' if QUICK else 'acorn')
OUT = PLACE / 'aof'
DISC = os.environ.get('M2_DISC', str(BUILD / 'newer' / 'disc.dat'))
ACORNDW = os.environ.get('ACORNDW', 'C:/Program Files/Acorn Disk Wrangler/acorndw.exe')
FOLDER = '$.P14'
LIBRARY = '$.P14Lib'  # a directory has room for only 47 files, so the library has its own
IN_LIBRARY = set(
    'CharCodes Debug Exceptions Fields Sets Slist Sort Storage Strings SystemTypes TKCalls'.split()
)
COMPILER = 'adfs::0.$.M2.New.m2c'
ASSEMBLER = 'adfs::0.$.PanosLib.Asm32'
SWITCHES = '$D-,$R-,$T-'  # no debug tables and no checks: Acorn's 1.4 has none
SHORT = 10  # characters in a name on an ADFS disc
MACHINES = 6  # that run at once


def disc(*arguments):
    done = subprocess.run([ACORNDW, *map(str, arguments)], capture_output=True, text=True)
    if done.returncode:
        raise SystemExit(f'{arguments[0]} {arguments[-2:]}: {done.stderr}{done.stdout}')


def panos(image, commands, folder=FOLDER):
    """Gives Panos some commands in a directory, and returns what it writes for each."""
    path = f'|adfs::0.{FOLDER if folder == LIBRARY else LIBRARY}'
    start = ['set date 17-Feb-86 11:00', f'set var m2$Path "{path}"', f'.swd adfs::0.{folder}']
    return (quick_panos if QUICK else acorn_panos).run(image, start + commands)[len(start) :]


def imports(text):
    """The modules that a module names in its imports."""
    text = re.sub(r'\(\*.*?\*\)', '', text, flags=re.S)
    found = re.findall(r'\bFROM\s+(\w+)\s+IMPORT', text)
    for names in re.findall(
        r'(?<!\w)(?<!FROM )IMPORT\s+([\w\s,]+);', re.sub(r'FROM\s+\w+\s+IMPORT[^;]*;', '', text)
    ):
        found += re.split(r'[\s,]+', names.strip())
    return found


def in_order(definitions):
    """Names of the definition modules, each after those that it imports."""
    done = []

    def add(name):
        if name in done or name not in definitions:
            return
        for other in imports(definitions[name]):
            add(other)
        done.append(name)

    for name in definitions:
        add(name)
    return done


def put(image, files, folder):
    """Puts texts on a disc, under the first ten characters of their names."""
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        paths = []
        for name, text in files.items():
            path = pathlib.Path(temporary) / name[:SHORT]
            path.write_bytes(text.encode('latin1'))
            paths.append(path)
        disc('put', image, *paths, folder, '--replace')


def versions(definitions):
    """A mark for each definition module, which changes if it or one that it imports does."""
    marks = {}
    for name in in_order(definitions):
        used = [marks[n] for n in imports(definitions[name]) if n in marks]
        marks[name] = hashlib.sha256(repr((definitions[name], used)).encode()).hexdigest()[:16]
    return marks


def move_into(new, old):
    """Puts a disc in the place of another. The emulator can still have it open for a moment."""
    for _ in range(20):
        try:
            return new.replace(old)
        except PermissionError:
            time.sleep(1)
    return new.replace(old)


def with_definitions():
    """Returns a disc that has the symbol files of all the definition modules. Compiles those that
    have changed since the last time."""
    definitions = {p.stem: p.read_text('latin1') for p in sorted((HERE / 'def').glob('*.def'))}
    ready, known = PLACE / 'definitions.dat', PLACE / 'definitions.json'
    now = versions(definitions)
    before = json.loads(known.read_text()) if known.exists() and ready.exists() else {}
    if now == before:
        return ready
    ready.parent.mkdir(parents=True, exist_ok=True)
    image = ready.with_name('new.dat')
    shutil.copy(ready if before else DISC, image)
    for folder in (LIBRARY, FOLDER):  # Panos's own come last, as they use the library
        for part in () if before else ('', '._def', '._mod', '._asm', '._sym', '._aof', '._key'):
            disc('mkdir', image, folder + part)
        here = {n: t for n, t in definitions.items() if (n in IN_LIBRARY) == (folder == LIBRARY)}
        changed = [n for n in in_order(here) if now[n] != before.get(n)]
        if not changed:
            continue
        put(image, {n: here[n] for n in changed}, folder + '._def')
        said = panos(image, [f'{COMPILER} {n} -def' for n in changed], folder)
        if any(said):
            print('\n'.join(filter(None, said)))
            raise SystemExit('The definition modules have mistakes')
    move_into(image, ready)
    known.write_text(json.dumps(now))
    return ready


def compile_module(name, ready, switches=SWITCHES, source=None, out=None):
    """Compiles one module, or another version of it. Returns what the compiler said, which is nothing if all is well."""
    source = (source or HERE / 'mod' / f'{name}.mod').read_text('latin1')
    out = out or OUT
    folder = LIBRARY if name in IN_LIBRARY else FOLDER
    marked = re.search(r'Compiled with: "(.*?)"', source)
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        image = pathlib.Path(temporary) / 'disc.dat'
        shutil.copy(ready, image)
        put(image, {name: source}, folder + '._mod')
        command = f'{COMPILER} {name} -switches "{marked[1] if marked else switches}"'
        said = panos(image, [command], folder)[0]
        object_file = pathlib.Path(temporary) / name[:SHORT]
        (out / f'{name}.aof').unlink(missing_ok=True)
        if not said:
            disc('get', image, f'{folder}._aof.{name[:SHORT]}', temporary)
            out.mkdir(exist_ok=True)
            shutil.copy(object_file, out / f'{name}.aof')
        return said


def assembler_source(name):
    return HERE / 'asm' / f'{name}.asm'


def assemble_module(name, ready):
    """Assembles one module. Returns the assembler's complaints, if any."""
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temporary:
        image = pathlib.Path(temporary) / 'disc.dat'
        shutil.copy(ready, image)
        put(
            image,
            {p.stem: p.read_text('latin1') for p in (HERE / 'asm').glob('*.asm')},
            f'{FOLDER}._asm',
        )
        said = panos(image, [f'{ASSEMBLER} {name[:SHORT]}'])[0]
        (OUT / f'{name}.aof').unlink(missing_ok=True)
        if 'passes required' not in said or '**' in said:
            return said
        disc('get', image, f'{FOLDER}._aof.{name[:SHORT]}', temporary)
        OUT.mkdir(exist_ok=True)
        shutil.copy(pathlib.Path(temporary) / name[:SHORT], OUT / f'{name}.aof')
        return ''


def make(name, ready):
    if assembler_source(name).exists():
        return assemble_module(name, ready)
    return compile_module(name, ready)


def main(names):
    names = names or [
        p.stem for p in sorted([*(HERE / 'mod').glob('*.mod'), *(HERE / 'asm').glob('*.asm')])
    ]
    ready = with_definitions()
    bad = 0
    with concurrent.futures.ThreadPoolExecutor(MACHINES) as pool:
        for name, said in zip(names, pool.map(lambda n: make(n, ready), names)):
            if said:
                print(f'== {name}\n{said}')
                bad += 1
    return bad


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
