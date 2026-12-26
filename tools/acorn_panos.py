"""Acorn's own Panos, in Beebium: a BBC Micro B+ with a 32016 second processor, at full speed.

run(DISC, COMMANDS) gives it commands, and returns what it writes for each of them. The disc is a
hard disc image that has the compiler, and it is changed.

The largest modules need more than the 1 MB that Acorn sold for a BBC Micro. 2 MB is enough for those. So BOARD
is that of the Cambridge Workstation, on which Acorn must have built Panos, with 4 MB. Beebium has it from 0.30."""

import os
import pathlib
import shutil
import subprocess
import uuid

TOP = pathlib.Path(__file__).resolve().parent.parent.parent
CONSOLE = os.environ.get('BEEBIUM_CONSOLE', str(TOP / 'tools/venv/Scripts/beebium-console.exe'))
ROMS = pathlib.Path(os.environ.get('BEEBIUM_ROMS', TOP / 'tools/beebium/roms'))
SCRATCH = pathlib.Path(os.environ.get('M2_BUILD', TOP / 'build/m2fixed')) / 'console'
LARGE_BOARD = ['--tube-acw-32016', 'ram=4096']
ORDINARY_BOARD = ['--tube-32016', 'ram=1024']
BOARD = LARGE_BOARD
PROMPT = '->'
SECONDS = 900  # for one command: a large module takes a minute and a half
SHAPE = bytes.fromhex(
    '0000000800000000000001000102800600800080 0001'.replace(' ', '')
)  # of the disc


def console(name, *arguments, seconds=60):
    environment = dict(os.environ, BEEBIUM_CONSOLE_DIRPATH=str(SCRATCH))
    done = subprocess.run(
        [CONSOLE, '--name', name, *arguments],
        capture_output=True,
        timeout=seconds,
        env=environment,
    )
    return done.stdout.decode('latin1').replace('\r', '')


def give(name, command):
    """Types a command, and returns what came after it, without the next prompt."""
    text = console(
        name, 'run', command, '--timeout', str(SECONDS - 10), '--prompt', PROMPT, seconds=SECONDS
    )
    lines = [l for l in text.splitlines() if l.strip() and l.strip() != PROMPT]
    return '\n'.join(l for l in lines if l.removeprefix(PROMPT).strip() != command)


def run(disc, commands, clock=None):
    """clock is for a Master in place of the B+: the time that its clock starts from, as 2026-12-23T12:34."""
    SCRATCH.mkdir(parents=True, exist_ok=True)
    disc = pathlib.Path(disc).resolve()
    disc.with_suffix('.dsc').write_bytes(SHAPE)
    name = 'm2-' + uuid.uuid4().hex[:8]
    model = 'master-128' if clock else 'model-b-plus'
    machine = [
        '--speed',
        'unlimited',
        *BOARD,
        '--acorn-scsi',
        '--scsi-hdd',
        f'0:{disc}',
    ]
    roms = [(11, 'acorn-adfs_1_40.rom'), (9, 'acorn-dfs_2_26.rom')]
    if clock:
        machine += ['--rtc', f'clock=emulated:time={clock}']
        roms = [(13, 'acorn-adfs_1_40.rom')]  # in place of its own, which loses data on its way to a 32016
    for slot, rom in roms:
        machine += ['--sideways', f'slot={slot}:type=rom:image={ROMS / rom}']
    console(name, 'launch', '--model', model, '--', *machine)
    try:
        if clock:
            console(name, 'run', '*LIB $.Library', '--prompt', '*')  # it doesn't look there by itself
        give(name, '*Panos')
        return [give(name, command) for command in commands]
    finally:
        console(name, 'stop')
        shutil.rmtree(SCRATCH / name, ignore_errors=True)
