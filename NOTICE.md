# What is ours, and what isn't

The [MIT licence](LICENSE) covers only what was newly written for this project: the fixes, the programs in `tools/`, `tests/` and `ci/`, the comments, and these pages. It can't, and doesn't, give anyone rights in the work of others.

## Not ours

Panos is the work of Acorn Computers Ltd, whoever holds the rights now. What follows is here because it is interesting history. We don't claim to own it, and we give no licence for it.

| What | Where |
|---|---|
| Panos itself. The modules were worked out from the program of Acorn's Panos 1.40, so their design, their names and their messages are Acorn's | `mod/`, `def/`, `asm/` |
| Acorn's own source, nearly as it was: `CharCodes`, `Slist`, `Sort`, `Strings` and `SystemTypes` from the library of the Modula-2 compiler, and `Debug` from that of the Editor | `mod/`, `def/` |
| The definitions of the public procedures, from Acorn's Panos interface library of 1985 | `def/` |
| Parts of Panos 0.12, of 1984, where 1.40 still has the same procedure or table | `mod/`, `asm/` |
| `SYSTEM`, nearly as it is in the library of the Modula-2 compiler | `asm/` |
| Acorn's Modula-2 compiler of October 1985, with four small changes of ours | `acorn/m2c` |
| Acorn's linker for the 32016, of July 1986, with one small change of ours | `acorn/Link` |
| Acorn's assembler for the 32016, of March 1986, as it was | `acorn/Asm32` |

The original compiler is on [Graham Toal's site](https://gtoal.com/acorn/panos/Modula2/). The assembler and the linker are from a hard disc of Panos 1.40. `tools/newer_compiler.py` and `tools/newer_linker.py` made the changed ones, and say what the changes are.

The program of Panos 1.40 itself isn't here.

## Thanks

- [Beebium](https://github.com/rob-smallshire/beebium), by Robert Smallshire, runs Acorn's Panos for the comparisons, and its client takes the code apart. It has the GPL, and none of its code is here.
- [Graham Toal](https://gtoal.com/acorn/panos/Modula2/) put Acorn's Modula-2 discs online.

## If something here is yours

Please open an issue, and it will be taken out or replaced.

This project isn't connected with Acorn, or endorsed by anyone who holds its rights. It was written with help from an AI assistant (Claude).
