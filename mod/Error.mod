IMPLEMENTATION MODULE Error;

(* The numbers of errors, and their messages. The texts of the messages are in a file, "!PError". A
   "%" in one stands for the error's information, which is kept for the last five errors that
   had any.
   This is module 4 of Panos 1.40. *)

FROM SYSTEM IMPORT ADR, REGISTER, TKCALL;
FROM Convert IMPORT CardinalToString;
FROM Failures IMPORT InitialisationFails;
FROM Fields IMPORT Extract, Insert;
FROM File IMPORT GetFileInformation, LoadFile, OSFileArray;
FROM Signals IMPORT SystemSignal;
FROM Store IMPORT SystemAllocate, SystemDeallocate, SystemDeallocateTop;
FROM Strings IMPORT ConcatCC, CopyCC, LengthC, LengthS;
FROM SystemTypes IMPORT String;
FROM TimeAndDate IMPORT TimeStamp;

CONST
    ErrorTextFileText = "Error text file has incorrect format";

CONST
    Remembered = 5; (* errors whose information is kept *)

TYPE
    CommonErrors = (NoCommonError, ResultTooLong); (* The names are ours. *)
    TextPointer = POINTER TO ARRAY [0..3FFFFFFEH] OF CHAR;
    PackedText = POINTER TO RECORD
        Code : CHAR;
        Facility : CHAR;
        Text : ARRAY [0..255] OF CHAR; (* the first is its length *)
    END;
    Information = RECORD
        Number : INTEGER; (* of the error *)
        Text : String;
    END;

VAR
    Next : CARDINAL; (* where the next error's information goes *)
    Texts : TextPointer;
    TextCount : CARDINAL;
    Kept : ARRAY [1..Remembered] OF Information;
    BBCText : ARRAY [0..1] OF CHAR; (* a packed text that is only a "%" *)
    NoInfo : CHAR;

(* Loads the texts, from the current directory or else from the root of the disc. If there are
   none, Panos stops. The name is ours. Acorn: 00385 *)
PROCEDURE LoadTexts;
VAR
    unused : CARDINAL;
    length : CARDINAL;

    (* The name is ours. Acorn: 001B0 *)
    PROCEDURE FailToStart (cause : ARRAY OF CHAR);
    BEGIN
        InitialisationFails ("Error", cause)
    END FailToStart;

    (* Reads a whole file. Returns FALSE if it can't be read. Acorn: 001C5 *)
    PROCEDURE ReadFile (name : ARRAY OF CHAR; VAR address : TextPointer; VAR length : CARDINAL) :
        BOOLEAN;
    VAR
        result : INTEGER;
        block : OSFileArray;
        stamp : TimeStamp;
    BEGIN
        result := GetFileInformation (block, stamp, name);
        IF result < 0 THEN
        ELSE
            length := block [2];
            result := SystemAllocate (address, length);
            IF result < 0 THEN
            ELSE
                result := LoadFile (name, length, address)
            END
        END;
        RETURN result >= 0
    END ReadFile;

    (* Packs the messages of the file, each in the place of its line. Lines that don't begin with
       four hexadecimal digits are comments. Panos can't go on if one line is wrong. Acorn: 0027F
       *)
    PROCEDURE PackTexts (texts : TextPointer; length : CARDINAL);
    VAR
        from : CARDINAL;
        ch : CHAR;
        to : CARDINAL;
        unused : CARDINAL;
        number : CARDINAL;
        end : CARDINAL;
        digit : CARDINAL;
        sizePlace : CARDINAL;
        size : CARDINAL;

        (* Gets the value of a hexadecimal digit. Returns FALSE if it isn't one. Acorn: 00228 *)
        PROCEDURE HexDigit (ch : CHAR; VAR value : CARDINAL) : BOOLEAN;
        BEGIN
            value := ORD (ch);
            IF ("0" <= ch) AND (ch <= "9") THEN
                DEC (value, 48)
            ELSIF ("A" <= ch) AND (ch <= "F") THEN
                DEC (value, 55)
            ELSIF ("a" <= ch) AND (ch <= "f") THEN
                DEC (value, 87)
            ELSE
                value := 0;
                RETURN FALSE
            END;
            RETURN TRUE
        END HexDigit;

    BEGIN
        from := 0;
        to := 0;
        TextCount := 0;
        WHILE from < length DO
            IF HexDigit (texts^ [from], digit) THEN
                number := digit;
                end := from + 4;
                INC (from);
                WHILE from < end DO
                    IF (from = length) OR NOT HexDigit (texts^ [from], digit) THEN
                        FailToStart (ErrorTextFileText)
                    END;
                    number := number * 16 + digit;
                    INC (from)
                END;
                texts^ [to] := CHAR (number MOD 256);
                INC (to);
                texts^ [to] := CHAR (number DIV 256);
                INC (to);
                sizePlace := to;
                INC (to);
                size := 0;
                LOOP
                    IF from = length THEN
                        EXIT
                    ELSE
                        ch := texts^ [from];
                        INC (from);
                        IF ch = 12C THEN
                            EXIT
                        ELSE
                            INC (size);
                            IF size > 255 THEN
                                FailToStart (ErrorTextFileText)
                            END;
                            texts^ [to] := ch;
                            INC (to)
                        END
                    END
                END;
                texts^ [sizePlace] := CHAR (size);
                INC (TextCount)
            ELSE
                REPEAT
                    ch := texts^ [from];
                    INC (from)
                UNTIL (from = length) OR (ch = 12C)
            END
        END;
        IF to < length - 16 THEN
            SystemDeallocateTop (texts, ADR (texts^ [to]))
        END
    END PackTexts;

BEGIN
    IF NOT ReadFile ("!PError", Texts, length) AND NOT ReadFile ("$.!PError", Texts, length) THEN
        FailToStart ("Could not load error text file")
    END;
    PackTexts (Texts, length)
END LoadTexts;

(* Returns the number for an error. If info isn't empty, it is kept as the error's information. The
   BBC Micro's own message goes before it for the BBC's errors. Acorn: 003D0 *)
PROCEDURE ErrorCode (facility : Facility; code : CARDINAL; info : ARRAY OF CHAR) : INTEGER;
VAR
    i : CARDINAL;
    length : CARDINAL;
    j : CARDINAL;
    number : CARDINAL;
    used : CARDINAL;
    result : INTEGER;
    buffer : ARRAY [0..99] OF CHAR;
BEGIN
    number := code MOD 512 + 0F0000E00H + ORD (facility) * 4096 + ORD (facility) * 100000H;
    IF facility = BBCFacility THEN
        result := TKCALL (31, ADR (buffer [0]), 100);
        used := REGISTER (2);
        IF used < 100 THEN
            buffer [used] := 0C
        END;
        length := LengthC (info);
        IF (length # 0) AND (used + 2 <= 100) THEN
            buffer [used] := ":";
            buffer [used + 1] := " ";
            i := used + 2;
            j := 0;
            WHILE (i < 100) AND (j < length) DO
                buffer [i] := info [j];
                INC (j);
                INC (i)
            END;
            IF i < 100 THEN
                buffer [i] := 0C
            END
        END;
        RETURN SetErrorInformation (number, buffer)
    END;
    IF info [0] # 0C THEN
        RETURN SetErrorInformation (number, info)
    END;
    RETURN number
END ErrorCode;

(* The error of a facility whose caller gave too little room for a result. The name is ours.
   Acorn: 004B9 *)
PROCEDURE NoRoomForResult (facility : Facility) : INTEGER;
BEGIN
    RETURN ORD (reservedFacility) * 1000H + (ORD (ResultTooLong) + 0F0000E00H)
           + ORD (facility) * 100000H
END NoRoomForResult;

(* Makes an error from the number of one of the BBC Micro's. The name is ours. Acorn: 004DB *)
PROCEDURE BBCErrorAbout (number : CARDINAL; info : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (BBCFacility, number MOD 256, info)
END BBCErrorAbout;

(* The name is ours. 0.12 called it BBCError. Acorn: 004F9 *)
PROCEDURE BBCError (number : CARDINAL) : INTEGER;
BEGIN
    RETURN BBCErrorAbout (number, "")
END BBCError;

(* Adds a number to the end of a text. Acorn: 0050C *)
PROCEDURE CopyNumber (number, base : CARDINAL; VAR text : ARRAY OF CHAR);
VAR
    result : INTEGER;
    buffer : ARRAY [0..10] OF CHAR;
    length : CARDINAL;
BEGIN
    result := CardinalToString (buffer, length, number, base);
    ConcatCC (text, buffer, text)
END CopyNumber;

(* An error of Error's own. The name is ours. Acorn: 00549 *)
PROCEDURE OwnError (error : ErrorFacilityErrors) : INTEGER;
BEGIN
    RETURN ErrorCode (ErrorFacility, ORD (error), "")
END OwnError;

(* Finds the message for an error, or returns NIL. Acorn: 00560 *)
PROCEDURE FindText (facility, code : CARDINAL) : String;
VAR
    entry : TextPointer;
    i : CARDINAL;
    wantedFacility : CHAR;
    wanted : CHAR;
BEGIN
    IF facility = 14 THEN
        facility := 13
    END;
    IF facility = 12 THEN
        RETURN ADR (BBCText [0])
    ELSE
        wantedFacility := CHAR (facility);
        wanted := CHAR (code);
        i := 1;
        entry := Texts;
        WHILE i <= TextCount DO
            IF (entry^ [0] = wanted) AND (entry^ [1] = wantedFacility) THEN
                RETURN ADR (entry^ [2])
            ELSE
                entry := TextPointer (ADR (entry^ [3]) + ORD (entry^ [2]));
                INC (i)
            END
        END;
        RETURN NIL
    END
END FindText;

(* Copies as much of a text as there is room for, and says how much that is. Acorn: 005BE *)
PROCEDURE CopyPart (from : ARRAY OF CHAR; length : CARDINAL; VAR to : ARRAY OF CHAR;
                    VAR copied : CARDINAL);
VAR
    i : CARDINAL;
    room : CARDINAL;
BEGIN
    copied := length;
    room := HIGH (to) + 1;
    IF room < copied THEN
        copied := room
    END;
    i := 0;
    WHILE i < copied DO
        to [i] := from [i];
        INC (i)
    END;
    IF i < room THEN
        to [i] := 0C
    END
END CopyPart;

(* Finds what is kept with an error, or NIL. An error's number says which of the last five it is,
   in bits 28 to 30. Acorn: 005FA *)
PROCEDURE FindInformation (error : INTEGER; VAR info : String) : INTEGER;
VAR
    which : CARDINAL;
BEGIN
    IF error < 0 THEN
    ELSE
        RETURN OwnError (NotAnErrorCode)
    END;
    which := Extract (error, 28, 30);
    IF (which < 1) OR (which > 5) THEN
        info := NIL;
        RETURN OwnError (NoInformation)
    ELSE
        Insert (error, 20, 27, 0);
        WITH Kept [which] DO
            IF Number = error THEN
                info := Text
            ELSE
                info := NIL
            END
        END;
        RETURN 0
    END
END FindInformation;

(* Gets only the information that is kept with an error. If there was some, but others have
   replaced it, the text is empty and the result is still 0. Acorn: 0065E *)
PROCEDURE GetErrorInformation (VAR Info      : ARRAY OF CHAR;
                               VAR InfoLength: CARDINAL;
                                       Error : INTEGER) : INTEGER;
VAR
    result : INTEGER;
    text : String;
BEGIN
    result := FindInformation (Error, text);
    IF (result < 0) OR (text = NIL) THEN
        Info [0] := 0C;
        InfoLength := 0
    ELSE
        CopyPart (text^, LengthS (text), Info, InfoLength)
    END;
    RETURN result
END GetErrorInformation;

(* Returns the length. Acorn: 006A2 *)
PROCEDURE XGetErrorInformation (VAR Info : ARRAY OF CHAR; Error : INTEGER) : CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := GetErrorInformation (Info, length, Error);
    IF result < 0 THEN
        SystemSignal (result, 3)
    END;
    RETURN length
END XGetErrorInformation;

(* Makes the message for an error that has no text, such as "Error 16_1F".

   FIXED (#26): a '%' in the text stands for all of the information. One in the information divided
   it, so if a name had one, the message had only the part before it. No text has two.
   Acorn: 00854 *)
PROCEDURE GetErrorMessage(VAR DetectFacility: ARRAY OF CHAR;
                          VAR Length1       : CARDINAL;
                          VAR InterFacility : ARRAY OF CHAR;
                          VAR Length2       : CARDINAL;
                          VAR Message       : ARRAY OF CHAR;
                          VAR Length3       : CARDINAL;
                          ErrorCode         : INTEGER) : INTEGER;
VAR
    detector : CARDINAL;
    interested : CARDINAL;
    code : CARDINAL;
    text : String;
    info : String;
    result : INTEGER;
    ch : CHAR;
    i : CARDINAL;
    j : CARDINAL;
    name : ARRAY [0..23] OF CHAR;

    (* A program's own facilities all have one name. Acorn: 006C6 *)
    PROCEDURE FacilityAt (number : CARDINAL) : CARDINAL;
    BEGIN
        IF number > ORD (TheLargestFacility) THEN
            IF number = 255 THEN
                RETURN 20
            END;
            RETURN 21
        END;
        RETURN number
    END FacilityAt;

    (* Adds a character to the message, if there is room. Acorn: 006EE *)
    PROCEDURE Put (ch : CHAR);
    BEGIN
        IF Length3 > HIGH (Message) THEN
        ELSE
            Message [Length3] := ch;
            INC (Length3)
        END
    END Put;

    (* Acorn: 0071B *)
    PROCEDURE FacilityName (facility : CARDINAL; VAR name : ARRAY OF CHAR);
    VAR
        buffer : ARRAY [0..11] OF CHAR;
    BEGIN
        CASE facility OF
            0 :
                buffer := "32000"
        |   1 :
                buffer := "Convert"
        |   2 :
                buffer := "Store"
        |   19 :
                buffer := "Wild"
        |   3 :
                buffer := "IO"
        |   4 :
                buffer := "Loader"
        |   5 :
                buffer := "Random"
        |   6 :
                buffer := "Time"
        |   9 :
                buffer := "GlobalString"
        |   10 :
                buffer := "Control"
        |   16 :
                buffer := "Panos"
        |   12 :
                buffer := "BBC"
        |   20 :
                buffer := "User"
        |   13 :
                buffer := "KeyString"
        |   14 :
                buffer := "Parameter"
        |   15 :
                buffer := "File"
        |   7 :
                buffer := "Exception"
        |   8 :
                buffer := "Event"
        |   17 :
                buffer := "Command"
        |   18 :
                buffer := "Error"
        ELSE
            buffer := "<unknown>"
        END;
        CopyCC (buffer, name)
    END FacilityName;

BEGIN
    detector := FacilityAt (Extract (ErrorCode, 12, 19));
    interested := FacilityAt (Extract (ErrorCode, 20, 27));
    code := Extract (ErrorCode, 0, 8);
    IF (detector = 16) AND (interested # 16) THEN
        FacilityName (interested, name)
    ELSE
        FacilityName (detector, name)
    END;
    CopyPart (name, LengthC (name), DetectFacility, Length1);
    FacilityName (interested, name);
    CopyPart (name, LengthC (name), InterFacility, Length2);
    text := FindText (detector, code);
    IF text = NIL THEN
        name := "Error ";
        CopyNumber (code, 16, name);
        CopyPart (name, LengthC (name), Message, Length3)
    ELSE
        result := FindInformation (ErrorCode, info);
        IF (result < 0) OR (info = NIL) THEN
            info := ADR (NoInfo)
        END;
        Length3 := 0;
        name := "<unknown>";
        FOR j := 1 TO ORD (text^ [0]) DO
            ch := text^ [j];
            IF ch # "%" THEN
                Put (ch)
            ELSE
                i := 0;
                IF info^ [0] = 0C THEN
                    WHILE name [i] # 0C DO
                        Put (name [i]);
                        INC (i)
                    END
                ELSE
                    WHILE info^ [i] # 0C DO
                        Put (info^ [i]);
                        INC (i)
                    END
                END
            END
        END;
        IF Length3 <= HIGH (Message) THEN
            Message [Length3] := 0C
        END
    END;
    RETURN 0
END GetErrorMessage;

(* Returns the length of the facility's name. Acorn: 00A24 *)
PROCEDURE XGetErrorMessage(VAR DetectFacility: ARRAY OF CHAR;
                           VAR InterFacility : ARRAY OF CHAR;
                           VAR Length2       : CARDINAL;
                           VAR Message       : ARRAY OF CHAR;
                           VAR Length3       : CARDINAL;
                           ErrorCode         : INTEGER) : CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := GetErrorMessage (DetectFacility, length, InterFacility, Length2, Message, Length3,
        ErrorCode);
    IF result < 0 THEN
        SystemSignal (result, 9)
    END;
    RETURN length
END XGetErrorMessage;

(* Keeps a text as an error's information, in place of the oldest. Returns the error with its
   new number. If the text is empty, or the heap is full, nothing is kept. Acorn: 00A5E *)
PROCEDURE SetErrorInformation (Error: INTEGER;
                               Info : ARRAY OF CHAR) : INTEGER;
VAR
    text : String;
    i : CARDINAL;
    length : CARDINAL;
    unused : CARDINAL;
BEGIN
    length := LengthC (Info);
    IF (length = 0) OR (SystemAllocate (text, length + 1) < 0) THEN
        Insert (Error, 28, 30, 7);
        RETURN Error
    END;
    i := 0;
    WHILE i < length DO
        text^ [i] := Info [i];
        INC (i)
    END;
    text^ [i] := 0C;
    Insert (Error, 28, 30, Next);
    WITH Kept [Next] DO
        IF Text # NIL THEN
            SystemDeallocate (Text)
        END;
        Text := text;
        Number := Error;
        Insert (Number, 20, 27, 0)
    END;
    Next := Next MOD 5 + 1;
    RETURN Error
END SetErrorInformation;

(* Forgets all information. "dispose" is false only when Panos starts, as then there is nothing to
   give back. Acorn: 00AFE *)
PROCEDURE ForgetAll (dispose : BOOLEAN);
VAR
    i : CARDINAL;
BEGIN
    FOR i := 1 TO 5 DO
        WITH Kept [i] DO
            Number := 0;
            IF dispose AND (Text # NIL) THEN
                SystemDeallocate (Text)
            END;
            Text := NIL
        END
    END;
    Next := 1
END ForgetAll;

(* Acorn: 00B34 *)
PROCEDURE ClearErrorInformationCache;
BEGIN
    ForgetAll (TRUE)
END ClearErrorInformationCache;

BEGIN
    BBCText [0] := 1C;
    BBCText [1] := "%";
    NoInfo := 0C;
    ForgetAll (FALSE)
END Error.
