IMPLEMENTATION MODULE HostFiles;

(* Files that are kept by the BBC Micro, in any of its filing systems.
   This is module 24 of Panos 1.40. *)

IMPORT FileStream;
FROM SYSTEM IMPORT ADDRESS, ADR, REGISTER, TKCALL;
FROM CharCodes IMPORT CapitalCh;
FROM Convert IMPORT CardinalToString;
FROM Econet IMPORT FindOwnNetwork, HasEconet, ParseStation, SetTimeFromServer;
FROM Error IMPORT BBCError, BBCErrorAbout, Facility, FileFacilityErrors, IOFacilityErrors,
    NoRoomForResult;
FROM Failures IMPORT InitialisationFails, Panic;
FROM Fields IMPORT Extract, Insert;
FROM File IMPORT AllLikeDFS, FileError, FileErrorAbout, OSFileArray, PanosNames;
FROM FileStream IMPORT CallCLI, CloseFile, ComparePaths, FileArguments, HostStream, MoveSectors,
    PathRelation, RemoveCarets, Transfer, TransferBlock;
FROM GlobalString IMPORT GetGlobalString;
FROM Handler IMPORT EscapeError, EscapeSeen;
FROM IO IMPORT DevInterfaceP, DevProc, DeviceOperation, DevicePtr, DirEntryPtr, FileHandle,
    OpenType, OperationBits, OperationBitsSet, STRING, StreamBlockPtr, StreamStatus,
    StreamStatusBits;
FROM IOSupport IMPORT DisposeBuffer, IOError, NewBuffer, SplitName;
FROM Separators IMPORT Ampersand, Colon, Dollar, Dot, Underline;
FROM Store IMPORT SystemAllocate, SystemDeallocate;
FROM Strings IMPORT ConcatCC, CopyCC, ExtractCC, FindC, LengthC;
FROM TKRegisters IMPORT Register, TKCall;
FROM TimeAndDate IMPORT BinaryTime, BinaryTimeOfParts, IsSet, TimeStamp, ValidTimeStamp;
FROM Utils IMPORT EqualIgnoringCase, ExtractElement, SplitAtChar;

CONST
    Text = "...";
    FilingText = "Filing";

CONST
    (* where things are in the second sector of a DFS disc *)
    LoadLow = 0;
    LoadHigh = 1;
    ExecLow = 2;
    ExecHigh = 3;
    LengthLow = 4;
    LengthHigh = 5;
    Mixed = 6; (* the highest bits of those three, and of the sector *)

TYPE
    DevicePart = ARRAY [0..28] OF CHAR;
    PathName = ARRAY [0..133] OF CHAR;
    FullName = ARRAY [0..163] OF CHAR;
    LeafName = ARRAY [0..14] OF CHAR;
    PathPtr = POINTER TO PathName;
    VectorRef = POINTER TO ARRAY [0..100] OF CARDINAL;
    ADFSName = POINTER TO ARRAY [0..9] OF CHAR; (* the ADFS and Econet have such names *)

    (* The first two sectors of a DFS disc. The letter of a file's directory is the last character
       of its name. *)
    DFSName = ARRAY [0..7] OF CHAR;
    DFSSector = RECORD
        Title : DFSName;
        Files : ARRAY [1..31] OF DFSName;
    END;
    DFSCatalogue = ARRAY [0..1] OF DFSSector; (* the names, and then where the files are *)
    LetterPtr = POINTER TO Letter;
    Letter = RECORD
        Name : CHAR;
        Next : LetterPtr;
    END;

    FilingSystem = (DFS, NFS, ADFS, WDFS);
    SystemSet = SET OF FilingSystem;
    OperationSet = SET OF DeviceOperation;
    FilingSystemRecord = RECORD
        Number : CARDINAL; (* the BBC Micro's number for it *)
        Name : ARRAY [0..3] OF CHAR;
        Selected : PathPtr; (* the directory that the filing system has *)
        Default : PathPtr; (* and the one that names without a directory are in *)
    END;

    (* A file server that has been logged on to. *)
    ServerPtr = POINTER TO Server;
    Server = RECORD
        Next : ServerPtr;
        Selected : PathName;
        Default : PathName;
        Disc : ARRAY [0..15] OF CHAR;
        Library : ARRAY [0..11] OF CHAR;
        Handles : ARRAY [0..3] OF CHAR; (* a block for OSWORD: a function and three handles *)
        Station : ARRAY [0..3] OF CHAR; (* another: a function, the station and the network *)
    END;

VAR
    Systems : ARRAY FilingSystem OF FilingSystemRecord;
    Previous : PathPtr; (* the directory that "back" would select *)
    OneDrive : BOOLEAN;
    Current : FilingSystem;
    DefaultSystem : FilingSystem;
    SystemOfNumber : ARRAY [4..11] OF FilingSystem;
    Servers : ServerPtr;
    CurrentServer : ServerPtr;
    DefaultServer : ServerPtr;
    Spare : ARRAY [1..3] OF ServerPtr;
    SystemPart : DevicePart; (* the name of the filing system *)
    Device : DevicePart; (* what was given, which may have a file server too *)
    Path : PathName;

(* An error about the file that is being used. Acorn: 075B0 *)
PROCEDURE NamedError (error : FileFacilityErrors) : INTEGER;
VAR
    buffer : ARRAY [0..163] OF CHAR;
BEGIN
    ConcatCC (Device, Colon, buffer);
    ConcatCC (buffer, Path, buffer);
    RETURN FileErrorAbout (error, buffer)
END NamedError;

(* Acorn: 075FF *)
PROCEDURE NamedBBCError (code : CARDINAL) : INTEGER;
VAR
    buffer : ARRAY [0..163] OF CHAR;
BEGIN
    ConcatCC (Device, Colon, buffer);
    ConcatCC (buffer, Path, buffer);
    RETURN BBCErrorAbout (code, buffer)
END NamedBBCError;

(* Acorn: 0764E *)
PROCEDURE FindFilingSystem (name : ARRAY OF CHAR) : FilingSystem;
VAR
    system : FilingSystem;
BEGIN
    IF LengthC (name) # 0 THEN
        FOR system := DFS TO WDFS DO
            IF EqualIgnoringCase (Systems [system].Name, name) THEN
                RETURN system
            END
        END;
        Panic ("Filing.GetFS - bad name")
    END;
    RETURN DefaultSystem
END FindFilingSystem;

(* Acorn: 07699 *)
PROCEDURE NameOfFilingSystem (number : CARDINAL; VAR name : ARRAY OF CHAR) : INTEGER;
VAR
    system : FilingSystem;
    unused : CARDINAL;
BEGIN
    FOR system := DFS TO WDFS DO
        IF Systems [system].Number = number THEN
            CopyCC (Systems [system].Name, name);
            RETURN 0
        END
    END;
    RETURN FileError (1)
END NameOfFilingSystem;

(* Takes one of the three that were set apart, if there is one left. Acorn: 076D9 *)
PROCEDURE NewServer (VAR server : ServerPtr) : INTEGER;
VAR
    i : CARDINAL;
BEGIN
    i := 1;
    WHILE (i <= 3) AND (Spare [i]^.Selected [0] # 0C) DO
        INC (i)
    END;
    IF i > 3 THEN
        RETURN SystemAllocate (server, 312)
    END;
    server := Spare [i];
    RETURN 0
END NewServer;

(* Acorn: 07719 *)
PROCEDURE DisposeServer (VAR server : ServerPtr);
VAR
    i : CARDINAL;
BEGIN
    i := 1;
    WHILE (i <= 3) AND (Spare [i] # server) DO
        INC (i)
    END;
    IF i > 3 THEN
        SystemDeallocate (server)
    ELSE
        Spare [i]^.Selected [0] := 0C
    END
END DisposeServer;

(* Finds out about the file server that has just been logged on to, if there is one, and makes the
   root (or the user's own directory) the default one. Acorn: 07757 *)
PROCEDURE SetDirectory () : INTEGER;
VAR
    file : FileHandle;
    transfer : TransferBlock;
    result : INTEGER;
    code : CARDINAL;
    root : FullName;
    disc : ARRAY [0..15] OF CHAR;
    before : ServerPtr;
    server : ServerPtr;
    present : BOOLEAN;
BEGIN
    IF Current = NFS THEN
        present := HasEconet ();
        IF NOT present THEN
            RETURN FileError (36)
        END;
        result := SelectDirectory ("& ");
        IF result < 0 THEN
            RETURN result
        END;
        file.Number := Systems [Current].Number;
        file.Server := NIL;
        transfer [0] := ADR (disc);
        result := Transfer (5, file, transfer);
        IF result < 0 THEN
            RETURN result
        END;
        result := NewServer (server);
        IF result < 0 THEN
            RETURN result
        END;
        server^.Next := NIL;
        server^.Station [0] := 0C;
        result := TKCALL (7, 19, ADR (server^.Station [0]));
        code := INTEGER (REGISTER (1));
        IF result < 0 THEN
            RETURN BBCError (code)
        END;
        IF Servers = NIL THEN
            Servers := server;
            DefaultServer := server;
            CurrentServer := server
        ELSE
            CurrentServer := Servers;
            before := Servers;
            WHILE (CurrentServer # NIL) AND ((CurrentServer^.Station [1] # server^.Station [1]) OR
                (CurrentServer^.Station [2] # server^.Station [2])) DO
                before := CurrentServer;
                CurrentServer := CurrentServer^.Next
            END;
            IF CurrentServer = NIL THEN
                before^.Next := server;
                CurrentServer := server
            ELSE
                server^.Next := CurrentServer^.Next;
                CurrentServer^ := server^;
                DisposeServer (server)
            END
        END;
        CopyCC (disc, CurrentServer^.Disc);
        CurrentServer^.Library [0] := "/";
        transfer [0] := ADR (CurrentServer^.Library [1]);
        IF Transfer (6, file, transfer) < 0 THEN
            CurrentServer^.Library [0] := 0C
        END;
        CurrentServer^.Default [0] := 0C;
        CurrentServer^.Selected [0] := 0C
    END;
    GetRoot (root);
    ConcatCC (root, Dot, root);
    IF Current = NFS THEN
        ConcatCC (root, Ampersand, root)
    ELSE
        ConcatCC (root, Dollar, root)
    END;
    WITH Systems [Current] DO
        CopyCC (root, Default^);
        CopyCC (Text, Selected^)
    END;
    RETURN 0
END SetDirectory;

(* Finds a file server that has been logged on to. If the name is empty, takes the default one.
   Acorn: 07943 *)
PROCEDURE FindServer (station : ARRAY OF CHAR; VAR server : ServerPtr) : INTEGER;
VAR
    result : INTEGER;
    network : CARDINAL;
    number : CARDINAL;
    buffer : ARRAY [0..30] OF CHAR;
BEGIN
    result := 0;
    IF station [0] = 0C THEN
        server := DefaultServer
    ELSE
        result := ParseStation (station, network, number);
        IF result >= 0 THEN
            server := Servers;
            WHILE (server # NIL) AND ((ORD (server^.Station [1]) # number) OR (ORD (server^.Station
                [2]) # network)) DO
                server := server^.Next
            END
        END
    END;
    IF server = NIL THEN
        ConcatCC (Device, Colon, buffer);
        result := FileErrorAbout (NotLoggedOn, buffer)
    END;
    RETURN result
END FindServer;

(* Keeps the state of the current file server. Acorn: 079D2 *)
PROCEDURE SaveServer (server : ServerPtr);
VAR
    result : INTEGER;
BEGIN
    IF server # NIL THEN
        WITH server^ DO
            CopyCC (Systems [NFS].Selected^, Selected);
            CopyCC (Systems [NFS].Default^, Default);
            Handles [0] := 6C;
            result := TKCALL (7, 19, ADR (Handles [0]))
        END
    END
END SaveServer;

(* Makes a file server the current one. Acorn: 07A21 *)
PROCEDURE UseServer (server : ServerPtr);
VAR
    result : INTEGER;
BEGIN
    IF server # NIL THEN
        WITH server^ DO
            CopyCC (Selected, Systems [NFS].Selected^);
            CopyCC (Default, Systems [Current].Default^);
            Handles [0] := 7C;
            result := TKCALL (7, 19, ADR (Handles [0]));
            Station [0] := 1C;
            result := TKCALL (7, 19, ADR (Station [0]))
        END
    END
END UseServer;

(* Makes the filing system that has a file the current one. The name is ours. Acorn: 07A94 *)
PROCEDURE UseFilingSystem (file : FileHandle);
VAR
    result : INTEGER;
    number : CARDINAL;
BEGIN
    number := file.Number MOD 256;
    IF NOT (number IN {4, 5, 8, 11}) THEN
        Panic ("SelectFS -  bad id")
    END;
    IF Systems [Current].Number # number THEN
        Current := SystemOfNumber [number];
        result := TKCALL (6, 143, 18, number)
    END;
    IF (Current = NFS) AND (file.Server # NIL) AND (file.Server # CurrentServer) THEN
        SaveServer (CurrentServer);
        UseServer (file.Server);
        CurrentServer := file.Server
    END
END UseFilingSystem;

(* Does what OSFILE does. The name is in the selected directory. Acorn: 07B8E *)
PROCEDURE Catalogue (action : CARDINAL; name : ARRAY OF CHAR; VAR block : OSFileArray) : INTEGER;
VAR
    result : INTEGER;
    length : CARDINAL;
    unused : CARDINAL;

    (* Acorn: 07B1A *)
    PROCEDURE Clear (VAR block : OSFileArray) : INTEGER;
    BEGIN
            block [0] := 0;
            block [1] := 0;
            block [2] := 0;
            block [3] := 0;
            RETURN 2
    END Clear;

    (* Acorn: 07B32 *)
    PROCEDURE CallOSFile (onlyLocks : BOOLEAN) : INTEGER;
    BEGIN
            Register [0] := 10;
            Register [1] := action;
            Register [2] := ADR (name [0]);
            Register [3] := length;
            Register [4] := block [0];
            Register [5] := block [1];
            Register [6] := block [2];
            Register [7] := block [3];
            IF (action = 4) AND (Current = DFS) OR onlyLocks THEN
                Register [7] := CARDINAL (BITSET (Register [7]) * {3, 7})
            END;
            TKCall;
            RETURN Register [1]
    END CallOSFile;

BEGIN
    length := LengthC (name);
    IF (length = 0) OR (Current = NFS) AND (name [0] = "&") THEN
        IF action = 5 THEN
            RETURN Clear (block)
        END;
        RETURN NamedError (NullName)
    END;
    result := CallOSFile (FALSE);
    IF (Register [1] MOD 256 = 168) AND (Current = NFS) THEN
        IF action IN {2, 3} THEN
            RETURN 0
        ELSIF action IN {1, 4} THEN
            result := CallOSFile (TRUE)
        END
    END;
    IF (Current = DFS) AND (action # 0) THEN
        Register [7] := CARDINAL (BITSET (Register [7]) + {0, 1, 4, 5})
    END;
    block [0] := Register [4];
    block [1] := Register [5];
    block [2] := Register [6];
    block [3] := Register [7];
    IF action = 5 THEN
        IF result < 1 THEN
            IF (Current = DFS) AND IsDFSDirectory (name) THEN
                result := Clear (block)
            ELSE
                result := NamedError (FileNotFound)
            END
        END
    ELSIF INTEGER (Register [0]) < 0 THEN
        result := NamedBBCError (result)
    ELSIF (Current IN SystemSet {ADFS, WDFS}) AND (action # 0) AND (result # 1) AND (result # 2) THEN
        result := NamedError (FileNotFound)
    ELSIF result = 0 THEN
        IF (Current = DFS) AND (action = 6) AND (Systems [DFS].Selected^ [3] = "$") AND (length = 1)
            THEN
        ELSIF action IN {4, 6} THEN
            result := NamedError (FileNotFound)
        END
    END;
    RETURN result
END Catalogue;

(* Returns what the file is, or 0 if there is none. Acorn: 07CFD *)
PROCEDURE PANOSFile (Command : CARDINAL; filename : ARRAY OF CHAR;
                     VAR ParamBlockArray : OSFileArray) : INTEGER;
VAR
    result : INTEGER;
    directory : PathName;
    leaf : FullName;
    oldServer : ServerPtr;
    file : FileHandle;
    place : CARDINAL;
    station : ARRAY [0..20] OF CHAR;
    device : DevicePtr;
    number : CARDINAL;
    ofExtension : BOOLEAN;
    isStream : BOOLEAN;
    ourDriver : DevProc;
BEGIN
    result := SplitName (filename, device, Device, Path, FALSE, isStream, TRUE, TRUE);
    IF result < 0 THEN
        RETURN result
    END;
    ourDriver := HostDriver;
    IF CARDINAL (device^.Driver) # CARDINAL (ourDriver) THEN
        RETURN NamedError (BadFSName)
    END;
    IF FindC (Device, "#", place) THEN
        ExtractCC (Device, place + 1, LengthC (Device), station);
        ExtractCC (Device, 0, place, SystemPart)
    ELSE
        CopyCC (Device, SystemPart);
        station [0] := 0C
    END;
    number := Systems [FindFilingSystem (SystemPart)].Number;
    file.Number := number;
    file.Server := NIL;
    CopyCC (Path, directory);
    UseFilingSystem (file);
    IF Current = NFS THEN
        oldServer := CurrentServer;
        result := FindServer (station, CurrentServer);
        IF result < 0 THEN
            RETURN result
        END;
        IF oldServer # CurrentServer THEN
            SaveServer (oldServer);
            UseServer (CurrentServer)
        END
    END;
    MakePath (directory, directory, ofExtension);
    SplitLeaf (directory, leaf);
    result := GoToDirectory (directory, Command = 0, ofExtension);
    IF result >= 0 THEN
        result := Catalogue (Command, leaf, ParamBlockArray)
    END;
    RETURN result
END PANOSFile;

(* Selects a directory with the filing system's own commands. Acorn: 07E74 *)
PROCEDURE SelectDirectory (path : ARRAY OF CHAR) : INTEGER;
VAR
    command : PathName;
    result : INTEGER;
    dot : CARDINAL;
    start : CARDINAL;
BEGIN
    dot := 0;
    IF Current = NFS THEN
        IF path [0] = ":" THEN
            IF FindC (path, ".", dot) THEN
                start := dot + 1
            ELSE
                start := dot
            END;
            ExtractCC (path, 1, dot, command);
            ConcatCC ("sdisc ", command, command);
            result := CallCLI (command);
            IF result < 0 THEN
                CopyCC (Text, Systems [Current].Selected^);
                RETURN result
            END;
            IF start # dot THEN
                ExtractCC (path, start, LengthC (path), path)
            ELSE
                RETURN result
            END
        END;
        IF path [0] = "&" THEN
            IF dot = 0 THEN
                result := CallCLI ("dir");
                IF result < 0 THEN
                    RETURN result
                END
            END;
            ExtractCC (path, 2, LengthC (path), path);
            IF path [0] = 0C THEN
                RETURN 0
            END
        END
    END;
    ConcatCC ("dir ", path, command);
    RETURN CallCLI (command)
END SelectDirectory;

(* The name of the disc that is used if none is given. Acorn: 07FAA *)
PROCEDURE GetRoot (VAR path : ARRAY OF CHAR);
BEGIN
    IF Current = NFS THEN
        IF CurrentServer # NIL THEN
            ConcatCC (Colon, CurrentServer^.Disc, path)
        ELSE
            path [0] := 0C
        END
    ELSE
        CopyCC (":0", path)
    END
END GetRoot;

(* Selects a directory, if it isn't selected already, by the shortest way. Acorn: 07FED *)
PROCEDURE GoToDirectory (path : ARRAY OF CHAR; writing, ofExtension : BOOLEAN) : INTEGER;
VAR
    command : PathName;
    oldPath : PathName;
    i : CARDINAL;
    length : CARDINAL;
    ignored : INTEGER;
    pathLength : CARDINAL;
    suffix : ARRAY [0..1] OF CHAR;
    result : INTEGER;
    relation : PathRelation;
    carets : CARDINAL;
    difference : CARDINAL;
    same : CARDINAL;
    block : OSFileArray;
BEGIN
    CopyCC (Systems [Current].Selected^, oldPath);
    IF Current = DFS THEN
        i := 0;
        pathLength := LengthC (path);
        suffix := ".$";
        IF FindC (path, ".", i) AND (path [pathLength - 1] # "&") THEN
            suffix [1] := path [pathLength - 1]
        END;
        IF (pathLength > 6) OR (pathLength > 4) AND (path [4] # ".") THEN
            RETURN FileErrorAbout (DirectoryNotFound, path)
        END;
        IF i # pathLength THEN
            path [i] := 0C
        END;
        INC (i);
        ConcatCC (path, suffix, command);
        IF command [i] # "$" THEN
            ignored := SelectDirectory (Dollar)
        END;
        IF (command [i] # "$") AND NOT ofExtension AND writing AND (Catalogue (5, command, block)
            # 2) THEN
            result := FileErrorAbout (NotADirectory, command)
        ELSE
            result := SelectDirectory (command)
        END;
        IF result >= 0 THEN
            CopyCC (command, Systems [DFS].Selected^)
        ELSE
            CopyCC (Text, oldPath)
        END
    ELSE
        same := ComparePaths (Systems [Current].Selected^, path, relation, difference);
        IF relation = Same THEN
            RETURN 0
        END;
        CopyCC (path, Systems [Current].Selected^);
        IF Current # NFS THEN
            IF EqualIgnoringCase (path, Previous^) THEN
                CopyCC (oldPath, Previous^);
                RETURN CallCLI ("back")
            END;
            CopyCC (oldPath, Previous^)
        END;
        command [0] := 0C;
        carets := 0;
        IF (relation = Elsewhere) AND (same # 0) THEN
            IF Current = NFS THEN
                same := 0
            ELSE
                command [0] := "^";
                command [1] := 0C;
                i := same;
                carets := 1;
                WHILE FindC (oldPath, ".", i) DO
                    INC (carets);
                    INC (i);
                    ConcatCC (command, ".^", command)
                END
            END
        END;
        i := LengthC (path);
        IF i <= same THEN
            IF (Current # NFS) AND (difference <= carets + 1) THEN
                ExtractCC (path, 3, i, command)
            END
        ELSE
            IF carets # 0 THEN
                IF difference < carets + 1 THEN
                    ExtractCC (path, 3, same, command)
                ELSE
                    ConcatCC (command, Dot, command)
                END
            END;
            ExtractCC (path, same, i, path);
            ConcatCC (command, path, command)
        END;
        result := SelectDirectory (command);
        IF (result < 0) AND writing AND ofExtension THEN
            length := LengthC (command);
            i := length;
            WHILE (length # 0) AND (command [length] # ".") DO
                DEC (length)
            END;
            IF length # 0 THEN
                ExtractCC (command, length + 1, i, path)
            ELSE
                CopyCC (command, path)
            END;
            command [length] := 0C;
            IF Current IN SystemSet {ADFS, WDFS} THEN
                CopyCC (Text, Previous^)
            END;
            IF length # 0 THEN
                result := SelectDirectory (command)
            ELSE
                result := 0
            END;
            IF result >= 0 THEN
                ConcatCC ("cdir ", path, command);
                result := CallCLI (command);
                IF result >= 0 THEN
                    result := SelectDirectory (path)
                END
            END;
            IF result < 0 THEN
                CopyCC (Text, oldPath)
            END
        END
    END;
    IF result < 0 THEN
        IF (Current = NFS) AND (same = 0) THEN
            CopyCC (Text, Systems [Current].Selected^)
        ELSE
            CopyCC (oldPath, Systems [Current].Selected^);
            IF Current IN SystemSet {ADFS, WDFS} THEN
                CopyCC (Text, Previous^)
            END
        END
    END;
    RETURN result
END GoToDirectory;

(* Makes the whole path of a file from the name that was given. Acorn: 0866E *)
PROCEDURE MakePath (name : ARRAY OF CHAR; VAR path : ARRAY OF CHAR; VAR hadExtension : BOOLEAN);
VAR
    first : CHAR;
    whole : FullName;
    unused : CARDINAL;
    dot : CARDINAL;
    unused2 : CARDINAL;
    unused3 : CARDINAL;

    (* Changes "dir.name-ext" to the file that it stands for. Acorn: 0842F *)
    PROCEDURE ReplaceExtension (VAR path : ARRAY OF CHAR);
    VAR
            length : CARDINAL;
            valueLength : CARDINAL;
            name : ARRAY [0..50] OF CHAR;
            value : ARRAY [0..30] OF CHAR;
            prefix : ARRAY [0..30] OF CHAR;
            suffix : ARRAY [0..30] OF CHAR;
            extension : ARRAY [0..3] OF CHAR;
            leaf : ARRAY [0..163] OF CHAR;
            unused : CARDINAL;
    BEGIN
            length := LengthC (path) + 1;
            REPEAT
                DEC (length)
            UNTIL (length = 0) OR (path [length] = "-");
            IF (path [length] = "-") AND PanosNames THEN
                ExtractCC (path, length + 1, LengthC (path), extension);
                hadExtension := extension [0] # 0C;
                IF (Current = DFS) OR AllLikeDFS THEN
                    ConcatCC ("File$", SystemPart, name);
                    ConcatCC (name, ":-", name);
                    ConcatCC (name, extension, name);
                    IF GetGlobalString (value, valueLength, name) < 0 THEN
                        ConcatCC ("File$-", extension, name);
                        IF GetGlobalString (value, valueLength, name) < 0 THEN
                            hadExtension := FALSE;
                            RETURN
                        END
                    END;
                    SplitAtChar ("-", FALSE, value, prefix, suffix)
                ELSE
                    suffix [0] := 0C;
                    IF extension [0] # 0C THEN
                        ConcatCC (Underline, extension, prefix);
                        ConcatCC (prefix, Dot, prefix)
                    ELSE
                        prefix [0] := 0C
                    END
                END;
                path [length] := 0C
            ELSE
                hadExtension := FALSE;
                RETURN
            END;
            INC (length);
            REPEAT
                DEC (length)
            UNTIL (length = 0) OR (path [length] = ".");
            IF path [length] = "." THEN
                INC (length);
                ExtractCC (path, length, LengthC (path), leaf)
            ELSE
                CopyCC (path, leaf)
            END;
            path [length] := 0C;
            ConcatCC (path, prefix, path);
            ConcatCC (path, leaf, path);
            IF suffix [0] # 0C THEN
                ConcatCC (path, suffix, path)
            END
    END ReplaceExtension;

BEGIN
    CopyCC (name, path);
    ReplaceExtension (path);
    first := path [0];
    IF first = "$" THEN
        IF Systems [Current].Default^ [0] = "&" THEN
            GetRoot (whole)
        ELSE
            dot := 0;
            IF FindC (Systems [Current].Default^, ".", dot) THEN
            END;
            ExtractCC (Systems [Current].Default^, 0, dot, whole)
        END;
        ConcatCC (whole, Dot, whole);
        ConcatCC (whole, path, path)
    ELSIF first = "@" THEN
        ExtractCC (path, 1, LengthC (path), path);
        ConcatCC (Systems [Current].Default^, path, path)
    ELSIF first = "&" THEN
        GetRoot (whole);
        ConcatCC (whole, Dot, whole);
        IF Current # NFS THEN
            path [0] := "$"
        END;
        ConcatCC (whole, path, path)
    ELSIF first = ":" THEN
        first := path [1];
        IF (Current # NFS) AND OneDrive AND ((first = "1") OR (first = "3") OR (first = "5")) THEN
            DEC (path [1])
        END;
        dot := 0;
        IF FindC (path, ".", dot) THEN
            IF path [dot + 1] = "&" THEN
                IF Current # NFS THEN
                    path [dot + 1] := "$"
                END
            ELSIF path [dot + 1] = "$" THEN
            ELSE
                ExtractCC (path, dot, LengthC (path), whole);
                path [dot] := 0C;
                ConcatCC (path, ".$", path);
                ConcatCC (path, whole, path)
            END
        ELSE
            ConcatCC (path, ".$", path)
        END
    ELSIF LengthC (path) # 0 THEN
        ConcatCC (Systems [Current].Default^, Dot, whole);
        ConcatCC (whole, path, path)
    ELSE
        CopyCC (Systems [Current].Default^, path)
    END;
    RemoveCarets (path)
END MakePath;

(* Takes the last part off a path.

   FIXED (#108): "leaf" has to have room for as much as a path, and now has. It had room for 15
   characters, and nothing checked that. So a longer name, which the filing system would refuse,
   first went over the stack. Acorn: 0890A *)
PROCEDURE SplitLeaf (VAR path, leaf : ARRAY OF CHAR);
VAR
    start : CARDINAL;
    place : CARDINAL;
BEGIN
    start := 0;
    place := 0;
    WHILE FindC (path, ".", place) DO
        INC (place);
        start := place
    END;
    ExtractCC (path, start, place, leaf);
    path [start - 1] := 0C
END SplitLeaf;

(* Acorn: 08954 *)
PROCEDURE DeleteIfEmpty (directory : ARRAY OF CHAR);
VAR
    leaf : FullName;
    result : INTEGER;
    file : FileHandle;
    block : OSFileArray;
    transfer : TransferBlock;
    buffer : ARRAY [0..15] OF CHAR;
    whole : FullName;
BEGIN
    IF Current # DFS THEN
        file.Number := Systems [Current].Number;
        file.Server := NIL;
        transfer [2] := 0;
        transfer [0] := ADR (buffer);
        transfer [1] := 1;
        result := Transfer (8, file, transfer);
        IF transfer [1] = 1 THEN
            CopyCC (directory, whole);
            SplitLeaf (directory, leaf);
            IF GoToDirectory (directory, FALSE, FALSE) >= 0 THEN
                IF (Current # NFS) AND EqualIgnoringCase (whole, Previous^) THEN
                    CopyCC (Text, Previous^)
                END;
                block [3] := 0;
                result := Catalogue (4, leaf, block);
                result := Catalogue (6, leaf, block)
            END
        END
    END
END DeleteIfEmpty;

(* Acorn: 08A4F *)
PROCEDURE IsDFSDirectory (name : ARRAY OF CHAR) : BOOLEAN;
VAR
    ch : CHAR;
    result : INTEGER;
    transfer : TransferBlock;
    buffer : ARRAY [0..11] OF CHAR;
    file : FileHandle;
    answer : INTEGER;
BEGIN
    IF Current # DFS THEN
        RETURN FALSE
    END;
    IF name [0] = 0C THEN
        RETURN FALSE
    END;
    IF name [0] = 0C THEN
        RETURN FALSE
    END;
    IF Systems [DFS].Selected^ [LengthC (Systems [DFS].Selected^) - 1] # "$" THEN
        RETURN FALSE
    END;
    IF name [1] # 0C THEN
        RETURN FALSE
    END;
    ch := name [0];
    IF (ch = "$") OR (ch = "&") THEN
        RETURN TRUE
    END;
    result := SelectDirectory (name);
    file.Number := 4;
    file.Server := NIL;
    transfer [2] := 0;
    transfer [0] := ADR (buffer [0]);
    transfer [1] := 1;
    answer := Transfer (8, file, transfer);
    result := SelectDirectory ("$ ");
    IF (answer >= 0) AND (transfer [1] # 1) THEN
        RETURN TRUE
    END;
    RETURN FALSE
END IsDFSDirectory;

(* With one drive, the other side of a disc (drives 1, 3 and 5) is not used. Acorn: 08B1B *)
PROCEDURE UseOneDrive (one : BOOLEAN);
VAR
    system : FilingSystem;
BEGIN
    IF one THEN
        OneDrive := TRUE;
        system := DFS;
        LOOP
            IF Systems [system].Default # NIL THEN
                IF (Systems [system].Default^ [0] = ":") AND (ORD (Systems [system].Default^ [1]) MOD 2 #
                    0) THEN
                    DEC (Systems [system].Default^ [1]);
                    Systems [system].Default^ [2] := ".";
                    Systems [system].Default^ [3] := "$";
                    Systems [system].Default^ [4] := 0C
                END;
                IF (Systems [system].Selected^ [0] = ":") AND (ORD (Systems [system].Selected^ [1]) MOD 2
                    # 0) THEN
                    CopyCC (Text, Systems [system].Selected^)
                END
            END;
            IF system = DFS THEN
                system := ADFS
            ELSE
                EXIT
            END
        END
    ELSE
        OneDrive := FALSE
    END
END UseOneDrive;

(* Acorn: 08D5B *)
PROCEDURE HostDriver (operation : DeviceOperation; name, data : ARRAY OF CHAR;
                      interface : DevInterfaceP) : INTEGER;
VAR
    result : INTEGER;
    ignored : INTEGER;
    block : OSFileArray;
    stamp : TimeStamp;
    i : CARDINAL;
    writing : BOOLEAN;
    ofExtension : BOOLEAN;
    leaf : FullName;
    path : FullName;
    place : CARDINAL;
    oldServer : ServerPtr;
    file : FileHandle;
    station : ARRAY [0..30] OF CHAR;
    system : FilingSystem;
    size : CARDINAL;
    difference : CARDINAL;
    unused : CARDINAL;
    relation : PathRelation;

    (* Acorn: 08BDC *)
    PROCEDURE FullServerName (server : ServerPtr; VAR name : ARRAY OF CHAR);
    VAR
            result : INTEGER;
            length : CARDINAL;
            buffer : ARRAY [0..21] OF CHAR;
    BEGIN
            result := CardinalToString (name, length, ORD (server^.Station [2]), 10);
            ConcatCC ("nfs#", name, name);
            ConcatCC (name, Dot, name);
            result := CardinalToString (buffer, length, ORD (server^.Station [1]), 10);
            ConcatCC (name, buffer, name);
            ConcatCC (name, CurrentServer^.Library, name);
            ConcatCC (name, Colon, name)
    END FullServerName;

    (* Is there such a filing system in the BBC Micro? Acorn: 08C8B *)
    PROCEDURE IsPresent (file : FileHandle) : BOOLEAN;
    VAR
            wanted : CARDINAL;
            result : INTEGER;
            number : CARDINAL;
            present : BOOLEAN;
            current : CARDINAL;
    BEGIN
            wanted := file.Number MOD 256;
            result := TKCALL (12, 0, 0);
            current := REGISTER (1);
            IF current = wanted THEN
                present := TRUE
            ELSE
                result := TKCALL (6, 143, 18, wanted);
                result := TKCALL (12, 0, 0);
                number := REGISTER (1);
                present := number = wanted
            END;
            RETURN present
    END IsPresent;

    (* Acorn: 08CFE *)
    PROCEDURE Allocate (VAR place : ADDRESS; size : CARDINAL);
    BEGIN
            IF SystemAllocate (place, size) < 0 THEN
                InitialisationFails (FilingText, "Insufficient memory")
            END
    END Allocate;

    (* Acorn: 08D24 *)
    PROCEDURE GiveName (name : ARRAY OF CHAR; VAR to : STRING) : INTEGER;
    VAR
            length : CARDINAL;
    BEGIN
            length := LengthC (name);
            IF length > to.Length THEN
                RETURN NoRoomForResult (FileFacility)
            END;
            CopyCC (name, to.Data^);
            to.Length := length;
            RETURN 0
    END GiveName;

BEGIN
    CopyCC (name, Device);
    CopyCC (data, Path);
    place := 0;
    IF FindC (name, "#", place) THEN
        ExtractCC (name, place + 1, LengthC (name), station);
        name [place] := 0C;
        place := 0;
        IF FindC (station, "/", place) THEN
            station [place] := " "
        END
    ELSE
        station [0] := 0C
    END;
    system := FindFilingSystem (name);
    CopyCC (Systems [system].Name, SystemPart);
    file.Number := Systems [system].Number;
    file.Server := NIL;
    IF operation = DevAdd THEN
        Current := system
    ELSE
        UseFilingSystem (file)
    END;
    IF Current = NFS THEN
        IF operation IN OperationSet {DevAdd, DevLogon} THEN
        ELSE
            IF (station [0] = 0C) AND (operation = DevLogoff) THEN
                CopyCC (data, station)
            END;
            oldServer := CurrentServer;
            result := FindServer (station, CurrentServer);
            IF result < 0 THEN
                RETURN result
            END;
            IF oldServer # CurrentServer THEN
                SaveServer (oldServer);
                UseServer (CurrentServer)
            END
        END
    ELSIF station [0] # 0C THEN
        RETURN FileErrorAbout (BadFSName, Device)
    END;
    result := 0;
    IF (operation = DevReadDirectoryNames) AND (Current = DFS) THEN
        MakePath (data, path, ofExtension);
        result := ReadNames (interface^.DirContents, path)
    ELSE
        leaf [0] := 0C;
        IF operation IN OperationSet {DevAdd, DevRemove, DevRename, DevReadDirectory,
            DevCapabilities, DevFullPathName, DevLogon, DevLogoff} THEN
        ELSE
            MakePath (data, path, ofExtension);
            CASE operation OF
                DevReadDirectoryNames :
                    IF Current IN SystemSet {ADFS, WDFS} THEN
                        SplitLeaf (path, leaf)
                    END
            |   DevDelete :
                    IF (Current IN SystemSet {ADFS, WDFS}) AND EqualIgnoringCase (path,
                        Previous^) THEN
                        CopyCC (Text, Previous^)
                    END;
                    place := ComparePaths (path, Systems [Current].Default^, relation, difference);
                    IF relation # Elsewhere THEN
                        RETURN FileError (38)
                    END;
                    SplitLeaf (path, leaf)
            |   DevSelectDirectory :
            ELSE
                SplitLeaf (path, leaf)
            END;
            writing := (operation IN OperationSet {DevSaveFile, DevCreateFile}) OR (operation =
                DevOpen) AND (interface^.Mode = OpenOut);
            result := GoToDirectory (path, writing, ofExtension);
            IF result < 0 THEN
                RETURN result
            END
        END;
        CASE operation OF
            DevAdd :
                IF NOT IsPresent (file) THEN
                    result := FileErrorAbout (BadFSName, Device)
                ELSE
                    IF Systems [Current].Default # NIL THEN
                        RETURN 0
                    END;
                    IF Current = DFS THEN
                        size := 7
                    ELSE
                        size := 134
                    END;
                    WITH Systems [Current] DO
                        Allocate (Default, size * 2);
                        Selected := PathPtr (CARDINAL (Default) + size);
                        CopyCC (Text, Selected^);
                        CopyCC (Ampersand, Default^)
                    END;
                    IF Current IN SystemSet {ADFS, WDFS} THEN
                        Allocate (Previous, 134);
                        CopyCC (Text, Previous^)
                    ELSIF Current = NFS THEN
                        Allocate (Spare [1], 936);
                        FOR i := 1 TO 3 DO
                            Spare [i] := ServerPtr ((i - 1) * 312 + CARDINAL (Spare [1]));
                            Spare [i]^.Selected [0] := 0C
                        END;
                        IF HasEconet () THEN
                            FindOwnNetwork;
                            IF IsSet () THEN
                            ELSE
                                SetTimeFromServer
                            END
                        END
                    END;
                    ignored := SetDirectory ()
                END
        |   DevRemove :
                IF SystemPart [0] # 0C THEN
                    result := GoToDirectory (Systems [Current].Default^, FALSE, FALSE);
                    file.Number := Systems [DefaultSystem].Number;
                    file.Server := DefaultServer;
                    UseFilingSystem (file)
                END
        |   DevCapabilities :
                WITH interface^.Capabilities DO
                    Operations := OperationBitsSet{OPMedia, OPInput, OPOutput, OPUpdate, OPSeek};
                    IF EqualIgnoringCase (name, "DFS") THEN
                        LeafNameLength := 7
                    ELSE
                        LeafNameLength := 10
                    END;
                    DeviceWidth := 0;
                    DeviceHeight := 0;
                    Reserved1 := 1
                END
        |   DevReadDirectory :
                IF (DefaultSystem = NFS) AND (DefaultServer # NIL) THEN
                    FullServerName (DefaultServer, path)
                ELSE
                    ConcatCC (name, Colon, path)
                END;
                ConcatCC (path, Systems [Current].Default^, path);
                result := GiveName (path, interface^.DirName)
        |   DevGetInformation :
                WITH interface^.Information DO
                    result := GetCatalogue (block, TimeStamp, leaf);
                    IF result >= 0 THEN
                        Type := CARDINAL (result);
                        LoadAddress := block [0];
                        ExecAddress := block [1];
                        Size := block [2];
                        Access := BITSET (block [3])
                    END
                END
        |   DevSetInformation :
                WITH interface^.Information DO
                    block [0] := CARDINAL (LoadAddress);
                    block [1] := CARDINAL (ExecAddress);
                    block [2] := CARDINAL (Size);
                    block [3] := CARDINAL (Access);
                    result := SetCatalogue (leaf, block, TimeStamp)
                END
        |   DevCreateFile :
                result := GetCatalogue (block, stamp, leaf);
                IF (result = 1) OR (result = 2) AND NOT ofExtension AND IsDFSDirectory (leaf) THEN
                    result := NamedError (FileAlreadyExists)
                ELSE
                    result := BinaryTime (stamp);
                    IF result < 0 THEN
                    ELSE
                        AddressesOfStamp (block [0], block [1], stamp)
                    END;
                    IF result < 0 THEN
                        block [0] := 0;
                        block [1] := 0
                    END;
                    block [2] := 0;
                    block [3] := interface^.FileSize;
                    result := Catalogue (0, leaf, block)
                END
        |   DevCreateDirectory :
                IF Current # DFS THEN
                    ConcatCC ("cdir ", leaf, path);
                    result := CallCLI (path)
                ELSE
                    result := FileError (31)
                END
        |   DevSaveFile :
                ignored := BinaryTime (stamp);
                AddressesOfStamp (block [0], block [1], stamp);
                block [2] := CARDINAL (interface^.Buffer.Data);
                block [3] := CARDINAL (interface^.Buffer.Data) + interface^.Buffer.Length;
                result := Catalogue (0, leaf, block)
        |   DevDelete :
                result := Catalogue (6, leaf, block);
                IF (result >= 0) AND ofExtension THEN
                    DeleteIfEmpty (path)
                END
        |   DevLoadFile :
                result := LoadTheFile (leaf, interface^.Buffer.Length, CARDINAL
                    (interface^.Buffer.Data))
        |   DevOpen :
                result := OpenStream (interface^.Mode, leaf, interface^.StreamRef)
        |   DevSelectDirectory :
                DefaultSystem := Current;
                IF Current = NFS THEN
                    DefaultServer := CurrentServer
                END;
                CopyCC (Systems [Current].Selected^, Systems [Current].Default^)
        |   DevFullPathName :
                MakePath (data, path, ofExtension);
                IF (Current = NFS) AND (CurrentServer # NIL) THEN
                    FullServerName (CurrentServer, station);
                    ConcatCC (station, path, path)
                ELSE
                    ConcatCC (Colon, path, path);
                    ConcatCC (SystemPart, path, path)
                END;
                result := GiveName (path, interface^.PhysicalName)
        |   DevRename :
                result := Rename (data, interface^.NewName.Data^)
        |   DevReadDirectoryNames :
                result := ReadNames (interface^.DirContents, leaf)
        |   DevLogon :
                IF Current = NFS THEN
                    ConcatCC (station, "  ", path);
                    ConcatCC (path, data, path);
                    ConcatCC ("i am ", path, path);
                    SaveServer (CurrentServer);
                    oldServer := CurrentServer;
                    result := CallCLI (path);
                    IF result < 0 THEN
                        ConcatCC ("i am ", data, path);
                        result := CallCLI (path)
                    END;
                    IF result >= 0 THEN
                        result := SetDirectory ();
                        IF result >= 0 THEN
                            SaveServer (CurrentServer);
                            UseServer (oldServer);
                            IF oldServer # NIL THEN
                                CurrentServer := oldServer
                            END
                        END
                    END
                END
        |   DevLogoff :
                IF Current IN SystemSet {NFS, ADFS, WDFS} THEN
                    result := CallCLI ("bye");
                    IF result >= 0 THEN
                        CopyCC (Ampersand, Systems [Current].Selected^);
                        CopyCC (Ampersand, Systems [Current].Default^);
                        IF (Current = NFS) AND (CurrentServer # NIL) THEN
                            IF CurrentServer = Servers THEN
                                Servers := CurrentServer^.Next
                            ELSE
                                oldServer := Servers;
                                WHILE oldServer^.Next # CurrentServer DO
                                    oldServer := oldServer^.Next
                                END;
                                oldServer^.Next := CurrentServer^.Next
                            END;
                            DefaultServer := Servers;
                            UseServer (DefaultServer);
                            DisposeServer (CurrentServer);
                            CurrentServer := DefaultServer
                        END
                    END
                END
        ELSE
            result := IOError (IllegalOperation)
        END
    END;
    RETURN result
END HostDriver;

(* Makes a time from the date that the Econet file server keeps.

   FIXED (#43): the year is 1981 and seven bits. Later file servers put the highest three above the
   day, and others leave those as 0. Only the other four were used, so it couldn't be after 1996.
   Acorn: 09641 *)
PROCEDURE StampOfDate (VAR stamp : TimeStamp; date : CARDINAL) : INTEGER;
BEGIN
    RETURN BinaryTimeOfParts (stamp, CARDINAL (BITSET (date) * {13, 14, 15}) DIV 512 + CARDINAL
        (BITSET (date) * {20, 21, 22, 23}) DIV 100000H + 81, CARDINAL (BITSET (date) * {16, 17, 18,
        19}) DIV 10000H, CARDINAL (BITSET (date) * {8, 9, 10, 11, 12}) DIV 256, 0, 0, 0, 0)
END StampOfDate;

(* Acorn: 0968A *)
PROCEDURE GetCatalogue (VAR block : OSFileArray; VAR stamp : TimeStamp; name : ARRAY OF CHAR) :
    INTEGER;
VAR
    stamped : BOOLEAN;
    result : INTEGER;
BEGIN
    stamped := FALSE;
    result := Catalogue (5, name, block);
    IF result < 0 THEN
        RETURN result
    END;
    IF Current = DFS THEN
        IF Extract (block [0], 16, 17) = 2 THEN
            stamp.MS := Extract (block [0], 8, 15);
            stamp.LS := 0;
            Insert (stamp.LS, 24, 31, Extract (block [0], 0, 7));
            Insert (stamp.LS, 6, 23, Extract (block [1], 0, 17));
            block [0] := 0FFFFFF00H + stamp.MS;
            block [1] := stamp.LS;
            stamped := TRUE
        END
    ELSIF block [0] DIV 256 = 0FFFFFFH THEN
        stamp.MS := block [0] MOD 256;
        stamp.LS := block [1];
        stamped := TRUE
    END;
    IF stamped AND ValidTimeStamp (stamp) THEN
    ELSIF (Current = NFS) AND (StampOfDate (stamp, block [3]) >= 0) THEN
    ELSE
        stamp.MS := 0;
        stamp.LS := 0
    END;
    RETURN result
END GetCatalogue;

(* Acorn: 0977C *)
PROCEDURE SetCatalogue (name : ARRAY OF CHAR; block : OSFileArray; stamp : TimeStamp) : INTEGER;
VAR
    result : INTEGER;
    copy : OSFileArray;
    unused : TimeStamp;
BEGIN
    IF (stamp.LS # 0) OR (stamp.MS # 0) THEN
        IF NOT ValidTimeStamp (stamp) THEN
            RETURN NamedError (BadDateStamp)
        END;
        IF (block [0] > 0FFFFFF00H) AND (block [0] < 0FFFFFFFFH) OR ((block [0] = 0) OR (block [0]
            = 0FFFFFFFFH)) AND ((block [1] = 0) OR (block [1] = 0FFFFFFFFH)) THEN
            IF NOT ValidTimeStamp (stamp) THEN
                RETURN NamedError (BadDateStamp)
            END;
            AddressesOfStamp (block [0], block [1], stamp)
        END
    END;
    copy := block;
    result := Catalogue (2, name, copy);
    IF result >= 0 THEN
        copy := block;
        result := Catalogue (3, name, copy);
        IF result >= 0 THEN
            copy := block;
            result := Catalogue (4, name, copy)
        END
    END;
    RETURN result
END SetCatalogue;

(* Loads a file, a part at a time so that Escape works. Acorn: 0985B *)
PROCEDURE LoadTheFile (name : ARRAY OF CHAR; length : CARDINAL; start : CARDINAL) : INTEGER;
VAR
    result : INTEGER;
    ignored : INTEGER;
    size : CARDINAL;
    nameLength : CARDINAL;
    address : CARDINAL;
    handle : CARDINAL;
    part : CARDINAL;
    left : CARDINAL;
    block : OSFileArray;
BEGIN
    result := Catalogue (5, name, block);
    IF result < 0 THEN
        RETURN result
    END;
    size := block [2];
    IF size > length THEN
        RETURN NamedError (FileTooLargeForBuffer)
    END;
    IF (Current # NFS) OR (size <= 10240) THEN
    ELSE
        address := ADR (name [0]);
        nameLength := LengthC (name);
        result := TKCALL (11, 64, address, nameLength);
        handle := REGISTER (1);
        IF result < 0 THEN
        ELSE
            left := size;
            LOOP
                IF EscapeSeen THEN
                    result := EscapeError;
                    EXIT
                END;
                part := left;
                IF part > 10240 THEN
                    part := 10240
                END;
                Register [0] := 15;
                Register [1] := 4;
                Register [2] := handle;
                Register [3] := start;
                Register [4] := part;
                TKCall;
                result := INTEGER (Register [1]);
                IF result < 0 THEN
                    result := NamedBBCError (result);
                    EXIT
                ELSE
                    INC (start, part);
                    DEC (left, part);
                    IF left = 0 THEN
                        EXIT
                    END
                END
            END;
            ignored := TKCALL (11, 0, handle);
            RETURN result
        END
    END;
    block [0] := start;
    block [1] := 0;
    RETURN Catalogue (255, name, block)
END LoadTheFile;

(* Gives a file the time now. Acorn: 09971 *)
PROCEDURE StampFile (name : ARRAY OF CHAR) : INTEGER;
VAR
    block : OSFileArray;
    execAddress : CARDINAL;
    stamp : TimeStamp;
    result : INTEGER;
BEGIN
    result := BinaryTime (stamp);
    IF result < 0 THEN
        RETURN result
    ELSE
        AddressesOfStamp (block [0], execAddress, stamp);
        result := Catalogue (2, name, block);
        IF result < 0 THEN
            RETURN result
        END;
        block [1] := execAddress;
        RETURN Catalogue (3, name, block)
    END
END StampFile;

(* The BBC Micro has no place for a file's time, so it is kept in its addresses. Acorn: 099CB *)
PROCEDURE AddressesOfStamp (VAR load, exec : CARDINAL; stamp : TimeStamp);
BEGIN
    IF Current = DFS THEN
        load := 0;
        exec := 0;
        Insert (load, 16, 17, 2);
        Insert (load, 8, 15, Extract (stamp.MS, 0, 7));
        Insert (load, 0, 7, Extract (stamp.LS, 24, 31));
        Insert (exec, 0, 17, Extract (stamp.LS, 6, 23))
    ELSE
        load := Extract (stamp.MS, 0, 7) + 0FFFFFF00H;
        exec := stamp.LS
    END
END AddressesOfStamp;

(* Opens a file and makes a stream for it. Acorn: 09AF3 *)
PROCEDURE OpenStream (type : OpenType; name : ARRAY OF CHAR; stream : StreamBlockPtr) : INTEGER;
VAR
    file : FileHandle;
    result : INTEGER;
    size : CARDINAL;
    block : OSFileArray;
    extent : CARDINAL;

    (* Acorn: 09A58 *)
    PROCEDURE Open () : INTEGER;
    VAR
            handle : CARDINAL;
            length : CARDINAL;
            ignored : INTEGER;
            answer : INTEGER;
    BEGIN
            length := LengthC (name);
            IF length = 0 THEN
                RETURN FileError (12)
            END;
            answer := TKCALL (11, (ORD (type) + 1) * 64, ADR (name [0]), length);
            handle := INTEGER (REGISTER (1));
            IF answer < 0 THEN
                handle := NamedBBCError (handle)
            ELSE
                file.Server := NIL;
                IF Current = NFS THEN
                    file.Server := CurrentServer
                END;
                file.Number := CARDINAL (handle) * 256 + Systems [Current].Number;
                IF type = OpenOut THEN
                    ignored := StampFile (name)
                END
            END;
            RETURN handle
    END Open;

BEGIN
    IF Catalogue (5, name, block) = 2 THEN
        RETURN NamedError (NotAFile)
    END;
    CASE type OF
        OpenIn, OpenUpdate :
            result := Open ()
    |   OpenOut :
            IF Current = DFS THEN
                result := Catalogue (6, name, block)
            END;
            result := Open ()
    ELSE
        result := IOError (ImplementationFail)
    END;
    IF result >= 0 THEN
        WITH stream^ DO
            Proc := HostStream;
            OpenMode := type;
            Status := StreamStatus{};
            File := file
        END;
        result := FileArguments (extent, 2, file);
        IF result < 0 THEN
        ELSE
            size := extent;
            IF (type = OpenIn) AND (size <= 2048) AND NewBuffer (stream, size) THEN
                result := LoadTheFile (name, stream^.Buffer.BufferSize, CARDINAL
                    (stream^.Buffer.Data));
                IF result < 0 THEN
                    DisposeBuffer (stream)
                END;
                stream^.Buffer.ValidBytes := size;
                stream^.Status := stream^.Status + StreamStatus{UserFlag}
            ELSIF NOT NewBuffer (stream, 512) THEN
                result := IOError (NoWorkspace)
            END
        END;
        IF ((result < 0) OR (UserFlag IN stream^.Status)) AND (CloseFile (stream^.File) < 0) THEN
            Panic ("IO - Failed to close file")
        END
    END;
    RETURN result
END OpenStream;

(* Acorn: 09C11 *)
PROCEDURE Rename (old, new : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    same : CARDINAL;
    lastDot : CARDINAL;
    place : CARDINAL;
    oldPath : PathName;
    newPath : PathName;
    oldEnd : PathName;
    newEnd : PathName;
    command : ARRAY [0..255] OF CHAR;
    dollar : ARRAY [0..1] OF CHAR;
    ampersand : ARRAY [0..1] OF CHAR;
    relation : PathRelation;
    difference : CARDINAL;
    oldExtension : BOOLEAN;
    newExtension : BOOLEAN;
    block : OSFileArray;
BEGIN
    MakePath (old, oldPath, oldExtension);
    MakePath (new, newPath, newExtension);
    same := ComparePaths (oldPath, newPath, relation, difference);
    IF same = 0 THEN
        RETURN FileError (13)
    END;
    IF relation = Inside THEN
        RETURN FileError (33)
    END;
    IF (relation = Elsewhere) AND (same = LengthC (newPath) + 1) THEN
        RETURN NamedError (RenameAsDirectory)
    END;
    ExtractCC (oldPath, same, LengthC (oldPath), oldEnd);
    ExtractCC (newPath, same, LengthC (newPath), newEnd);
    dollar [0] := "$";
    dollar [1] := 0C;
    ampersand [0] := "&";
    ampersand [1] := 0C;
    IF EqualIgnoringCase (oldEnd, dollar) OR EqualIgnoringCase (oldEnd, ampersand) OR
        EqualIgnoringCase (newEnd, dollar) OR EqualIgnoringCase (newEnd, ampersand) THEN
        RETURN FileError (32)
    END;
    ExtractCC (oldPath, 0, same - 1, command);
    result := GoToDirectory (command, FALSE, FALSE);
    IF result < 0 THEN
        RETURN result
    END;
    result := Catalogue (5, oldEnd, block);
    IF result < 0 THEN
        RETURN result
    ELSE
        IF result = 2 THEN
            place := 0;
            IF FindC (new, "-", place) THEN
                RETURN FileErrorAbout (EmbeddedSpecialCharacter, new)
            END
        END;
        same := ComparePaths (oldPath, Systems [Current].Default^, relation, difference);
        IF relation # Elsewhere THEN
            RETURN FileError (37)
        END;
        same := ComparePaths (oldPath, Systems [Current].Selected^, relation, difference);
        IF relation # Elsewhere THEN
            CopyCC (Text, Systems [Current].Selected^)
        END;
        ConcatCC ("rename ", oldEnd, command);
        ConcatCC (command, "  ", command);
        ConcatCC (command, newEnd, command);
        result := CallCLI (command);
        IF (result < 0) AND newExtension AND (Current # DFS) THEN
            place := 0;
            lastDot := 0;
            WHILE FindC (newEnd, ".", place) DO
                lastDot := place;
                INC (place)
            END;
            ExtractCC (newEnd, 0, lastDot, newEnd);
            ConcatCC ("cdir ", newEnd, newEnd);
            IF CallCLI (newEnd) >= 0 THEN
                result := CallCLI (command)
            END
        END;
        IF (result >= 0) AND oldExtension AND (Current # DFS) THEN
            SplitLeaf (oldPath, oldEnd);
            IF GoToDirectory (oldPath, FALSE, FALSE) >= 0 THEN
                DeleteIfEmpty (oldPath)
            END
        END;
        RETURN result
    END
END Rename;

(* Makes a list of all that is in a directory. Acorn: 0A60F *)
PROCEDURE ReadNames (VAR entries : DirEntryPtr; path : ARRAY OF CHAR) : INTEGER;
VAR
    unused : ARRAY [0..11] OF CHAR;
    unused2 : ARRAY [0..11] OF CHAR;
    result : INTEGER;
    unused3 : ARRAY [0..7] OF CHAR;

    (* Acorn: 09F50 *)
    PROCEDURE AddEntry (VAR list : DirEntryPtr; name : ARRAY OF CHAR) : INTEGER;
    VAR
            result : INTEGER;
            entry : DirEntryPtr;
    BEGIN
            result := SystemAllocate (entry, 48);
            IF result < 0 THEN
                Insert (result, 20, 27, ORD (FileFacility));
                RETURN result
            END;
            WITH entry^ DO
                Next := list;
                CopyCC (name, Name)
            END;
            list := entry;
            RETURN 0
    END AddEntry;

    (* The directory itself is a file, "", that can be read. Acorn: 09F9B *)
    PROCEDURE ReadADFS () : INTEGER;
    VAR
            result : INTEGER;
            answer : INTEGER;
            ignored : INTEGER;
            count : CARDINAL;
            i : CARDINAL;
            access : BITSET;
            name : ADFSName;
            numbers : VectorRef;
            file : FileHandle;
            transfer : TransferBlock;
            ch : CHAR;
            isDirectory : BOOLEAN;
            buffer : ARRAY [0..3027] OF CHAR;
    BEGIN
            answer := TKCALL (11, 64, ADR (path [0]), LengthC (path));
            result := INTEGER (REGISTER (1));
            IF answer < 0 THEN
                RETURN NamedBBCError (result)
            END;
            file.Server := NIL;
            file.Number := result * 256 + 8;
            transfer [0] := ADR (buffer);
            transfer [1] := 3000;
            transfer [2] := 0;
            ignored := Transfer (3, file, transfer);
            ignored := CloseFile (file);
            count := 1;
            name := ADFSName (ADR (buffer) + 5);
            WHILE name^ [0] # 0C DO
                access := BITSET {};
                isDirectory := FALSE;
                i := 0;
                LOOP
                    ch := name^ [i];
                    IF 7 IN BITSET (ORD (ch)) THEN
                        IF i <= 3 THEN CASE i OF
                            3 :
                                isDirectory := TRUE
                        |   2 :
                                access := access + BITSET {3, 7}
                        |   1 :
                                access := access + BITSET {1, 5}
                        |   0 :
                                access := access + BITSET {0, 4}
                        END END;
                        DEC (ch, 128);
                        name^ [i] := ch
                    END;
                    IF (ch = 15C) OR (ch = " ") THEN
                        name^ [i] := 0C;
                        IF i >= 3 THEN
                            EXIT
                        END
                    END;
                    INC (i);
                    IF i = 10 THEN
                        EXIT
                    END
                END;
                result := AddEntry (entries, name^);
                IF result < 0 THEN
                    RETURN result
                END;
                numbers := VectorRef (CARDINAL (name) + 10);
                WITH entries^.Info DO
                    dir := isDirectory;
                    params [0] := numbers^ [0];
                    params [1] := numbers^ [1];
                    params [2] := numbers^ [2];
                    params [3] := CARDINAL (access);
                    IF (0FFFFFF00H < params [0]) AND (params [0] < 0FFFFFFFFH) THEN
                        stamp.MS := params [0] MOD 256;
                        stamp.LS := params [1]
                    ELSE
                        stamp.MS := 0;
                        stamp.LS := 0
                    END
                END;
                name := ADFSName (CARDINAL (name) + 26);
                INC (count)
            END;
            RETURN 0
    END ReadADFS;

    (* Reads the catalogue of the disc. Acorn: 0A14B *)
    PROCEDURE ReadDFS () : INTEGER;
    VAR
            i : CARDINAL;
            j : CARDINAL;
            length : CARDINAL;
            mixed : CARDINAL;
            access : CARDINAL;
            ch : CHAR;
            letter : CHAR;
            capital : CHAR;
            seventh : CARDINAL;
            found : BOOLEAN;
            directory : LetterPtr;
            directories : LetterPtr;
            name : ARRAY [0..1] OF CHAR;
            catalogue : DFSCatalogue;
            result : INTEGER;
    BEGIN
            result := MoveSectors (FALSE, ORD (path [1]) - 48, 0, 2, ADR (catalogue));
            IF result < 0 THEN
                RETURN result
            END;
            directories := NIL;
            length := LengthC (path);
            ch := CapitalCh (path [length - 1]);
            i := 1;
            WHILE (i <= 31) AND (catalogue [0].Files [i] [0] # 0C) AND (result >= 0) DO
                seventh := ORD (catalogue [0].Files [i] [7]);
                letter := CHAR (CARDINAL (BITSET (seventh) * {0..6}));
                capital := CapitalCh (letter);
                IF capital = ch THEN
                    IF 7 IN BITSET (seventh) THEN
                        access := 11
                    ELSE
                        access := 3
                    END;
                    j := 6;
                    WHILE catalogue [0].Files [i] [j] = " " DO
                        DEC (j)
                    END;
                    catalogue [0].Files [i] [j + 1] := 0C;
                    result := AddEntry (entries, catalogue [0].Files [i]);
                    IF result >= 0 THEN
                        WITH entries^.Info DO
                            dir := FALSE;
                            mixed := ORD (catalogue [1].Files [i] [Mixed]);
                            params [0] := ORD (catalogue [1].Files [i] [LoadHigh]) * 256 + CARDINAL
                                (BITSET (mixed) * {2, 3}) * 4000H + ORD (catalogue [1].Files [i]
                                [LoadLow]);
                            IF BITSET (params [0]) * {16, 17} = {16, 17} THEN
                                params [0] := CARDINAL (BITSET (params [0]) + {18..31})
                            END;
                            params [1] := ORD (catalogue [1].Files [i] [ExecHigh]) * 256 + CARDINAL
                                (BITSET (mixed) * {6, 7}) * 400H + ORD (catalogue [1].Files [i]
                                [ExecLow]);
                            IF BITSET (params [1]) * {16, 17} = {16, 17} THEN
                                params [1] := CARDINAL (BITSET (params [1]) + {18..31})
                            END;
                            params [2] := ORD (catalogue [1].Files [i] [LengthHigh]) * 256 +
                                CARDINAL
                                (BITSET (mixed) * {4, 5}) * 1000H + ORD (catalogue [1].Files [i]
                                [LengthLow]);
                            params [3] := access;
                            IF BITSET (mixed) * {2, 3} = {3} THEN
                                stamp.MS := ORD (catalogue [1].Files [i] [LoadHigh]);
                                stamp.LS := ORD (catalogue [1].Files [i] [LoadLow]) * 1000000H +
                                    params
                                    [1] MOD 40000H * 64;
                                params [0] := 0FFFFFF00H + stamp.MS;
                                params [1] := stamp.LS
                            ELSE
                                stamp.MS := 0;
                                stamp.LS := 0
                            END
                        END
                    END
                ELSIF ch = "$" THEN
                    directory := directories;
                    found := FALSE;
                    WHILE (directory # NIL) AND NOT found DO
                        IF capital = directory^.Name THEN
                            found := TRUE
                        ELSE
                            directory := directory^.Next
                        END
                    END;
                    IF NOT found THEN
                        result := SystemAllocate (directory, 8);
                        IF result < 0 THEN
                            RETURN result
                        END;
                        directory^.Next := directories;
                        directories := directory;
                        directory^.Name := capital;
                        name [0] := letter;
                        name [1] := 0C;
                        result := AddEntry (entries, name);
                        IF result < 0 THEN
                            RETURN result
                        END;
                        WITH entries^.Info DO
                            dir := TRUE;
                            params [0] := 0;
                            params [1] := 0;
                            params [2] := 0;
                            params [3] := 0;
                            stamp.MS := 0;
                            stamp.LS := 0
                        END
                    END
                END;
                INC (i)
            END;
            RETURN result
    END ReadDFS;

    (* Acorn: 0A45E *)
    PROCEDURE ReadNFS () : INTEGER;
    VAR
            unused : CARDINAL;
            place : CARDINAL;
            access : BITSET;
            left : CARDINAL;
            number : CARDINAL;
            space : CARDINAL;
            count : CARDINAL;
            serverAccess : BITSET;
            buffer : ARRAY [0..127] OF CHAR;
            date : TimeStamp;
            numbers : VectorRef;
            name : ADFSName;
    BEGIN
            number := 0;
            LOOP
                buffer [0] := 0C;
                buffer [1] := 20C;
                buffer [2] := 0C;
                buffer [3] := 3C;
                buffer [4] := 0C;
                buffer [5] := 0C;
                buffer [6] := 0C;
                buffer [7] := 0C;
                buffer [8] := CHAR (number);
                buffer [9] := 4C;
                buffer [10] := 15C;
                result := TKCALL (7, 20, ADR (buffer [0]));
                IF result < 0 THEN
                    RETURN result
                END;
                count := ORD (buffer [4]);
                place := 6;
                left := count;
                WHILE left # 0 DO
                    name := ADFSName (ADR (buffer [place]));
                    space := 0;
                    IF FindC (name^, " ", space) THEN
                        name^ [space] := 0C
                    END;
                    result := AddEntry (entries, name^);
                    IF result < 0 THEN
                        RETURN result
                    END;
                    numbers := VectorRef (ADR (buffer [place + 10]));
                    WITH entries^.Info DO
                        serverAccess := BITSET (numbers^ [2]) * {0..23};
                        dir := 5 IN serverAccess;
                        params [0] := numbers^ [0];
                        params [1] := numbers^ [1];
                        access := BITSET {};
                        IF 0 IN serverAccess THEN
                            access := access + BITSET {4, 6}
                        END;
                        IF 1 IN serverAccess THEN
                            access := access + BITSET {5}
                        END;
                        IF 2 IN serverAccess THEN
                            access := access + BITSET {0, 2}
                        END;
                        IF 3 IN serverAccess THEN
                            access := access + BITSET {1}
                        END;
                        IF 4 IN serverAccess THEN
                            access := access + BITSET {3, 7}
                        END;
                        params [3] := CARDINAL (access);
                        numbers := VectorRef (ADR (buffer [place + 24]));
                        params [2] := CARDINAL (BITSET (numbers^ [0]) * {0..23});
                        IF (0FFFFFF00H < params [0]) AND (params [0] < 0FFFFFFFFH) THEN
                            stamp.LS := params [1];
                            stamp.MS := params [0] MOD 256
                        ELSIF StampOfDate (date, CARDINAL (serverAccess)) >= 0 THEN
                            stamp := date
                        ELSE
                            stamp.MS := 0;
                            stamp.LS := 0
                        END
                    END;
                    INC (number);
                    DEC (left);
                    INC (place, 27)
                END;
                IF count < 4 THEN
                    EXIT
                END
            END;
            RETURN 0
    END ReadNFS;

BEGIN
    CASE Current OF
        ADFS, WDFS :
            RETURN ReadADFS ()
    |   DFS :
            RETURN ReadDFS ()
    |   NFS :
            RETURN ReadNFS ()
    ELSE
        Panic ("Filing - bad FS")
    END
END ReadNames;

(* Acorn: 0A666 *)
PROCEDURE Initialise ();
BEGIN
    FileStream.Initialise
END Initialise;

(* Acorn: 0A670 *)
PROCEDURE SetUp ();
VAR
    i : CARDINAL;
    system : FilingSystem;
    place : CARDINAL;
    result : INTEGER;
BEGIN
    i := 0;
    place := 0;
    FOR system := DFS TO WDFS DO
        WITH Systems [system] DO
            IF NOT ExtractElement ("DFS NFS ADFS WDFS", place, Name) THEN
                InitialisationFails (FilingText, "inconsistency")
            END;
            REPEAT
                INC (i)
            UNTIL i IN {4, 5, 8, 11};
            Number := i;
            Default := NIL;
            SystemOfNumber [Number] := system
        END
    END;
    result := TKCALL (12, 0, 0);
    i := INTEGER (REGISTER (1));
    IF (result < 0) OR (i > 11) OR NOT (i IN {4, 5, 8, 11}) THEN
        InitialisationFails (FilingText, "unknown filing system is active")
    END;
    Current := SystemOfNumber [i];
    DefaultSystem := Current;
    Servers := NIL;
    CurrentServer := NIL;
    DefaultServer := NIL
END SetUp;

BEGIN
    SetUp
END HostFiles.
