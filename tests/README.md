# Testing the fixes

`run.py` tries each fault on two versions of Panos, both in the [Beebium](https://github.com/rob-smallshire/beebium) emulator: Acorn's 1.40, and the one built from this source. Ours has to write what is expected. Acorn's is shown beside it, to see that the case does find the fault.

```sh
python tests/run.py          # every case
python tests/run.py 62 35    # these only
```

It returns how many cases went wrong, so 0 is good. A case whose fix isn't in the source that you built goes wrong, of course.

`programs.py` looks for the opposite: that nothing else has changed. It runs Acorn's compilers, linker and utilities on both, and compares what they write and the files that they make.

```sh
python tests/programs.py           # every group of commands
python tests/programs.py store c   # these only
```

Run both before a pull request. Each takes a few minutes.

## What you need

- Python 3, and Beebium 0.30 or later with its Python client (the `beebium` package, which has `beebium-console`)
- [AcornDiskWrangler](https://github.com/drdpj/AcornDiskWrangler), which puts files on the discs
- An image of a hard disc with Panos 1.40, with its C compiler
- Acorn's `PanData`, which is `$.PanosLib.PanosData` on that disc

None of Acorn's discs or ROMs is in this repository.

| Variable | What |
|---|---|
| `HARD_DISC` | The image of the hard disc. It is copied, and never changed |
| `PANDATA` | Acorn's `PanData` |
| `ACORNDW` | AcornDiskWrangler's program |
| `BEEBIUM_CONSOLE` | The program `beebium-console` |
| `BEEBIUM_ROMS` | The folder of ROMs in Beebium's source |
| `M2_BUILD` | A folder for what is built, outside the repository |
| `MACHINES` | How many emulators run at once. It is 6 if not given |

To compile Panos you also need `M2_DISC`: see [README.md](../README.md#compiling-and-comparing). That is done on a 32016 with 4 MB. The tests run on an ordinary one with 1 MB.

If a variable isn't set, a place beside this repository is tried, which is unlikely to be right for you.

## First time

```sh
python tools/m2.py       # compiles everything, which takes some minutes
python tools/link.py     # leaves PanData in M2_BUILD
python tests/run.py
```

`run.py` compiles `faults.c` with Acorn's C compiler the first time, and again when it has changed.

## How it works

1. `faults.c` is an ordinary Panos program in C. It calls Panos's procedures directly, and `faults 62` does the case for issue 62.
2. For each case and each version of Panos, `run.py` makes a copy of the disc, starts a new emulator from it, and types that command. The cases can't disturb each other, even when Acorn's Panos stops or damages its memory.
3. It compares what was written with `EXPECTED`.

A case in `MASTERS` runs on a Master 128 instead, with ADFS 1.40 in place of its own. Its clock starts at the time given there, and runs at the speed of the emulator.

A case that stops Acorn's Panos has no last line `done`, and takes until the time limit. Only the first lines of what it wrote are shown.

## Adding a case

1. In `faults.c`, write a function that does it, and add its number to `main`. Declare what it calls as `extern int Name() asm;`. A string is two arguments: its address and its length. `VAR` parameters are addresses.
2. Don't print addresses, or anything else that changes from one build to the next. Print whether it is right.
3. Run it, and look at both answers. **Work out from the definition module what ours should say**, and don't just copy what it said.
4. Put that in `EXPECTED`.

The number is that of the issue. If one issue needs several cases, add 100, 200 and so on: 170 is a second one for issue 70, that a long file is still loaded whole.

## When programs.py finds a difference

It may be a mistake, so find out why. Some things depend only on how large Panos is, though, and those aren't. An error message can have an address in it. And after some errors, Pascal's library writes a trace of the stack on every version of Panos that was tried except Acorn's 1.40. To see whether a fix is to blame, build the replica, and try the same on that. The commands here were chosen so that they don't depend on it.

**C programs are the worst for this.** Before `main`, Acorn's C library writes a zero at a place that it never set, which can be inside Panos. What that does depends on the sizes of Panos and of the program. It once made a Panos of 124,312 bytes end after a program, and the replica did the same when it was padded to that size. It can end Acorn's 1.40 too. Our Panos prevents it since #109. So that Acorn's goes on as well, `run.py` takes it out of `faults` for Acorn's Panos, and `programs.py` for both. Without that, Acorn's ran `faults` again and again once it had grown to a certain size.

## What isn't tested

For the Econet's faults (25, 43 and 55), `faults.c` puts some 6502 code in the BBC Micro that answers as an Econet would, and lets ADFS be the file server. That shows what Panos does with the answers, but not that a real file server gives them.

These are tests of what programs can see, and of what can be typed (`TYPED` in `run.py`). A fault in something that no program can call directly needs a command, or a program that leads to it.
