# Panos in Modula-2, with fixes

Acorn's Panos 1.40, the operating system of the 32016 second processor, with its faults being fixed. Programs that were compiled for Acorn's Panos must go on working.

**The canonical source is [panos-modula2](https://github.com/drdpj/panos-modula2)**, a replica in which nothing is repaired. This repository began as a copy of it, with its history. The tag `replica` is where the two part, so `git diff replica` shows everything that is different here.

[FIXES.md](FIXES.md) has the order the faults are done in, what must not change, and how to add a fix. [tests/](tests/README.md) tries the fixes beside Acorn's Panos. [AGENTS.md](AGENTS.md) is for anyone who works on this, whether a person or an AI assistant.

This Panos calls itself **1.4f1** when it starts and in `SYS$Version`, where Acorn's says 1.4. The number after the `f` goes up with each release: it is in `mod/PanosVersion.mod`.

- **A fault of Acorn's** has [an issue here](https://github.com/drdpj/panos-modula2-fixed/labels/acorn-fault), which is closed when it is fixed. In the source it is marked `FAULT:` until then, and `FIXED (#62):` after, with its number. Issues 1 to 88 have the same numbers in the canonical repository, where they stay open.
- **A mistake in the replica** is corrected there, and then merged into this one.
- **A mistake in a fix** belongs in the issues here.

## Building it

You need [AcornDiskWrangler](https://github.com/drdpj/AcornDiskWrangler), Python 3, an image of a hard disc with Panos 1.40, and a 32016 with at least 2 MB, such as the one in Beebium (see [Memory](#compiling-and-comparing)). Everything else is here: the compiler, the assembler and the linker go on the disc with the source.

```sh
cp panos.dat disc.dat
python tools/make_disc.py disc.dat     # ACORNDW says where AcornDiskWrangler's program is
```

**Or use the source discs of a release**, which need nothing but Panos on a hard disc. They have everything that is needed to build it: the source, the compiler, the assembler, the linker and the build script. There are two sets, with the same files. Use one of them:

| Set | For | With each disc in drive 0, type |
|---|---|---|
| Four DFS discs | any machine | `dfs::0.Install` |
| Two ADFS discs | a machine whose ADFS can read floppies. Acorn's 1.40, for a hard disc with a 32016, can't. ADFS 1.30 can, and works with a 32016 if it has the [patched Pandora](https://github.com/drdpj/pandora-adfs-fix) | `adfs::4.$.Install` |

`tools/make_source_discs.py` makes them.

Start Panos from `disc.dat`, and type:

```
.obey adfs::0.$.P14.Build
```

That compiles 47 modules, assembles 10 files and links them. It takes about 36 minutes in Beebium at full speed. The result is `$.P14._rif.PanData`. To start from it, put it in the place of `$.PanosLib.PanosData` **on a copy** of the disc.

`Build-cmd` is that command file, and `PanData-lnk` is the linker's list of files. `make_disc.py` writes both. The linker gives one warning, that `MOD2_DATA` isn't used. That is right: `asm/MOD2_DATA.asm` says what it is for.

## Installing it

A release has **a replacement for disc 1** of the seven that Acorn's Panos 1.40 came on. It is Acorn's disc, with the new `PanData` in place of the old one and an `Upgrade` command. The other six discs don't have `PanData`, so they stay as they are.

**To upgrade a hard disc that has Panos 1.40, this disc is all you need.** Make a copy of the hard disc first. Then start Panos from the hard disc, put the new disc in drive 0, and type:

```
dfs::0.Upgrade
```

Press CTRL-BREAK, and start Panos again. It says 1.4f1. Only one file is replaced, `adfs::0.$.PanosLib.PanosData`, and the old one is kept beside it as `PanosOld`. To go back to that:

```
copy adfs::0.$.PanosLib.PanosOld adfs::0.$.PanosLib.PanosData -exact -force
```

If there is a `PanosOld` already, `Upgrade` says so and leaves it alone, so it stays the Panos that you had first.

**To install Panos on a new hard disc**, do as Acorn's guide says, with this disc in place of disc 1.

`tools/make_floppy.py` makes the disc, from Acorn's and a `PanData`:

```sh
python tools/make_floppy.py disc1.dsd PanData new-disc1.dsd
```

## The source that the fixes start from

This is about the replica, before any fix. All 56 modules are written: 47 in Modula-2 and 9 in assembler (which has a tenth file, that isn't a module). [Its STATUS.md](https://github.com/drdpj/panos-modula2/blob/main/STATUS.md) lists them. In the linked program, all the tables, links and data are the same as in Acorn's. What differs is the code of ten modules, in 49 of the 921 procedures in Modula-2.

- **Where a procedure isn't the same**, it is nearly always the size of a branch, or which of the scratch registers R0 to R3 is used. In `File`, from `GetDirEntry` to the end, Acorn's compiler no longer remembered what was in those, and ours does. The compiler is a likely reason (see below).
- **The names of most local variables are ours**, as the program doesn't have them.

`python tools/compare.py` compares each procedure in Modula-2. One is "the same" when all its bytes are, and everything that it calls or uses is the same too. `tools/compare_asm.py` does it for the assembler modules, and `tools/link.py` for the whole program. Here they also show each procedure that a fix has changed.

## What is known

- **The compiler** is the one that Acorn released in October 1985 (`m2c`, "Modula-2 compiler 181 1.01/21"). It gives most of 1.4's code byte for byte, but Acorn seems to have had a later one.
- **Switches:** `$D-,$R-,$T-` (no debug tables and no checks), except in `Sort` and `ErrorOutput`, which have the check of array indexes, and `Dump`, which has all the checks.
- **Some of Acorn's own source of 1.4 has survived.** `Strings`, `SystemTypes`, `CharCodes`, `Slist` and `Sort` are from the compiler's library, on disc 7 of the Modula-2 set. `Debug` is from the library of the Editor. They needed few changes, or none.
- **The definition modules** of the public procedures are from Acorn's Panos interface library of 1985, disc 6. What 1.4 added is at the end of each.
- **Panos 0.12** (1984) is the ancestor of the rest. Its names are used where a procedure is still the same one.
- **Eight modules were always assembler**: 5 `TKRegisters`, 15 `ModuleTable`, 17 `Fields`, 18 `Sets`, 29 `TrapHandler`, 30 `Blocks`, 52 `LinkTable` and 56 `SYSTEM`. The assembler is that of 1986, "32016 ZASM 2.12". Module 1, `MOD2_INIT`, was made by Acorn's Modula-2 linker. Here it is source, as it was in 0.12.
- **How a program's call gets to Panos** is explained in `asm/LinkTable.asm`, and what happens then in `asm/TrapHandler.asm`.

## The folders

| Folder | Has |
|---|---|
| `def/`, `mod/` | The definition and implementation modules |
| `asm/` | The assembler modules |
| `tests/` | The tests of the fixes |
| `ci/` | What GitHub checks for each pull request |
| `acorn/` | Acorn's compiler `m2c` and linker `Link`, with small changes (see below), and the assembler `Asm32` |
| `tools/` | Python programs that compile, compare, and draft source from Acorn's code |

The comment above each procedure ends with its address in Acorn's program, such as `Acorn: 10684`. A bug report can give that, the module, the procedure and the line.

## Compiling and comparing

```sh
python tools/m2.py Convert            # compiles or assembles it. With no name, does it with everything
python tools/compare.py -v Convert    # shows what differs
python tools/compare_asm.py           # the same for the assembler modules
python tools/link.py                  # links Panos, and compares that
```

These are for working on the source. They need things that aren't here, and variables that say where they are:

| Variable | What |
|---|---|
| `PANDATA` | Acorn's `PanData`, the file that Panos 1.40 is in |
| `M2_DISC` | An image of a hard disc that has Panos, `acorn/m2c` as `$.M2.New._rif.m2c`, and `acorn/Asm32` as `$.PanosLib._rif.Asm32` (which it usually has) |
| `ACORNDW` | [AcornDiskWrangler](https://github.com/drdpj/AcornDiskWrangler), which puts files on it |
| `BEEBIUM_CONSOLE`, `BEEBIUM_ROMS` | [Beebium](https://github.com/rob-smallshire/beebium) 0.30 or later, which runs Acorn's Panos. Its Python client has to be installed too |
| `RUN_TOOL` | For quick tries: the program that runs a command in [Panos in C](https://github.com/drdpj/panos) |

**What counts is Acorn's own Panos**, in Beebium: `tools/m2.py` compiles there, one freshly started machine for each module. With `M2_QUICK=1` it uses Panos in C, which is much faster and has given the same object files.

- **Memory.** A BBC Micro's 32016 has 1 MB at most, and that is too little for the largest modules. With 2 MB, the whole build works. `tools/acorn_panos.py` uses the board of the Cambridge Workstation, with 4 MB, which Beebium has from version 0.30 (`--tube-acw-32016`).
- **The compiler is older than Panos 1.4.** It is of October 1985, and Panos 1.4 of February 1986. Panos shows that Acorn had a later one by then, so `acorn/m2c` has four changes. `tools/newer_compiler.py` made it from Acorn's. All the modules that were identical before still are.
  - *Labels*: room for 2000 and not 1000. Without this, `HostFiles` stops with "Label table overflow".
  - *Links*: if a procedure passes on a `VAR` parameter of the procedure outside it to one beside it, the old one leaves out the static link. The new one gives the instruction that Panos 1.4 has.
  - *Registers*: an index could be worked out in the register that has the address of its array. `DecodeArg.AddValue` is right only with this, and is then the same as Acorn's.
  - *ADR*: this is a mistake of the old one, and has nothing to do with Panos 1.4. For `ADR (x [i])` it reads something that was never set, so now and then it stops with "Assertion failed", depending on what was compiled before.
- **The linker has one change** too: `tools/newer_linker.py` made `acorn/Link`. Acorn's linker doesn't accept an empty table that can only be read, unless its object file says that it has been filled. In Panos 1.4 there is one, at the start of all the tables, and the assembler can't write that. `asm/MOD2_DATA.asm` says more.
- Where our code still differs from Acorn's only in the size of a branch, or in a scratch register, the later compiler may be the reason.

A directory on an ADFS disc has room for 47 files. So the library modules are in a directory of their own, which the compiler finds through `m2$Path`.

## Faults of the compiler

What it makes of these isn't what they say:

- **`s >= {...}` for a set gives a branch that looks at the wrong flags.** `Handler.Continue` has that fault.
- **An address can be worked out from the wrong register**, as in one place in `Loader`. `CodeAddress` there is now written so that it isn't.
- `ADR (x [i])`, and passing on a `VAR` parameter of an outer procedure, went wrong in Acorn's compiler of 1985. `acorn/m2c` has those put right (see above).

The replica's page says [how a module was written from Acorn's code, and what the code shows about its source](https://github.com/drdpj/panos-modula2#writing-a-module). The programs in `tools/` for that, such as `draft.py` and `search.py`, came with the replica. Fixes don't need them.

## Whose it is

[NOTICE.md](NOTICE.md) says what is Acorn's here and what is ours. The other project, [Panos in C](https://github.com/drdpj/panos), is what the names come from where Acorn's own aren't known.
