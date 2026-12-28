IMPLEMENTATION MODULE Convert;

(* Numbers and Booleans to and from strings. This is module 36 of Panos 1.40.

   A number can begin with its base, as in 16_FF. Without one it is in base 10. *)

FROM SYSTEM IMPORT MAXCARD, MAXINT;
FROM Error IMPORT ConvertFacilityErrors, ErrorCode, Facility, NoRoomForResult;
FROM Signals IMPORT SystemSignal;
FROM Strings IMPORT CopyCC, LengthC;
FROM Utils IMPORT EqualIgnoringCase;

CONST
    LowestBase = 2;
    HighestBase = 36;

VAR
    (* The text of the number that is being converted. The longest has a sign, a base and 32
       digits. *)
    Buffer : ARRAY [0..35] OF CHAR;
    BufferIndex : CARDINAL;

(* Acorn: 10684 *)
PROCEDURE ConvError (error : ConvertFacilityErrors) : INTEGER;
BEGIN
    RETURN ErrorCode (StrToIntFacility, ORD (error), "")
END ConvError;

(* The character for a digit. The caller makes sure that it is in the base. Acorn: 10698 *)
PROCEDURE PrintChar (number : CARDINAL) : CHAR;
VAR
    ch : CHAR;
BEGIN
    IF (0 <= number) AND (number <= 9) THEN
        ch := CHAR (ORD ("0") + number)
    ELSE
        ch := CHAR (ORD ("A") + number - 10)
    END;
    RETURN ch
END PrintChar;

(* Puts a number at the end of what is in the buffer. Acorn: 106C9 *)
PROCEDURE PutDigits (number : CARDINAL; base : CARDINAL);
BEGIN
    IF number >= base THEN
        PutDigits (number DIV base, base)
    END;
    Buffer [BufferIndex] := PrintChar (number MOD base);
    INC (BufferIndex)
END PutDigits;

(* Reads a number without a sign from S, starting at index.

   FAULT: only one base should be allowed. The check for a second one never works, as nothing sets
   baseFound. So 10_16_FF is accepted, as 255. Acorn: 106FF *)
PROCEDURE GetCard (VAR S : ARRAY OF CHAR; index : CARDINAL; VAR Number : CARDINAL) : INTEGER;
VAR
    base : CARDINAL;
    digit : CARDINAL;
    digitFound : BOOLEAN; (* since the start, or since the base *)
    baseFound : BOOLEAN;
    ch : CHAR;
BEGIN
    Number := 0;
    base := 10;
    baseFound := FALSE;
    digitFound := FALSE;
    LOOP
        IF index > HIGH (S) THEN
            EXIT
        END;
        ch := S [index];
        IF ch = 0C THEN
            EXIT
        END;
        IF ("0" <= ch) AND (ch <= "9") THEN
            digit := ORD (ch) - ORD ("0");
            digitFound := TRUE
        ELSIF ("A" <= ch) AND (ch <= "Z") THEN
            digit := ORD (ch) - ORD ("A") + 10;
            digitFound := TRUE
        ELSIF ("a" <= ch) AND (ch <= "z") THEN
            digit := ORD (ch) - ORD ("a") + 10;
            digitFound := TRUE
        ELSIF ch = "_" THEN
            IF NOT digitFound OR baseFound THEN
                RETURN ConvError (BadNumberString)
            END;
            base := Number;
            Number := 0;
            digitFound := FALSE;
            IF NOT ((LowestBase <= base) AND (base <= HighestBase)) THEN
                RETURN ConvError (NumberNotInBase)
            END
        ELSE
            RETURN ConvError (BadNumberString)
        END;
        IF digitFound THEN
            IF digit >= base THEN
                RETURN ConvError (BadNumberString)
            END;
            IF (MAXCARD - digit) DIV base < Number THEN
                RETURN ConvError (Overflow)
            END;
            Number := Number * base + digit
        END;
        INC (index)
    END;
    IF digitFound THEN
        RETURN 0
    ELSE
        RETURN ConvError (BadNumberString)
    END
END GetCard;

(* Acorn: 10819 *)
PROCEDURE StringToInteger (VAR Number : INTEGER; VAR S : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    index : CARDINAL;
    sign : INTEGER;
    number : CARDINAL;
BEGIN
    index := 0;
    sign := 1;
    CASE S [0] OF
        "+" :
            INC (index)
    |   "-" :
            sign := -1;
            INC (index)
    ELSE
    END;
    result := GetCard (S, index, number);
    IF result < 0 THEN
        RETURN result
    END;
    IF (sign < 0) AND (number > 80000000H) OR (sign > 0) AND (number > MAXINT) THEN
        RETURN ConvError (Overflow)
    END;
    Number := sign * INTEGER (number);
    RETURN 0
END StringToInteger;

(* Acorn: 10884 *)
PROCEDURE StringToCardinal (VAR Number : CARDINAL; VAR S : ARRAY OF CHAR) : INTEGER;
VAR
    index : CARDINAL;
BEGIN
    index := 0;
    CASE S [0] OF
        "+" :
            INC (index)
    |   "-" :
            RETURN ConvError (BadNumberString)
    ELSE
    END;
    RETURN GetCard (S, index, Number)
END StringToCardinal;

(* FIXED (#7): if S is too short for the number, this returns an error, as CardinalToString does.
   CopyCC stopped the program. Acorn: 108BC *)
PROCEDURE IntegerToString (VAR S : ARRAY OF CHAR; VAR Slength : CARDINAL;
                           Number : INTEGER; Base : CARDINAL) : INTEGER;
BEGIN
    BufferIndex := 0;
    IF NOT ((LowestBase <= Base) AND (Base <= HighestBase)) THEN
        RETURN ConvError (BadBase)
    END;
    IF Number < 0 THEN
        Number := -Number;
        Buffer [BufferIndex] := "-";
        INC (BufferIndex)
    END;
    IF Base # 10 THEN
        PutDigits (Base, 10);
        Buffer [BufferIndex] := "_";
        INC (BufferIndex)
    END;
    PutDigits (Number, Base);
    Buffer [BufferIndex] := 0C;
    IF BufferIndex > HIGH (S) + 1 THEN
        RETURN NoRoomForResult (StrToIntFacility)
    END;
    CopyCC (Buffer, S);
    Slength := BufferIndex;
    RETURN 0
END IntegerToString;

(* Acorn: 10937 *)
PROCEDURE CardinalToString (VAR S : ARRAY OF CHAR; VAR Slength : CARDINAL;
                            Number : CARDINAL; Base : CARDINAL) : INTEGER;
BEGIN
    BufferIndex := 0;
    IF NOT ((LowestBase <= Base) AND (Base <= HighestBase)) THEN
        RETURN ConvError (BadBase)
    END;
    IF Base # 10 THEN
        PutDigits (Base, 10);
        Buffer [BufferIndex] := "_";
        INC (BufferIndex)
    END;
    PutDigits (Number, Base);
    Buffer [BufferIndex] := 0C;
    IF BufferIndex > HIGH (S) + 1 THEN
        RETURN NoRoomForResult (StrToIntFacility)
    END;
    CopyCC (Buffer, S);
    Slength := BufferIndex;
    RETURN 0
END CardinalToString;

(* Acorn: 109AE *)
PROCEDURE BooleanToString (VAR S : ARRAY OF CHAR; VAR Slength : CARDINAL;
                           B : BOOLEAN) : INTEGER;
BEGIN
    IF B THEN
        CopyCC ("True", S)
    ELSE
        CopyCC ("False", S)
    END;
    Slength := LengthC (S);
    RETURN 0
END BooleanToString;

(* Acorn: 109E6 *)
PROCEDURE StringToBoolean (VAR B : BOOLEAN; S : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := 0;
    IF EqualIgnoringCase ("True", S) THEN
        B := TRUE
    ELSIF EqualIgnoringCase ("False", S) THEN
        B := FALSE
    ELSE
        result := ConvError (BadBooleanString)
    END;
    RETURN result
END StringToBoolean;

(* ---- The same, but signalling their errors ---- *)

(* Acorn: 10A27 *)
PROCEDURE XStringToBoolean (VAR S : ARRAY OF CHAR) : BOOLEAN;
VAR
    result : INTEGER;
    B : BOOLEAN;
BEGIN
    result := StringToBoolean (B, S);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN B
END XStringToBoolean;

(* Acorn: 10A48 *)
PROCEDURE XStringToInteger (VAR S : ARRAY OF CHAR) : INTEGER;
VAR
    result, Number : INTEGER;
BEGIN
    result := StringToInteger (Number, S);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN Number
END XStringToInteger;

(* Acorn: 10A69 *)
PROCEDURE XStringToCardinal (VAR S : ARRAY OF CHAR) : CARDINAL;
VAR
    result : INTEGER;
    Number : CARDINAL;
BEGIN
    result := StringToCardinal (Number, S);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN Number
END XStringToCardinal;

(* Acorn: 10A8A *)
PROCEDURE XIntegerToString (VAR S : ARRAY OF CHAR; Number : INTEGER; Base : CARDINAL) : CARDINAL;
VAR
    result : INTEGER;
    Slength : CARDINAL;
BEGIN
    result := IntegerToString (S, Slength, Number, Base);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN Slength
END XIntegerToString;

(* Acorn: 10AB1 *)
PROCEDURE XCardinalToString (VAR S : ARRAY OF CHAR; Number : CARDINAL;
                             Base : CARDINAL) : CARDINAL;
VAR
    result : INTEGER;
    Slength : CARDINAL;
BEGIN
    result := CardinalToString (S, Slength, Number, Base);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN Slength
END XCardinalToString;

(* Acorn: 10AD8 *)
PROCEDURE XBooleanToString (VAR S : ARRAY OF CHAR; B : BOOLEAN) : CARDINAL;
VAR
    result : INTEGER;
    Slength : CARDINAL;
BEGIN
    result := BooleanToString (S, Slength, B);
    IF result < 0 THEN
        SystemSignal (result, 3)
    END;
    RETURN Slength
END XBooleanToString;

END Convert.
