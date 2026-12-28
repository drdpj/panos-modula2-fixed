IMPLEMENTATION MODULE GlobalString;

(* Named strings that programs and the user can set, such as "CLI$Path". Names that begin with
   "SYS$" belong to Panos, and their values are worked out when they are asked for. Each name in
   the store is a byte with its length, and the name, and then its value in the same way.
   This is module 25 of Panos 1.40. *)

FROM SYSTEM IMPORT ADR;
FROM Blocks IMPORT CopyBytes;
FROM Error IMPORT EnvFacilityErrors, ErrorCode, Facility, NoRoomForResult;
FROM Failures IMPORT InitialisationFails;
FROM PanosVersion IMPORT Version;
FROM Separators IMPORT Dash;
FROM Signals IMPORT SystemSignal;
FROM Store IMPORT SystemAllocate;
FROM Strings IMPORT ConcatCC, CopyCC, LengthC;
FROM SystemTypes IMPORT String;
FROM TimeAndDate IMPORT Date, Time;
FROM Utils IMPORT BeginsWith, EqualIgnoringCase, ExtractElement;

CONST
    GlobalStringText = "GlobalString";
    SYSTimeText = "SYS$Time";
    UnsetText = "<unset>";
    SYSDateText = "SYS$Date";
    SYSVersionText = "SYS$Version";

CONST
    Beginnings = 7;
    FirstBeginning = 128; (* the character that stands for it *)

TYPE
    Prefix = RECORD
        Length : CARDINAL;
        Text : ARRAY [0..9] OF CHAR;
    END;

VAR
    StoreSize : CARDINAL;
    Buffer : String;
    Used : CARDINAL;
    Prefixes : ARRAY [1..Beginnings] OF Prefix;
    NoRoomError : INTEGER;

(* Makes an empty store with room for Size bytes. Acorn: 0A758 *)
PROCEDURE Initialise (Size : CARDINAL);
VAR
    i : CARDINAL;
    unused : CARDINAL;
    place : CARDINAL;
BEGIN
    Used := 0;
    StoreSize := Size;
    IF SystemAllocate (Buffer, Size) < 0 THEN
        InitialisationFails (GlobalStringText, "store allocation failed")
    END;
    place := 0;
    FOR i := 1 TO 7 DO
        WITH Prefixes [i] DO
            IF ExtractElement ("Context$ File$dfs:- File$ Program$ Alias$ CLI$ Link$Lib", place,
                Text) THEN
                Length := LengthC (Text)
            ELSE
                InitialisationFails (GlobalStringText, "internal inconsistency")
            END
        END
    END;
    IF SetGlobalString ("File$-", Dash) < 0 THEN
        InitialisationFails (GlobalStringText, "unexpected error")
    END;
    NoRoomError := NoRoomForResult (EnvFacility)
END Initialise;

(* Acorn: 0A80D *)
PROCEDURE GlobalError (error : EnvFacilityErrors) : INTEGER;
BEGIN
    RETURN ErrorCode (EnvFacility, ORD (error), "")
END GlobalError;

(* The same, about a name. Acorn: 0A824 *)
PROCEDURE GlobalErrorAbout (error : EnvFacilityErrors; Name : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (EnvFacility, ORD (error), Name)
END GlobalErrorAbout;

(* If a name begins with one of the usual beginnings, puts its number in place of that.
   Acorn: 0A83A *)
PROCEDURE Shorten (VAR Name : ARRAY OF CHAR);
VAR
    i : CARDINAL;
    length : CARDINAL;
    rest : CARDINAL;
BEGIN
    i := 0;
    length := LengthC (Name);
    WHILE i < 7 DO
        INC (i);
        WITH Prefixes [i] DO
            IF (length >= Length) AND BeginsWith (Text, Name) THEN
                rest := length - Length;
                CopyBytes (rest, ADR (Name [Length]), ADR (Name [1]));
                Name [0] := CHAR (128 + i - 1);
                Name [1 + rest] := 0C;
                RETURN
            END
        END
    END
END Shorten;

(* Puts back the beginning of a name. Returns FALSE if there isn't room for it.

   FIXED (#37): a name that begins with a character from 135 up stays as it is, as no beginning
   has that number. It got one from past the end of the table. Acorn: 0A8AD *)
PROCEDURE Lengthen (VAR Name : ARRAY OF CHAR) : BOOLEAN;
VAR
    length : CARDINAL;
BEGIN
    IF (ORD (Name [0]) >= 128) AND (ORD (Name [0]) < 128 + Beginnings) THEN
        length := LengthC (Name) - 1;
        WITH Prefixes [ORD (Name [0]) - 128 + 1] DO
            IF length + Length > (HIGH (Name) + 1) THEN
                RETURN FALSE
            END;
            CopyBytes (length, ADR (Name [1]), ADR (Name [0]));
            Name [length] := 0C;
            ConcatCC (Text, Name, Name)
        END
    END;
    RETURN TRUE
END Lengthen;

(* Does this name belong to Panos? If so, the value isn't in the store. Acorn: 0A927 *)
PROCEDURE IsReserved (Name : ARRAY OF CHAR) : BOOLEAN;
BEGIN
    RETURN BeginsWith ("SYS$", Name)
END IsReserved;

(* Finds where a name is in the store. Capitals and small letters are the same. Acorn: 0A93D *)
PROCEDURE Find (Name : ARRAY OF CHAR; VAR Place : CARDINAL) : BOOLEAN;
VAR
    ch : CHAR;
    size : CARDINAL;
    stored : CHAR;
    length : CARDINAL;
    found : BOOLEAN;
    i : CARDINAL;
    j : CARDINAL;
BEGIN
    Shorten (Name);
    length := LengthC (Name);
    Place := 0;
    i := 0;
    found := FALSE;
    WHILE (i < Used) AND NOT found DO
        Place := i;
        size := ORD (Buffer^ [i]);
        INC (i);
        IF size = length THEN
            j := 0;
            LOOP
                IF j = size THEN
                    EXIT
                END;
                stored := Buffer^ [i];
                ch := Name [j];
                IF ("A" <= stored) AND (stored <= "Z") THEN
                    stored := CHAR (ORD (stored) + 32)
                END;
                IF ("A" <= ch) AND (ch <= "Z") THEN
                    ch := CHAR (ORD (ch) + 32)
                END;
                IF stored # ch THEN
                    EXIT
                END;
                INC (j);
                INC (i)
            END;
            found := j = size;
            i := Place + size + 1
        ELSE
            INC (i, size)
        END;
        i := ORD (Buffer^ [i]) + i + 1
    END;
    RETURN found
END Find;

(* Takes a name and its value out of the store. Acorn: 0AA19 *)
PROCEDURE Remove (Place : CARDINAL);
VAR
    both : CARDINAL;
    nameSize : CARDINAL;
    valueSize : CARDINAL;
    after : CARDINAL;
BEGIN
    nameSize := ORD (Buffer^ [Place]) + 1;
    valueSize := ORD (Buffer^ [nameSize + Place]) + 1;
    both := valueSize + nameSize;
    after := Used - (both + Place);
    CopyBytes (after, ADR (Buffer^ [both + Place]), ADR (Buffer^ [Place]));
    DEC (Used, both)
END Remove;

(* Puts a name and its value at the end of the store. Returns FALSE if there isn't room.
   Acorn: 0AA5E *)
PROCEDURE Add (Name, Value : ARRAY OF CHAR) : BOOLEAN;
VAR
    length : CARDINAL;
    place : CARDINAL;
    valueLength : CARDINAL;
    both : CARDINAL;
BEGIN
    Shorten (Name);
    length := LengthC (Name);
    valueLength := LengthC (Value);
    both := valueLength + length + 2;
    IF (valueLength > 255) OR (length > 255) THEN
        RETURN FALSE
    ELSE
        IF both > StoreSize - Used THEN
            RETURN FALSE
        END;
        place := Used;
        INC (Used, both);
        Buffer^ [place] := CHAR (length);
        CopyBytes (length, ADR (Name [0]), ADR (Buffer^ [place + 1]));
        INC (place, 1 + length);
        Buffer^ [place] := CHAR (valueLength);
        CopyBytes (valueLength, ADR (Value [0]), ADR (Buffer^ [place + 1]));
        RETURN TRUE
    END
END Add;

(* Gets a name or a value from the store. Returns FALSE if there isn't room for it. Acorn: 0AB03 *)
PROCEDURE GetText (VAR Text : ARRAY OF CHAR; Place : CARDINAL) : BOOLEAN;
VAR
    length : CARDINAL;
    unused : CARDINAL;
BEGIN
    length := ORD (Buffer^ [Place]);
    IF length > (HIGH (Text) + 1) THEN
        RETURN FALSE
    ELSE
        CopyBytes (length, ADR (Buffer^ [Place + 1]), ADR (Text [0]));
        IF length = (HIGH (Text) + 1) THEN
        ELSE
            Text [length] := 0C
        END;
        RETURN TRUE
    END
END GetText;

(* Works out the value of a name that belongs to Panos. Returns FALSE if there is no such name.
   Length is 0 if there isn't room for the value. Acorn: 0AB4A *)
PROCEDURE GetReserved (Name : ARRAY OF CHAR; VAR Value : ARRAY OF CHAR; VAR Length : CARDINAL) :
    BOOLEAN;
VAR
    unused : CARDINAL;
    buffer : ARRAY [0..31] OF CHAR;
BEGIN
    Length := 0;
    IF EqualIgnoringCase (SYSTimeText, Name) THEN
        IF Time (buffer, Length) >= 0 THEN
            buffer [Length] := 0C
        ELSE
            buffer := UnsetText;
            Length := 7
        END
    ELSIF EqualIgnoringCase (SYSDateText, Name) THEN
        IF Date (buffer, Length) >= 0 THEN
            buffer [Length] := 0C
        ELSE
            buffer := UnsetText;
            Length := 7
        END
    ELSIF EqualIgnoringCase (SYSVersionText, Name) THEN
        CopyCC (Version, buffer)
    ELSE
        RETURN FALSE
    END;
    IF Length = 0 THEN
        Length := LengthC (buffer)
    END;
    IF Length > (HIGH (Value) + 1) THEN
        Length := 0
    ELSE
        CopyCC (buffer, Value)
    END;
    RETURN TRUE
END GetReserved;

(* Gets the value of a name. Acorn: 0AC4A *)
PROCEDURE GetGlobalString (VAR EnvValue: ARRAY OF CHAR;
                           VAR EnvValueLength: CARDINAL;
                           EnvName : ARRAY OF CHAR): INTEGER;
VAR
    place : CARDINAL;
BEGIN
    IF IsReserved (EnvName) AND GetReserved (EnvName, EnvValue, EnvValueLength) THEN
        IF EnvValueLength = 0 THEN
            RETURN NoRoomError
        END;
        RETURN 0
    END;
    IF Find (EnvName, place) THEN
        place := ORD (Buffer^ [place]) + place + 1;
        IF GetText (EnvValue, place) THEN
            EnvValueLength := LengthC (EnvValue);
            RETURN 0
        END;
        RETURN NoRoomError
    END;
    RETURN GlobalErrorAbout (EnvVarNotFound, EnvName)
END GetGlobalString;

(* FIXED (#38): if there isn't room for the new value, the old one is kept. It was lost.
   Acorn: 0ACD1 *)
PROCEDURE SetGlobalString (EnvName, EnvValue: ARRAY OF CHAR): INTEGER;
VAR
    place : CARDINAL;
    length : CARDINAL;
    oldLength : CARDINAL;
BEGIN
    IF IsReserved (EnvName) THEN
        RETURN GlobalErrorAbout (CantSetReservedString, EnvName)
    END;
    IF Find (EnvName, place) THEN
        length := LengthC (EnvValue);
        oldLength := ORD (Buffer^ [ORD (Buffer^ [place]) + place + 1]);
        IF (length > 255) OR (length > StoreSize - Used + oldLength) THEN
            RETURN GlobalError (NoRoom)
        END;
        Remove (place)
    END;
    IF Add (EnvName, EnvValue) THEN
        RETURN 0
    END;
    RETURN GlobalError (NoRoom)
END SetGlobalString;

(* Removes a name. Acorn: 0AD1D *)
PROCEDURE DeleteGlobalString (Name: ARRAY OF CHAR): INTEGER;
VAR
    place : CARDINAL;
BEGIN
    IF IsReserved (Name) THEN
        RETURN GlobalErrorAbout (CantDeleteReservedString, Name)
    END;
    IF Find (Name, place) THEN
        Remove (place);
        RETURN 0
    END;
    RETURN GlobalErrorAbout (EnvVarNotFound, Name)
END DeleteGlobalString;

(* Gets a name by its number, which starts at 0. Setting or deleting any string can change the
   numbers. Fails if there are no more. Acorn: 0ADCF *)
PROCEDURE GetGlobalStringName (VAR Name: ARRAY OF CHAR;
                               VAR NameLength: CARDINAL;
                                   index: CARDINAL): INTEGER;
VAR
    place : CARDINAL;

    (* The names that belong to Panos come after all the others. Acorn: 0AD5D *)
    PROCEDURE ReservedName (Index : CARDINAL; VAR Name : ARRAY OF CHAR; VAR NameLength : CARDINAL)
        : INTEGER;
    VAR
        length : CARDINAL;
        buffer : ARRAY [0..11] OF CHAR;
    BEGIN
        CASE Index OF
            0 :
                buffer := SYSTimeText
        |   1 :
                buffer := SYSDateText
        |   2 :
                buffer := SYSVersionText
        ELSE
            RETURN GlobalError (EnvVarNotFound)
        END;
        length := LengthC (buffer);
        IF length > (HIGH (Name) + 1) THEN
            RETURN NoRoomError
        END;
        CopyCC (buffer, Name);
        NameLength := length;
        RETURN 0
    END ReservedName;

BEGIN
    place := 0;
    WHILE (index # 0) AND (place < Used) DO
        INC (place, ORD (Buffer^ [place]) + 1);
        INC (place, ORD (Buffer^ [place]) + 1);
        DEC (index)
    END;
    IF place >= Used THEN
        RETURN ReservedName (index, Name, NameLength)
    END;
    IF GetText (Name, place) AND Lengthen (Name) THEN
        NameLength := LengthC (Name);
        RETURN 0
    END;
    RETURN NoRoomError
END GetGlobalStringName;

(* Returns the length of the value. Acorn: 0AE44 *)
PROCEDURE XGetGlobalString (VAR EnvValue: ARRAY OF CHAR;
                            EnvName : ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := GetGlobalString (EnvValue, length, EnvName);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN length
END XGetGlobalString;

(* Acorn: 0AE6B *)
PROCEDURE XDeleteGlobalString (Name: ARRAY OF CHAR);
VAR
    result : INTEGER;
BEGIN
    result := DeleteGlobalString (Name);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END
END XDeleteGlobalString;

(* Acorn: 0AE86 *)
PROCEDURE XSetGlobalString (EnvName, EnvValue: ARRAY OF CHAR);
VAR
    result : INTEGER;
BEGIN
    result := SetGlobalString (EnvName, EnvValue);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END
END XSetGlobalString;

(* Acorn: 0AEA7 *)
PROCEDURE XGetGlobalStringName (VAR Name: ARRAY OF CHAR;
                                VAR NameLength: CARDINAL;
                                   index: CARDINAL);
VAR
    result : INTEGER;
BEGIN
    result := GetGlobalStringName (Name, NameLength, index);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END
END XGetGlobalStringName;

BEGIN

END GlobalString.
