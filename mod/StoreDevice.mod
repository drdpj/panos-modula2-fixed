IMPLEMENTATION MODULE StoreDevice;

(* The device store:, which keeps files in memory.
   This is module 48 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, TKCALL, WORD;
FROM Blocks IMPORT CopyBytes;
FROM Error IMPORT FileFacilityErrors, IOFacilityErrors;
FROM File IMPORT FileError, FileErrorAbout;
FROM FileStream IMPORT ComparePaths, PathRelation, RemoveCarets;
FROM IO IMPORT CapabilitiesPtr, DataPointer, DevInterfaceP, DeviceOperation, DirEntryPtr,
    OpenType, OperationBits, OperationBitsSet, StreamBlockPtr, StreamOperation, StreamStatus,
    StreamStatusBits;
FROM IOSupport IMPORT IOError;
FROM Separators IMPORT Colon, Dollar, Dot;
FROM Store IMPORT SystemAllocate, SystemDeallocate, SystemDeallocateTop;
FROM Strings IMPORT ConcatCC, CopyCC, CopySC, ExtractCC, FindC, FindS, LengthC;
FROM SystemTypes IMPORT String;
FROM TimeAndDate IMPORT BinaryTime, TimeStamp;
FROM Utils IMPORT EqualIgnoringCase;

CONST
    Used = 52434C53H; (* the magic number of a directory *)
    Unused = 35C43425H;
    MostOpen = 10;
    PerSection = 10;

TYPE
    PathName = ARRAY [0..123] OF CHAR;
    OperationSet = SET OF DeviceOperation;
    FileName = ARRAY [0..15] OF CHAR;
    ByteBlock = RECORD (* for OSWORD *)
        Address : ADDRESS;
        Byte : CHAR;
    END;

    (* A piece of a file. What is in the piece comes after this. *)
    ExtentPtr = POINTER TO Extent;
    Extent = RECORD
        Data : String;
        High : CARDINAL; (* the offset of its last byte *)
        NotUsed : CARDINAL;
        Next : ExtentPtr;
    END;

    FilePtr = POINTER TO FileRecord;
    FileRecord = RECORD
        Magic : CARDINAL; (* only a directory has it *)
        Name : FileName;
        Next : FilePtr; (* in the same directory. The last is followed by the root *)
        Contents : FilePtr; (* of a directory: its first file, or the root if it is empty *)
        Stamp : TimeStamp;
        LoadAddress : ADDRESS;
        ExecAddress : ADDRESS;
        Attributes : BITSET;
        Length : CARDINAL;
        Extents : ExtentPtr;
    END;

    (* The room for directories *)
    SectionPtr = POINTER TO Section;
    Section = RECORD
        Directories : ARRAY [1..PerSection] OF FileRecord;
        Next : SectionPtr;
    END;

    OpenFile = RECORD
        InUse : BOOLEAN;
        Mode : OpenType;
        File : FilePtr;
        Offset : CARDINAL; (* of the next byte *)
        Length : CARDINAL;
    END;

VAR
    Sections : SectionPtr;
    Root : FilePtr;
    I : CARDINAL;
    Current : FilePtr; (* the current directory *)
    OpenFiles : ARRAY [1..MostOpen] OF OpenFile;
    CurrentPath : PathName;
    LastPath : PathName; (* what the driver was last asked about *)

(* Allocates store, or sets the address to NIL. Acorn: 14FA4 *)
PROCEDURE New (VAR address : ADDRESS; size : CARDINAL);
VAR
    result : INTEGER;
BEGIN
    result := SystemAllocate (address, size);
    IF result < 0 THEN
        address := NIL
    END
END New;

(* Finds a free record for a directory, or NIL. It stays free until its magic number is set.
   Acorn: 14FBF *)
PROCEDURE FindFree (VAR directory : FilePtr);
VAR
    section : SectionPtr;
    i : CARDINAL;
    before : SectionPtr;
BEGIN
    i := 0;
    section := Sections;
    before := section;
    WHILE (section # NIL) AND (i = 0) DO
        INC (i);
        WHILE (i <= 10) AND (section^.Directories [i].Magic = 52434C53H) DO
            INC (i)
        END;
        IF i > 10 THEN
            before := section;
            section := section^.Next;
            i := 0
        END
    END;
    IF section = NIL THEN
        New (section, 564);
        IF section = NIL THEN
            directory := NIL;
            RETURN
        END;
        IF before = NIL THEN
            Sections := section
        ELSE
            before^.Next := section
        END;
        section^.Next := NIL;
        FOR i := 1 TO 10 DO
            section^.Directories [i].Magic := 35C43425H
        END;
        i := 1
    END;
    directory := ADR (section^.Directories [i])
END FindFree;

(* Frees the record of a directory. If its section has no others, gives that back. The first
   section always has the root. Acorn: 1508A *)
PROCEDURE FreeDirectory (VAR directory : FilePtr);
VAR
    i : CARDINAL;
    before : SectionPtr;
    section : SectionPtr;
    found : CARDINAL;
    isEmpty : BOOLEAN;
BEGIN
    found := 0;
    section := Sections;
    LOOP
        isEmpty := TRUE;
        FOR i := 1 TO 10 DO
            IF directory = ADR (section^.Directories [i]) THEN
                directory^.Magic := 35C43425H;
                found := i
            ELSIF section^.Directories [i].Magic = 52434C53H THEN
                isEmpty := FALSE
            END
        END;
        IF found = 0 THEN
            before := section;
            section := section^.Next
        ELSE
            IF isEmpty THEN
                before^.Next := section^.Next;
                SystemDeallocate (section)
            END;
            EXIT
        END
    END
END FreeDirectory;

(* Finds a number for a file to be opened with. It is an error if ten files are open. *)
PROCEDURE FindNumber () : INTEGER;
VAR
    number : INTEGER;
BEGIN
    number := 1;
    WHILE (number <= 10) AND OpenFiles [number].InUse DO
        INC (number)
    END;
    IF number > 10 THEN
        RETURN FileError (23)
    END;
    RETURN number
END FindNumber;

(* Opens a file, and returns its number. Acorn: 15102 *)
PROCEDURE Use (file : FilePtr) : INTEGER;
VAR
    number : INTEGER;
BEGIN
    number := FindNumber ();
    IF number >= 0 THEN
        OpenFiles [number].InUse := TRUE;
        OpenFiles [number].File := file;
        OpenFiles [number].Length := file^.Length
    END;
    RETURN number
END Use;

(* Makes an extent for this many bytes, or for as many as there is room for, up to a limit, if the
   size is negative. For no bytes it is NIL.

   FIXED (#129): it is NIL too if there is only room for the 16 bytes at its start. The file kept
   the extent that had been given back, and Panos stopped when the file was deleted. Acorn: 1515C *)
PROCEDURE NewExtent (VAR extent : ExtentPtr; size : INTEGER) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    IF size < 0 THEN
        size := -16400
    ELSE
        INC (size, 16)
    END;
    IF size # 16 THEN
        result := SystemAllocate (extent, size);
        IF result < 0 THEN
            RETURN result
        END;
        IF size < 0 THEN
            size := result
        END;
        IF size <= 16 THEN
            SystemDeallocate (extent);
            extent := NIL;
            RETURN FileError (6)
        ELSE
            WITH extent^ DO
                Data := String (CARDINAL (extent) + 16);
                High := size - 1 - 16;
                NotUsed := 0;
                Next := NIL
            END
        END
    ELSE
        extent := NIL
    END;
    RETURN 0
END NewExtent;

(* Gives back an extent and those after it. Acorn: 151DA *)
PROCEDURE FreeExtents (VAR extent : ExtentPtr);
VAR
    next : ExtentPtr;
BEGIN
    WHILE extent # NIL DO
        next := extent^.Next;
        SystemDeallocate (extent);
        extent := next
    END
END FreeExtents;

(* Checks that a file with this name could be made, and that it could then be opened. *)
PROCEDURE CheckNew (name : ARRAY OF CHAR) : INTEGER;
BEGIN
    IF LengthC (name) > 15 THEN
        RETURN FileErrorAbout (BadFileName, name)
    END;
    RETURN FindNumber ()
END CheckNew;

(* Makes a file with room for "size" bytes, or for as many as an extent has if that is negative.
   Then opens it, and returns its number.

   FIXED (#64): the name's length is checked before there is a file. If the name was too long, the
   store for the file wasn't given back.

   FIXED (#65): so is whether too many files are open. That was an error, but the new file stayed.
   Acorn: 151F9 *)
PROCEDURE Create (directory : FilePtr; name : ARRAY OF CHAR; size : INTEGER) : INTEGER;
VAR
    file : FilePtr;
    result : INTEGER;
    ignored : INTEGER;
    extent : ExtentPtr;
BEGIN
    IF FindIn (directory, name) # 0 THEN
        RETURN FileErrorAbout (FileAlreadyExists, name)
    END;
    result := CheckNew (name);
    IF result < 0 THEN
        RETURN result
    END;
    result := NewExtent (extent, size);
    IF result < 0 THEN
        RETURN result
    END;
    New (file, 56);
    IF file = NIL THEN
        FreeExtents (extent);
        RETURN FileError (6)
    END;
    WITH file^ DO
        CopyCC (name, Name);
        Extents := extent;
        Contents := NIL;
        Next := directory^.Contents;
        directory^.Contents := file;
        Attributes := {0, 1, 3};
        ignored := BinaryTime (Stamp);
        LoadAddress := 0;
        ExecAddress := 0
    END;
    IF result >= 0 THEN
        file^.Length := 0;
        result := Use (file)
    END;
    RETURN result
END Create;

(* Deletes a file, or a directory with nothing in it. FIXED (#66): it is an error if the file is
   open. It was deleted too, and its stream then used store that could belong to something else.
   Acorn: 152AF *)
PROCEDURE Delete (directory : FilePtr; name : ARRAY OF CHAR) : INTEGER;
VAR
    file : FilePtr;
    before : FilePtr;
    kind : CARDINAL;
    result : INTEGER;
    relation : PathRelation;
    difference : CARDINAL;
    ignored : CARDINAL;
BEGIN
    file := directory;
    kind := FindIn (file, name);
    IF kind = 0 THEN
        RETURN FileErrorAbout (FileNotFound, name)
    END;
    result := CheckAttributes (file, {3});
    IF result < 0 THEN
        RETURN result
    END;
    IF IsOpen (file) THEN
        RETURN FileErrorAbout (FileIsOpen, name)
    END;
    IF (file^.Contents # NIL) AND (file^.Contents # Root) THEN
        RETURN FileErrorAbout (DirectoryNotEmpty, name)
    END;
    IF kind = 2 THEN
        ignored := ComparePaths (LastPath, CurrentPath, relation, difference);
        IF relation # Elsewhere THEN
            RETURN FileError (38)
        END
    END;
    IF directory^.Contents = file THEN
        directory^.Contents := file^.Next
    ELSE
        before := directory^.Contents;
        WHILE before^.Next # file DO
            before := before^.Next
        END;
        before^.Next := file^.Next
    END;
    IF kind = 2 THEN
        FreeDirectory (file)
    ELSE
        FreeExtents (file^.Extents);
        SystemDeallocate (file)
    END;
    RETURN 0
END Delete;

(* Makes a directory. It is locked from the start, so it can't be deleted or renamed until its
   attributes are changed. That was listed as a fault (#67), but a new directory is locked by ADFS
   too.

   FIXED (#68): a clock that isn't set doesn't matter, as for a file. It was an error, though the
   directory had been made.
   Acorn: 1536C *)
PROCEDURE CreateDirectory (path : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    ignored : INTEGER;
    directory : FilePtr;
    parent : FilePtr;
BEGIN
    result := FindDirectory (parent, path);
    IF result < 0 THEN
        RETURN result
    END;
    IF FindIn (parent, path) # 0 THEN
        RETURN FileErrorAbout (DirectoryAlreadyExists, path)
    END;
    FindFree (directory);
    IF directory = NIL THEN
        RETURN FileError (6)
    END;
    WITH directory^ DO
        IF LengthC (path) > 15 THEN
            RETURN FileErrorAbout (BadFileName, path)
        ELSE
            Magic := 52434C53H;
            CopyCC (path, Name);
            Extents := NIL;
            Contents := Root;
            Next := parent^.Contents;
            parent^.Contents := directory;
            Attributes := {};
            Length := 0;
            LoadAddress := 0;
            ExecAddress := 0;
            ignored := BinaryTime (Stamp);
            RETURN 0
        END
    END
END CreateDirectory;

(* Finds the directory that a path's last part is in, and changes the path to only that part.
   Acorn: 1542E *)
PROCEDURE FindDirectory (VAR directory : FilePtr; VAR path : ARRAY OF CHAR) : INTEGER;
VAR
    start : CARDINAL;
    dot : CARDINAL;
    kind : CARDINAL;
    part : PathName;
BEGIN
    dot := 0;
    directory := Current;
    LOOP
        start := dot;
        IF FindC (path, ".", dot) THEN
            ExtractCC (path, start, dot, part);
            kind := FindIn (directory, part);
            IF kind # 2 THEN
                ExtractCC (path, 0, dot, part);
                IF kind = 1 THEN
                    RETURN FileErrorAbout (NotADirectory, part)
                END;
                RETURN FileErrorAbout (DirectoryNotFound, part)
            END;
            INC (dot)
        ELSE
            ExtractCC (path, start, dot, path);
            RETURN 0
        END
    END
END FindDirectory;

(* Finds a file in a directory, which is what "file" is at first. Returns 1 for a file, 2 for a
   directory and 0 for neither. The root is in every directory, as it comes after the last file.
   Acorn: 154E0 *)
PROCEDURE FindIn (VAR file : FilePtr; name : ARRAY OF CHAR) : CARDINAL;
VAR
    directory : FilePtr;
BEGIN
    directory := file;
    file := file^.Contents;
    WHILE (file # NIL) AND NOT EqualIgnoringCase (file^.Name, name) DO
        file := file^.Next
    END;
    IF file = NIL THEN
        file := directory;
        RETURN 0
    END;
    IF file^.Contents = NIL THEN
        RETURN 1
    END;
    RETURN 2
END FindIn;

(* Finds a file, and the directory that it is in. Returns what it is, or an error. Acorn: 1552A *)
PROCEDURE Find (VAR directory, file : FilePtr; path : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := FindDirectory (directory, path);
    IF result >= 0 THEN
        file := directory;
        result := FindIn (file, path)
    END;
    RETURN result
END Find;

(* Acorn: 1556F *)
PROCEDURE IsOpen (file : FilePtr) : BOOLEAN;
VAR
    i : CARDINAL;
BEGIN
    FOR i := 1 TO 10 DO
        IF OpenFiles [i].InUse AND (OpenFiles [i].File = file) THEN
            RETURN TRUE
        END
    END;
    RETURN FALSE
END IsOpen;

(* Checks that a file has these attributes. The root is always locked. Acorn: 155BB *)
PROCEDURE CheckAttributes (file : FilePtr; wanted : BITSET) : INTEGER;
VAR
    i : CARDINAL;
    missing : BITSET;
BEGIN
    missing := wanted - file^.Attributes;
    IF 9 IN file^.Attributes THEN
        RETURN FileErrorAbout (FileIsLocked, file^.Name)
    END;
    IF missing = {} THEN
    ELSE
        FOR i := 0 TO 9 DO
            IF i IN missing THEN
                CASE i OF
                    3 :
                        RETURN FileErrorAbout (FileIsLocked, file^.Name)
                |   0 :
                        RETURN FileErrorAbout (FileIsReadProtected, file^.Name)
                |   1 :
                        RETURN FileErrorAbout (FileIsWriteProtected, file^.Name)
                END
            END
        END
    END;
    RETURN 0
END CheckAttributes;

(* Opens a file. For output, the size is as in Create.

   FIXED (#65): if too many files are open, a file that is there already is kept. It was replaced by
   an empty one.

   FIXED (#124): so is one with a name of 16 characters, which only renaming can give it. That can't
   be made again, so there was an error, and the file was gone. Acorn: 1564A *)
PROCEDURE Open (mode : OpenType; size : INTEGER; VAR number : CARDINAL; path : ARRAY OF CHAR) :
    INTEGER;
VAR
    result : INTEGER;
    directory : FilePtr;
    file : FilePtr;
    kind : CARDINAL;
BEGIN
    result := 0;
    IF LengthC (path) = 0 THEN
        RETURN FileError (12)
    END;
    result := FindDirectory (directory, path);
    IF result < 0 THEN
        RETURN result
    END;
    file := directory;
    kind := FindIn (file, path);
    CASE mode OF
        OpenIn :
            IF kind = 0 THEN
                result := FileErrorAbout (FileNotFound, path)
            ELSE
                result := CheckAttributes (file, {0});
                IF result >= 0 THEN
                    result := Use (file)
                END
            END
    |   OpenUpdate :
            IF kind = 0 THEN
                RETURN FileErrorAbout (FileNotFound, path)
            END;
            IF IsOpen (file) THEN
                RETURN FileErrorAbout (FileIsOpen, path)
            END;
            result := CheckAttributes (file, {0, 1});
            IF result >= 0 THEN
                result := Use (file)
            END
    |   OpenOut :
            IF kind # 0 THEN
                result := CheckAttributes (file, {1, 3});
                CopyCC (file^.Name, path);
                IF result >= 0 THEN
                    result := CheckNew (path)
                END;
                IF result >= 0 THEN
                    result := Delete (directory, path)
                END
            END;
            IF result >= 0 THEN
                result := Create (directory, path, size)
            END
    ELSE
        result := IOError (ImplementationFail)
    END;
    IF result >= 0 THEN
        number := result;
        OpenFiles [number].Mode := mode;
        OpenFiles [number].Offset := 0
    END;
    RETURN result
END Open;

(* Makes a whole path, which begins at the root. A '-' at the end is taken off. '&' is the root
   too. FIXED (#69): a '^' is understood in a path that begins with the root too. In "$.Dir.^" it was
   a name, which wasn't there. Acorn: 15793 *)
PROCEDURE WholePath (data : ARRAY OF CHAR; VAR path : ARRAY OF CHAR) : INTEGER;
VAR
    i : CARDINAL;
BEGIN
    i := 0;
    IF FindC (data, ":", i) THEN
        RETURN FileErrorAbout (EmbeddedSpecialCharacter, data)
    END;
    i := LengthC (data);
    IF (i # 0) AND (data [i - 1] = "-") THEN
        data [i - 1] := 0C;
        DEC (i)
    END;
    IF data [0] = "&" THEN
        IF (data [1] = ".") AND (data [2] = "$") THEN
            ExtractCC (data, 2, i, data);
            DEC (i, 2)
        ELSE
            data [0] := "$"
        END
    END;
    IF data [0] = "$" THEN
        CopyCC (data, path)
    ELSE
        IF data [0] = "@" THEN
            ExtractCC (data, 1, i, data)
        ELSIF i # 0 THEN
            ConcatCC (Dot, data, data)
        END;
        ConcatCC (CurrentPath, data, path)
    END;
    RemoveCarets (path);
    RETURN 0
END WholePath;

(* FIXED (#70): of a file that is still being written, only what was there when it was last closed
   is loaded, as the check for room uses that length. It was loaded a whole extent at a time, so
   memory after the buffer could be overwritten.

   FIXED (#71): it is an error to rename a directory to a name inside itself, as on a disc. It was
   done, and the directory was then lost.

   FIXED (#72): a new name of more than 16 characters is an error. It stopped the program with a
   range error.
   Acorn: 158A4 *)
PROCEDURE StoreDriver (operation : DeviceOperation; name, data : ARRAY OF CHAR;
                       interface : DevInterfaceP) : INTEGER;
VAR
    result : INTEGER;
    number : CARDINAL;
    before : FilePtr;
    directory : FilePtr;
    newDirectory : FilePtr;
    file : FilePtr;
    i : CARDINAL;
    source : String;
    target : String;
    j : CARDINAL;
    extent : ExtentPtr;
    left : CARDINAL; (* to load *)
    part : CARDINAL;
    path : PathName;
    ignored : INTEGER;
    entry : DirEntryPtr;
    byte : ByteBlock;
    access : BITSET;
    relation : PathRelation;
    difference : CARDINAL;
    ignored2 : CARDINAL;
BEGIN
    j := 0;
    IF FindC (name, "#", j) THEN
        RETURN FileErrorAbout (BadFSName, name)
    END;
    IF operation IN OperationSet{DevAdd, DevCapabilities, DevLogon, DevLogoff} THEN
    ELSE
        result := WholePath (data, path);
        IF result < 0 THEN
            RETURN result
        END;
        CopyCC (path, LastPath)
    END;
    result := 0;
    CASE operation OF
        DevAdd :
            CopyCC (Dollar, CurrentPath);
            FindFree (Root);
            Root^.Magic := 52434C53H;
            Root^.Attributes := {9};
            Root^.Stamp.LS := 0;
            Root^.Stamp.MS := 0;
            Root^.Length := 0;
            CopyCC (Dollar, Root^.Name);
            Root^.Next := NIL;
            Root^.Contents := Root;
            Root^.Extents := NIL;
            Current := Root;
            FOR I := 1 TO 10 DO
                OpenFiles [I].InUse := FALSE
            END
    |   DevOpen :
            result := Open (interface^.Mode, -16384, number, path);
            IF result >= 0 THEN
                WITH interface^.StreamRef^ DO
                    Proc := StoreStream;
                    OpenMode := interface^.Mode;
                    Status := StreamStatus{};
                    File.Number := number
                END
            END
    |   DevLoadFile :
            result := Open (OpenIn, 0, number, path);
            IF (result >= 0) AND (OpenFiles [number].Length > interface^.Buffer.Length) THEN
                OpenFiles [number].InUse := FALSE;
                result := FileErrorAbout (FileTooLargeForBuffer, path)
            END;
            IF result >= 0 THEN
                extent := OpenFiles [number].File^.Extents;
                target := String (interface^.Buffer.Data);
                left := OpenFiles [number].Length;
                IF (extent = NIL) OR (left = 0) THEN
                ELSIF CARDINAL (target) >= 0FFFF0000H THEN
                    byte.Address := ADR (target^ [0]);
                    REPEAT
                        source := extent^.Data;
                        IF left > extent^.High + 1 THEN
                            part := extent^.High + 1
                        ELSE
                            part := left
                        END;
                        DEC (left, part);
                        FOR i := 0 TO part - 1 DO
                            byte.Byte := source^ [i];
                            ignored := TKCALL (7, 6, ADR (byte));
                            INC (byte.Address)
                        END;
                        extent := extent^.Next
                    UNTIL (extent = NIL) OR (left = 0)
                ELSE
                    j := 0;
                    REPEAT
                        IF left > extent^.High + 1 THEN
                            part := extent^.High + 1
                        ELSE
                            part := left
                        END;
                        CopyBytes (part, extent^.Data, ADR (target^ [j]));
                        INC (j, part);
                        DEC (left, part);
                        extent := extent^.Next
                    UNTIL (extent = NIL) OR (left = 0)
                END;
                OpenFiles [number].InUse := FALSE
            END
    |   DevSaveFile :
            result := Open (OpenOut, interface^.Buffer.Length, number, path);
            IF result >= 0 THEN
                target := OpenFiles [number].File^.Extents^.Data;
                source := String (interface^.Buffer.Data);
                IF interface^.Buffer.Length # 0 THEN
                    IF CARDINAL (source) >= 0FFFF0000H THEN
                        byte.Address := ADR (source^ [0]);
                        FOR j := 0 TO CARDINAL (interface^.Buffer.Length - 1) DO
                            ignored := TKCALL (7, 5, ADR (byte));
                            target^ [j] := byte.Byte;
                            INC (byte.Address)
                        END
                    ELSE
                        CopyBytes (interface^.Buffer.Length, source, target)
                    END
                END;
                OpenFiles [number].Length := interface^.Buffer.Length;
                Close (OpenFiles [number])
            END
    |   DevCreateFile :
            result := FindDirectory (directory, path);
            IF result >= 0 THEN
                result := FindIn (directory, path);
                IF result = 0 THEN
                    result := Create (directory, path, interface^.FileSize);
                    IF result >= 0 THEN
                        OpenFiles [result].Mode := OpenOut;
                        OpenFiles [result].Length := interface^.FileSize;
                        Close (OpenFiles [result])
                    END
                ELSE
                    result := FileErrorAbout (FileAlreadyExists, path)
                END
            END
    |   DevCreateDirectory :
            result := CreateDirectory (path)
    |   DevDelete :
            result := FindDirectory (directory, path);
            IF result >= 0 THEN
                result := Delete (directory, path)
            END
    |   DevRename :
            result := Find (directory, file, path);
            IF result >= 0 THEN
                IF result = 0 THEN
                    result := FileErrorAbout (NoSuchFile, path)
                ELSE
                    IF result = 2 THEN
                        ignored2 := ComparePaths (LastPath, CurrentPath, relation, difference);
                        IF relation # Elsewhere THEN
                            RETURN FileError (37)
                        END;
                        j := 0;
                        IF FindS (interface^.NewName.Data, "-", j) THEN
                            RETURN FileErrorAbout (EmbeddedSpecialCharacter,
                                interface^.NewName.Data^)
                        END
                    END;
                    result := CheckAttributes (file, {3});
                    IF result >= 0 THEN
                        CopySC (interface^.NewName.Data, path);
                        result := WholePath (path, path);
                        IF result < 0 THEN
                            RETURN result
                        END;
                        ignored2 := ComparePaths (LastPath, path, relation, difference);
                        IF relation = Inside THEN
                            RETURN FileError (33)
                        END;
                        result := FindDirectory (newDirectory, path);
                        IF result >= 0 THEN
                            result := FindIn (newDirectory, path);
                            IF result # 0 THEN
                                CopySC (interface^.NewName.Data, path);
                                result := FileErrorAbout (FileAlreadyExists, path)
                            ELSIF LengthC (path) > HIGH (file^.Name) + 1 THEN
                                result := FileErrorAbout (BadFileName, path)
                            ELSE
                                IF directory # newDirectory THEN
                                    IF directory^.Contents = file THEN
                                        directory^.Contents := file^.Next
                                    ELSE
                                        before := directory^.Contents;
                                        WHILE before^.Next # file DO
                                            before := before^.Next
                                        END;
                                        before^.Next := file^.Next
                                    END;
                                    file^.Next := newDirectory^.Contents;
                                    newDirectory^.Contents := file
                                END;
                                CopyCC (path, file^.Name)
                            END
                        END
                    END
                END
            END
    |   DevGetInformation :
            result := Find (directory, file, path);
            IF result >= 0 THEN
                WITH interface^.Information DO
                    Type := CARDINAL (result);
                    IF result = 0 THEN
                        result := FileErrorAbout (NoSuchFile, path)
                    ELSE
                        Size := file^.Length;
                        TimeStamp := file^.Stamp;
                        Access := file^.Attributes;
                        IF 3 IN Access THEN
                            EXCL (Access, 3)
                        ELSE
                            Access := Access + {3}
                        END;
                        LoadAddress := file^.LoadAddress;
                        ExecAddress := file^.ExecAddress
                    END
                END
            END
    |   DevSetInformation :
            result := Find (directory, file, path);
            IF result >= 0 THEN
                WITH interface^.Information DO
                    IF result = 0 THEN
                        result := FileErrorAbout (NoSuchFile, path)
                    ELSE
                        file^.Stamp := TimeStamp;
                        file^.LoadAddress := LoadAddress;
                        file^.ExecAddress := ExecAddress;
                        file^.Attributes := file^.Attributes * {9};
                        Access := Access * {0, 1, 2, 3, 4, 5, 6, 7};
                        IF (3 IN Access) OR (9 IN file^.Attributes) THEN
                            EXCL (Access, 3)
                        ELSE
                            Access := Access + {3}
                        END;
                        file^.Attributes := file^.Attributes + Access
                    END
                END
            END
    |   DevReadDirectory :
            ConcatCC (Colon, CurrentPath, path);
            ConcatCC (name, path, path);
            FOR j := 0 TO LengthC (path) DO
                interface^.DirName.Data^ [j] := path [j]
            END;
            interface^.DirName.Length := LengthC (path)
    |   DevSelectDirectory :
            result := Find (directory, file, path);
            IF result >= 0 THEN
                IF result = 2 THEN
                    Current := file;
                    CopyCC (path, CurrentPath)
                ELSIF result = 0 THEN
                    result := FileErrorAbout (DirectoryNotFound, path)
                ELSE
                    result := FileErrorAbout (NotADirectory, path)
                END
            END
    |   DevReadDirectoryNames :
            result := Find (directory, file, path);
            IF result >= 0 THEN
                IF result # 2 THEN
                    result := FileErrorAbout (NotADirectory, path)
                ELSE
                    file := file^.Contents;
                    j := 0;
                    WHILE NOT EqualIgnoringCase (file^.Name, Dollar) AND (result >= 0) DO
                        New (entry, 48);
                        IF entry = NIL THEN
                            result := FileError (6)
                        ELSE
                            WITH entry^ DO
                                Next := interface^.DirContents;
                                CopyCC (file^.Name, Name);
                                Info.dir := file^.Contents # NIL;
                                Info.stamp := file^.Stamp;
                                Info.params [0] := CARDINAL (file^.LoadAddress);
                                Info.params [1] := CARDINAL (file^.ExecAddress);
                                Info.params [2] := file^.Length;
                                access := file^.Attributes;
                                IF 3 IN access THEN
                                    EXCL (access, 3)
                                ELSE
                                    access := access + {3}
                                END;
                                Info.params [3] := CARDINAL (access)
                            END;
                            interface^.DirContents := entry
                        END;
                        file := file^.Next
                    END
                END
            END
    |   DevCapabilities :
            WITH interface^.Capabilities DO
                Operations := OperationBitsSet{OPMedia, OPInput, OPOutput, OPUpdate, OPSeek};
                LeafNameLength := 15;
                DeviceWidth := 0;
                DeviceHeight := 0;
                Reserved1 := 0
            END
    |   DevBufferAddress :
            result := Find (directory, file, path);
            IF result >= 0 THEN
                IF result = 1 THEN
                    IF (file^.Extents = NIL) OR (file^.Extents^.Next # NIL) THEN
                        result := FileErrorAbout (FileNotContiguous, path)
                    ELSE
                        interface^.StoreBuffer.Data := DataPointer (file^.Extents^.Data);
                        interface^.StoreBuffer.Length := file^.Length
                    END
                ELSIF result = 0 THEN
                    result := FileErrorAbout (FileNotFound, path)
                ELSE
                    result := FileErrorAbout (NotAFile, path)
                END
            END
    |   DevFullPathName :
            FOR j := 0 TO LengthC (path) DO
                interface^.PhysicalName.Data^ [j] := path [j]
            END;
            interface^.PhysicalName.Length := LengthC (path)
    |   DevRemove, DevLogon, DevLogoff :
    ELSE
        result := IOError (IllegalOperation)
    END;
    RETURN result
END StoreDriver;

(* Finds the extent that a byte of a file is in. Returns the offset of the byte in that. If the
   file doesn't have so many extents, adds more if "extend" is TRUE. The byte can be past the
   end of the file, as an extent can have more room than is used. Acorn: 1610F *)
PROCEDURE FindOffset (offset : CARDINAL; file : FilePtr; VAR extent : ExtentPtr; VAR missing :
    BOOLEAN;
                      extend : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    missing := FALSE;
    IF file^.Extents = NIL THEN
        IF extend THEN
            result := NewExtent (file^.Extents, -1);
            IF result < 0 THEN
                RETURN result
            END
        ELSE
            missing := TRUE;
            RETURN 0
        END
    END;
    extent := file^.Extents;
    WHILE (extent # NIL) AND (offset > extent^.High) DO
        DEC (offset, extent^.High + 1);
        IF extent^.Next = NIL THEN
            IF extend THEN
                result := NewExtent (extent^.Next, -1);
                IF result < 0 THEN
                    RETURN result
                END
            ELSE
                missing := TRUE;
                RETURN 0
            END
        END;
        extent := extent^.Next
    END;
    RETURN offset
END FindOffset;

(* Fills a file with zeros from its end to where its stream is, if that is further. There have to be
   extents for them already. *)
PROCEDURE FillGap (VAR open : OpenFile);
VAR
    place : INTEGER;
    extent : ExtentPtr;
    atEnd : BOOLEAN;
BEGIN
    WHILE open.Length < open.Offset DO
        place := FindOffset (open.Length, open.File, extent, atEnd, FALSE);
        REPEAT
            extent^.Data^ [place] := 0C;
            INC (place);
            INC (open.Length)
        UNTIL (open.Length = open.Offset) OR (place > INTEGER (extent^.High))
    END
END FillGap;

(* Closes a file. Acorn: 16193 *)
PROCEDURE Close (VAR open : OpenFile);
VAR
    result : INTEGER;
    extent : ExtentPtr;
    atEnd : BOOLEAN;
BEGIN
    IF open.Mode # OpenIn THEN
        IF open.Length = 0 THEN
            FreeExtents (open.File^.Extents)
        ELSE
            result := FindOffset (open.Length - 1, open.File, extent, atEnd, FALSE);
            IF result < INTEGER (extent^.High - 30) THEN
                SystemDeallocateTop (extent, ADR (extent^.Data^ [result + 1]))
            END;
            extent^.High := result
        END;
        open.File^.Length := open.Length
    END;
    open.InUse := FALSE
END Close;

(* FIXED (#73): if a stream is moved past the end of its file, what is written then comes after
   zeros, and IOBytesOutstanding gives 0. It came after bytes that could be anything, and
   IOBytesOutstanding gave a very large number.

   FIXED (#74): IOBlockRead ends at the end of the file, as IORead does. It never ended there if the
   last extent had room left, as it went on reading no bytes.
   Acorn: 161F6 *)
PROCEDURE StoreStream (stream : StreamBlockPtr; operation : StreamOperation; argument : WORD) :
    INTEGER;
VAR
    result : INTEGER;
    place : INTEGER;
    last : INTEGER;
    done : CARDINAL;
    part : INTEGER;
    text : String;
    store : String;
    capabilities : CapabilitiesPtr;
    extent : ExtentPtr;
    lastExtent : ExtentPtr;
    atEnd : BOOLEAN;
    space : INTEGER;
    left : CARDINAL;
BEGIN
    result := 0;
    CASE operation OF
        IOStreamData :
            capabilities := CapabilitiesPtr (argument);
            WITH capabilities^ DO
                CASE stream^.OpenMode OF
                    OpenIn :
                        Operations := OperationBitsSet{OPMedia, OPInput, OPSeek}
                |   OpenOut :
                        Operations := OperationBitsSet{OPMedia, OPOutput, OPSeek}
                |   OpenUpdate :
                        Operations := OperationBitsSet{OPMedia, OPUpdate, OPSeek}
                END;
                DeviceWidth := 0;
                DeviceHeight := 0
            END
    |   IOClose :
            Close (OpenFiles [stream^.File.Number])
    |   IORead, IOCurrentByte :
            IF stream^.OpenMode = OpenOut THEN
                result := IOError (IllegalOperation)
            ELSE
                WITH OpenFiles [stream^.File.Number] DO
                    result := FindOffset (Offset, File, extent, atEnd, FALSE);
                    IF atEnd OR (Offset >= Length) THEN
                        stream^.Status := stream^.Status + StreamStatus{FileEnd};
                        result := IOError (EndFile)
                    ELSIF result >= 0 THEN
                        IF operation = IORead THEN
                            INC (Offset)
                        END;
                        result := ORD (extent^.Data^ [result])
                    END
                END
            END
    |   IOWrite :
            IF stream^.OpenMode = OpenIn THEN
                result := IOError (IllegalOperation)
            ELSE
                WITH OpenFiles [stream^.File.Number] DO
                    place := FindOffset (Offset, File, extent, atEnd, TRUE);
                    IF place < 0 THEN
                        RETURN place
                    ELSE
                        FillGap (OpenFiles [stream^.File.Number]);
                        extent^.Data^ [place] := CHAR (argument);
                        INC (Offset);
                        IF Offset > Length THEN
                            Length := Offset
                        END
                    END
                END
            END
    |   IOBlockRead :
            IF stream^.OpenMode = OpenOut THEN
                result := IOError (IllegalOperation)
            ELSE
                text := String (argument);
                left := CARDINAL (stream^.Param);
                done := 0;
                WITH OpenFiles [stream^.File.Number] DO
                    REPEAT
                        place := FindOffset (Offset, File, extent, atEnd, FALSE);
                        IF atEnd OR (Offset >= Length) THEN
                            place := IOError (EndFile)
                        END;
                        IF place >= 0 THEN
                            IF Length <= Offset + left THEN
                                last := FindOffset (Length - 1, File, lastExtent, atEnd, FALSE);
                                result := IOError (EndFile)
                            ELSE
                                lastExtent := NIL
                            END;
                            IF lastExtent # extent THEN
                                last := extent^.High
                            END;
                            space := last - place + 1;
                            IF left > CARDINAL (space) THEN
                                part := space
                            ELSE
                                part := left
                            END;
                            store := extent^.Data;
                            CopyBytes (part, ADR (store^ [place]), ADR (text^ [done]));
                            INC (place, part);
                            INC (done, part);
                            INC (Offset, part);
                            DEC (left, part)
                        ELSE
                            left := 0;
                            result := place
                        END;
                        stream^.Param := WORD (done)
                    UNTIL left = 0
                END;
                IF (result < 0) AND (result = IOError (EndFile)) THEN
                    stream^.Status := stream^.Status + StreamStatus{FileEnd}
                END
            END
    |   IOBlockWrite :
            IF stream^.OpenMode = OpenIn THEN
                result := IOError (IllegalOperation)
            ELSE
                left := CARDINAL (stream^.Param);
                text := String (argument);
                done := 0;
                WITH OpenFiles [stream^.File.Number] DO
                    REPEAT
                        place := FindOffset (Offset, File, extent, atEnd, TRUE);
                        IF place >= 0 THEN
                            FillGap (OpenFiles [stream^.File.Number]);
                            space := INTEGER (extent^.High) - place + 1;
                            IF left > CARDINAL (space) THEN
                                part := space
                            ELSE
                                part := left
                            END;
                            store := extent^.Data;
                            CopyBytes (part, ADR (text^ [done]), ADR (store^ [place]));
                            INC (place, part);
                            INC (done, part);
                            INC (Offset, part);
                            DEC (left, part);
                            IF Offset > Length THEN
                                Length := Offset
                            END
                        ELSE
                            left := 0;
                            result := place
                        END;
                        stream^.Param := WORD (done)
                    UNTIL left = 0
                END
            END
    |   IOWritePtr :
            EXCL (stream^.Status, FileEnd);
            OpenFiles [stream^.File.Number].Offset := CARDINAL (argument)
    |   IOReadPtr :
            stream^.Param := WORD (OpenFiles [stream^.File.Number].Offset)
    |   IOBytesOutstanding :
            IF stream^.OpenMode = OpenOut THEN
                result := IOError (IllegalOperation)
            ELSE
                WITH OpenFiles [stream^.File.Number] DO
                    IF Offset > Length THEN
                        stream^.Param := WORD (0)
                    ELSE
                        stream^.Param := WORD (Length - Offset)
                    END
                END
            END
    |   IOFlushOut :
    ELSE
        result := IOError (IllegalOperation)
    END;
    RETURN result
END StoreStream;

BEGIN
    Sections := NIL
END StoreDevice.
