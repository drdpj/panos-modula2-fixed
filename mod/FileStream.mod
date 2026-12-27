IMPLEMENTATION MODULE FileStream;

(* Streams on files that the BBC Micro keeps, and the calls of its filing systems. The names are
   ours.
   This is module 31 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, TKCALL, WORD;
FROM Blocks IMPORT CopyBytes;
FROM Error IMPORT BBCError, IOFacilityErrors;
FROM Handler IMPORT EscapeError, EscapeSeen;
FROM HostFiles IMPORT UseFilingSystem;
FROM IO IMPORT CapabilitiesPtr, FileHandle, OpenType, OperationBits, OperationBitsSet,
    StreamBlock, StreamBlockPtr, StreamOperation, StreamStatusBits;
FROM IOSupport IMPORT DisposeBuffer, IOError;
FROM Strings IMPORT ConcatCC, ExtractCC, FindC, LengthC;
FROM SystemTypes IMPORT String;
FROM TKRegisters IMPORT Register, TKCall;
FROM Utils IMPORT Capitalize;

CONST
    LargestTransfer = 10240;

TYPE
    AddressPtr = POINTER TO ADDRESS;
    DiscCommand = ARRAY [0..11] OF CHAR;
    ByteBlock = ARRAY [0..1] OF CARDINAL; (* an address, and the byte there *)

VAR
    EndError : INTEGER;
    OperationError : INTEGER;

(* Gives a command to the BBC Micro's command line. Acorn: 0BE18 *)
PROCEDURE CallCLI (command : ARRAY OF CHAR) : INTEGER;
BEGIN
    Register [0] := 8;
    Register [1] := ADR (command [0]);
    Register [2] := LengthC (command);
    TKCall;
    IF Register [0] # 0 THEN
        RETURN BBCError (Register [1])
    END;
    RETURN 0
END CallCLI;

(* Acorn: 0BE52 *)
PROCEDURE CloseFile (file : FileHandle) : INTEGER;
BEGIN
    UseFilingSystem (file);
    Register [0] := 11;
    Register [1] := 0;
    Register [2] := file.Number DIV 256;
    TKCall;
    RETURN Register [1]
END CloseFile;

(* Gets or sets a number that belongs to a file, as OSARGS does. Acorn: 0BE7E *)
PROCEDURE FileArguments (VAR value : CARDINAL; command : CARDINAL; file : FileHandle) :
    INTEGER;
VAR
    result : INTEGER;
BEGIN
    UseFilingSystem (file);
    Register [0] := 12;
    Register [1] := command;
    Register [2] := file.Number DIV 256;
    Register [3] := value;
    TKCall;
    IF INTEGER (Register [0]) < 0 THEN
        result := BBCError (Register [1]);
        value := 0
    ELSE
        result := 0;
        value := Register [3]
    END;
    RETURN result
END FileArguments;

(* Copies a string from the BBC Micro's memory. It ends at a space or a carriage return.
   Acorn: 0BED2 *)
PROCEDURE ReadHostString (from : CARDINAL; to : String; count : CARDINAL);
VAR
    length : CARDINAL;
    i : CARDINAL;
    ch : CHAR;
    block : ByteBlock;
    result : INTEGER;
    text : String;
BEGIN
    text := to;
    block [0] := from;
    block [1] := 0;
    result := TKCALL (7, 5, ADR (block [0]));
    length := block [1];
    i := 0;
    LOOP
        INC (block [0]);
        result := TKCALL (7, 5, ADR (block [0]));
        ch := CHAR (BITSET (block [1]) * {0..6});
 text^ [i] := ch;
        IF (ch = 15C) OR (ch = " ") THEN
            text^ [i] := 0C;
            EXIT
        ELSE
            INC (i);
            DEC (length);
            IF length = 0 THEN
                IF i < count THEN
                    text^ [i] := 0C
                END;
                EXIT
            END
        END
    END
END ReadHostString;

(* Reads or writes bytes of a file, or reads names, as OSGBPB does. Acorn: 0BF59 *)
PROCEDURE Transfer (command : CARDINAL; file : FileHandle; VAR block : TransferBlock) :
    INTEGER;
VAR
    result : INTEGER;
    positioned : INTEGER;
    left : CARDINAL;
    handle : CARDINAL;
    system : CARDINAL;
    names : ADDRESS;
    hostBlock : CARDINAL;
    nameLength : CARDINAL;
    inParts : BOOLEAN;
    unused : CARDINAL;
BEGIN
    hostBlock := 0FFFF0100H;
    UseFilingSystem (file);
    system := file.Number MOD 256;
    handle := file.Number DIV 256;
    inParts := FALSE;
    left := block [1];
    IF (command > 4) AND (block [0] < 0FFFF0000H) THEN
        names := block [0];
        block [0] := hostBlock
    ELSE
        names := NIL;
        IF (command <= 4) AND (system = 5) AND (left > 10240) THEN
            inParts := TRUE
        END
    END;
    IF (command = 1) AND (system = 5) THEN
        positioned := TKCALL (12, 1, handle, block [2])
    END;
    left := block [1];
    LOOP
        IF EscapeSeen THEN
            EXIT
        END;
        block [1] := left;
        IF inParts AND (block [1] > 10240) THEN
            block [1] := 10240
        END;
        DEC (left, block [1]);
        Register [0] := 15;
        Register [1] := command;
        Register [2] := handle;
        Register [3] := block [0];
        Register [4] := block [1];
        Register [5] := block [2];
        TKCall;
        block [0] := Register [3];
        block [1] := Register [4];
        block [2] := Register [5];
        IF (left = 0) OR (INTEGER (Register [0]) < 0) THEN
            EXIT
        END
    END;
    IF EscapeSeen THEN
    ELSE
        IF inParts THEN
            INC (block [1], left)
        END;
        IF (INTEGER (Register [0]) < 0) AND (command # 8) THEN
            result := BBCError (Register [1])
        ELSE
            IF names # NIL THEN
                IF command = 6 THEN
                    INC (hostBlock)
                END;
                IF command = 5 THEN
                    nameLength := 16
                ELSE
                    nameLength := 10
                END;
                ReadHostString (hostBlock, names, nameLength)
            END;
            result := 0
        END
    END;
    IF EscapeSeen THEN
        result := EscapeError
    END;
    RETURN result
END Transfer;

(* Takes each '^' out of a path, with the part before it. Acorn: 0C0AF *)
PROCEDURE RemoveCarets (VAR path : ARRAY OF CHAR);
VAR
    caret : CARDINAL;
    i : CARDINAL;
    before : ARRAY [0..163] OF CHAR;
    rest : ARRAY [0..163] OF CHAR;
    from : CARDINAL;
BEGIN
    caret := 0;
    WHILE FindC (path, "^", caret) DO
        from := caret;
        i := caret;
        LOOP
            IF i = 0 THEN
                EXIT
            ELSE
                DEC (i);
                IF (path [i] = "$") OR (path [i] = "&") THEN
                    from := i + 1;
                    EXIT
                END;
                IF path [i] = "." THEN
                    IF from < caret THEN
                        from := i;
                        EXIT
                    END;
                    from := i
                END
            END
        END;
        ExtractCC (path, 0, from, before);
        ExtractCC (path, caret + 1, LengthC (path), rest);
        ConcatCC (before, rest, path);
        caret := i
    END
END RemoveCarets;

(* Is the second path the same as the first, or inside it? Sets depth to how many names they have
   in common, and returns the place in them where they begin to differ. Acorn: 0C16C *)
PROCEDURE ComparePaths (outer, inner : ARRAY OF CHAR; VAR relation : PathRelation;
                        VAR depth : CARDINAL) : CARDINAL;
VAR
    i : CARDINAL;
    ch : CHAR;
    common : CARDINAL;
BEGIN
    depth := 0;
    common := 0;
    i := 0;
    Capitalize (outer);
    Capitalize (inner);
    LOOP
        ch := outer [i];
        IF ch = 0C THEN
            IF inner [i] = "." THEN
                relation := Inside;
                RETURN i + 1
            END;
            IF inner [i] = 0C THEN
                relation := Same
            ELSE
                relation := Elsewhere
            END;
            RETURN common
        ELSIF ch # inner [i] THEN
            relation := Elsewhere;
            IF (ch = ".") AND (inner [i] = 0C) THEN
                common := i + 1;
                INC (depth)
            END;
            RETURN common
        ELSE
            IF ch = "." THEN
                INC (depth);
                common := i + 1
            END;
            INC (i)
        END
    END
END ComparePaths;

(* Reads or writes sectors of a floppy disc of the DFS. Acorn: 0C225 *)
PROCEDURE MoveSectors (write : BOOLEAN; drive, sector, count : CARDINAL; address : ADDRESS) :
    INTEGER;
VAR
    moving : CARDINAL;
    inTrack : CARDINAL;
    result : INTEGER;
    block : DiscCommand;
    addressPtr : AddressPtr;
BEGIN
    block [0] := CHAR (drive);
    addressPtr := ADR (block [1]);
    addressPtr^ := address;
    block [5] := 3C;
    IF NOT write THEN
        block [6] := "S"
    ELSE
        block [6] := "K"
    END;
    inTrack := 10 - sector MOD 10;
    result := 0;
    WHILE (count # 0) AND (result >= 0) DO
        IF count > inTrack THEN
            moving := inTrack
        ELSE
            moving := count
        END;
        block [7] := CHAR (sector DIV 10);
        block [8] := CHAR (sector MOD 10);
        block [9] := CHAR (ORD (" ") + moving);
        result := TKCALL (7, 127, ADR (block [0]));
        IF result < 0 THEN
            RETURN result
        ELSE
            DEC (count, moving);
            INC (sector, moving);
            inTrack := 10
        END
    END;
    RETURN result
END MoveSectors;

(* Fills the buffer from the file. Fails if there is nothing more there. Acorn: 0C2D8 *)
PROCEDURE Fill (VAR stream : StreamBlock) : INTEGER;
VAR
    result : INTEGER;
    got : CARDINAL;
    unused : CARDINAL;
    block : TransferBlock;
BEGIN
    WITH stream DO
        block [0] := CARDINAL (Buffer.Data);
        block [1] := Buffer.BufferSize;
        block [2] := Buffer.FilePointer + Buffer.Index;
        result := Transfer (3, File, block);
        got := Buffer.BufferSize - block [1];
        Buffer.ValidBytes := got;
        Buffer.Index := 0
    END;
    IF (result < 0) AND (CARDINAL (result) MOD 256 = 254) THEN
        IF got = 0 THEN
            INCL (stream.Status, FileEnd);
            result := EndError
        ELSE
            result := 0
        END
    END;
    RETURN result
END Fill;

(* Empties the buffer, and writes what is in it if the stream can write. If "refill" is true, a
   stream for both reading and writing then fills it again.

   FIXED (#32): the stream stays at its place, though all of the buffer is written. It went on
   from the end of that. So after one byte was read, flushing moved up to 511 bytes on.
   Acorn: 0C346 *)
PROCEDURE Empty (VAR stream : StreamBlock; refill : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
    place : CARDINAL; (* in the file *)
    block : TransferBlock;
BEGIN
    result := 0;
    WITH stream DO
        IF OpenMode = OpenIn THEN
            IF UserFlag IN Status THEN
            ELSE
                INC (Buffer.FilePointer, Buffer.Index);
                Buffer.Index := 0;
                Buffer.ValidBytes := 0
            END
        ELSE
            place := Buffer.FilePointer + Buffer.Index;
            IF Buffer.ValidBytes > Buffer.Index THEN
                Buffer.Index := Buffer.ValidBytes
            END;
            IF Buffer.Index # 0 THEN
                block [0] := CARDINAL (Buffer.Data);
                block [1] := Buffer.Index;
                block [2] := Buffer.FilePointer;
                result := Transfer (1, File, block)
            END;
            Buffer.FilePointer := place;
            Buffer.Index := 0;
            Buffer.ValidBytes := 0;
            IF (OpenMode = OpenUpdate) AND refill AND (Fill (stream) < 0) THEN
            END
        END
    END;
    RETURN result
END Empty;

(* Does what a stream on a file is asked to do.

   FIXED (#33): a stream that reads and writes can be moved to the end of the file, or past it.
   That gave the error for the end, though it had moved, unless the end was in the buffer.

   FIXED (#34): after moving past the end of a file that is all in the buffer, no bytes are
   outstanding. The number was negative.
   Acorn: 0C600 *)
PROCEDURE HostStream (stream : StreamBlockPtr; operation : StreamOperation; argument : WORD) :
    INTEGER;
VAR
    result : INTEGER;
    offset : CARDINAL;
    length : CARDINAL;
    wanted : CARDINAL;

    (* Acorn: 0C3C2 *)
    PROCEDURE Describe (capabilities : CapabilitiesPtr; mode : OpenType);
    BEGIN
        CASE mode OF
            OpenIn :
                capabilities^.Operations := OperationBitsSet{OPMedia, OPInput, OPSeek}
        |   OpenOut :
                capabilities^.Operations := OperationBitsSet{OPMedia, OPOutput, OPSeek}
        |   OpenUpdate :
                capabilities^.Operations := OperationBitsSet{OPMedia, OPUpdate, OPSeek}
        END;
        capabilities^.DeviceWidth := 0;
        capabilities^.DeviceHeight := 0
    END Describe;

    (* Writes what is left, and closes the file. If both fail, returns the first error.
       Acorn: 0C3F8 *)
    PROCEDURE Close (stream : StreamBlockPtr) : INTEGER;
    VAR
        closed : INTEGER;
        written : INTEGER;
    BEGIN
        written := Empty (stream^, FALSE);
        DisposeBuffer (stream);
        IF UserFlag IN stream^.Status THEN
            closed := 0
        ELSE
            closed := CloseFile (stream^.File)
        END;
        IF written < 0 THEN
            closed := written
        END;
        RETURN closed
    END Close;

    (* The stream's parameter is the length, and then how much was read.

       FIXED (#35): the place in the buffer can be past the bytes that were read, after writing to
       an update stream or moving past the end of a small file. Then nothing is copied from the
       buffer. The count was negative, and memory was copied without end.
       Acorn: 0C427 *)
    PROCEDURE ReadBlock (stream : StreamBlockPtr; to : String) : INTEGER;
    VAR
        wanted : CARDINAL;
        notMoved : CARDINAL;
        block : TransferBlock;
        buffered : CARDINAL;
        result : INTEGER;
        done : CARDINAL;
    BEGIN
        IF stream^.OpenMode = OpenOut THEN
            RETURN OperationError
        END;
        wanted := CARDINAL (stream^.Param);
        WITH stream^.Buffer DO
            IF Index >= ValidBytes THEN (* nothing is left in the buffer *)
                buffered := 0
            ELSIF ValidBytes < Index + wanted THEN
                buffered := ValidBytes - Index
            ELSE
                buffered := wanted
            END;
            CopyBytes (buffered, ADR (Data^ [Index]), ADR (to^ [0]));
            INC (Index, buffered)
        END;
        done := buffered;
        DEC (wanted, buffered);
        stream^.Param := WORD (done);
        IF wanted = 0 THEN
            RETURN 0
        END;
        IF UserFlag IN stream^.Status THEN
            INCL (stream^.Status, FileEnd);
            RETURN EndError
        END;
        result := Empty (stream^, FALSE);
        IF result < 0 THEN
            RETURN result
        END;
        IF wanted < stream^.Buffer.BufferSize THEN
            result := Fill (stream^);
            IF result >= 0 THEN
                WITH stream^.Buffer DO
                    IF wanted > ValidBytes THEN
                        result := EndError;
                        INCL (stream^.Status, FileEnd);
                        wanted := ValidBytes
                    END;
                    CopyBytes (wanted, ADR (Data^ [Index]), ADR (to^ [done]));
                    INC (Index, wanted)
                END;
                INC (done, wanted)
            END;
            stream^.Param := WORD (done)
        ELSE
            block [0] := CARDINAL (CARDINAL (to) + done);
            block [1] := wanted;
            block [2] := stream^.Buffer.FilePointer;
            result := Transfer (3, stream^.File, block);
            IF (result < 0) AND (CARDINAL (result) MOD 256 = 254) THEN
                result := EndError;
                INCL (stream^.Status, FileEnd)
            END;
            notMoved := block [1];
            DEC (wanted, notMoved);
            stream^.Param := WORD (wanted + done);
            stream^.Buffer.ValidBytes := 0;
            INC (stream^.Buffer.FilePointer, wanted);
            IF (stream^.OpenMode = OpenUpdate) AND (Fill (stream^) < 0) THEN
            END
        END;
        RETURN result
    END ReadBlock;

    (* Acorn: 0C562 *)
    PROCEDURE WriteBlock (stream : StreamBlockPtr; from : String) : INTEGER;
    VAR
        length : CARDINAL;
        result : INTEGER;
        unused : CARDINAL;
        offset : CARDINAL;
        block : TransferBlock;
    BEGIN
        IF stream^.OpenMode = OpenIn THEN
            RETURN OperationError
        END;
        length := CARDINAL (stream^.Param);
        IF length = 0 THEN
            RETURN 0
        END;
        IF stream^.Buffer.BufferSize > stream^.Buffer.Index + length THEN
            WITH stream^.Buffer DO
                CopyBytes (length, ADR (from^ [0]), ADR (Data^ [Index]));
                INC (Index, length)
            END;
            RETURN 0
        END;
        offset := stream^.Buffer.FilePointer + stream^.Buffer.Index;
        result := Empty (stream^, FALSE);
        IF result >= 0 THEN
            block [0] := CARDINAL (from);
            block [1] := length;
            block [2] := offset;
            result := Transfer (1, stream^.File, block);
            stream^.Buffer.FilePointer := offset + length;
            IF (stream^.OpenMode = OpenUpdate) AND (Fill (stream^) < 0) THEN
            END
        END;
        RETURN result
    END WriteBlock;

BEGIN
    result := 0;
    CASE operation OF
        IOStreamData :
            Describe (CapabilitiesPtr (argument), stream^.OpenMode)
    |   IOClose :
            result := Close (stream)
    |   IORead, IOCurrentByte :
            IF stream^.OpenMode = OpenOut THEN
                result := OperationError
            ELSE
                WITH stream^.Buffer DO
                    IF Index >= ValidBytes THEN
                        IF UserFlag IN stream^.Status THEN
                            INCL (stream^.Status, FileEnd);
                            result := EndError
                        ELSE
                            result := Empty (stream^, FALSE);
                            IF result >= 0 THEN
                                result := Fill (stream^)
                            END
                        END
                    END;
                    IF result >= 0 THEN
                        result := ORD (Data^ [Index]);
                        IF operation = IORead THEN
                            INC (Index)
                        END
                    END
                END
            END
    |   IOWrite :
            IF stream^.OpenMode = OpenIn THEN
                result := OperationError
            ELSE
                WITH stream^.Buffer DO
                    IF Index >= BufferSize THEN
                        result := Empty (stream^, TRUE)
                    END;
                    IF result >= 0 THEN
                        Data^ [Index] := CHAR (argument);
                        INC (Index)
                    END
                END
            END
    |   IOBlockRead :
            result := ReadBlock (stream, String (argument))
    |   IOBlockWrite :
            result := WriteBlock (stream, String (argument))
    |   IOWritePtr :
            wanted := CARDINAL (argument);
            EXCL (stream^.Status, FileEnd);
            WITH stream^.Buffer DO
                IF (stream^.OpenMode # OpenIn) AND (Index > ValidBytes) THEN
                    ValidBytes := Index
                END;
                IF (FilePointer <= wanted) AND (wanted <= FilePointer + ValidBytes) THEN
                    Index := wanted - FilePointer
                ELSIF UserFlag IN stream^.Status THEN
                    Index := wanted
                ELSE
                    result := Empty (stream^, FALSE);
                    IF result >= 0 THEN
                        FilePointer := wanted;
                        IF stream^.OpenMode = OpenUpdate THEN
                            result := Fill (stream^);
                            IF result = EndError THEN (* there is nothing to read, but it has moved *)
                                result := 0
                            END
                        END
                    END
                END
            END
    |   IOReadPtr :
            stream^.Param := WORD (stream^.Buffer.FilePointer + stream^.Buffer.Index)
    |   IOBytesOutstanding :
            WITH stream^ DO
                IF OpenMode = OpenOut THEN
                    result := OperationError
                ELSIF UserFlag IN Status THEN
                    IF Buffer.Index < Buffer.ValidBytes THEN
                        Param := WORD (Buffer.ValidBytes - Buffer.Index)
                    ELSE
                        Param := WORD (0)
                    END
                ELSE
                    result := FileArguments (length, 2, File);
                    IF result >= 0 THEN
                        offset := Buffer.FilePointer + Buffer.Index;
                        result := 0;
                        IF offset < length THEN
                            Param := WORD (length - offset)
                        ELSE
                            Param := WORD (0)
                        END
                    END
                END
            END
    |   IOFlushOut :
            result := Empty (stream^, TRUE);
            IF result >= 0 THEN
                result := FileArguments (wanted, 255, stream^.File)
            END
    ELSE
        result := OperationError
    END;
    RETURN result
END HostStream;

(* Acorn: 0C7D3 *)
PROCEDURE Initialise;
BEGIN
    EndError := IOError (EndFile);
    OperationError := IOError (IllegalOperation)
END Initialise;

END FileStream.
