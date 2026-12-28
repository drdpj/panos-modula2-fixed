# Working on this repository

This is Acorn's Panos 1.40, the operating system of the 32016 second processor, in Modula-2 and 32016 assembler, with its faults being fixed. Acorn's own compiler of 1985 builds it, inside Panos, in the Beebium emulator.

Read these first:

- [README.md](README.md): what this is, how it is built, and what is known about the compiler
- [FIXES.md](FIXES.md): what is fixed, what comes next, and what must not change
- [tests/README.md](tests/README.md): how the tests are run

## The rules

1. **Programs that were compiled for Acorn's Panos must go on working.** Names, sizes of parameters, layouts of shared records and results are fixed. FIXES.md says more, and lists known traps.
2. **The replica isn't changed from here.** [panos-modula2](https://github.com/drdpj/panos-modula2) is the canonical source, and nothing is repaired there. A mistake in the replica is corrected there, and then merged into this one.
3. **Tests run in Beebium**, on Panos built by Acorn's compiler. The quick way of compiling (`M2_QUICK=1`) is only for finding mistakes in the source early. It says nothing about whether a fix is right.
4. **A fix has a case in `tests/`** that goes wrong with Acorn's Panos and right with ours. If a case can't be made, the pull request says why.
5. **Report what was run, and what it said.** If something wasn't tried, say that.

## The folders

| Folder | Has |
|---|---|
| `def/`, `mod/` | Definition and implementation modules |
| `asm/` | The assembler modules. `LinkTable.asm` lists what programs can call |
| `acorn/` | Acorn's compiler, linker and assembler. Don't change them |
| `tools/` | Python programs that compile, link and compare |
| `tests/` | The tests of the fixes |
| `ci/` | What GitHub checks for each pull request |

## Commands

Set the variables that [tests/README.md](tests/README.md) lists, then:

```sh
python tools/m2.py Store File    # compiles these modules. With no name, does all of them
python tools/link.py             # links Panos
python tests/run.py              # runs all the cases on Acorn's Panos and on ours
python tests/run.py 62           # runs the case for issue 62
python tests/programs.py         # checks that Acorn's own programs do the same on both
```

- For a release, `tools/make_floppy.py` puts a `PanData` on disc 1 of Acorn's installation discs, and `tools/make_source_discs.py` makes the discs of the source, for DFS and ADFS, from which Panos can build itself. The images go with the release, and never in the repository.
- Compile again every module whose source has changed, and everything that imports a definition module that has. `m2.py` doesn't work that out.
- `link.py` ends by saying which modules differ from Acorn's. Those should be the ones with fixes, and those that the replica never matched (see [its STATUS.md](https://github.com/drdpj/panos-modula2/blob/main/STATUS.md)).
- `m2.py`, `run.py` and `programs.py` start up to six emulators at once, and `MACHINES` changes that for the last two. Run one of them at a time: with too many emulators, a command can reach its time limit and look like a fault.

## Making a fix

1. Read the issue, the procedure, **and everything that calls it**. Something may count on the fault.
2. Make the smallest change that does it, **in the style of the original code**. It should look as if Acorn had written it:
   - Follow the module that you are in. Some set `result` and return it at the end, and others return at once.
   - Use its idioms, names and layout: capitals for global variables and fields, small letters for locals, `ELSE` for the ordinary case, and no semicolon before `END`.
   - Use the procedures, constants and errors that are there before you add any.
   - Keep it tidy: one `IF` with `ELSIF` and `ELSE` rather than several, and nothing done twice.
   - Comment what isn't clear from the code, such as a number or a special case, in a few words beside it. Don't comment what the code says itself.
   - Don't tidy, rename or reorder what the fix doesn't need.
3. In the comment above the procedure, change `FAULT:` to `FIXED (#62):`. Say what it does now and what it did before. Keep the `Acorn:` address.
4. Add the case to `tests/faults.c` and `tests/run.py`.
5. Compile, link, and run **all** the cases and `programs.py`.
6. If you learnt something that the next person should know, add it to the traps in FIXES.md.
7. Make a pull request for each issue, or for one group that belongs together. It says `Fixes #62`, and what was run. Never write "fixes" or "closes" before an issue of the canonical repository, such as `drdpj/panos-modula2#62`: GitHub would then close it there.
8. Don't merge it yourself, unless you were asked to.

## What GitHub checks

Each pull request, merged with `main`, has to pass two checks before it can be merged:

- **Build Panos**: Acorn's compiler and linker can build it. They run in [Panos in C](https://github.com/drdpj/panos). This finds fixes that merge without a conflict but don't work together. **It says nothing about whether a fix is right**, so the tests in Beebium are still yours to run.
- **Files and description**: there are no disc images or paths from somebody's machine, and the issues after "Fixes" are those that the source marks as `FIXED (#62)`.

`python ci/check.py main` does the second one here. `python ci/build.py FOLDER` does the first, with `RUN_TOOL` and `ACORNDW` set.

When `main` has changed, a pull request has to be brought up to date before it can be merged. If the change is in the same modules, run the tests in Beebium again too.

## Traps in the language and the tools

- The source is Modula-2 of 1985. There is no short form for much that later compilers have, and `HIGH` of an array with no elements is `MAXCARD`, not -1.
- **Checks are off** (`$R-`, `$T-`) nearly everywhere, so an index that is too large isn't noticed.
- `NIL` is 80000000 hex, and the 32016 has 24 address bits. So writing through `NIL` writes at address 0, where Panos keeps its tables.
- Only the first ten characters of a module's name are used on an ADFS disc.
- The compiler has faults of its own. README.md lists those that are known. If code that looks right does something odd, read what was compiled.
- Acorn's linker ignores the case of letters, so a C function `obey` clashes with Panos's `Obey`.
- Read and write the source as Latin-1.

## What not to commit

Disc images, ROMs, Acorn's `PanData`, built files, or anything about the machine that you work on: no local paths, names of accounts or email addresses. `git diff --cached` before each commit.
