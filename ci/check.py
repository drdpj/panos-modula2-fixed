"""check.py [BASE]: look for what shouldn't be in this repository, and see that a pull request says what it fixes.

BASE is the commit that a pull request will be merged into, and BODY, in the environment, is what it says. Without
them, only the files are looked at."""

import os
import re
import subprocess
import sys

CANONICAL = 'drdpj/panos-modula2'
LARGEST = 400_000  # bytes in a file: Acorn's compiler is the largest, and a disc or a ROM set is more
IMAGES = re.compile(r'\.(dat|dsc|adf|adl|adfs|ssd|dsd|scp|hfe|rom|beebrom)$|PanData\d*$', re.I)
PERSONAL = re.compile(rb'[A-Za-z]:[\\/]+Users[\\/]|/home/\w|/Users/\w|/c/Users/')
CLOSES = r'\b(?:fix(?:e[sd])?|close[sd]?|resolve[sd]?)\b:?\s+'
FIXED = re.compile(r'FIXED \(((?:#\d+(?:, )?)+)\)')


def git(*arguments):
    return subprocess.run(['git', *arguments], check=True, capture_output=True).stdout


def numbers(text):
    return {int(n) for n in re.findall(r'#(\d+)', text)}


def look_at_files():
    wrong = []
    for name in git('ls-files', '-z').decode().split('\0')[:-1]:
        with open(name, 'rb') as file:
            content = file.read()
        if IMAGES.search(name) or len(content) > LARGEST:
            wrong.append(f'{name}: disc images, ROMs and built files should not be here')
        if name != 'ci/check.py' and PERSONAL.search(content):
            wrong.append(f"{name}: has a path from somebody's own machine")
        if re.match(r'(mod|def)/', name):
            module = re.search(rb'^(?:DEFINITION|IMPLEMENTATION) MODULE (\w+)', content, re.M)
            if not module or not name[4:].startswith(module[1].decode() + '.'):
                wrong.append(f'{name}: the module has another name')
    return wrong


def fixed_in(commit):
    """The issues that the source says are fixed."""
    found = set()
    for name in git('ls-tree', '-r', '--name-only', commit, 'mod', 'asm').decode().split():
        for match in FIXED.findall(git('show', f'{commit}:{name}').decode('latin1')):
            found |= numbers(match)
    return found


def look_at_request(base, body):
    """The issues that it closes should be those that it marks as FIXED."""
    messages = git('log', '--format=%B', f'{base}..HEAD').decode()
    wrong = []
    if re.search(CLOSES + re.escape(CANONICAL) + r'(?:#|/issues/)\d', messages + body, re.I):
        wrong.append(f'This would close an issue of {CANONICAL}, where faults are kept')
    closes = {int(n) for n in re.findall(CLOSES + r'#(\d+)', body, re.I)}
    marked = fixed_in('HEAD') - fixed_in(base)
    if marked - closes:
        wrong.append(f'FIXED in the source, but the description has no "Fixes #": {sorted(marked - closes)}')
    if closes - marked and git('diff', '--name-only', base, 'HEAD', '--', 'mod', 'asm'):
        wrong.append(f'The description fixes these, but no comment says FIXED: {sorted(closes - marked)}')
    return wrong


if __name__ == '__main__':
    problems = look_at_files()
    if len(sys.argv) > 1:
        problems += look_at_request(sys.argv[1], os.environ.get('BODY', ''))
    print('\n'.join(problems) or 'All is well')
    sys.exit(bool(problems))
