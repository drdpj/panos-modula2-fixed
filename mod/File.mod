IMPLEMENTATION MODULE File;

(* Files, whatever device they are on, and directories.
   This is module 21 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, MAXCARD, WORD;
FROM CharCodes IMPORT CapitalCh;
FROM Error IMPORT ErrorCode, Facility, FileFacilityErrors, NoRoomForResult;
FROM Failures IMPORT Panic;
FROM GlobalString IMPORT GetGlobalString, GetGlobalStringName;
FROM Handler IMPORT EscapeError, EscapeSeen;
FROM IO IMPORT DevInterfaceP, DevInterfaceR, DeviceOperation, DevicePtr, DirEntryPtr,
    FullDeviceType, IOCapabilities;
FROM IOSupport IMPORT DefaultDevice, SplitName;
FROM Separators IMPORT Colon, Dot;
FROM Sets IMPORT Incl, Initialise;
FROM Slist IMPORT Add, AddInOrder, Remove;
FROM Sort IMPORT Sort;
FROM Storage IMPORT ALLOCATE, DEALLOCATE;
FROM Store IMPORT GetNewSystemTag, ReturnSystemTag, SystemAllocateWithTag;
FROM Strings IMPORT CaseMode, CompareCC, CompareSS, ConcatCC, CopyCC, CopyCS, CopySC, Dispose,
    EqualCC, ExtractCC, FindC, LengthC, LengthS;
FROM SystemTypes IMPORT Comparison, String;
FROM TimeAndDate IMPORT BinaryTime, TimeStamp;
FROM TrapHandler IMPORT CallFoundProc, CallInfoProc, CallNameProc, CallPlainProc;
FROM Utils IMPORT EqualIgnoringCase;
FROM Wild IMPORT Match, Replace;

CONST
    OpenDirectory = 1234567H; (* what a handle points to begins with one of these *)
    ClosedDirectory = 76543210H;

TYPE
    DevicePart = ARRAY [0..28] OF CHAR;
    PatternDevice = ARRAY [0..29] OF CHAR;
    PathName = ARRAY [0..133] OF CHAR;
    FullName = ARRAY [0..163] OF CHAR;
    LeafName = ARRAY [0..14] OF CHAR;
    Extension = ARRAY [0..4] OF CHAR;
    DFSPath = ARRAY [0..17] OF CHAR;
    AnyDepth = (ThisDirectory, AnyDirectory, Everything); (* what "..." means for the rest *)

    (* A file that has been found. If the information isn't wanted, there is only the name. *)
    FoundPtr = POINTER TO Found;
    Found = RECORD
        Name : String;
        Kind : CARDINAL;
        Params : OSFileArray;
        Stamp : TimeStamp;
    END;
    LinkPtr = POINTER TO Link;
    Link = RECORD
        Next : LinkPtr;
        File : FoundPtr;
    END;

    FoundList = POINTER TO ARRAY [1..100000] OF FoundPtr;
    DirHandle = POINTER TO Directory;
    Directory = RECORD
        Magic : CARDINAL;
        ReadInfo : BOOLEAN;
        Files : FoundList;
        Count : CARDINAL;
    END;

    (* A search of a directory. *)
    SearchPtr = POINTER TO SearchRecord;
    SearchRecord = RECORD
        Path : PathName;
        Wanted : LeafName; (* the extension, or that whose directory is being looked in *)
        Handle : DirHandle;
        WithInfo : BOOLEAN;
        WithoutExtensions : BOOLEAN;
        Files : LinkPtr;
    END;

    (* On the DFS, global strings such as "FILE$-mod" say where the files with an extension are, and
       "FILE$DFS:-mod" too. This is one of them. *)
    VariablePtr = POINTER TO Variable;
    Variable = RECORD
        Next : VariablePtr;
        Name : ARRAY [0..15] OF CHAR;
        Ext : Extension;
    END;
    (* How the files with an extension are named in a directory. *)
    TemplatePtr = POINTER TO Template;
    Template = RECORD
        Next : TemplatePtr;
        Ext : Extension;
        Pattern : LeafName;
        Length : CARDINAL;
        Wanted : BOOLEAN;
    END;
    (* A directory that has such files. *)
    NodePtr = POINTER TO Node;
    Node = RECORD
        Next : NodePtr;
        Kind : CARDINAL; (* 0 for the directory itself *)
        Leaf : LeafName;
        Path : DFSPath;
        PathLength : CARDINAL;
        Templates : TemplatePtr;
        Children : NodePtr;
    END;
    DFSSearchPtr = POINTER TO DFSSearch;
    DFSSearch = RECORD
        Handle : DirHandle;
        Path : PathName;
        WithInfo : BOOLEAN;
        Files : LinkPtr;
    END;
    DFSVisitPtr = POINTER TO DFSVisit;
    DFSVisit = RECORD
        Search : DFSSearchPtr;
        Node : NodePtr;
        Deep : BOOLEAN;
        Path : PathName;
    END;

    PlainVisitorPtr = POINTER TO PlainVisitor;
    PlainVisitor = RECORD
        Proc : ProcessProc;
        Arg : WORD;
    END;

VAR
    NameChars : ARRAY [0..7] OF BITSET; (* the ordinary characters in a name *)
    Ch : CHAR;

(* Acorn: 047C4 *)
PROCEDURE FileError (error : CARDINAL) : INTEGER;
BEGIN
    RETURN ErrorCode (FileFacility, error, "")
END FileError;

(* Acorn: 047DA *)
PROCEDURE FileErrorAbout (error : FileFacilityErrors; info : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (FileFacility, ORD (error), info)
END FileErrorAbout;

(* Checks that a string could be the name of a file, without its device. In a logical name, no part
   can begin with '_', as the disc keeps extensions in such directories. An empty name is good.
   If there are spaces at the end, they are cut off. Acorn: 047F0 *)
PROCEDURE CheckPath (VAR path : ARRAY OF CHAR; logical : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
    partStart : BOOLEAN;
    started : BOOLEAN;
    inExtension : BOOLEAN;
    noName : BOOLEAN;
    afterColon : BOOLEAN;
    driveAllowed : BOOLEAN;
    firstSpace : INTEGER;
    i : CARDINAL;
    ch : CHAR;
    length : CARDINAL;
    special : BOOLEAN;
BEGIN
    result := 0;
    special := FALSE;
    partStart := TRUE;
    started := FALSE;
    inExtension := FALSE;
    noName := TRUE;
    afterColon := FALSE;
    driveAllowed := TRUE;
    firstSpace := -1;
    length := LengthC (path);
    IF length = 0 THEN
        RETURN 0
    END;
    FOR i := 0 TO length - 1 DO
        ch := path [i];
        IF ch # " " THEN
            IF firstSpace # -1 THEN
                result := -1
            END
        ELSE
            special := FALSE
        END;
        IF (ch = "_") AND partStart AND logical THEN
            result := -1
        END;
        IF ch # "." THEN
            IF special THEN
                result := -1
            ELSE
                partStart := FALSE
            END
        ELSE
            special := FALSE
        END;
        IF NOT (ORD (ch) MOD 32 IN NameChars [ORD (ch) DIV 32]) THEN
            IF (inExtension OR afterColon) AND (ch # " ") THEN
                result := -1
            END;
            CASE ch OF
                "@" :
                    IF i # 0 THEN
                        result := -1
                    END;
                    special := TRUE;
                    started := TRUE
            |   ":" :
                    IF (i # 0) OR (path [i + 1] = 0C) THEN
                        result := -1
                    END;
                    partStart := TRUE;
                    afterColon := TRUE
            |   "." :
                    IF partStart THEN
                        result := -1
                    ELSE
                        partStart := TRUE
                    END
            |   "-" :
                    IF noName THEN
                        result := -1
                    ELSE
                        inExtension := TRUE
                    END;
                    length := i
            |   "^" :
                    special := TRUE;
                    started := TRUE
            |   "$" :
                    IF started THEN
                        result := -1
                    ELSE
                        special := TRUE;
                        started := TRUE
                    END
            |   "&" :
                    special := TRUE;
                    started := TRUE;
                    IF NOT driveAllowed THEN
                        result := -1
                    END
            |   " " :
                    IF firstSpace = -1 THEN
                        firstSpace := i
                    END
            ELSE
                result := -1
            END;
            IF ch # "." THEN
                driveAllowed := FALSE
            END;
            noName := TRUE
        ELSE
            noName := FALSE;
            IF afterColon THEN
                IF path [i + 1] = "." THEN
                    driveAllowed := TRUE;
                    afterColon := FALSE
                END
            ELSE
                driveAllowed := FALSE;
                started := TRUE
            END
        END
    END;
    IF partStart THEN
        result := -1
    END;
    IF (result >= 0) AND (firstSpace > -1) THEN
        path [firstSpace] := 0C
    END;
    IF NOT PanosNames THEN
        RETURN 0
    ELSIF (result = -1) OR (INTEGER (LengthC (path) - length) > 5) THEN
        RETURN FileErrorAbout (EmbeddedSpecialCharacter, path)
    ELSE
        RETURN result
    END
END CheckPath;

(* Takes a name apart, and calls the driver of its device. Acorn: 049EA *)
PROCEDURE CallDevice (VAR device : DevicePtr; operation : DeviceOperation; name : ARRAY OF CHAR;
                      interface : DevInterfaceP; logical : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
    unused : CARDINAL;
    type : DevicePart;
    path : PathName;
    isStream : BOOLEAN;
BEGIN
    result := SplitName (name, device, type, path, FALSE, isStream, TRUE, logical);
    IF result >= 0 THEN
        result := device^.Driver (operation, type, path, interface)
    END;
    RETURN result
END CallDevice;

(* Acorn: 04A4B *)
PROCEDURE CallDriver (operation : DeviceOperation; name : ARRAY OF CHAR; interface :
    DevInterfaceP;
                      logical : BOOLEAN) : INTEGER;
VAR
    device : DevicePtr;
BEGIN
    RETURN CallDevice (device, operation, name, interface, logical)
END CallDriver;

(* Logs on or off. The driver is given the user's name in place of the file's. Acorn: 04A66 *)
PROCEDURE CallForUser (operation : DeviceOperation; device, user : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    noRequest : DevInterfaceP;
    driver : DevicePtr;
    type : DevicePart;
    path : PathName;
    isStream : BOOLEAN;
BEGIN
    result := SplitName (device, driver, type, path, FALSE, isStream, FALSE, FALSE);
    IF result >= 0 THEN
        result := driver^.Driver (operation, type, user, noRequest)
    END;
    RETURN result
END CallForUser;

(* Acorn: 04AC1 *)
PROCEDURE Logon (Device : ARRAY OF CHAR; User : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN CallForUser (DevLogon, Device, User)
END Logon;

(* Acorn: 04ADA *)
PROCEDURE Logoff (Device : ARRAY OF CHAR; User : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN CallForUser (DevLogoff, Device, User)
END Logoff;

(* Its device becomes the one for names that have none. Acorn: 04AF3 *)
PROCEDURE SetWorkingDirectory(Path: ARRAY OF CHAR): INTEGER;
VAR
    result : INTEGER;
    device : DevicePtr;
BEGIN
    result := CallDevice (device, DevSelectDirectory, Path, NIL, TRUE);
    IF result < 0 THEN
        RETURN result
    ELSE
        DefaultDevice := device;
        RETURN result
    END
END SetWorkingDirectory;

(* Acorn: 04B1B *)
PROCEDURE GetWorkingDirectory(VAR Path: ARRAY OF CHAR;
                              VAR Length: CARDINAL): INTEGER;
VAR
    result : INTEGER;
    request : DevInterfaceR;
BEGIN
    WITH request.DirName DO
        Data := ADR (Path);
        Length := HIGH (Path) + 1
    END;
    result := CallDriver (DevReadDirectory, "", ADR (request), TRUE);
    Length := request.DirName.Length;
    RETURN result
END GetWorkingDirectory;

(* Makes a file whose contents can be anything. Acorn: 04B5B *)
PROCEDURE CreateFile(Name: ARRAY OF CHAR; Size: CARDINAL): INTEGER;
VAR
    request : DevInterfaceR;
BEGIN
    request.FileSize := Size;
    RETURN CallDriver (DevCreateFile, Name, ADR (request), TRUE)
END CreateFile;

(* A directory's name can't have an extension. Acorn: 04B82 *)
PROCEDURE CreateDirectory(Name: ARRAY OF CHAR): INTEGER;
VAR
    request : DevInterfaceR;
    dash : CARDINAL;
BEGIN
    dash := 0;
    IF FindC (Name, "-", dash) THEN
        RETURN FileErrorAbout (EmbeddedSpecialCharacter, Name)
    END;
    request.DirectorySize := 50;
    RETURN CallDriver (DevCreateDirectory, Name, ADR (request), TRUE)
END CreateDirectory;

(* Deletes a file or an empty directory. Acorn: 04BCE *)
PROCEDURE DeleteFile(filename: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN CallDriver (DevDelete, filename, NIL, TRUE)
END DeleteFile;

(* Both names must be on the same device. Acorn: 04BE4 *)
PROCEDURE RenameFile(OldName: ARRAY OF CHAR;
                     NewName: ARRAY OF CHAR): INTEGER;
VAR
    request : DevInterfaceR;
    oldType : DevicePart;
    newType : DevicePart;
    oldPath : PathName;
    newPath : PathName;
    oldDevice : DevicePtr;
    newDevice : DevicePtr;
    result : INTEGER;
    isStream : BOOLEAN;
BEGIN
    result := SplitName (NewName, newDevice, newType, newPath, FALSE, isStream, TRUE, TRUE);
    IF result >= 0 THEN
        result := SplitName (OldName, oldDevice, oldType, oldPath, FALSE, isStream, TRUE, TRUE);
        IF result >= 0 THEN
            IF oldDevice # newDevice THEN
                result := FileError (4)
            ELSE
                request.NewName.Data := ADR (newPath);
                request.NewName.Length := LengthC (newPath);
                result := oldDevice^.Driver (DevRename, oldType, oldPath, ADR (request))
            END
        END
    END;
    RETURN result
END RenameFile;

(* The length must be right, as GetFileInformation gives it. Acorn: 04CA1 *)
PROCEDURE LoadFile(FileName: ARRAY OF CHAR;
                   Blength: CARDINAL; Buffer: ADDRESS): INTEGER;
VAR
    request : DevInterfaceR;
BEGIN
    request.Buffer.Data := Buffer;
    request.Buffer.Length := Blength;
    RETURN CallDriver (DevLoadFile, FileName, ADR (request), TRUE)
END LoadFile;

(* Acorn: 04CCD *)
PROCEDURE SaveFile(FileName: ARRAY OF CHAR;
                   Blength: CARDINAL; Buffer: ADDRESS ): INTEGER;
VAR
    request : DevInterfaceR;
BEGIN
    request.Buffer.Data := Buffer;
    request.Buffer.Length := Blength;
    RETURN CallDriver (DevSaveFile, FileName, ADR (request), TRUE)
END SaveFile;

(* Returns 1 for a file and 2 for a directory. Acorn: 04CF9 *)
PROCEDURE Information (VAR information : OSFileArray; VAR stamp : TimeStamp; name : ARRAY OF CHAR;
                       logical : BOOLEAN) : INTEGER;
VAR
    request : DevInterfaceR;
    result : INTEGER;
BEGIN
    result := CallDriver (DevGetInformation, name, ADR (request), logical);
    IF result < 0 THEN
    ELSE
        stamp := request.Information.TimeStamp;
        information [0] := CARDINAL (request.Information.LoadAddress);
        information [1] := CARDINAL (request.Information.ExecAddress);
        information [2] := request.Information.Size;
        information [3] := CARDINAL (request.Information.Access);
        result := request.Information.Type
    END;
    RETURN result
END Information;

(* Acorn: 04D4C *)
PROCEDURE GetFileInformation(VAR Catalogue: OSFileArray;
                             VAR DateStamp: TimeStamp;
                             filename: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN Information (Catalogue, DateStamp, filename, TRUE)
END GetFileInformation;

(* The length can't be changed. Acorn: 04D63 *)
PROCEDURE SetFileInformation(filename: ARRAY OF CHAR;
                             Catalogue: OSFileArray;
                             DateStamp: TimeStamp): INTEGER;
VAR
    request : DevInterfaceR;
BEGIN
    WITH request.Information DO
        TimeStamp := DateStamp;
        LoadAddress := Catalogue [0];
        ExecAddress := Catalogue [1];
        Size := Catalogue [2];
        Access := BITSET (Catalogue [3])
    END;
    RETURN CallDriver (DevSetInformation, filename, ADR (request), TRUE)
END SetFileInformation;

(* Acorn: 04DA7 *)
PROCEDURE SetDateStamp(filename: ARRAY OF CHAR;
                       DateStamp: TimeStamp): INTEGER;
VAR
    result : INTEGER;
    block : OSFileArray;
    stamp : TimeStamp;
BEGIN
    result := GetFileInformation (block, stamp, filename);
    IF result >= 0 THEN
        result := SetFileInformation (filename, block, DateStamp)
    END;
    RETURN result
END SetDateStamp;

(* Returns what GetFileInformation does. Acorn: 04DE4 *)
PROCEDURE GetDateStamp(VAR DateStamp: TimeStamp;
                       filename: ARRAY OF CHAR): INTEGER;
VAR
    block : OSFileArray;
BEGIN
    RETURN GetFileInformation (block, DateStamp, filename)
END GetDateStamp;

(* Gives a file the date now. Acorn: 04E05 *)
PROCEDURE Touch(filename: ARRAY OF CHAR): INTEGER;
VAR
    result : INTEGER;
    stamp : TimeStamp;
BEGIN
    result := BinaryTime (stamp);
    IF result >= 0 THEN
        result := SetDateStamp (filename, stamp)
    END;
    RETURN result
END Touch;

(* Gets the list of files from the driver, and visits each. After an error the rest aren't visited,
   but the list still has to be given back. Returns how many were visited, or the error.

   FIXED (#27): nor are they if an event has to be dealt with. This ended at once then, and the rest
   of the list was never given back. Acorn: 04E30 *)
PROCEDURE VisitAll (name : ARRAY OF CHAR; visitor : InfoProc; argument : WORD; ofUser : BOOLEAN) :
    INTEGER;
VAR
    request : DevInterfaceR;
    entry : DirEntryPtr;
    result : INTEGER;
    count : CARDINAL;
    done : DirEntryPtr;
BEGIN
    request.DirContents := NIL;
    result := CallDriver (DevReadDirectoryNames, name, ADR (request), ofUser);
    entry := DirEntryPtr (request.DirContents);
    count := 0;
    WHILE entry # NIL DO
        IF EscapeSeen THEN
            result := EscapeError
        END;
        IF result >= 0 THEN
            IF ofUser THEN
                result := CallInfoProc (visitor, entry^.Name, entry^.Info, argument)
            ELSE
                result := visitor (entry^.Name, entry^.Info, argument)
            END;
            IF result >= 0 THEN
                INC (count)
            END
        END;
        done := entry;
        entry := entry^.Next;
        DEALLOCATE (done, 48)
    END;
    IF result >= 0 THEN
        RETURN count
    ELSE
        RETURN result
    END
END VisitAll;

(* The same, without the information. FIXED (#27) in the same way. Acorn: 04ECA *)
PROCEDURE PhysicalDirRead (DirName : ARRAY OF CHAR; processproc : UserProc; Argument : WORD) :
    INTEGER;
VAR
    request : DevInterfaceR;
    entry : DirEntryPtr;
    result : INTEGER;
    count : CARDINAL;
    done : DirEntryPtr;
BEGIN
    request.DirContents := NIL;
    result := CallDriver (DevReadDirectoryNames, DirName, ADR (request), TRUE);
    entry := DirEntryPtr (request.DirContents);
    count := 0;
    WHILE entry # NIL DO
        IF EscapeSeen THEN
            result := EscapeError
        END;
        IF result >= 0 THEN
            result := CallNameProc (ProcessProc (processproc), entry^.Name, Argument);
            IF result >= 0 THEN
                INC (count)
            END
        END;
        done := entry;
        entry := entry^.Next;
        DEALLOCATE (done, 48)
    END;
    IF result >= 0 THEN
        RETURN count
    ELSE
        RETURN result
    END
END PhysicalDirRead;

(* Copies a text, or fails if it doesn't fit. Acorn: 04F46 *)
PROCEDURE CopyOut (from : ARRAY OF CHAR; VAR to : ARRAY OF CHAR; VAR length : CARDINAL;
                   facility : Facility) : INTEGER;
VAR
    i : CARDINAL;
    size : CARDINAL;
BEGIN
    size := LengthC (from);
    IF size > (HIGH (to) + 1) THEN
        length := 0;
        RETURN NoRoomForResult (FileFacility)
    ELSE
        FOR i := 1 TO size DO
            to [i - 1] := from [i - 1]
        END;
        IF size < (HIGH (to) + 1) THEN
            to [size] := 0C
        END;
        length := size;
        RETURN 0
    END
END CopyOut;

(* Acorn: 04F9F *)
PROCEDURE PhysicalDirReadWithInfo (dirname : ARRAY OF CHAR; processproc : InfoProc;
                                   userarg : WORD) : INTEGER;
BEGIN
    RETURN VisitAll (dirname, processproc, userarg, TRUE)
END PhysicalDirReadWithInfo;

(* For File itself. The name is as the disc has it. Acorn: 04FB6 *)
PROCEDURE VisitPhysical (name : ARRAY OF CHAR; visitor : InfoProc; argument : WORD) : INTEGER;
BEGIN
    RETURN VisitAll (name, visitor, argument, FALSE)
END VisitPhysical;

(* Gets the whole name of a file, as the disc has it, in two parts: the device, and the path from
   the root. Acorn: 04FCD *)
PROCEDURE GetFullName (VAR device : ARRAY OF CHAR; VAR deviceLength : CARDINAL; VAR path : ARRAY
    OF CHAR;
                       VAR pathLength : CARDINAL; name : ARRAY OF CHAR;
                       logical : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
    request : DevInterfaceR;
    driver : DevicePtr;
    type : DevicePart;
    whole : FullName;
    colon : CARDINAL;
    length : CARDINAL;
BEGIN
    WITH request.PhysicalName DO
        Data := ADR (whole);
        Length := 164
    END;
    result := CallDevice (driver, DevFullPathName, name, ADR (request), logical);
    IF result >= 0 THEN
        length := request.PhysicalName.Length;
        IF length < 164 THEN
            whole [length] := 0C
        END;
        colon := 1;
        IF FindC (whole, ":", colon) THEN
            IF colon > 29 THEN
                Panic ("File - device driver fails (FullPathName)")
            END;
            ExtractCC (whole, 0, colon, type);
            ExtractCC (whole, colon + 1, CARDINAL (length), whole)
        ELSE
            result := CopyOut (driver^.Name, type, length, FileFacility)
        END;
        IF result >= 0 THEN
            result := CopyOut (type, device, deviceLength, FileFacility);
            IF result >= 0 THEN
                result := CopyOut (whole, path, pathLength, FileFacility)
            END
        END
    ELSE
        deviceLength := 0;
        pathLength := 0
    END;
    RETURN result
END GetFullName;

(* Acorn: 050EB *)
PROCEDURE PhysicalFileName(VAR FilingSystem    : ARRAY OF CHAR;
                           VAR Length1         : CARDINAL;
                           VAR PhysicalFileName: ARRAY OF CHAR;
                           VAR Length2         : CARDINAL;
                           filename: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN GetFullName (FilingSystem, Length1, PhysicalFileName, Length2, filename, TRUE)
END PhysicalFileName;

(* Finds where a file is in memory. Only a device that keeps its files there can say.
   Acorn: 05110 *)
PROCEDURE StoreFileAddress (VAR Address : ADDRESS; VAR Length : CARDINAL;
                            filename : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    request : DevInterfaceR;
BEGIN
    result := CallDriver (DevBufferAddress, filename, ADR (request), TRUE);
    Address := request.StoreBuffer.Data;
    Length := request.StoreBuffer.Length;
    RETURN result
END StoreFileAddress;

(* What a name is, as the disc has it: 1 for a file, 2 for a directory, and 0 if there is none.
   Acorn: 05142 *)
PROCEDURE Kind (name : ARRAY OF CHAR) : CARDINAL;
VAR
    request : DevInterfaceR;
BEGIN
    IF CallDriver (DevGetInformation, name, ADR (request), FALSE) >= 0 THEN
        RETURN request.Information.Type
    END;
    RETURN 0
END Kind;

(* Visits the files of a directory of the DFS. One whose name is that of a directory for an
   extension is looked in too, and one that a template matches gets its logical name.
   Acorn: 05172 *)
PROCEDURE VisitDFS (name : ARRAY OF CHAR; VAR info : InfoRec; argument : WORD) : INTEGER;
VAR
    visit : DFSVisitPtr;
    result : INTEGER;
    isDirectory : BOOLEAN;
    matched : BOOLEAN;
    child : NodePtr;
    path : PathName;
    template : TemplatePtr;
    star : CARDINAL;
    length : CARDINAL;
    leaf : LeafName;
BEGIN
    visit := DFSVisitPtr (argument);
    WITH visit^ DO WITH Search^ DO
        isDirectory := FALSE;
        child := Node^.Children;
        WHILE child # NIL DO
            IF EscapeSeen THEN
                RETURN EscapeError
            END;
            IF CompareCC (child^.Leaf, name, IgnoreCase) = EQ THEN
                IF Deep THEN
                    result := SearchDFS (Search, child, TRUE);
                    IF result < 0 THEN
                        RETURN result
                    ELSIF result = 1 THEN
                        isDirectory := TRUE
                    END
                ELSE
                    Join (Search^.Path, child^.Path, path);
                    IF Kind (path) = 2 THEN
                        isDirectory := TRUE
                    END
                END
            END;
            child := child^.Next
        END;
        IF isDirectory THEN
            RETURN 0
        END;
        template := Node^.Templates;
        WHILE template # NIL DO
            IF (Match (matched, template^.Pattern, name) >= 0) AND matched THEN
                IF template^.Wanted THEN
                    star := 0;
                    IF FindC (template^.Pattern, "*", star) THEN
                    END;
                    length := LengthC (name) - (template^.Length - star);
                    ExtractCC (name, star, length + 1, leaf);
                    ConcatCC (leaf, template^.Ext, leaf);
                    result := AddFile (leaf, info, Search^.WithInfo, Search^.Files,
                        Search^.Handle)
                ELSE
                    result := 0
                END;
                RETURN result
            ELSE
                template := template^.Next
            END
        END;
        IF Node^.Kind = 0 THEN
            result := AddFile (name, info, Search^.WithInfo, Search^.Files, Search^.Handle)
        ELSE
            result := 0
        END
    END END;
    RETURN result
END VisitDFS;

(* Visits the files of one directory. Returns 1 if it is there, and 0 if not. Acorn: 052FF *)
PROCEDURE SearchDFS (search : DFSSearchPtr; node : NodePtr; deep : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
    visit : DFSVisitPtr;
BEGIN
    ALLOCATE (visit, 148);
    IF visit = NIL THEN
        RETURN FileError (ORD (NotEnoughWorkSpace))
    END;
    visit^.Search := search;
    visit^.Node := node;
    visit^.Deep := deep;
    Join (search^.Path, node^.Path, visit^.Path);
    result := VisitPhysical (visit^.Path, VisitDFS, WORD (visit));
    IF result >= 0 THEN
        result := 1
    ELSIF Kind (visit^.Path) # 2 THEN
        result := 0
    END;
    DEALLOCATE (visit, 148);
    RETURN result
END SearchDFS;

(* Reads a directory. Returns how many files there are. If the filter ends with an extension, only
   files with that are found, but the rest of the filter isn't looked at.

   FIXED (#28): it is an error if there isn't room in the heap for what this keeps. That was
   written at the start of memory.

   FIXED (#29): a name that ends with '-' is that of the directory without it, as in "Src-". It was
   taken as a directory too, but then the '-' came before the names of the files that were looked
   for in it. On ADFS that gave an error, or no files. Acorn: 05617 *)
PROCEDURE ReadDirectory (VAR handle : DirHandle; name : ARRAY OF CHAR;
                         readInfo, withoutExtensions : BOOLEAN; filter : ARRAY OF CHAR;
                         logical : BOOLEAN) : INTEGER;
VAR
    hasFilter : BOOLEAN;
    filterExt : Extension;
    ownNode : NodePtr;
    filterNode : NodePtr;
    tag : CARDINAL;
    nodes : NodePtr;
    tree : NodePtr;
    files : LinkPtr;
    device : DevicePart;
    path : PathName;
    unused : ARRAY [0..135] OF CHAR;
    extensionPath : PathName;
    variables : VariablePtr;
    deviceVariables : VariablePtr;
    pattern : ARRAY [0..30] OF CHAR;
    length : CARDINAL;
    i : CARDINAL;
    place : CARDINAL;
    start : CARDINAL;
    node : NodePtr;
    result : INTEGER;
    result2 : INTEGER;
    matched : BOOLEAN;
    variableName : ARRAY [0..15] OF CHAR;
    variable : VariablePtr;
    other : VariablePtr;
    child : NodePtr;
    parent : NodePtr;
    end : CARDINAL;
    dfsSearch : DFSSearchPtr;
    search : SearchPtr;
    link : LinkPtr;
    next : LinkPtr;
    capabilities : IOCapabilities;
    noRoom : INTEGER;
    isFull : BOOLEAN; (* there was no room for one of the nodes and variables *)

    (* Acorn: 05370 *)
    PROCEDURE AddVariable (VAR list : VariablePtr; name : ARRAY OF CHAR);
    VAR
            variable : VariablePtr;
            length : CARDINAL;
            dash : CARDINAL;
            found : BOOLEAN;
    BEGIN
            ALLOCATE (variable, 28);
            IF variable = NIL THEN
                isFull := TRUE;
                RETURN
            END;
            CopyCC (name, variable^.Name);
            length := LengthC (name);
            dash := 0;
            found := FindC (name, "-", dash);
            ExtractCC (name, dash, length, variable^.Ext);
            Add (list, variable)
    END AddVariable;

    (* Acorn: 053CA *)
    PROCEDURE DisposeVariables (list : VariablePtr);
    VAR
            variable : VariablePtr;
    BEGIN
            WHILE list # NIL DO
                variable := list;
                list := list^.Next;
                DEALLOCATE (variable, 28)
            END
    END DisposeVariables;

    (* Acorn: 053EA *)
    PROCEDURE NewNode (kind : CARDINAL; path : ARRAY OF CHAR) : NodePtr;
    VAR
            node : NodePtr;
            result : INTEGER;
    BEGIN
            result := SystemAllocateWithTag (node, 56, tag);
            IF result < 0 THEN
                isFull := TRUE;
                RETURN NIL
            END;
            WITH node^ DO
                Next := NIL;
                Kind := kind;
                CopyCC (path, Path);
                PathLength := LengthC (Path);
                Templates := NIL;
                Children := NIL
            END;
            RETURN node
    END NewNode;

    (* Uses the global string that says where files with an extension are. Acorn: 05432 *)
    PROCEDURE AddMapping (name, extension : ARRAY OF CHAR);
    VAR
            buffer : ARRAY [0..17] OF CHAR;
            length : CARDINAL;
            i : CARDINAL;
            node : NodePtr;
            result : INTEGER;
            path : PathName;
            leaf : LeafName;
            kind : CARDINAL;
            template : TemplatePtr;
    BEGIN
            result := GetGlobalString (buffer, length, name);
            IF result < 0 THEN
            ELSIF length <= 1 THEN
            ELSE
                i := 0;
                IF NOT FindC (buffer, "-", i) THEN
                ELSE
                    buffer [i] := "*";
                    SplitPath (buffer, path, leaf);
                    node := nodes;
                    WHILE (node # NIL) AND (CompareCC (node^.Path, path, IgnoreCase) # EQ) DO
                        node := node^.Next
                    END;
                    IF node = NIL THEN
                        length := LengthC (path);
                        i := 0;
                        LOOP
                            IF i = length THEN
                                EXIT
                            ELSE
                                Ch := path [i];
                                IF (Ch = ".") OR (Ch = ":") OR (Ch = "&") OR (Ch = "$") OR (Ch =
                                    "@")
                                    OR (Ch = "^") THEN
                                    EXIT
                                END;
                                INC (i)
                            END
                        END;
                        IF (i = length) OR (Ch = ".") THEN
                            kind := 1
                        ELSE
                            RETURN
                        END;
                        node := NewNode (kind, path);
                        IF node = NIL THEN
                            RETURN
                        END;
                        AddInOrder (nodes, node, HasMoreParts)
                    END;
                    result := SystemAllocateWithTag (template, 36, tag);
                    IF result < 0 THEN
                        isFull := TRUE;
                        RETURN
                    END;
                    CopyCC (extension, template^.Ext);
                    CopyCC (leaf, template^.Pattern);
                    template^.Length := LengthC (leaf);
                    template^.Wanted := TRUE;
                    AddInOrder (node^.Templates, template, IsMoreSpecial);
                    IF withoutExtensions THEN
                        template^.Wanted := FALSE
                    ELSIF hasFilter THEN
                        IF CompareCC (extension, filterExt, IgnoreCase) = EQ THEN
                            filterNode := node
                        ELSE
                            template^.Wanted := FALSE
                        END
                    END
                END
            END
    END AddMapping;

    (* Acorn: 055D2 *)
    PROCEDURE IsInside (node, outer : NodePtr) : BOOLEAN;
    VAR
            i : CARDINAL;
    BEGIN
            IF outer^.PathLength = 0 THEN
                RETURN node^.Kind = 1
            ELSE
                i := 0;
                WHILE (outer^.Path [i] = node^.Path [i]) AND (i < outer^.PathLength) DO
                    INC (i)
                END;
                RETURN (i = outer^.PathLength) AND (node^.Path [i] = ".")
            END
    END IsInside;

BEGIN
    IF Kind (name) # 2 THEN
        RETURN FileErrorAbout (DirectoryNotFound, name)
    END;
    length := LengthC (name);
    IF name [length - 1] = "-" THEN (* its extension is empty *)
        name [length - 1] := 0C
    END;
    result := GetFullName (device, length, path, length, name, logical);
    IF result < 0 THEN
        RETURN result
    END;
    hasFilter := FALSE;
    filterExt [0] := 0C;
    length := LengthC (filter);
    IF length # 0 THEN
        place := length;
        LOOP
            DEC (place);
            Ch := filter [place];
            IF Ch = "-" THEN
                IF place = length - 1 THEN
                ELSIF INTEGER (length) - INTEGER (place) > 5 THEN
                ELSE
                    ExtractCC (filter, place, length, filterExt);
                    hasFilter := TRUE
                END;
                EXIT
            ELSIF (Ch = "?") OR (Ch = "*") OR (Ch = ".") THEN
                EXIT
            ELSIF place = 0 THEN
                EXIT
            END
        END
    END;
    ConcatCC (device, Colon, device);
    result := FullDeviceType (capabilities, device);
    tag := 0;
    IF PanosNames AND (AllLikeDFS OR EqualIgnoringCase (device, "DFS:")) THEN
        variables := NIL;
        deviceVariables := NIL;
        isFull := FALSE;
        IF capabilities.Reserved1 # 0 THEN
            ConcatCC ("FILE$", device, pattern);
            ConcatCC (pattern, "-*", pattern);
            i := 0;
            noRoom := NoRoomForResult (EnvFacility);
            LOOP
                result2 := GetGlobalStringName (variableName, length, i);
                IF result2 < 0 THEN
                    IF result2 = noRoom THEN
                    ELSE
                        EXIT
                    END
                ELSE
                    IF (Match (matched, "FILE$-*", variableName) >= 0) AND matched THEN
                        AddVariable (variables, variableName)
                    ELSIF (Match (matched, pattern, variableName) >= 0) AND matched THEN
                        AddVariable (deviceVariables, variableName)
                    END
                END;
                INC (i)
            END
        END;
        result2 := GetNewSystemTag ();
        IF result2 < 0 THEN
            RETURN result2
        END;
        tag := CARDINAL (result2);
        nodes := NIL;
        ownNode := NewNode (0, "");
        IF ownNode # NIL THEN
            Add (nodes, ownNode)
        END;
        filterNode := ownNode;
        variable := deviceVariables;
        WHILE variable # NIL DO
            AddMapping (variable^.Name, variable^.Ext);
            variable := variable^.Next
        END;
        variable := variables;
        WHILE variable # NIL DO
            other := deviceVariables;
            WHILE (other # NIL) AND (CompareCC (variable^.Ext, other^.Ext, IgnoreCase) # EQ) DO
                other := other^.Next
            END;
            IF other = NIL THEN
                AddMapping (variable^.Name, variable^.Ext)
            END;
            variable := variable^.Next
        END;
        DisposeVariables (variables);
        DisposeVariables (deviceVariables);
        IF isFull THEN
            result2 := ReturnSystemTag (tag);
            RETURN FileError (ORD (NotEnoughWorkSpace))
        END;
        tree := NIL;
        WHILE nodes # NIL DO
            node := nodes;
            Remove (nodes, node);
            parent := tree;
            WHILE (parent # NIL) AND NOT IsInside (node, parent) DO
                parent := parent^.Next
            END;
            IF parent = NIL THEN
                Add (tree, node)
            ELSE
                LOOP
                    child := parent^.Children;
                    WHILE (child # NIL) AND NOT IsInside (node, child) DO
                        child := child^.Next
                    END;
                    IF child = NIL THEN
                        Add (parent^.Children, node);
                        start := parent^.PathLength;
                        IF node^.Path [start] = "." THEN
                            INC (start)
                        END;
                        end := start;
                        REPEAT
                            INC (end)
                        UNTIL (end = node^.PathLength) OR (node^.Path [end] = ".");
                        ExtractCC (node^.Path, start, end, node^.Leaf);
                        EXIT
                    ELSE
                        parent := child
                    END
                END
            END
        END
    END;
    ALLOCATE (handle, 16);
    IF handle = NIL THEN
        result2 := ReturnSystemTag (tag);
        RETURN FileError (ORD (NotEnoughWorkSpace))
    END;
    handle^.Magic := OpenDirectory;
    handle^.ReadInfo := readInfo;
    handle^.Count := 0;
    files := NIL;
    IF NOT PanosNames OR NOT AllLikeDFS AND NOT EqualIgnoringCase (device, "DFS:") THEN
        ALLOCATE (search, 168);
        IF search = NIL THEN
            DEALLOCATE (handle, 16);
            RETURN FileError (ORD (NotEnoughWorkSpace))
        END;
        CopyCC (name, search^.Path);
        search^.Handle := handle;
        search^.WithInfo := readInfo;
        search^.WithoutExtensions := withoutExtensions;
        search^.Files := files;
        CopyCC (filterExt, search^.Wanted);
        IF PanosNames AND (capabilities.Reserved1 # 0) THEN
            IF hasFilter THEN
                search^.Wanted [0] := "_";
                Join (name, search^.Wanted, extensionPath);
                result := VisitPhysical (extensionPath, VisitExtension, WORD (search));
                IF EscapeSeen THEN
                ELSIF (result < 0) AND (Kind (extensionPath) = 0) THEN
                    result := 0
                END
            ELSE
                result := VisitPhysical (name, VisitDirectory, WORD (search))
            END
        ELSE
            result := VisitPhysical (name, VisitPlain, WORD (search))
        END;
        files := search^.Files;
        DEALLOCATE (search, 168)
    ELSE
        ALLOCATE (dfsSearch, 148);
        IF dfsSearch = NIL THEN
            DEALLOCATE (handle, 16);
            result2 := ReturnSystemTag (tag);
            RETURN FileError (ORD (NotEnoughWorkSpace))
        END;
        dfsSearch^.Handle := handle;
        CopyCC (name, dfsSearch^.Path);
        dfsSearch^.WithInfo := readInfo;
        dfsSearch^.Files := files;
        IF withoutExtensions THEN
            result := SearchDFS (dfsSearch, ownNode, FALSE)
        ELSIF hasFilter THEN
            result := SearchDFS (dfsSearch, filterNode, FALSE)
        ELSE
            node := tree;
            REPEAT
                result := SearchDFS (dfsSearch, node, TRUE);
                node := node^.Next
            UNTIL (result < 0) OR (node = NIL)
        END;
        files := dfsSearch^.Files;
        DEALLOCATE (dfsSearch, 148);
        result2 := ReturnSystemTag (tag)
    END;
    IF (result >= 0) AND (handle^.Count # 0) THEN
        ALLOCATE (handle^.Files, 4 * handle^.Count);
        IF handle^.Files = NIL THEN
            result := FileError (ORD (NotEnoughWorkSpace))
        END
    END;
    IF result < 0 THEN
        link := files;
        WHILE link # NIL DO
            Remove (files, link);
            Dispose (link^.File^.Name);
            CASE readInfo OF
                TRUE :
                    DEALLOCATE (link^.File, 32)
            |   FALSE :
                    DEALLOCATE (link^.File, 4)
            END;
            next := link^.Next;
            DEALLOCATE (link, 8);
            link := next
        END;
        DEALLOCATE (handle, 16);
        RETURN result
    END;
    WITH handle^ DO
        IF Count # 0 THEN
            link := files;
            FOR i := 1 TO Count DO
                Files^ [i] := link^.File;
                next := link;
                link := link^.Next;
                DEALLOCATE (next, 8)
            END;
            Sort (Files^, Count, IsBefore)
        END
    END;
    RETURN handle^.Count
END ReadDirectory;

(* Reads a directory. The extension is what follows the '-', or empty for all files.
   Acorn: 05C77 *)
PROCEDURE InitDirRead(VAR handle   : DirHandle;
                        dirName    : ARRAY OF CHAR;
                        readInfo   : BOOLEAN;
                        targetIsDir: BOOLEAN;
                        target     : ARRAY OF CHAR  ): INTEGER;
VAR
    result : INTEGER;
    type : DevicePart;
    path : FullName;
    device : DevicePtr;
    isStream : BOOLEAN;
BEGIN
    result := SplitName (dirName, device, type, path, FALSE, isStream, TRUE, TRUE);
    IF result >= 0 THEN
        ConcatCC (Colon, path, path);
        ConcatCC (type, path, path);
        result := ReadDirectory (handle, path, readInfo, targetIsDir, target, TRUE)
    END;
    RETURN result
END InitDirRead;

(* Visits the files of the directory itself. When it finds a directory for an extension, looks in
   that too. Acorn: 05D09 *)
PROCEDURE VisitDirectory (name : ARRAY OF CHAR; VAR info : InfoRec; argument : WORD) : INTEGER;
VAR
    search : SearchPtr;
    path : FullName;
    unused : CARDINAL;
BEGIN
    search := SearchPtr (argument);
    IF name [0] = "_" THEN
        IF search^.WithoutExtensions THEN
            RETURN 0
        END;
        CopyCC (name, search^.Wanted);
        Join (search^.Path, search^.Wanted, path);
        RETURN VisitPhysical (path, VisitExtension, WORD (search))
    END;
    RETURN AddFile (name, info, search^.WithInfo, search^.Files, search^.Handle)
END VisitDirectory;

(* Visits the files of a device that keeps names as they are. Those without the extension that is
   wanted are passed over.

   FIXED (#30): capitals don't matter here, as nowhere else in names. "*-txt" didn't find
   "README-TXT".
   Acorn: 05D82 *)
PROCEDURE VisitPlain (name : ARRAY OF CHAR; VAR info : InfoRec; argument : WORD) : INTEGER;
VAR
    j : INTEGER;
    length : CARDINAL;
    i : CARDINAL;
    search : SearchPtr;
BEGIN
    search := SearchPtr (argument);
    IF search^.Wanted [0] # 0C THEN
        i := LengthC (name);
        length := LengthC (search^.Wanted);
        IF length >= i THEN
            RETURN 0
        END;
        FOR j := length TO 1 BY -1 DO
            IF CapitalCh (name [i - 1]) # CapitalCh (search^.Wanted [j - 1]) THEN
                RETURN 0
            ELSE
                DEC (i)
            END
        END
    END;
    RETURN AddFile (name, info, search^.WithInfo, search^.Files, search^.Handle)
END VisitPlain;

(* Visits the files of a directory for an extension, such as "_mod". Acorn: 05DF0 *)
PROCEDURE VisitExtension (name : ARRAY OF CHAR; VAR info : InfoRec; argument : WORD) : INTEGER;
VAR
    i : CARDINAL;
    search : SearchPtr;
    unused : CARDINAL;
    leaf : LeafName;
BEGIN
    search := SearchPtr (argument);
    i := 0;
    WHILE (i <= HIGH (name)) AND (name [i] # 0C) DO
        INC (i)
    END;
    ConcatCC (name, search^.Wanted, leaf);
    leaf [i] := "-";
    RETURN AddFile (leaf, info, search^.WithInfo, search^.Files, search^.Handle)
END VisitExtension;

(* Adds a file to the list. FIXED (#28): it is an error if there isn't room for it. It was written
   at the start of memory. Acorn: 05E51 *)
PROCEDURE AddFile (name : ARRAY OF CHAR; VAR info : InfoRec; withInfo : BOOLEAN; VAR files :
    LinkPtr;
                   VAR handle : DirHandle) : INTEGER;
VAR
    link : LinkPtr;
    unused : CARDINAL;
BEGIN
    ALLOCATE (link, 8);
    IF link = NIL THEN
        RETURN FileError (ORD (NotEnoughWorkSpace))
    END;
    CASE withInfo OF
        TRUE :
            ALLOCATE (link^.File, 32)
    |   FALSE :
            ALLOCATE (link^.File, 4)
    END;
    IF link^.File = NIL THEN
        DEALLOCATE (link, 8);
        RETURN FileError (ORD (NotEnoughWorkSpace))
    END;
    WITH link^.File^ DO
        Name := CopyCS (name);
        IF Name = NIL THEN
            DEALLOCATE (link^.File, 32); (* the size isn't used *)
            DEALLOCATE (link, 8);
            RETURN FileError (ORD (NotEnoughWorkSpace))
        END;
        IF withInfo THEN
            Params := info.params;
            Stamp := info.stamp;
            Kind := ORD (info.dir) + 1
        END
    END;
    Add (files, link);
    INC (handle^.Count);
    RETURN 0
END AddFile;

(* Acorn: 05F1B *)
PROCEDURE HasMoreParts (first, second : ADDRESS) : BOOLEAN;
VAR
    a : NodePtr;
    b : NodePtr;

    (* Acorn: 05EC4 *)
    PROCEDURE PartsIn (name : ARRAY OF CHAR) : CARDINAL;
    VAR
            i : CARDINAL;
            count : CARDINAL;
            length : CARDINAL;
            hasColon : BOOLEAN;
    BEGIN
            length := LengthC (name);
            IF length = 0 THEN
                RETURN 0
            END;
                hasColon := FALSE;
                count := 1;
                FOR i := 0 TO length - 1 DO
                    IF (name [i] = ":") AND (i # 0) THEN
                        hasColon := TRUE
                    END;
                    IF name [i] = "." THEN
                        INC (count)
                    END
                END;
                IF hasColon THEN
                    INC (count)
                END;
                RETURN count
    END PartsIn;

BEGIN
    a := NodePtr (first);
    b := NodePtr (second);
    RETURN PartsIn (a^.Path) < PartsIn (b^.Path)
END HasMoreParts;

(* Acorn: 05F52 *)
PROCEDURE IsMoreSpecial (first, second : ADDRESS) : BOOLEAN;
VAR
    a : TemplatePtr;
    b : TemplatePtr;
BEGIN
    a := TemplatePtr (first);
    b := TemplatePtr (second);
    RETURN (a^.Length > b^.Length) OR (a^.Length = b^.Length) AND (CompareCC (a^.Ext, b^.Ext,
        IgnoreCase) = LT)
END IsMoreSpecial;

(* Is the name of one file before that of another? Capitals don't matter. Acorn: 05F85 *)
PROCEDURE IsBefore (first, second : WORD) : BOOLEAN;
VAR
    a : FoundPtr;
    b : FoundPtr;
BEGIN
    a := FoundPtr (first);
    b := FoundPtr (second);
    RETURN CompareSS (a^.Name, b^.Name, IgnoreCase) = LT
END IsBefore;

(* From here to the end of the module, Acorn's compiler no longer remembered which values were in R0
   to R3, and ours does. So some of these procedures have other scratch registers. A small change
   to another procedure can set that off, but it isn't known what did it here. *)

(* Gets a file by its number, which starts at 1. Information is given only if InitDirRead
   was asked for it. Acorn: 05FA8 *)
PROCEDURE GetDirEntry(  VAR filename: ARRAY OF CHAR;
                        VAR nameLength: CARDINAL;
                        VAR infoRec     : InfoRec;
                        index    : CARDINAL;
                        handle   : DirHandle): INTEGER;
VAR
    length : CARDINAL;
BEGIN
    IF (handle = NIL) OR (handle^.Magic # OpenDirectory) THEN
        RETURN FileError (5)
    END;
    IF (index = 0) OR (index > handle^.Count) THEN
        RETURN FileError (7)
    END;
    WITH handle^.Files^ [index]^ DO
        length := LengthS (Name);
        IF length > (HIGH (filename) + 1) THEN
            RETURN NoRoomForResult (FileFacility)
        END;
        CopySC (Name, filename);
        nameLength := length;
        IF handle^.ReadInfo THEN
            infoRec.dir := Kind = 2;
            infoRec.params := Params;
            infoRec.stamp := Stamp
        END;
        RETURN 0
    END
END GetDirEntry;

(* Gives back a directory that was read. Acorn: 06033 *)
PROCEDURE EndDirRead(handle: DirHandle): INTEGER;
VAR
    i : CARDINAL;
    size : CARDINAL;
BEGIN
    IF (handle = NIL) OR (handle^.Magic # 1234567H) THEN
        RETURN FileError (5)
    END;
    WITH handle^ DO
        Magic := ClosedDirectory;
        FOR i := 1 TO handle^.Count DO
            Dispose (Files^ [i]^.Name);
            CASE handle^.ReadInfo OF
                TRUE :
                    DEALLOCATE (Files^ [i], 32)
            |   FALSE :
                    DEALLOCATE (Files^ [i], 4)
            END
        END;
        size := 4 * Count;
        IF size # 0 THEN
            DEALLOCATE (Files, size)
        END
    END;
    DEALLOCATE (handle, 16);
    RETURN 0
END EndDirRead;

(* Acorn: 06597 *)
PROCEDURE ExpandPattern (name : ARRAY OF CHAR; visitor : InfoProc; argument : WORD;
                         withoutExtensions, ofUser : BOOLEAN) : INTEGER;
VAR
    found : BOOLEAN;
    result : INTEGER;
    pattern : PathName;
    directory : FullName;
    device : PatternDevice;

    (* Visits the files of a directory that match a pattern, and those of the directories inside
       it. Acorn: 06243 *)
    PROCEDURE Search (directory : FullName; depth : AnyDepth; pattern : PathName; visitor :
        InfoProc;
                      argument : WORD; ofUser, logical : BOOLEAN) : INTEGER;
    VAR
            result : INTEGER;
            ended : INTEGER;
            more : BOOLEAN;
            matched : BOOLEAN;
            handle : DirHandle;
            count : INTEGER;
            place : CARDINAL;
            patternLength : CARDINAL;
            length : CARDINAL;
            info : InfoRec;
            leaf : ARRAY [0..14] OF CHAR;
            part : ARRAY [0..133] OF CHAR;
            rest : PathName;
            path : FullName;

        (* Moves the parts at the start of a pattern that aren't wild to the end of the directory.
           Returns true if that was all of it. Then "directory" is the name of a file.
           Acorn: 060CC *)
        PROCEDURE TakePlainParts (VAR directory : FullName; VAR depth : AnyDepth;
                                  VAR pattern : PathName) : BOOLEAN;
        VAR
                    i : CARDINAL;
                    length : CARDINAL;
                    dot : CARDINAL;
                    part : FullName;
        BEGIN
                    IF depth # ThisDirectory THEN
                        RETURN FALSE
                    END;
                    length := LengthC (pattern);
                    dot := 0;
                    i := 0;
                    LOOP
                        IF i = length THEN
                            Join (directory, pattern, directory);
                            RETURN TRUE
                        END;
                        IF pattern [i] = "." THEN
                            IF (length > i + 2) AND (pattern [i + 1] = ".") AND (pattern [i + 2] =
                                ".")
                                THEN
                                IF i # 0 THEN
                                    ExtractCC (pattern, 0, i, part);
                                    Join (directory, part, directory)
                                END;
                                IF length > i + 3 THEN
                                    ExtractCC (pattern, i + 3, length, pattern);
                                    depth := AnyDirectory
                                ELSE
                                    depth := Everything
                                END;
                                RETURN FALSE
                            END;
                            dot := i
                        ELSIF (pattern [i] = "?") OR (pattern [i] = "*") THEN
                            IF dot # 0 THEN
                                ExtractCC (pattern, 0, dot, part);
                                Join (directory, part, directory);
                                ExtractCC (pattern, dot + 1, length, pattern)
                            END;
                            RETURN FALSE
                        END;
                        INC (i)
                    END
        END TakePlainParts;

        (* Acorn: 06213 *)
        PROCEDURE CallVisitor (VAR name : FullName; visitor : InfoProc; VAR info : InfoRec;
            argument : WORD;
                               ofUser : BOOLEAN) : INTEGER;
        BEGIN
                    IF ofUser THEN
                        RETURN CallFoundProc (visitor, name, info, argument)
                    END;
                    RETURN visitor (name, info, argument)
        END CallVisitor;

    BEGIN
            IF TakePlainParts (directory, depth, pattern) THEN
                result := Information (info.params, info.stamp, directory, logical);
                IF result >= 0 THEN
                    info.dir := result = 2
                ELSE
                    RETURN 0
                END;
                INC (found);
                RETURN CallVisitor (directory, visitor, info, argument, ofUser)
            END;
            IF Kind (directory) # 2 THEN
                RETURN 0
            END;
            IF depth = Everything THEN
                more := FALSE;
                part := ""
            ELSE
                place := 0;
                patternLength := LengthC (pattern);
                IF FindC (pattern, ".", place) THEN
                    ExtractCC (pattern, 0, place, part);
                    IF (patternLength > place + 2) AND (pattern [place + 1] = ".") AND (pattern [place + 2] = ".")
                        THEN
                        IF patternLength = place + 3 THEN
                            more := FALSE
                        ELSE
                            more := TRUE
                        END
                    ELSE
                        INC (place);
                        more := TRUE
                    END;
                    ExtractCC (pattern, place, patternLength, rest)
                ELSE
                    CopyCC (pattern, part);
                    more := FALSE
                END
            END;
            IF NOT more THEN
                result := ReadDirectory (handle, directory, TRUE, withoutExtensions, part, logical);
                IF result < 0 THEN
                    RETURN result
                END;
                count := result;
                place := 0;
                WHILE (result >= 0) AND (place < CARDINAL (count)) DO
                    INC (place);
                    result := GetDirEntry (leaf, length, info, place, handle);
                    IF result < 0 THEN
                    ELSIF (depth = Everything) AND (part [0] = 0C) OR (Match (matched, part,
                        leaf) >=
                        0) AND matched THEN
                        INC (found);
                        Join (directory, leaf, path);
                        result := CallVisitor (path, visitor, info, argument, ofUser)
                    END
                END;
                ended := EndDirRead (handle);
                IF result < 0 THEN
                    RETURN result
                END;
                IF ended < 0 THEN
                    RETURN ended
                END
            END;
            IF more OR (depth # ThisDirectory) THEN
                result := ReadDirectory (handle, directory, TRUE, TRUE, "", logical);
                IF result < 0 THEN
                    RETURN result
                END;
                count := result;
                place := 0;
                result := 0;
                WHILE (result >= 0) AND (place < CARDINAL (count)) DO
                    INC (place);
                    result := GetDirEntry (leaf, length, info, place, handle);
                    IF (result < 0) OR NOT info.dir THEN
                    ELSE
                        Join (directory, leaf, path);
                        IF more THEN
                            IF (Match (matched, part, leaf) >= 0) AND matched THEN
                                result := Search (path, ThisDirectory, rest, visitor, argument,
                                    ofUser, FALSE)
                            END
                        END;
                        IF result < 0 THEN
                        ELSIF depth # ThisDirectory THEN
                            result := Search (path, depth, pattern, visitor, argument, ofUser,
                                FALSE)
                        END
                    END
                END;
                ended := EndDirRead (handle);
                IF result < 0 THEN
                    RETURN result
                END;
                IF ended < 0 THEN
                    RETURN ended
                END
            END;
            RETURN 0
    END Search;

BEGIN
    result := SplitPattern (name, device, pattern);
    IF result < 0 THEN
        RETURN result
    END;
    result := CountDots (device, pattern);
    IF result < 0 THEN
        RETURN result
    END;
    CopyCC (device, directory);
    found := FALSE;
    result := Search (directory, ThisDirectory, pattern, visitor, argument, ofUser, TRUE);
    IF result < 0 THEN
        RETURN result
    END;
    RETURN ORD (found)
END ExpandPattern;

(* Acorn: 0661D *)
PROCEDURE CallPlainVisitor (name : ARRAY OF CHAR; VAR info : InfoRec; argument : WORD) : INTEGER;
VAR
    plain : PlainVisitorPtr;
BEGIN
    plain := PlainVisitorPtr (argument);
    RETURN CallPlainProc (plain^.Proc, name, plain^.Arg)
END CallPlainVisitor;

(* Visits every file that matches a pattern. Returns how many there are. Acorn: 06636 *)
PROCEDURE Expand (wildName      : ARRAY OF CHAR;
                  processProc   : ProcessProc;
                  processArg    : WORD;
                  targetIsDir   : BOOLEAN       ): INTEGER;
VAR
    plain : PlainVisitor;
BEGIN
    plain.Proc := processProc;
    plain.Arg := processArg;
    RETURN ExpandPattern (wildName, CallPlainVisitor, WORD (ADR (plain)), targetIsDir, TRUE)
END Expand;

(* Acorn: 06669 *)
PROCEDURE ExpandWithInfo (template : ARRAY OF CHAR; processproc : InfoProc; userarg : WORD;
                          WithoutExtensions : BOOLEAN) : INTEGER;
BEGIN
    RETURN ExpandPattern (template, processproc, userarg, WithoutExtensions, TRUE)
END ExpandWithInfo;

(* Acorn: 06684 *)
PROCEDURE ExpandForPanos (name : ARRAY OF CHAR; visitor : InfoProc; argument : WORD;
                          withoutExtensions : BOOLEAN) : INTEGER;
BEGIN
    RETURN ExpandPattern (name, visitor, argument, withoutExtensions, FALSE)
END ExpandForPanos;

(* Acorn: 0669F *)
PROCEDURE SplitPath (path : ARRAY OF CHAR; VAR directory, leaf : ARRAY OF CHAR);
VAR
    i : CARDINAL;
    length : CARDINAL;
BEGIN
    length := LengthC (path);
    i := length - 1;
    LOOP
        IF i = 0 THEN
            CopyCC ("", directory);
            CopyCC (path, leaf);
            EXIT
        END;
        IF path [i] = "." THEN
            ExtractCC (path, 0, i, directory);
            ExtractCC (path, i + 1, length, leaf);
            EXIT
        END;
        IF path [i] = ":" THEN
            IF path [i - 1] = ":" THEN
                DEC (i)
            END;
            ExtractCC (path, 0, i + 1, directory);
            ExtractCC (path, i + 1, length, leaf);
            EXIT
        END;
        DEC (i)
    END
END SplitPath;

(* Puts a name after a directory, with a dot between them if there should be one. The result can go
   in the place of either. Acorn: 06758 *)
PROCEDURE Join (a, b : ARRAY OF CHAR; VAR to : ARRAY OF CHAR);
VAR
    length : CARDINAL;
BEGIN
    CopyCC (a, to);
    length := LengthC (a);
    IF (length # 0) AND (a [length - 1] # ":") AND NOT EqualCC ("", b) THEN
        ConcatCC (to, Dot, to)
    END;
    ConcatCC (to, b, to)
END Join;

(* Divides a pattern into its device, with a colon, and the rest. If there is no device, that part
   is empty. Acorn: 067C5 *)
PROCEDURE SplitPattern (name : ARRAY OF CHAR; VAR device : PatternDevice;
                        VAR pattern : PathName) : INTEGER;
VAR
    result : INTEGER;
    driver : DevicePtr;
    isStream : BOOLEAN;
BEGIN
    result := SplitName (name, driver, device, pattern, FALSE, isStream, FALSE, FALSE);
    IF result >= 0 THEN
        IF isStream THEN
            ConcatCC (device, Colon, device)
        ELSE
            device [0] := 0C
        END
    END;
    RETURN result
END SplitPattern;

(* Counts the "..."s in a pattern. There can be at most one, and two dots alone are wrong.
   Acorn: 0681A *)
PROCEDURE CountDots (VAR device : PatternDevice; VAR pattern : PathName) : INTEGER;
VAR
    i : CARDINAL;
    length : CARDINAL;
    count : INTEGER;
    whole : FullName;
BEGIN
    count := 0;
    length := LengthC (pattern);
    i := 0;
    WHILE length >= i + 2 DO
        IF (pattern [i + 0] = ".") AND (pattern [i + 1] = ".") THEN
            IF (length = i + 2) OR (pattern [i + 2] # ".") THEN
                ConcatCC (device, pattern, whole);
                RETURN FileErrorAbout (NullPathComponent, whole)
            END;
            INC (count);
            IF count > 1 THEN
                ConcatCC (device, pattern, whole);
                RETURN FileErrorAbout (TooManyWildPaths, whole)
            END;
            INC (i, 3)
        END;
        REPEAT
            INC (i)
        UNTIL (i >= length) OR (pattern [i] = ".")
    END;
    RETURN count
END CountDots;

(* Makes a new name from one that matches the old pattern. If one pattern has "...", so must the
   other. The name is the whole one, as Expand gives it. Acorn: 06AE9 *)
PROCEDURE FileReplace (VAR Result : ARRAY OF CHAR; VAR ResultLength : CARDINAL; Old : ARRAY OF
    CHAR;
                       Name : ARRAY OF CHAR; New : ARRAY OF CHAR) : INTEGER;
VAR
    oldParts : CARDINAL;
    nameParts : CARDINAL;
    before : CARDINAL;
    result : INTEGER;
    oldDots : INTEGER;
    newDots : INTEGER;
    after : CARDINAL;
    oldDevice : PatternDevice;
    nameDevice : PatternDevice;
    newDevice : PatternDevice;
    oldPath : PathName;
    namePath : PathName;
    newPath : PathName;
    middle : PathName;
    oldWhole : FullName;
    newWhole : FullName;
    nameWhole : FullName;

    (* How many parts are there in a name, up to a length? Dots divide them. Acorn: 068E0 *)
    PROCEDURE CountParts (VAR path : PathName) : CARDINAL;
    VAR
            i : CARDINAL;
            length : CARDINAL;
            count : CARDINAL;
    BEGIN
            length := LengthC (path);
            count := 0;
            i := 0;
            WHILE i < length DO
                INC (count);
                REPEAT
                    INC (i)
                UNTIL (i = length) OR (path [i] = ".")
            END;
            RETURN count
    END CountParts;

    (* How many parts are there before the "..."? Acorn: 06911 *)
    PROCEDURE PartsBefore (VAR pattern : PathName) : CARDINAL;
    VAR
            i : CARDINAL;
            count : CARDINAL;
    BEGIN
            count := 0;
            i := 0;
            WHILE (pattern [i + 0] # ".") OR (pattern [i + 1] # ".") OR (pattern [i + 2] # ".") DO
                INC (count);
                REPEAT
                    INC (i)
                UNTIL pattern [i] = "."
            END;
            RETURN count
    END PartsBefore;

    (* Acorn: 06958 *)
    PROCEDURE PartsAfter (VAR pattern : PathName) : CARDINAL;
    VAR
            i : CARDINAL;
            count : CARDINAL;
    BEGIN
            count := 0;
            i := LengthC (pattern) - 1;
            WHILE (pattern [i - 0] # ".") OR (pattern [i - 1] # ".") OR (pattern [i
                -
                2] # ".") DO
                INC (count);
                REPEAT
                    DEC (i)
                UNTIL pattern [i] = "."
            END;
            RETURN count
    END PartsAfter;

    (* Takes some parts off both ends of a name, and gives what is left. Acorn: 069A9 *)
    PROCEDURE MiddleOf (VAR name : PathName; before, after : CARDINAL; VAR middle : PathName);
    VAR
            i : CARDINAL;
            j : CARDINAL;
            length : CARDINAL;
            k : CARDINAL;
    BEGIN
            length := LengthC (name);
            i := 0;
            FOR k := 1 TO before DO
                REPEAT
                    INC (i)
                UNTIL (name [i - 1] = ".") OR (i = length)
            END;
            j := length;
            FOR k := 1 TO after DO
                REPEAT
                    DEC (j)
                UNTIL (name [j] = ".") OR (j = 0)
            END;
            ExtractCC (name, i, j, middle)
    END MiddleOf;

    (* Puts parts of a name in the place of "...". Acorn: 06A1A *)
    PROCEDURE ReplaceEllipsis (VAR pattern, middle : PathName; VAR whole : FullName);
    VAR
            rest : FullName;
            i : CARDINAL;
            j : CARDINAL;
            length : CARDINAL;
    BEGIN
            length := LengthC (pattern);
            i := 0;
            WHILE (pattern [i + 0] # ".") OR (pattern [i + 1] # ".") OR (pattern [i + 2] # ".") DO
                INC (i)
            END;
            j := length;
            WHILE (pattern [j - 1] # ".") OR (pattern [j - 2] # ".") OR (pattern [j - 3] # ".") DO
                DEC (j)
            END;
            ExtractCC (pattern, 0, i, whole);
            Join (whole, middle, whole);
            ExtractCC (pattern, j, length, rest);
            Join (whole, rest, whole)
    END ReplaceEllipsis;

BEGIN
    result := SplitPattern (Old, oldDevice, oldPath);
    IF result < 0 THEN
        RETURN result
    END;
    result := SplitPattern (New, newDevice, newPath);
    IF result < 0 THEN
        RETURN result
    END;
    result := SplitPattern (Name, nameDevice, namePath);
    IF result < 0 THEN
        RETURN result
    END;
    oldDots := CountDots (oldDevice, oldPath);
    IF oldDots < 0 THEN
        RETURN oldDots
    END;
    newDots := CountDots (newDevice, newPath);
    IF newDots < 0 THEN
        RETURN newDots
    END;
    IF oldDots # newDots THEN
        RETURN FileError (16)
    END;
    IF oldDots = 1 THEN
        before := PartsBefore (oldPath);
        after := PartsAfter (oldPath);
        IF CountParts (namePath) < before + after THEN
            RETURN FileError (17)
        END;
        MiddleOf (namePath, before, after, middle);
        ReplaceEllipsis (oldPath, middle, oldWhole);
        ReplaceEllipsis (newPath, middle, newWhole);
        ConcatCC (oldDevice, oldWhole, oldWhole);
        ConcatCC (newDevice, newWhole, newWhole);
        ConcatCC (nameDevice, namePath, nameWhole);
        result := Replace (Result, ResultLength, oldWhole, Name, newWhole)
    ELSE
        oldParts := CountParts (oldPath);
        nameParts := CountParts (namePath);
        IF oldParts # nameParts THEN
            RETURN FileError (17)
        END;
        ConcatCC (oldDevice, oldPath, oldWhole);
        ConcatCC (newDevice, newPath, newWhole);
        ConcatCC (nameDevice, namePath, nameWhole);
        result := Replace (Result, ResultLength, oldWhole, nameWhole, newWhole)
    END;
    RETURN result
END FileReplace;

(* Is this a name with '*', '?' or "..." in it? FIXED (#31): with a count of 0 it isn't.
   There is no last character then, and this went on until it found a zero byte. Acorn: 06D21 *)
PROCEDURE IsWild(filename: ARRAY OF CHAR): BOOLEAN;
VAR
    i : CARDINAL;
    ch : CHAR;
BEGIN
    IF HIGH (filename) = MAXCARD THEN (* it has no characters *)
        RETURN FALSE
    END;
    i := 0;
    WHILE i <= HIGH (filename) DO
        ch := filename [i];
        IF ch = 0C THEN
            RETURN FALSE
        END;
        IF (ch = "*") OR (ch = "?") THEN
            RETURN TRUE
        ELSE
            IF (ch = ".") AND (i + 2 <= HIGH (filename)) AND (filename [i + 1] = ".") AND
                (filename [i + 2] = ".") THEN
                RETURN TRUE
            END;
            INC (i)
        END
    END;
    RETURN FALSE
END IsWild;

BEGIN
    Initialise (NameChars, FALSE);
    FOR Ch := "A" TO "Z" DO
        Incl (NameChars, Ch);
        Incl (NameChars, ORD (Ch) - ORD ("A") + ORD ("a"))
    END;
    FOR Ch := "0" TO "9" DO
        Incl (NameChars, Ch)
    END;
    Incl (NameChars, 33);
    Incl (NameChars, 47);
    Incl (NameChars, 95);
    AllLikeDFS := FALSE;
    PanosNames := TRUE
END File.
