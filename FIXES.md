# Fixing the faults

The numbers are those of [the issues](https://github.com/drdpj/panos-modula2-fixed/labels/acorn-fault). An issue that is closed is fixed, and `FIXED (#62)` in the source says how. The exception is 67, which turned out not to be a fault. Those up to 88 have the same numbers in [panos-modula2](https://github.com/drdpj/panos-modula2/labels/acorn-fault), where they stay open.

## What must not change

A compiled program finds Panos's procedures by name when it is loaded, so the code can move. These have to stay as they are:

- the names in `asm/LinkTable.asm`, and how many words of parameters each call takes off the stack
- the layout of records that programs share with Panos
- results that programs already rely on

The definition modules don't settle what programs do. Look at the compiled ones too.

## What is left, and in which order

The faults that damaged memory, or made Panos hang or stop, came first, then those that gave wrong results, and then leaks, messages and rare cases. Those that could break programs came last. They are all fixed, but for these:

| | Issues |
|---|---|
| To be left as they are, as programs may rely on them | 2, 6, 13, 18 |
| No visible effect | 63, 84, 88 |

A fix takes its number out of this table, and puts it in the list of those that are fixed, below.

## What Acorn's 1.42 fixed, and what is fixed here

Acorn made a later Panos, 1.42. It is on a disc of theirs for testing the floating point unit, and only its program is known, not its source. For each fault, the code of the procedure that has it was compared in 1.40 and 1.42.

| Fault | In Acorn's 1.42 | Here |
|---|---|---|
| 79: `Replace` writes a zero past the end | fixed | fixed |
| 80: `Replace` with a last `*` that stands for nothing | partly: no memory is overwritten, but the length is still one too many | fixed |
| 86: events that nothing waits for are queued | fixed | fixed |
| 87: a full event queue isn't noticed | fixed | fixed |
| 115: the screen's events aren't counted | partly: from reading its code, they are, but one that comes before there is a handler stops them | fixed |
| 56: a tab stops the printer from looking for Escape | fixed | fixed |
| 57: Escape is never noticed while printing | fixed | fixed |
| All the others up to 88 | not fixed: the code with the fault is the same | some: see the list |

**Fixed here:** 1, 3, 4, 5, 7 to 12, 14 to 17, 19 to 62, 64, 65, 66, 68 to 83, 85, 86, 87, 108, 109, 115, 124, 129 and 133.

[The closed issues](https://github.com/drdpj/panos-modula2-fixed/issues?q=is%3Aissue+is%3Aclosed) are always up to date. 109 is a fault of Acorn's C library that Panos now makes harmless.

**Nothing from 1.42 is used here.** The source is that of 1.40, and each fix was written for it. 1.42 is useful in two ways: it shows which changes Acorn thought safe, and if something odd happens in it too, a fix here isn't to blame. It has other changes in about 15 modules, which nobody has gone through.

## Known traps

- **The sizes in `LinkTable`** are what each call takes off the stack, so they mustn't change for a call that works. Those of `XInitDirRead` (#82) and `XGetGlobalStringName` (#83) were one word too small, and are what the definition modules say now. Acorn's own utilities pass all 7 words to the first. The two TBI programs have a piece of code that passes 6, but the one it leaves out is the handle, so it never worked, and nothing in them calls it. No program that was looked at calls the second.
- **1 and 39** were thought to turn something that succeeds into an error, but don't. A command file that ends well gives 0, where it gave whatever was on the stack. And a program that can't be resumed ends with an error, where all of Panos stopped.
- **67** isn't a fault: a new directory in `store:` is locked, and one on ADFS is too, so a program that deletes or renames either has to unlock it first.
- **2, 6, 13 and 18** should stay as they are. A fix would refuse command lines, numbers or key strings that are accepted today.
- **The size of Panos matters to C programs.** Each writes a zero at a place that it never set, before its `main`. `Name` in `Program` makes that harmless (#109), so leave that part as it is.
- **The event queue** has 16 places, and a program that is slow to deal with events now loses those that don't fit (#87), as in Acorn's 1.42. The event 128 says how many, if it is turned on. The screen's events (4) take one place, and X is how many there were (#115).
- **A year with two digits** is 1980 to 2079 now (#78). It was 1910 to 1999, and 00 to 09 were refused. So "17 Feb 75" given to `BinaryTimeOfTextualTime` was 1975, and is 2075. A standard time has all four digits, and those from 1910 to 1999 mean what they did. The command `set date` still refuses two digits other than 84 to 99, as the check is in `set`: type `set date 23-dec-2026 12:34`.
- **A program with a name that nobody has declared** among its variables is refused now (#53), as it always was if the name is in its links. It ran before, with some of its words wrong. None of the 148 programs that were looked at is like that: Acorn's own, and others that were built with Acorn's linker.
- **A date from a file server** has seven bits for the year now (#25, #43), as later servers send it: the highest three are above the day. Older ones leave those as 0, so their dates mean what they did.
- **An error's information** isn't divided by a `%` any more (#26). None of Panos's texts has two, so nothing used that.
- **Capitals in an extension** don't matter in `store:` now (#30), as on a disc. So `delete store:*-txt` takes `README-TXT` too.
- **Moving past the end of a file** is still allowed in `store:` (#73), as it is on a disc, since a program may do that and then write. What is between is zeros now.
- **A file named `^` in `store:`** could be made with a path from the root, such as `store:$.^`. That is the root itself now (#69), as in any other path.
- **A file dated after 1999** still works on Acorn's 1.40, which can run, copy and rename it. It shows the date as raw numbers, such as `FFFFFF5D 4BB053AA`, and leaves it as it is on the disc.

## Adding a fix

1. One branch and one pull request for each issue, or for a group that can't be separated. It says `Fixes #62`, which closes the issue here. **Never put that word before an issue of the canonical repository**, as `drdpj/panos-modula2#62`: it would be closed there, where the fault is kept on purpose.
2. Change the `FAULT:` comment to `FIXED (#62):`, and say what is different now.
3. Move its number in this page, from what is left to what is fixed. Add a trap if the next person should know something.
4. Add a case to [the tests](tests/README.md), and run all of them. They run in Beebium, on Acorn's Panos and on this one.
5. Say in the pull request what was run, and what it said.

## Taking corrections from the replica

```sh
git fetch canonical
git merge canonical/main
```

In a new clone, first type `git remote add canonical https://github.com/drdpj/panos-modula2.git`.
