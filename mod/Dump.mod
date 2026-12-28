IMPLEMENTATION MODULE Dump;

(* Writes a program's memory to a file, for a debugger to look at after the program has gone wrong.
   The file begins with a table: a DumpHeaderData, and an IndexHeaderData for each thing that is
   in the file, with an IndexEntryData for each piece of it. After the table come the pieces.
   Compiled with: "$D-"
   This is module 53 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, WORD;
FROM Failures IMPORT Panic;
FROM Handler IMPORT UsersEnvironmentPTR;
FROM IO IMPORT CloseStream, FindOutput, SBlockWrite;
FROM Loader IMPORT GetProgramInfo, ModuleEntryRef, ProgramInfo, ScanModules;
FROM Signals IMPORT SystemSignal;
FROM Store IMPORT ForEachBlock, SystemAllocateHere, SystemDeallocate;

TYPE
    SectionKind = (PureKind, ReadOnlyKind, WriteableKind, UninitKind); (* as Loader has them *)
    PieceCounts = ARRAY DumpContent OF CARDINAL;

    (* Where the next piece is described in the table, and where it will be in the file *)
    PositionPtr = POINTER TO Position;
    Position = RECORD
        Next : ADDRESS;
        InFile : CARDINAL;
    END;

(* Writes the table, and then what it says. Acorn: 16ADC *)
PROCEDURE WriteFile (stream : CARDINAL; table : ADDRESS; VAR information : ProgramInfo;
                     environment : UsersEnvironmentPTR) : INTEGER;
VAR
    place : ADDRESS;
    end : ADDRESS;
    header : DumpHeader;
    index : IndexHeader;
    result : INTEGER;
    size : CARDINAL;
    written : CARDINAL;
    i : CARDINAL;
    entry : IndexEntry;

    (* Acorn: 16AC8 *)
    PROCEDURE WriteWord (stream, value : CARDINAL) : INTEGER;
    VAR
            written : CARDINAL;
    BEGIN
            RETURN SBlockWrite (written, stream, 4, ADR (value))
    END WriteWord;

BEGIN
    place := table;
    header := place;
    INC (place, 12);
    size := header^.headerSize;
    end := table + size;
    result := SBlockWrite (written, stream, size, table);
    IF result >= 0 THEN
        WHILE place < end DO
            index := place;
            INC (place, 8);
            FOR i := 1 TO index^.entries DO
                entry := place;
                INC (place, 12);
                CASE index^.type OF
                    Environment :
                        result := SBlockWrite (written, stream, 92, environment)
                |   EntryPoint :
                        result := WriteWord (stream, information.Entry)
                |   ImagePureLoadAddress :
                        result := WriteWord (stream, CARDINAL (information.Sections [0].Address))
                ELSE
                    result := SBlockWrite (written, stream, entry^.size, entry^.base)
                END;
                IF result < 0 THEN
                    RETURN result
                END
            END
        END;
        RETURN 0
    ELSE
        RETURN result
    END
END WriteFile;

(* Acorn: 16BA8 *)
PROCEDURE AddPiece (VAR position : Position; entry : IndexEntry);
BEGIN
    INC (position.InFile, entry^.size);
    INC (position.Next, 12)
END AddPiece;

(* Acorn: 16BBD *)
PROCEDURE AddBlock (address : ADDRESS; size : CARDINAL; VAR argument : WORD);
VAR
    entry : IndexEntry;
    position : PositionPtr;
BEGIN
    position := PositionPtr (argument);
    entry := IndexEntry (position^.Next);
    entry^.base := address;
    entry^.size := size;
    entry^.fileOffset := position^.InFile;
    AddPiece (position^, entry)
END AddBlock;

(* Acorn: 16BDD *)
PROCEDURE AddModule (module : ModuleEntryRef; VAR argument : WORD);
VAR
    entry : IndexEntry;
    position : PositionPtr;
BEGIN
    position := PositionPtr (argument);
    entry := IndexEntry (position^.Next);
    entry^.base := ADDRESS (module);
    entry^.size := 16;
    entry^.fileOffset := position^.InFile;
    AddPiece (position^, entry)
END AddModule;

(* Acorn: 16BFE *)
PROCEDURE CountBlock (address : ADDRESS; size : CARDINAL; VAR count : WORD);
BEGIN
    count := WORD (CARDINAL (count) + 1)
END CountBlock;

(* How many pieces a part has. Acorn: 16C0F *)
PROCEDURE CountBlocks () : CARDINAL;
VAR
    count : CARDINAL;
BEGIN
    count := 0;
    ForEachBlock (CountBlock, count);
    RETURN count
END CountBlocks;

(* Acorn: 16C25 *)
PROCEDURE CountModule (module : ModuleEntryRef; VAR count : WORD);
BEGIN
    count := WORD (CARDINAL (count) + 1)
END CountModule;

(* How many pieces a part has. Acorn: 16C36 *)
PROCEDURE CountModules () : CARDINAL;
VAR
    count : CARDINAL;
BEGIN
    count := 0;
    ScanModules (CountModule, count);
    RETURN count
END CountModules;

(* Counts the pieces, and returns how large the table will be. Acorn: 16C4C *)
PROCEDURE Measure (wanted : DumpContentBits; VAR counts : PieceCounts) : INTEGER;
VAR
    kind : DumpContent;
    size : CARDINAL;
BEGIN
    size := 12;
    FOR kind := Environment TO Heap DO
        IF kind IN wanted THEN
            INC (size, 8);
            CASE kind OF
                ModuleTable :
                    counts [kind] := CountModules ()
            |   Heap :
                    counts [kind] := CountBlocks ()
            ELSE
                counts [kind] := 1
            END;
            INC (size, counts [kind] * 12)
        ELSE
            counts [kind] := 0
        END
    END;
    RETURN size
END Measure;

(* Makes the table in the heap. The pieces are counted before the table is allocated, so it has no
   piece itself. Acorn: 16CF7 *)
PROCEDURE MakeTable (VAR table : ADDRESS; wanted : DumpContentBits; VAR information : ProgramInfo;
                     stack : ADDRESS) : INTEGER;
VAR
    size : CARDINAL;
    counts : PieceCounts;
    result : INTEGER;
    header : DumpHeader;
    entry : IndexEntry;
    kind : DumpContent;
    position : Position;
    argument : ADDRESS;
    section : SectionKind;
    index : IndexHeader;
BEGIN
    size := Measure (wanted, counts);
    result := SystemAllocateHere (table, size);
    IF result < 0 THEN
        RETURN result
    END;
    position.Next := table;
    position.InFile := size;
    header := DumpHeader (position.Next);
    header^.magic := DumpMagic;
    header^.content := wanted;
    header^.headerSize := size;
    INC (position.Next, 12);
    FOR kind := Environment TO Heap DO
        IF kind IN wanted THEN
            index := IndexHeader (position.Next);
            index^.type := kind;
            index^.entries := counts [kind];
            INC (position.Next, 8);
            entry := IndexEntry (position.Next);
            IF kind IN DumpContentBits {ModuleTable, Heap} THEN
                argument := ADR (position);
                IF kind = ModuleTable THEN
                    ScanModules (AddModule, argument)
                ELSE
                    ForEachBlock (AddBlock, argument)
                END
            ELSE
                CASE kind OF
                    Environment :
                        entry^.base := NIL;
                        entry^.size := 92
                |   EntryPoint :
                        entry^.base := NIL;
                        entry^.size := 4
                |   ImagePureLoadAddress :
                        entry^.base := NIL;
                        entry^.size := 4
                |   ImagePure .. ImageUninit :
                        section := SectionKind (ORD (kind) - ORD (ImagePure) + ORD (PureKind));
                        entry^.base := information.Sections [ORD (section)].Address;
                        entry^.size := information.Sections [ORD (section)].Size
                |   Stack :
                        entry^.base := stack;
                        entry^.size := CARDINAL (information.Stack) - CARDINAL (stack)
                END;
                entry^.fileOffset := position.InFile;
                AddPiece (position, entry)
            END
        END
    END;
    IF position.Next # table + size THEN
        Panic ("Dump.ConstructHeader fails")
    END;
    RETURN 0
END MakeTable;

(* FIXED (#23): an error in closing the file is returned. It was ignored, though the last of the
   file may be missing then.
   Acorn: 16E73 *)
PROCEDURE Dump(filename: ARRAY OF CHAR;
                content: DumpContentBits;
            environment: UsersEnvironmentPTR): INTEGER;
VAR
    stack : ADDRESS;
    result : INTEGER;
    closed : INTEGER;
    information : ProgramInfo;
    table : ADDRESS;
    stream : CARDINAL;
BEGIN
    IF environment = NIL THEN
        EXCL (content, Environment)
    END;
    stack := ADR (stack);
    GetProgramInfo (information);
    result := MakeTable (table, content, information, stack);
    IF result < 0 THEN
    ELSE
        result := FindOutput (filename);
        IF result < 0 THEN
        ELSE
            stream := CARDINAL (result);
            result := WriteFile (stream, table, information, environment);
            closed := CloseStream (stream);
            IF result >= 0 THEN
                result := closed
            END
        END;
        SystemDeallocate (table)
    END;
    RETURN result
END Dump;

(* Acorn: 16EE4 *)
PROCEDURE XDump(filename: ARRAY OF CHAR;
                content: DumpContentBits;
            environment: UsersEnvironmentPTR);
VAR
    result : INTEGER;
BEGIN
    result := Dump (filename, content, environment);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END
END XDump;

END Dump.
