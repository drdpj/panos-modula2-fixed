IMPLEMENTATION MODULE Console;

(* The keyboard and the screen: the devices kb:, vdu:, tt:, bbc:, rawkb: and rawvdu:.
   This is module 47 of Panos 1.40. *)

FROM SYSTEM IMPORT REGISTER, TKCALL, WORD;
FROM BBC IMPORT OSByte;
FROM CharCodes IMPORT Digits;
FROM Error IMPORT BBCError, ErrorCode, Facility, FileFacilityErrors, IOFacilityErrors;
FROM File IMPORT FileErrorAbout;
FROM Handler IMPORT EscapeError, EscapeSeen;
FROM IO IMPORT CapabilitiesPtr, DevInterfaceP, DeviceOperation, IOCapabilities, OpenModes,
    OpenType, OperationBits, OperationBitsSet, StreamBlockPtr, StreamOperation, StreamStatus,
    StreamStatusBits;
FROM IOSupport IMPORT IOError, IsTab;
FROM Strings IMPORT FindC;
FROM SystemTypes IMPORT String;
FROM Utils IMPORT EqualIgnoringCase;

CONST
    LineSize = 256;
    CtrlD = 4C; (* the end of the file *)
    CtrlU = 25C; (* loses the line *)
    Delete = 127;

VAR
    LineLength : CARDINAL;
    LineIndex : CARDINAL; (* of the next character to be read *)
    Line : ARRAY [0..LineSize-1] OF CHAR;
    KeptKey : INTEGER; (* what GetRaw will return next, or -1 *)
    Column : CARDINAL;
    Tube : String; (* the registers for characters to the BBC Micro *)
    EscapeResult : INTEGER;

(* Acorn: 147EC *)
PROCEDURE ConsoleDriver (operation : DeviceOperation; name, data : ARRAY OF CHAR;
                         interface : DevInterfaceP) : INTEGER;
VAR
    result : INTEGER;
    place : CARDINAL;
BEGIN
    place := 0;
    IF FindC (name, "#", place) THEN
        RETURN FileErrorAbout (BadFSName, name)
    END;
    result := 0;
    CASE operation OF
        DevAdd :
            Initialise
    |   DevOpen :
            result := OpenStream (interface^.Mode, name, data, interface^.StreamRef)
    |   DevCapabilities :
            result := Describe (name, data, interface^.Capabilities)
    |   DevLogoff :
    |   DevRemove, DevLogon :
    ELSE
        result := IOError (IllegalOperation)
    END;
    RETURN result
END ConsoleDriver;

(* Fills in the record of a new stream. Acorn: 1488C *)
PROCEDURE OpenStream (mode : OpenType; name, data : ARRAY OF CHAR; stream : StreamBlockPtr) :
    INTEGER;
VAR
    possible : OpenModes;
    raw : BOOLEAN;
BEGIN
    raw := FALSE;
    IF EqualIgnoringCase ("vdu", name) THEN
        possible := OpenModes{OpenOut}
    ELSIF EqualIgnoringCase ("rawvdu", name) THEN
        possible := OpenModes{OpenOut};
        raw := TRUE
    ELSIF EqualIgnoringCase ("kb", name) THEN
        possible := OpenModes{OpenIn}
    ELSIF EqualIgnoringCase ("rawkb", name) THEN
        possible := OpenModes{OpenIn};
        raw := TRUE
    ELSIF EqualIgnoringCase ("bbc", name) THEN
        possible := OpenModes{OpenIn, OpenOut, OpenUpdate};
        raw := TRUE
    ELSIF EqualIgnoringCase ("tt", name) THEN
        possible := OpenModes{OpenIn, OpenOut, OpenUpdate}
    ELSE
        possible := OpenModes{}
    END;
    IF mode IN possible THEN
        WITH stream^ DO
            Proc := ConsoleStream;
            OpenMode := mode;
            Status := StreamStatus{};
            UserWord1 := RefuseRead;
            UserWord2 := RefuseWrite;
            IF raw THEN
                Status := Status + StreamStatus{UserFlag};
                IF (mode = OpenIn) OR (mode = OpenUpdate) THEN
                    UserWord1 := GetRaw
                END;
                IF (mode = OpenOut) OR (mode = OpenUpdate) THEN
                    UserWord2 := PutRaw
                END
            ELSE
                IF (mode = OpenIn) OR (mode = OpenUpdate) THEN
                    UserWord1 := GetFromLine
                END;
                IF (mode = OpenOut) OR (mode = OpenUpdate) THEN
                    UserWord2 := PutChar
                END
            END
        END;
        RETURN 0
    END;
    RETURN IOError (BadOpenType)
END OpenStream;

(* Acorn: 1499F *)
PROCEDURE Describe (name, data : ARRAY OF CHAR; VAR capabilities : IOCapabilities) : INTEGER;
BEGIN
    IF EqualIgnoringCase ("vdu", name) THEN
        capabilities.Operations := OperationBitsSet{OPOutput, OPFiltered};
        capabilities.DeviceWidth := 80;
        capabilities.DeviceHeight := 24
    ELSIF EqualIgnoringCase ("rawvdu", name) THEN
        capabilities.Operations := OperationBitsSet{OPOutput};
        capabilities.DeviceWidth := 80;
        capabilities.DeviceHeight := 24
    ELSIF EqualIgnoringCase ("kb", name) THEN
        capabilities.Operations := OperationBitsSet{OPInteractive, OPInput, OPFiltered};
        capabilities.DeviceWidth := 0;
        capabilities.DeviceHeight := 0
    ELSIF EqualIgnoringCase ("rawkb", name) THEN
        capabilities.Operations := OperationBitsSet{OPInteractive, OPInput};
        capabilities.DeviceWidth := 0;
        capabilities.DeviceHeight := 0
    ELSIF EqualIgnoringCase ("bbc", name) THEN
        capabilities.Operations := OperationBitsSet{OPInteractive, OPInput, OPOutput, OPUpdate};
        capabilities.DeviceWidth := 80;
        capabilities.DeviceHeight := 24
    ELSIF EqualIgnoringCase ("tt", name) THEN
        capabilities.Operations := OperationBitsSet{OPInteractive, OPInput, OPOutput, OPUpdate,
            OPFiltered};
        capabilities.DeviceWidth := 80;
        capabilities.DeviceHeight := 24
    END;
    capabilities.LeafNameLength := 15;
    RETURN 0
END Describe;

(* Loses the key that GetRaw is keeping. Acorn: 14A7A *)
PROCEDURE Initialise;
BEGIN
    KeptKey := -1;
    EscapeResult := ErrorCode (IOFacility, 23, "")
END Initialise;

(* A program is about to run. What was typed for the last one is lost. Acorn: 14A95 *)
PROCEDURE PushEnvironment;
BEGIN
    DiscardLine
END PushEnvironment;

(* A program has ended. Acorn: 14A9E *)
PROCEDURE PopEnvironment;
BEGIN
    DiscardLine
END PopEnvironment;

(* Waits for a key. Returns its character, or an error. Acorn: 14AA7 *)
PROCEDURE ReadKey () : INTEGER;
VAR
    result : INTEGER;
    x : CARDINAL;
    y : CARDINAL;
    carry : BOOLEAN;
BEGIN
    LOOP
        result := OSByte (x, y, carry, 129, 3, 0);
        IF result < 0 THEN
            RETURN BBCError (result)
        ELSIF EscapeSeen THEN
            RETURN EscapeError
        ELSE
            IF carry THEN
                IF y = 255 THEN
                ELSE
                    result := TKCALL (6, 126);
                    RETURN EscapeResult
                END
            ELSE
                RETURN x
            END
        END
    END
END ReadKey;

(* Acorn: 14B10 *)
PROCEDURE Rubout (ch : CHAR);
BEGIN
    WHILE NOT (6 IN BITSET (Tube^ [0])) DO
    END;
    Tube^ [2] := ch
END Rubout;

(* Reads a line from the keyboard. Escape gives an error, and the line is lost. Output to the
   printer is turned off meanwhile.

   FIXED (#5): it is turned back on after Escape too. It was only done at the end of a line.
   Acorn: 14B6F *)
PROCEDURE ReadLine () : INTEGER;
VAR
    ch : CHAR;
    result : INTEGER;
    streams : CARDINAL;
    first : CARDINAL;
    unused : CARDINAL;

    (* Takes the last character off the line, and off the screen. A tab may have been several
       spaces, so this works out where the rest of the line ends. "start" is the column that the
       line began at. Acorn: 14B28 *)
    PROCEDURE RubOutLast (start : CARDINAL);
    VAR
        i : CARDINAL;
        column : CARDINAL;
        unused : CARDINAL;
    BEGIN
        column := first;
        IF start # 0 THEN
            FOR i := 0 TO start - 1 DO
                REPEAT
                    INC (column)
                UNTIL (Line [i] # 11C) OR IsTab (column)
            END
        END;
        REPEAT
            Rubout (177C);
            DEC (Column)
        UNTIL Column = column;
        DEC (LineLength)
    END RubOutLast;

    (* Puts the output streams back as they were. *)
    PROCEDURE RestoreStreams;
    VAR
        ignored : INTEGER;
    BEGIN
        IF streams # 4 THEN
            ignored := TKCALL (6, 3, streams)
        END
    END RestoreStreams;

BEGIN
    result := TKCALL (6, 3, 4);
    streams := REGISTER (2);
    LineIndex := 0;
    LineLength := 0;
    first := Column;
    REPEAT
        result := ReadKey ();
        IF result < 0 THEN
            DiscardLine;
            RestoreStreams;
            RETURN result
        END;
        ch := CHAR (result);
        IF ch = 15C THEN
            ch := 12C
        END;
        IF (ORD (ch) >= 32) AND (ch # 177C) OR (ch = 11C) OR (ch = 12C) OR (ch = 4C) THEN
            IF (LineLength < 255) OR (ch = 12C) OR (ch = 4C) THEN
                Line [LineLength] := ch;
                INC (LineLength);
                IF ch # 4C THEN
                    result := PutChar (ch)
                END
            ELSE
                Rubout (7C)
            END
        ELSIF ch = 177C THEN
            IF LineLength # 0 THEN
                RubOutLast (LineLength - 1)
            END
        ELSIF ch = 25C THEN
            WHILE LineLength # 0 DO
                RubOutLast (LineLength - 1)
            END
        END
    UNTIL (ch = 12C) OR (ch = 4C);
    RestoreStreams;
    RETURN 0
END ReadLine;

(* Loses the rest of the line that was read. Acorn: 14C55 *)
PROCEDURE DiscardLine;
BEGIN
    LineLength := 0;
    LineIndex := 0
END DiscardLine;

(* Returns the next character of the line, after reading a new line if there is none. If "take" is
   false, the next call returns it again. Acorn: 14C62 *)
PROCEDURE GetFromLine (take : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
    ch : CHAR;
BEGIN
    result := 0;
    IF LineIndex >= LineLength THEN
        result := ReadLine ()
    END;
    IF result >= 0 THEN
        ch := Line [LineIndex];
        IF ch = CtrlD THEN
            DiscardLine;
            RETURN IOError (EndFile)
        ELSE
            result := ORD (ch);
            IF take THEN
                INC (LineIndex)
            END
        END
    END;
    RETURN result
END GetFromLine;

(* Acorn: 14CB6 *)
PROCEDURE PutChar (ch : CHAR) : INTEGER;
    (* Acorn: 14CA0 *)
    PROCEDURE StartNewLine;
    BEGIN
        Rubout (15C);
        Rubout (12C);
        Column := 0
    END StartNewLine;

BEGIN
    IF (ORD (ch) >= 32) AND (ch # 177C) THEN
        Rubout (ch);
        INC (Column)
    ELSIF ch = 12C THEN
        StartNewLine
    ELSIF ch = 11C THEN
        REPEAT
            Rubout (" ");
            INC (Column)
        UNTIL IsTab (Column)
    ELSIF ch = 15C THEN
        Rubout (ch);
        Column := 0
    ELSE
        IF (ch = 14C) OR (ch = 15C) THEN
            StartNewLine
        END;
        Rubout ("[");
        Rubout (Digits [ORD (ch) DIV 16]);
        Rubout (Digits [ORD (ch) MOD 16]);
        Rubout ("]");
        INC (Column, 4)
    END;
    RETURN 0
END PutChar;

(* Returns the next key. If "take" is false, the next call returns it again. Escape is only a
   character here. Acorn: 14D5E *)
PROCEDURE GetRaw (take : BOOLEAN) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    DiscardLine;
    IF KeptKey >= 0 THEN
        result := KeptKey
    ELSE
        result := ReadKey ();
        IF result = EscapeResult THEN
            result := 27
        END;
        KeptKey := result;
        IF result < 0 THEN
            RETURN result
        END
    END;
    IF take THEN
        KeptKey := -1
    END;
    RETURN result
END GetRaw;

(* Acorn: 14D93 *)
PROCEDURE PutRaw (ch : CHAR) : INTEGER;
BEGIN
    WHILE NOT (6 IN BITSET (Tube^ [0])) DO
    END;
    Tube^ [2] := ch;
    RETURN 0
END PutRaw;

(* Acorn: 14DAD *)
PROCEDURE RefuseRead (take : BOOLEAN) : INTEGER;
BEGIN
    RETURN IOError (IllegalOperation)
END RefuseRead;

(* Acorn: 14DB8 *)
PROCEDURE ReadEnd (take : BOOLEAN) : INTEGER;
BEGIN
    RETURN IOError (EndFile)
END ReadEnd;

(* Acorn: 14DC5 *)
PROCEDURE RefuseWrite (ch : CHAR) : INTEGER;
BEGIN
    RETURN IOError (IllegalOperation)
END RefuseWrite;

(* Acorn: 14DD0 *)
PROCEDURE ConsoleStream (stream : StreamBlockPtr; operation : StreamOperation; argument : WORD) :
    INTEGER;
VAR
    result : INTEGER;
    i : CARDINAL;
    capabilities : CapabilitiesPtr;
    text : String;
    x : CARDINAL;
    y : CARDINAL;
    carry : BOOLEAN;
BEGIN
    result := 0;
    CASE operation OF
        IOStreamData :
            capabilities := CapabilitiesPtr (argument);
            WITH capabilities^ DO
                CASE stream^.OpenMode OF
                    OpenIn :
                        Operations := OperationBitsSet{OPInteractive, OPInput}
                |   OpenOut :
                        Operations := OperationBitsSet{OPOutput}
                |   OpenUpdate :
                        Operations := OperationBitsSet{OPInteractive, OPInput, OPOutput, OPUpdate}
                END;
                IF NOT (UserFlag IN stream^.Status) THEN
                    Operations := Operations + OperationBitsSet{OPFiltered}
                END;
                result := OSByte (DeviceHeight, DeviceWidth, carry, 160, 9, 0)
            END
    |   IORead :
            WITH stream^ DO
                result := UserWord1 (TRUE);
                IF result < 0 THEN
                    UserWord1 := RefuseRead;
                    IF result = IOError (EndFile) THEN
                        Status := Status + StreamStatus{FileEnd}
                    END
                END
            END
    |   IOCurrentByte :
            WITH stream^ DO
                result := UserWord1 (FALSE);
                IF result < 0 THEN
                    IF result = IOError (EndFile) THEN
                        UserWord1 := ReadEnd;
                        Status := Status + StreamStatus{FileEnd}
                    ELSE
                        UserWord1 := RefuseRead
                    END
                END
            END
    |   IOWrite :
            result := stream^.UserWord2 (CHAR (argument))
    |   IOBlockRead :
            WITH stream^ DO
                i := 0;
                text := String (argument);
                LOOP
                    IF i >= CARDINAL (Param) THEN
                        EXIT
                    ELSE
                        result := UserWord1 (TRUE);
                        IF result < 0 THEN
                            EXIT
                        ELSE
                            text^ [i] := CHAR (result);
                            INC (i);
                            IF UserFlag IN Status THEN
                                IF CHAR (result) = 15C THEN
                                    EXIT
                                END
                            ELSIF CHAR (result) = 12C THEN
                                EXIT
                            END
                        END
                    END
                END;
                Param := WORD (i)
            END
    |   IOBlockWrite :
            WITH stream^ DO
                i := 0;
                text := String (argument);
                WHILE (i < CARDINAL (Param)) AND (result >= 0) DO
                    IF EscapeSeen THEN
                        result := EscapeError
                    ELSE
                        result := UserWord2 (text^ [i]);
                        IF result >= 0 THEN
                            INC (i)
                        END
                    END
                END;
                Param := WORD (i)
            END
    |   IOBytesOutstanding :
            WITH stream^ DO
                IF stream^.OpenMode = OpenOut THEN
                    result := IOError (IllegalOperation)
                ELSIF UserFlag IN Status THEN
                    result := OSByte (x, y, carry, 128, 255, 0);
                    Param := WORD (x)
                ELSE
                    Param := WORD (LineLength - LineIndex)
                END
            END
    |   IOClose, IOFlushOut :
    ELSE
        result := IOError (IllegalOperation)
    END;
    RETURN result
END ConsoleStream;

BEGIN
    DiscardLine;
    Column := 0;
    Tube := String(-16)
END Console.
