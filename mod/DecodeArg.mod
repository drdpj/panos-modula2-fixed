IMPLEMENTATION MODULE DecodeArg;

(* Finds the arguments of a program in what the user typed. A key string says what they can be.
   This is module 35 of Panos 1.40. *)

IMPORT Strings;
FROM SYSTEM IMPORT ADDRESS, ADR, WORD;
FROM CharCodes IMPORT CapitalCh;
FROM Convert IMPORT BooleanToString, CardinalToString, IntegerToString, StringToBoolean,
    StringToCardinal, StringToInteger;
FROM Error IMPORT ErrorCode, Facility, GetErrorInformation, NoRoomForResult,
    SetErrorInformation, StoreFacilityErrors;
FROM ErrorOutput IMPORT Line, Start, Text;
FROM File IMPORT ExpandForPanos, InfoProc, InfoRec, IsWild;
FROM GlobalString IMPORT GetGlobalString;
FROM IO IMPORT ErrorStream, FindInput, FindOutput, SelectInput, SelectOutput, SetControlStream,
    SetErrorStream;
FROM Program IMPORT Arguments, FileName, HelpRequired, IdentifyRequired, Stop;
FROM Sets IMPORT In, Incl, Initialise;
FROM Store IMPORT SystemAllocateHere, SystemDeallocate;
FROM Strings IMPORT ConcatCC, ConcatSC, ConcatSS, CopyCC, CopyCS, CopySC, CopySS, EqualCC,
    ExtractCC, ExtractSS, FindC, FindS, LengthC, LengthS;
FROM SystemTypes IMPORT String;
FROM TrapHandler IMPORT CallHelpProc;

CONST
    MaxQuantity = 10000;

TYPE
    Password = ARRAY [0..4] OF CHAR;
    ArgumentName = ARRAY [0..40] OF CHAR;
    LargeSet = ARRAY [0..7] OF BITSET;

    (* How a word matches the names of a keyword. A short one leaves out the end of a name, which
       begins with a small letter. *)
    Match = (WholeName, ShortName, NoName);

    TypeOfArgument = (StateType, IntegerType, CardinalType, BooleanType, FileType, RestType,
        LiteralType, StringType);
    ArgumentTypeSet = SET OF TypeOfArgument;

    (* The options, in the order of their letters. The last is for all the ways to give a quantity. *)
    Option = (OptionA, OptionK, OptionP, OptionN, OptionS, OptionI, OptionC, OptionB, OptionE,
        OptionL, OptionR, OptionQuantity);
    OptionSet = SET OF Option;

    (* A value of an argument. If it was wrong, the string is the information for its error. *)
    ValueR = RECORD
        Error : INTEGER;
        CASE TypeOfArgument OF
            StringType :
                StringValue : String;
        |   IntegerType :
                IntegerValue : INTEGER;
        |   CardinalType :
                CardinalValue : CARDINAL;
        |   BooleanType :
                BooleanValue : BOOLEAN;
        END;
    END;
    ValuesPtr = POINTER TO ARRAY [0..255] OF ValueR;
    FilesPtr = POINTER TO ARRAY [0..255] OF InfoRec;

    (* A keyword, and what the user gave for it. *)
    KeywordP = POINTER TO KeywordR;
    KeywordR = RECORD
        Next : KeywordP;
        Names : String; (* such as "Verbose=Verbosity" *)
        Type : TypeOfArgument;
        Quantity : CARDINAL; (* how many values it has *)
        Present : BOOLEAN; (* was its name given? *)
        State : BOOLEAN; (* was it given without "no"? *)
        Values : RECORD
            Size : CARDINAL; (* how many there is room for *)
            Array : ValuesPtr;
            Files : FilesPtr; (* for option E only *)
        END;
        Parsing : RECORD
            KeywordNeeded : BOOLEAN; (* option K *)
            PresenceMatters : BOOLEAN; (* option P *)
            CanHaveNo : BOOLEAN; (* option N *)
            Extension : String;
            MinimumQuantity : CARDINAL; (* 1 for option A *)
            MaximumQuantity : CARDINAL;
            ExactQuantityRequired : BOOLEAN;
            NextArgumentIndex : CARDINAL; (* where the next value goes *)
        END;
    END;
    (* Procedures that have an ARRAY OF CHAR, for a string whose length has to be found *)
    ErrorProc = PROCEDURE (CARDINAL, ADDRESS, CARDINAL) : INTEGER;
    ConvertProc = PROCEDURE (ADDRESS, String, CARDINAL) : INTEGER;
    InformationProc = PROCEDURE (INTEGER, String, CARDINAL) : INTEGER;

    DecodedInformation = POINTER TO Decoded;
    Decoded = RECORD
        Validity : Password;
        Keywords : KeywordP;
    END;

VAR
    ValidPassword : Password;
    Spaces : LargeSet;

    (* The text that is being read, and the first error in it. *)
    FirstError : INTEGER;
    Offset : CARDINAL; (* of the next character *)
    LastOffset : CARDINAL; (* of the one before *)
    Characters : String;
    TextLength : CARDINAL;
    Quoted : BOOLEAN; (* was the last word in quotes? *)
    Escaped : BOOLEAN; (* did the last character have a '\' in front? *)
    WhoseText : Facility; (* for errors *)

(* An error in a key string, which is the program's fault. Acorn: 0E644 *)
PROCEDURE KeyError (code : CARDINAL; text : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (ArgumentKeyFacility, code, text)
END KeyError;

(* An error in what the user typed. Acorn: 0E65A *)
PROCEDURE UserError (code : CARDINAL; text : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (ArgumentUserFacility, code, text)
END UserError;

(* Is this from DecodeInit, and not given back? Acorn: 0E670 *)
PROCEDURE IsValid (arguments : DecodedInformation) : BOOLEAN;
BEGIN
    RETURN (arguments # NIL) AND EqualCC (arguments^.Validity, ValidPassword)
END IsValid;

(* Finds the keyword that a word names.

   FIXED (#9): a word that is short for two names isn't an error if it is the whole of another one,
   wherever that is. It was, unless that came before the second. Acorn: 0E729 *)
PROCEDURE FindKeyword (word : String; keywords : KeywordP; VAR keyword : KeywordP;
                       VAR error : INTEGER) : BOOLEAN;
VAR
    errorProc : ErrorProc;
    candidate : KeywordP;
    short : KeywordP;
    ambiguous : BOOLEAN;

    (* Compares a word with each of a keyword's names. There is a '=' between them. Acorn: 0E694
       *)
    PROCEDURE MatchNames (names, word : String; start : CARDINAL) : Match;
    VAR
                nameEnd : CARDINAL;
                i : CARDINAL;
                j : CARDINAL;
                end : CARDINAL;
                namesLength : CARDINAL;
                wordLength : CARDINAL;
    BEGIN
                i := 0;
                nameEnd := 0;
                namesLength := LengthS (names);
                wordLength := LengthS (word);
                WHILE nameEnd < namesLength DO
                    i := nameEnd;
                    IF FindS (names, "=", nameEnd) THEN
                        end := nameEnd
                    ELSE
                        end := namesLength;
                        nameEnd := namesLength
                    END;
                    j := start;
                    LOOP
                        IF i >= end THEN
                            IF j = wordLength THEN
                                RETURN WholeName
                            END;
                            EXIT
                        ELSE
                            IF j >= wordLength THEN
                                IF names^ [i] >= "a" THEN
                                    RETURN ShortName
                                ELSE
                                    EXIT
                                END
                            END;
                            IF CapitalCh (names^ [i]) = CapitalCh (word^ [j]) THEN
                                INC (i);
                                INC (j)
                            ELSE
                                EXIT
                            END
                        END
                    END;
                    INC (nameEnd)
                END;
                RETURN NoName
    END MatchNames;

BEGIN
    errorProc := ErrorProc (UserError);
    short := NIL;
    ambiguous := FALSE;
    candidate := keywords;
    WHILE candidate # NIL DO
        CASE MatchNames (candidate^.Names, word, 0) OF
            WholeName :
                keyword := candidate;
                RETURN TRUE
        |   ShortName :
                IF short = NIL THEN
                    short := candidate
                ELSE
                    ambiguous := TRUE
                END
        |   NoName :
        END;
        candidate := candidate^.Next
    END;
    IF ambiguous THEN
        error := errorProc (37, word, LengthS (word));
        RETURN FALSE
    ELSIF short # NIL THEN
        keyword := short;
        RETURN TRUE
    ELSE
        error := errorProc (4, word, LengthS (word));
        RETURN FALSE
    END
END FindKeyword;

(* Finds the argument that a program asks for. It must have one of these types. Acorn: 0E7B6 *)
PROCEDURE FindArgument (arguments : DecodedInformation; name : ARRAY OF CHAR; types :
    ArgumentTypeSet;
                        VAR keyword : KeywordP) : INTEGER;
VAR
    error : INTEGER;
    copy : ArgumentName;
BEGIN
    IF NOT IsValid (arguments) THEN
        RETURN KeyError (0, "")
    END;
    CopyCC (name, copy);
    IF FindKeyword (ADR (copy [0]), arguments^.Keywords, keyword, error) THEN
        IF keyword^.Type IN types THEN
            RETURN 0
        END;
        RETURN KeyError (1, "")
    END;
    RETURN error
END FindArgument;

(* Gets a value. If it is one that was wrong, returns its error, with the information that was
   kept.

   FIXED (#10): an error in finding the argument has no value, so it keeps its own information. That
   was replaced by what a pointer that was never set leads to.
   Acorn: 0E829 *)
PROCEDURE GetValue (arguments : DecodedInformation; VAR name : ARRAY OF CHAR; index : CARDINAL;
                    types : ArgumentTypeSet; VAR value : ValueR;
                    VAR information : InfoRec) : INTEGER;
VAR
    keyword : KeywordP;
    result : INTEGER;
BEGIN
    result := FindArgument (arguments, name, types, keyword);
    IF result = 0 THEN
        IF index = 0 THEN
            RETURN KeyError (3, "")
        END;
        IF index > keyword^.Quantity THEN
            RETURN KeyError (2, "")
        ELSE
            value := keyword^.Values.Array^ [index - 1];
            IF keyword^.Type = FileType THEN
                information := keyword^.Values.Files^ [index - 1]
            END;
            IF value.Error < 0 THEN
                RETURN SetErrorInformation (value.Error, value.StringValue^)
            END;
            RETURN 0
        END
    END;
    RETURN result
END GetValue;

(* Copies a string to a program's array, with a zero byte at the end if there is room.

   FIXED (#11): it writes nothing to an array without any elements. It wrote that byte there too.
   Acorn: 0E8A9 *)
PROCEDURE GiveText (string : String; VAR value : ARRAY OF CHAR; VAR length : CARDINAL) : INTEGER;
VAR
    i : CARDINAL;
BEGIN
    IF LengthS (string) > (HIGH (value) + 1) THEN
        RETURN NoRoomForResult (ArgumentUserFacility)
    ELSIF HIGH (value) + 1 = 0 THEN (* the array has no elements *)
        length := 0;
        RETURN 0
    END;
    FOR i := 0 TO HIGH (value) DO
        value [i] := string^ [i];
        IF string^ [i] = 0C THEN
            length := i;
            RETURN 0
        END
    END;
    length := HIGH (value) + 1;
    RETURN 0
END GiveText;

(* Gives back a string, unless it is NIL, and sets the variable to NIL. Acorn: 0E905 *)
PROCEDURE DisposeString (VAR string : String);
BEGIN
    IF string # NIL THEN
        Strings.Dispose (string);
        string := NIL
    END
END DisposeString;

(* Acorn: 0E91E *)
PROCEDURE Ok () : BOOLEAN;
BEGIN
    RETURN FirstError = 0
END Ok;

(* Remembers an error, unless there was one already. Acorn: 0E930 *)
PROCEDURE SetErrorWithText (code : CARDINAL; text : ARRAY OF CHAR);
BEGIN
    IF Ok () THEN
        IF WhoseText = ArgumentKeyFacility THEN
            FirstError := KeyError (code, text)
        ELSE
            FirstError := UserError (code, text)
        END
    END
END SetErrorWithText;

(* The same, for a message that has a word in it. There may be none, as after a '-' on its own.
   Acorn: 0E964 *)
PROCEDURE SetErrorWithString (code : CARDINAL; string : String);
VAR
    errorProc : ErrorProc;
BEGIN
    IF string = NIL THEN
        SetError (code)
    ELSIF Ok () THEN
        IF WhoseText = ArgumentKeyFacility THEN
            errorProc := ErrorProc (KeyError)
        ELSE
            errorProc := ErrorProc (UserError)
        END;
        FirstError := errorProc (code, ADR (string^ [0]), LengthS (string))
    END
END SetErrorWithString;

(* Remembers an error, unless there was one already. Acorn: 0E99B *)
PROCEDURE SetError (code : CARDINAL);
BEGIN
    SetErrorWithText (code, "")
END SetError;

(* Turns a string into a number. A wrong one is an error. Acorn: 0E9AD *)
PROCEDURE TakeNumber (VAR number : CARDINAL; string : String);
VAR
    setInformation : InformationProc;
    convert : ConvertProc;
    result : INTEGER;
BEGIN
    convert := ConvertProc (StringToCardinal);
    result := convert (ADR (number), string, LengthS (string));
    IF (result < 0) AND Ok () THEN
        setInformation := InformationProc (SetErrorInformation);
        FirstError := setInformation (result, string, LengthS (string))
    END
END TakeNumber;

(* Starts to read a text. Acorn: 0E9EC *)
PROCEDURE Select (VAR text : ARRAY OF CHAR);
BEGIN
    Characters := ADR (text [0]);
    TextLength := LengthC (text);
    Offset := 0
END Select;

(* Acorn: 0EA08 *)
PROCEDURE ExtractFrom (text : ARRAY OF CHAR; start, end : CARDINAL) : String;
VAR
    whole : String;
    part : String;
BEGIN
    whole := CopyCS (text);
    part := ExtractSS (whole, start, end);
    DisposeString (whole);
    RETURN part
END ExtractFrom;

(* Takes the next character. Acorn: 0EA2D *)
PROCEDURE Next (VAR c : CHAR) : BOOLEAN;
BEGIN
    LastOffset := Offset;
    IF Offset < TextLength THEN
        c := Characters^ [Offset];
        INC (Offset);
        RETURN TRUE
    END;
    c := 0C;
    RETURN FALSE
END Next;

(* Gets the next character without taking it. At the end sets it to zero and returns false.
   Acorn: 0EA56 *)
PROCEDURE Peek (VAR c : CHAR) : BOOLEAN;
BEGIN
    IF Offset < TextLength THEN
        c := Characters^ [Offset];
        RETURN TRUE
    END;
    c := 0C;
    RETURN FALSE
END Peek;

(* Puts back the character that was taken last. Acorn: 0EA78 *)
PROCEDURE Back;
BEGIN
    IF Escaped THEN
        Escaped := FALSE;
        Offset := LastOffset - 1
    ELSE
        Offset := LastOffset
    END
END Back;

(* Acorn: 0EA95 *)
PROCEDURE NextCapital (VAR c : CHAR) : BOOLEAN;
BEGIN
    IF Next (c) THEN
        c := CapitalCh (c);
        RETURN TRUE
    END;
    RETURN FALSE
END NextCapital;

(* Takes the next character, and a '\' in front of it. Acorn: 0EAB7 *)
PROCEDURE NextEscaped (VAR c : CHAR) : BOOLEAN;
BEGIN
    Escaped := FALSE;
    IF Next (c) THEN
        IF c = "\" THEN
            IF Next (c) THEN
                Escaped := TRUE;
                RETURN TRUE
            END;
            SetError (17);
            RETURN FALSE
        END;
        RETURN TRUE
    END;
    RETURN FALSE
END NextEscaped;

(* Acorn: 0EAF3 *)
PROCEDURE SkipSpace;
VAR
    ch : CHAR;
BEGIN
    WHILE Next (ch) AND In (ch, Spaces) DO
    END;
    Back
END SkipSpace;

(* Is this one of the characters that end a word? A ' ' stands for any space. Acorn: 0EB18 *)
PROCEDURE IsEnding (endings : ARRAY OF CHAR; c : CHAR) : BOOLEAN;
VAR
    place : CARDINAL;
BEGIN
    place := 0;
    IF In (c, Spaces) THEN
        c := " "
    END;
    RETURN FindC (endings, c, place)
END IsEnding;

(* Allocates a record. If there is no room, sets the address to NIL and remembers the error, even
   if there was one already. Acorn: 0EB48 *)
PROCEDURE New (VAR address : ADDRESS; size : CARDINAL);
VAR
    result : INTEGER;
BEGIN
    result := SystemAllocateHere (address, size);
    IF result < 0 THEN
        address := NIL;
        FirstError := result
    END
END New;

(* Remembers the same error if there was no room for a string, which is then NIL. It isn't in
   Acorn's program: FIXED (#75). The strings were written at the start of memory. *)
PROCEDURE CheckString (string : String);
BEGIN
    IF string = NIL THEN
        FirstError := ErrorCode (HeapFacility, ORD (NotEnoughFreeStore), "")
    END
END CheckString;

(* Acorn: 0EB66 *)
PROCEDURE Dispose (VAR address : ADDRESS);
BEGIN
    IF address # NIL THEN
        SystemDeallocate (address);
        address := NIL
    END
END Dispose;

(* Reads a word, and makes a string of it. Any of "endings" ends it, but isn't taken. It can also
   be in "<>", and then the '>' isn't taken either. The end of quotes is. A word can be empty
   only if it was in quotes. Returns FALSE, with NIL, if there is no word, or after an error.
   Acorn: 0EB7F *)
PROCEDURE ReadWord (noBrackets : BOOLEAN; endings : ARRAY OF CHAR; VAR word : String) : BOOLEAN;
VAR
    i : CARDINAL;
    ch : CHAR;
    buffer : ARRAY [0..255] OF CHAR;
BEGIN
    IF Next (ch) THEN
        IF (ch = '"') OR (ch = "'") THEN
            endings [0] := ch;
            endings [1] := 0C;
            Quoted := TRUE
        ELSIF (ch = "<") AND NOT noBrackets THEN
            endings [0] := ">";
            endings [1] := 0C;
            SkipSpace;
            Quoted := FALSE
        ELSE
            Back;
            Quoted := FALSE
        END
    ELSE
        Quoted := FALSE
    END;
    i := 0;
    WHILE NextEscaped (ch) AND (Escaped OR NOT IsEnding (endings, ch)) DO
        IF i <= 255 THEN
            buffer [i] := ch;
            INC (i)
        ELSE
            SetError (7)
        END
    END;
    Back;
    IF Quoted THEN
        IF NOT Next (ch) OR NOT IsEnding (endings, ch) THEN
            SetError (19)
        END
    END;
    IF Ok () AND (Quoted OR (i # 0)) THEN
        IF i <= 255 THEN
            buffer [i] := 0C
        END;
        word := CopyCS (buffer);
        CheckString (word)
    ELSE
        word := NIL
    END;
    RETURN Ok () AND (word # NIL)
END ReadWord;

(* Acorn: 0EC8C *)
PROCEDURE ReadName (VAR keyword : KeywordR) : BOOLEAN;
VAR
    unused : CARDINAL;
BEGIN
    IF ReadWord (TRUE, "/, [", keyword.Names) THEN
    ELSE
        SetError (6)
    END;
    RETURN Ok ()
END ReadName;

(* Reads the options of a keyword, and an extension. Returns FALSE after an error. Acorn: 0ED82 *)
PROCEDURE ParseOptions (VAR keyword : KeywordR) : BOOLEAN;
VAR
    ch : CHAR;
    options : OptionSet;
    option : Option;
    hasType : BOOLEAN;
    types : OptionSet;

    (* Reads the rest of an option that begins with this character.  FIXED (#12): the string with a
       quantity is given back. It wasn't.  FAULT: this should also find "/R/3", which can't have more than
       one value. It looks at the type, but that isn't set until all the options have been read.
       Acorn: 0ECAD *)
    PROCEDURE ReadOption (c : CHAR; VAR option : Option; VAR keyword : KeywordR) : BOOLEAN;
    VAR
                place : CARDINAL;
                quantity : CARDINAL;
                unused : CARDINAL;
                text : String;
    BEGIN
                place := 0;
                IF FindC ("AKPNSICBELR", c, place) THEN
                    option := VAL (Option, place)
                ELSIF c = "?" THEN
                    option := OptionQuantity;
                    keyword.Parsing.MaximumQuantity := 10000
                ELSIF (c = "=") OR ("0" <= c) AND (c <= "9") THEN
                    option := OptionQuantity;
                    IF c = "=" THEN
                        keyword.Parsing.ExactQuantityRequired := TRUE;
                        IF NOT Next (c) THEN
                            SetError (10)
                        END
                    END;
                    Back;
                    IF ReadWord (TRUE, "/, [", text) THEN
                        TakeNumber (quantity, text)
                    ELSE
                        SetError (10)
                    END;
                    DisposeString (text);
                    IF NOT Ok () THEN
                        quantity := 1
                    END;
                    WITH keyword.Parsing DO
                        IF quantity > 10000 THEN
                            SetError (11);
                            quantity := 1
                        END;
                        MaximumQuantity := quantity
                    END;
                    Back;
                    IF (keyword.Type = RestType) AND (keyword.Parsing.MaximumQuantity # 1) THEN
                        SetError (39)
                    END
                ELSE
                    SetError (8)
                END;
                RETURN Ok ()
    END ReadOption;

BEGIN
    options := OptionSet{};
    hasType := FALSE;
    WHILE Ok () AND Next (ch) AND (ch = "/") DO
        IF NextCapital (ch) THEN
            IF ReadOption (ch, option, keyword) THEN
                IF option IN options THEN
                    SetError (15)
                ELSE
                    INCL (options, option);
                    IF option IN OptionSet{OptionI, OptionC, OptionB, OptionE, OptionL, OptionR} THEN
                        IF hasType THEN
                            SetError (9)
                        ELSE
                            hasType := TRUE
                        END
                    END
                END
            END
        ELSE
            SetError (8)
        END
    END;
    Back;
    types := options * OptionSet{OptionI, OptionC, OptionB, OptionE, OptionL, OptionR};
    WITH keyword DO
        IF OptionS IN options THEN
            options := options + OptionSet{OptionN};
            keyword.Parsing.MaximumQuantity := 0;
            keyword.Parsing.ExactQuantityRequired := TRUE
        END;
        IF OptionN IN options THEN
            options := options + OptionSet{OptionP}
        END;
        IF OptionP IN options THEN
            options := options + OptionSet{OptionK}
        END;
        Parsing.KeywordNeeded := OptionK IN options;
        Parsing.PresenceMatters := OptionP IN options;
        Parsing.CanHaveNo := OptionN IN options;
        IF OptionA IN options THEN
            Parsing.MinimumQuantity := 1
        END;
        IF Parsing.MaximumQuantity = 0 THEN
            Type := StateType
        ELSIF OptionI IN types THEN
            Type := IntegerType
        ELSIF OptionC IN types THEN
            Type := CardinalType
        ELSIF OptionB IN types THEN
            Type := BooleanType
        ELSIF OptionE IN types THEN
            Type := FileType;
            IF Peek (ch) AND (ch = "-") AND ReadWord (TRUE, "/, [", Parsing.Extension) THEN
            END
        ELSIF OptionL IN types THEN
            Type := LiteralType
        ELSIF OptionR IN types THEN
            Type := RestType
        END
    END;
    RETURN Ok ()
END ParseOptions;

(* Adds to a keyword the value that a string says. One that is wrong is added too, with its error.
   The program finds out about that when it asks for the value. The string is given back.
   Acorn: 0EEEC *)
PROCEDURE AddFromString (VAR keyword : KeywordR; VAR string : String);
VAR
    result : INTEGER;
    value : ValueR;
    noFile : InfoRec;
    buffer : ARRAY [0..255] OF CHAR;
    length : CARDINAL;
    text : String;
BEGIN
    value.Error := 0;
    CASE keyword.Type OF
        BooleanType :
            value.Error := StringToBoolean (value.BooleanValue, string^)
    |   IntegerType :
            value.Error := StringToInteger (value.IntegerValue, string^)
    |   CardinalType :
            value.Error := StringToCardinal (value.CardinalValue, string^)
    |   FileType :
            IF (keyword.Parsing.Extension = NIL) OR IsEnding (string^, "-") THEN
                text := string;
                string := NIL
            ELSE
                text := ConcatSS (string, keyword.Parsing.Extension);
                DisposeString (string)
            END;
            CheckString (text);
            IF text = NIL THEN
                RETURN
            END;
            CopySC (text, buffer);
            DisposeString (text);
            result := ExpandForPanos (buffer, InfoProc (AddFile), ADR (keyword), FALSE);
            IF result > 0 THEN
                RETURN
            ELSE
                IF result = 0 THEN
                    IF IsWild (buffer) THEN
                        result := UserError (42, buffer)
                    ELSE
                        result := UserError (41, buffer)
                    END
                END;
                value.StringValue := CopyCS (buffer);
                CheckString (value.StringValue);
                value.Error := result
            END
    |   RestType .. StringType :
            value.StringValue := string;
            string := NIL
    END;
    DisposeString (string);
    IF Ok () THEN
        IF value.Error < 0 THEN
            IF GetErrorInformation (buffer, length, value.Error) < 0 THEN
            END;
            IF keyword.Type IN ArgumentTypeSet{FileType, RestType, LiteralType, StringType} THEN
                DisposeString (value.StringValue)
            END;
            value.StringValue := CopyCS (buffer);
            CheckString (value.StringValue)
        END;
        IF Ok () THEN
            AddValue (keyword, value, noFile)
        END
    END;
    IF NOT Ok () THEN (* it wasn't added *)
        DisposeValue (keyword, value)
    END
END AddFromString;

(* Adds one of the files that a pattern matches. Acorn: 0F081 *)
PROCEDURE AddFile (name : ARRAY OF CHAR; information : InfoRec; argument : WORD) : INTEGER;
VAR
    value : ValueR;
    keyword : KeywordP;
BEGIN
    keyword := KeywordP (argument);
    value.Error := 0;
    value.StringValue := CopyCS (name);
    CheckString (value.StringValue);
    IF Ok () THEN
        AddValue (keyword^, value, information)
    END;
    IF NOT Ok () THEN (* it wasn't added *)
        DisposeValue (keyword^, value)
    END;
    RETURN FirstError
END AddFile;

(* Gives back the string of a value, if it has one. For one that was wrong, the content is a string,
   whatever its type. *)
PROCEDURE DisposeValue (VAR keyword : KeywordR; VAR value : ValueR);
BEGIN
    IF (keyword.Type IN ArgumentTypeSet{FileType, RestType, LiteralType, StringType}) OR
        (value.Error < 0) THEN
        DisposeString (value.StringValue)
    END
END DisposeValue;

(* Puts a value in the next place.

   FIXED (#14): if a default was there, its string is given back. It wasn't. Acorn: 0F0C4 *)
PROCEDURE AddValue (VAR keyword : KeywordR; value : ValueR; VAR information : InfoRec);
VAR
    files : FilesPtr;
BEGIN
    IF keyword.Parsing.NextArgumentIndex >= keyword.Quantity THEN
        keyword.Quantity := keyword.Parsing.NextArgumentIndex + 1
    END;
    IF keyword.Quantity > keyword.Parsing.MaximumQuantity THEN
        SetErrorWithString (23, keyword.Names)
    ELSE
        IF keyword.Parsing.NextArgumentIndex >= keyword.Values.Size THEN
            Grow (keyword)
        END;
        IF NOT Ok () THEN
        ELSE
            DisposeValue (keyword, keyword.Values.Array^ [keyword.Parsing.NextArgumentIndex]);
            keyword.Values.Array^ [keyword.Parsing.NextArgumentIndex] := value;
            files := keyword.Values.Files;
            IF keyword.Type = FileType THEN
                keyword.Values.Files^ [keyword.Parsing.NextArgumentIndex] := information
            END;
            INC (keyword.Parsing.NextArgumentIndex)
        END
    END
END AddValue;

(* Makes room for more values.

   FIXED (#15): if there is room for only one of the two arrays, that one is given back. It was
   lost. Acorn: 0F14B *)
PROCEDURE Grow (VAR keyword : KeywordR);
VAR
    newArray : ValuesPtr;
    newFiles : FilesPtr;
    i : CARDINAL;
    newSize : CARDINAL;
BEGIN
    WITH keyword.Values DO
        IF Size = 0 THEN
            newSize := 1
        ELSE
            newSize := Size + 4
        END;
        New (newArray, newSize * 8);
        IF Ok () AND (keyword.Type = FileType) THEN
            New (newFiles, newSize * 28)
        END;
        IF NOT Ok () THEN
            Dispose (newArray)
        ELSE
            i := 0;
            WHILE i < newSize DO
                newArray^ [i].StringValue := NIL;
                INC (i)
            END;
            i := 0;
            WHILE i < Size DO
                newArray^ [i] := Array^ [i];
                IF keyword.Type = FileType THEN
                    newFiles^ [i] := Files^ [i]
                END;
                INC (i)
            END;
            Dispose (Array);
            Array := newArray;
            Size := newSize;
            IF keyword.Type = FileType THEN
                Dispose (Files);
                Files := newFiles
            END
        END
    END
END Grow;

(* Gives back all the values. Acorn: 0F200 *)
PROCEDURE RemoveValues (VAR keyword : KeywordR);
VAR
    i : CARDINAL;
BEGIN
    WITH keyword DO
        i := 0;
        WHILE i < Values.Size DO
            DisposeValue (keyword, Values.Array^ [i]);
            INC (i)
        END;
        Dispose (Values.Array);
        IF Type = FileType THEN
            Dispose (Values.Files)
        END;
        Values.Size := 0
    END
END RemoveValues;

(* Gives back all that a keyword has.

   FIXED (#22): that includes the extension of files, which was never given back. *)
PROCEDURE EmptyKeyword (VAR keyword : KeywordR);
BEGIN
    DisposeString (keyword.Names);
    DisposeString (keyword.Parsing.Extension);
    RemoveValues (keyword)
END EmptyKeyword;

(* Reads the default values, if there are any. The first value that the user gives will replace the
   first of them, and any that it doesn't replace stay. Acorn: 0F256 *)
PROCEDURE ParseDefaults (VAR keyword : KeywordR) : BOOLEAN;
VAR
    ch : CHAR;
    text : String;
    buffer : ARRAY [0..7] OF CHAR;
BEGIN
    IF Next (ch) AND (ch = "[") THEN
        IF keyword.Parsing.ExactQuantityRequired THEN
            SetError (22);
            RETURN FALSE
        END;
        REPEAT
            SkipSpace;
            IF ReadWord (TRUE, ", ]", text) THEN
                AddFromString (keyword, text)
            END;
            DisposeString (text)
        UNTIL NOT Ok () OR NOT Next (ch) OR (ch = "]");
        IF ch # "]" THEN
            SetError (16)
        END
    ELSE
        Back
    END;
    keyword.Parsing.NextArgumentIndex := 0;
    RETURN Ok ()
END ParseDefaults;

(* Copies a keyword to the heap, at the end of a list. Acorn: 0F2F9 *)
PROCEDURE AddKeyword (decoded : DecodedInformation; VAR keyword : KeywordR);
VAR
    new : KeywordP;

    PROCEDURE Append (VAR list : KeywordP);
    BEGIN
                    IF list = NIL THEN
                        list := new
                    ELSE
                        Append (list^.Next)
                    END
    END Append;

BEGIN
    New (new, 68);
    IF Ok () THEN
        new^ := keyword;
        Append (decoded^.Keywords)
    END
END AddKeyword;

(* If there is an error, the arguments stay as they were. Acorn: 0FA73 *)
PROCEDURE Decode (VAR arguments : DecodedInformation; VAR keys, text : ARRAY OF CHAR) : INTEGER;
VAR
    decoded : DecodedInformation;
    ignored : INTEGER;

    (* Reads a whole key string. Returns FALSE after an error.  FIXED (#16): after an error in a
       keyword, all that it has is given back. Its names were lost. Acorn: 0F325 *)
    PROCEDURE ParseKeys () : BOOLEAN;
    VAR
                keyword : KeywordR;
                ch : CHAR;
    BEGIN
                WhoseText := ArgumentKeyFacility;
                Select (keys);
                SkipSpace;
                REPEAT
                    WITH keyword DO
                        Next := NIL;
                        Names := NIL;
                        Quantity := 0;
                        Type := StringType;
                        Present := FALSE;
                        State := FALSE;
                        WITH Values DO
                            Size := 0;
                            Array := NIL;
                            Files := NIL
                        END;
                        WITH Parsing DO
                            KeywordNeeded := FALSE;
                            PresenceMatters := FALSE;
                            CanHaveNo := FALSE;
                            Extension := NIL;
                            MinimumQuantity := 0;
                            MaximumQuantity := 1;
                            ExactQuantityRequired := FALSE;
                            NextArgumentIndex := 0
                        END
                    END;
                    IF ReadName (keyword) AND ParseOptions (keyword) AND ParseDefaults (keyword) THEN
                        AddKeyword (decoded, keyword)
                    END;
                    IF NOT Ok () THEN
                        EmptyKeyword (keyword)
                    END;
                    IF Next (ch) AND (ch # ",") AND NOT In (ch, Spaces) THEN
                        SetError (5)
                    END;
                    WHILE Next (ch) AND ((ch = ",") OR In (ch, Spaces)) DO
                    END;
                    Back
                UNTIL (ch = 0C) OR NOT Ok ();
                RETURN Ok ()
    END ParseKeys;

    (* Reads what the user typed. Returns FALSE after an error.  FIXED (#17): for a comma at
       the end, the error is that nothing comes after it. The one before needs a word, and there is
       none. Acorn: 0F70E *)
    PROCEDURE ParseText () : BOOLEAN;
    VAR
                start : CARDINAL;
                word : String;
                keyword : KeywordP;
                next : KeywordP;
                ch : CHAR;
                afterComma : BOOLEAN;

        (* Finds the keyword that a word names, which can have "no" in front. If "mark" is TRUE,
           the keyword is marked as given.  FAULT: every keyword can have "no", and not only those
           with option N. Acorn: 0F40E *)
        PROCEDURE Find (word : String; mark : BOOLEAN; VAR keyword : KeywordP; VAR error :
            INTEGER) : BOOLEAN;
        VAR
                            error2 : INTEGER;
                            error1 : INTEGER;
        BEGIN
                            IF FindKeyword (word, decoded^.Keywords, keyword, error1) THEN
                                IF mark THEN
                                    keyword^.Present := TRUE;
                                    keyword^.State := TRUE
                                END;
                                RETURN TRUE
                            END;
                            IF (CapitalCh (word^ [0]) = "N") AND (CapitalCh (word^ [1]) = "O") AND
                                FindKeyword
                                (String (CARDINAL (word) + 2), decoded^.Keywords, keyword, error2)
                                    THEN
                                IF mark THEN
                                    keyword^.Present := TRUE;
                                    keyword^.State := FALSE
                                END;
                                RETURN TRUE
                            END;
                            error := error1;
                            RETURN FALSE
        END Find;

        (* Is there another of this quote in the rest of the text? It isn't in Acorn's program:
           FIXED (#133) *)
        PROCEDURE IsClosed (quote : CHAR) : BOOLEAN;
        VAR
                            place : CARDINAL;
        BEGIN
                            place := Offset;
                            WHILE place < TextLength DO
                                IF Characters^ [place] = quote THEN
                                    RETURN TRUE
                                ELSIF Characters^ [place] = "\" THEN
                                    INC (place)     (* the character after it doesn't close it *)
                                END;
                                INC (place)
                            END;
                            RETURN FALSE
        END IsClosed;

        (* Makes the word all the text for a keyword with option L or R.

           FIXED (#19): the word that was there is given back. It wasn't.

           FIXED (#20): only a '-' that begins a word can end the text. One inside a word did too.

           FIXED (#133): a quote inside a word, as in "isn't", is an ordinary character if there isn't
           another to close it. It was an error.
           Acorn: 0F499 *)
        PROCEDURE TakeText (type : TypeOfArgument; VAR text : String);
        VAR
                            named : KeywordP;
                            words : CARDINAL;
                            word : String;
                            end : CARDINAL;
                            error : INTEGER;
                            ch : CHAR;
                            quoted : BOOLEAN;
                            begins : BOOLEAN;
        BEGIN
                            DisposeString (text);
                            IF type = RestType THEN
                                text := ExtractSS (Characters, start, TextLength);
                                Offset := TextLength
                            ELSE
                                Offset := start;
                                SkipSpace;
                                start := Offset;
                                quoted := FALSE;
                                words := 0;
                                word := NIL;
                                LOOP
                                    DisposeString (word);
                                    end := Offset;
                                    SkipSpace;
                                    IF Next (ch) THEN
                                    INC (words);
                                    begins := (words = 1) OR (LastOffset # end);
                                    IF (ch = "-") AND begins THEN
                                        IF ReadWord (TRUE, "  ", word) AND Find (word, FALSE, named,
                                            error) THEN
                                            Offset := end;
                                            DEC (words);
                                            EXIT
                                        END
                                    ELSIF ((ch = "'") OR (ch = '"')) AND (begins OR IsClosed (ch))
                                        THEN
                                        Back;
                                        IF ReadWord (TRUE, "  ", word) THEN
                                            quoted := Quoted
                                        END
                                    END
                                    ELSE
                                        EXIT
                                    END
                                END;
                                DisposeString (word);
                                IF quoted AND (words = 1) THEN
                                    INC (start);
                                    DEC (end)
                                END;
                                text := ExtractSS (Characters, start, end)
                            END;
                            CheckString (text)
        END TakeText;

        (* The word came after a '-'. If it names a keyword, makes that the one for the next
           value, and the word its value. If not, returns FALSE, perhaps with an error. When the
           keyword before it takes text, though, the word is only part of that.  FIXED (#21):
           after "-noname", the copy of the word is given back. It wasn't. Acorn: 0F567 *)
        PROCEDURE TakeKeyword (report : BOOLEAN) : BOOLEAN;
        VAR
                            text : String;
                            error : INTEGER;
                            ch : CHAR;
                            before : CARDINAL;
        BEGIN
                            IF Quoted THEN
                                RETURN FALSE
                            END;
                            text := CopySS (word);
                            CheckString (text);
                            IF text = NIL THEN
                                RETURN FALSE
                            END;
                            IF Find (text, TRUE, keyword, error) THEN
                                start := Offset;
                                IF keyword^.Type IN ArgumentTypeSet {RestType, LiteralType} THEN
                                    DisposeString (text);
                                    TakeText (keyword^.Type, word);
                                    RETURN TRUE
                                END;
                                IF keyword^.State = FALSE THEN
                                    keyword^.Parsing.NextArgumentIndex := 0;
                                    DisposeString (text);
                                    DisposeString (word);
                                    RETURN TRUE
                                END;
                                DisposeString (word);
                                SkipSpace;
                                before := Offset;
                                SkipSpace;
                                IF Next (ch) AND (ch = "-") AND Peek (ch) AND (("0" > ch) OR (ch >
                                    "9"))
                                    THEN
                                    Offset := before
                                ELSIF keyword^.Parsing.NextArgumentIndex >=
                                    keyword^.Parsing.MaximumQuantity THEN
                                    Offset := before
                                ELSE
                                    Back;
                                    IF ReadWord (TRUE, ", ", word) THEN
                                    END
                                END;
                                DisposeString (text);
                                RETURN TRUE
                            END;
                            IF (keyword # NIL) AND (keyword^.Type IN ArgumentTypeSet {RestType,
                                LiteralType}) THEN
                                DisposeString (text);
                                TakeText (keyword^.Type, word);
                                RETURN TRUE
                            ELSE
                                DisposeString (text);
                                IF report THEN
                                    FirstError := error
                                END;
                                RETURN FALSE
                            END
        END TakeKeyword;

        (* Skips the keywords that need a name. Acorn: 0F6AB *)
        PROCEDURE SkipNamed (VAR keyword : KeywordP);
        BEGIN
                            WHILE (keyword # NIL) AND keyword^.Parsing.KeywordNeeded DO
                                keyword := keyword^.Next
                            END
        END SkipNamed;

        (* Checks that every keyword has enough values. Acorn: 0F6C9 *)
        PROCEDURE CheckQuantities (keywords : KeywordP);
        BEGIN
                            WHILE keywords # NIL DO
                                IF keywords^.Present AND NOT keywords^.State THEN
                                    keywords^.Quantity := 0
                                END;
                                IF keywords^.Quantity < keywords^.Parsing.MinimumQuantity THEN
                                    SetErrorWithString (26, keywords^.Names)
                                END;
                                IF keywords^.Parsing.ExactQuantityRequired AND (keywords^.Quantity
                                    <
                                    keywords^.Parsing.MaximumQuantity) THEN
                                    SetErrorWithString (27, keywords^.Names)
                                END;
                                keywords := keywords^.Next
                            END
        END CheckQuantities;

    BEGIN
                WhoseText := ArgumentUserFacility;
                Select (text);
                next := decoded^.Keywords;
                SkipNamed (next);
                IF Peek (ch) THEN
                END;
                start := Offset;
                word := NIL;
                afterComma := FALSE;
                WHILE ch # 0C DO
                    IF NOT afterComma THEN
                        keyword := next
                    END;
                    SkipSpace;
                    IF Next (ch) AND (ch = "-") AND Peek (ch) AND (("0" > ch) OR (ch > "9"))
                        THEN
                        IF NOT ReadWord (TRUE, ", ", word) OR NOT TakeKeyword (TRUE) THEN
                            SetErrorWithString (30, word)
                        ELSIF afterComma THEN
                            SetError (38)
                        END
                    ELSE
                        Back;
                        IF (keyword # NIL) AND (keyword^.Type IN ArgumentTypeSet{RestType,
                            LiteralType})
                            THEN
                            TakeText (keyword^.Type, word)
                        ELSIF ReadWord (TRUE, ", ", word) THEN
                        END
                    END;
                    IF keyword = NIL THEN
                        SetErrorWithString (24, word);
                        DisposeString (word);
                        RETURN FALSE
                    END;
                    IF Ok () AND (word # NIL) THEN
                        AddFromString (keyword^, word)
                    END;
                    DisposeString (word);
                    start := Offset;
                    SkipSpace;
                    IF Next (ch) AND (ch = ",") THEN
                        afterComma := TRUE
                    ELSE
                        afterComma := FALSE;
                        IF keyword^.Parsing.KeywordNeeded THEN
                        ELSE
                            next := keyword^.Next;
                            SkipNamed (next)
                        END;
                        Back
                    END;
                    SkipSpace;
                    IF Peek (ch) THEN
                    END
                END;
                IF afterComma THEN
                    SetError (38)
                END;
                IF (next # NIL) AND (next^.Type = RestType) AND (start # Offset) THEN
                    TakeText (RestType, word);
                    IF Ok () AND (word # NIL) THEN
                        AddFromString (next^, word)
                    END
                END;
                CheckQuantities (decoded^.Keywords);
                RETURN Ok ()
    END ParseText;

    (* There was an error in what the user typed. If they wanted help, or to know which version of
       the program this is, changes the error to one that says so. Looking makes errors of its
       own, which would replace the information of the first one. So that is kept here, and put
       back. Acorn: 0F8AD *)
    PROCEDURE LookForHelp ();
    VAR
                word : String;
                keyword : KeywordP;
                help : KeywordP;
                identify : KeywordP;
                ch : CHAR;
                wantsIdentity : BOOLEAN;
                ignored : INTEGER;
                wantsHelp : BOOLEAN;
                kept : CARDINAL;
                result : INTEGER;
                length : CARDINAL;
                got : INTEGER;
                buffer : ARRAY [0..255] OF CHAR;
    BEGIN
                result := FirstError;
                kept := CARDINAL (FirstError) DIV 10000000H MOD 8;
                IF (kept >= 1) AND (kept <= 5) THEN
                    got := GetErrorInformation (buffer, length, FirstError)
                ELSE
                    kept := 0
                END;
                wantsHelp := FALSE;
                wantsIdentity := FALSE;
                FirstError := 0;
                word := CopyCS ("HELP");
                IF (word = NIL) OR NOT FindKeyword (word, decoded^.Keywords, help, ignored) THEN
                    help := NIL
                END;
                DisposeString (word);
                word := CopyCS ("IDENTIFY");
                IF (word = NIL) OR NOT FindKeyword (word, decoded^.Keywords, identify, ignored)
                    THEN
                    identify := NIL
                END;
                DisposeString (word);
                IF (help = NIL) AND (identify = NIL) THEN
                ELSE
                    Select (text);
                    REPEAT
                        SkipSpace;
                        IF Next (ch) AND (ch # "-") THEN
                            Back
                        END;
                        IF ReadWord (TRUE, ", ", word) THEN
                            IF FindKeyword (word, decoded^.Keywords, keyword, ignored) THEN
                                IF keyword = help THEN
                                    wantsHelp := TRUE
                                ELSIF keyword = identify THEN
                                    wantsIdentity := TRUE
                                END
                            END;
                            DisposeString (word)
                        END;
                        SkipSpace;
                        IF Next (ch) AND (ch = ",") THEN
                            SkipSpace
                        ELSE
                            Back
                        END
                    UNTIL ch = 0C
                END;
                IF wantsHelp THEN
                    IF wantsIdentity THEN
                        FirstError := UserError (21, "")
                    ELSE
                        FirstError := UserError (31, "")
                    END
                ELSIF wantsIdentity THEN
                    FirstError := UserError (32, "")
                ELSIF (kept # 0) AND (got >= 0) THEN
                    FirstError := SetErrorInformation (result, buffer)
                ELSE
                    FirstError := result
                END
    END LookForHelp;

    (* Counts the values that are wrong. Acorn: 0FA38 *)
    PROCEDURE CountWrong (decoded : DecodedInformation) : INTEGER;
    VAR
                i : CARDINAL;
                keyword : KeywordP;
                wrong : CARDINAL;
    BEGIN
                wrong := 0;
                keyword := decoded^.Keywords;
                WHILE keyword # NIL DO
                    FOR i := 1 TO keyword^.Quantity DO
                        IF keyword^.Values.Array^ [i - 1].Error < 0 THEN
                            INC (wrong)
                        END
                    END;
                    keyword := keyword^.Next
                END;
                RETURN wrong
    END CountWrong;

BEGIN
    FirstError := 0;
    WhoseText := ArgumentKeyFacility;
    New (decoded, 12);
    IF Ok () THEN
        WITH decoded^ DO
            Validity := ValidPassword;
            Keywords := NIL
        END;
        IF ParseKeys () THEN
            IF ParseText () THEN
                arguments := decoded;
                RETURN CountWrong (decoded)
            END;
            LookForHelp
        END
    END;
    ignored := Forget (decoded);
    RETURN FirstError
END Decode;

(* Gives back all that Decode made. Acorn: 0FAD0 *)
PROCEDURE Forget (arguments : DecodedInformation) : INTEGER;
VAR
    keyword : KeywordP;
    next : KeywordP;
BEGIN
    IF IsValid (arguments) THEN
        keyword := arguments^.Keywords;
        WHILE keyword # NIL DO
            EmptyKeyword (keyword^);
            next := keyword^.Next;
            Dispose (keyword);
            keyword := next
        END;
        arguments^.Validity := "David";
        Dispose (arguments);
        RETURN 0
    END;
    RETURN KeyError (0, "")
END Forget;

(* The arguments can be NIL. Then there are only global strings. Acorn: 0FEA2 *)
PROCEDURE SubstituteIn (VAR result : ARRAY OF CHAR; VAR length : CARDINAL; text : ARRAY OF CHAR;
                        arguments : DecodedInformation) : INTEGER;
VAR
    keyword : KeywordP;
    ch : CHAR;
    done : CARDINAL;
    wordStart : CARDINAL;
    buffer : ARRAY [0..255] OF CHAR;
    valueLength : CARDINAL;
    line : String;
    total : CARDINAL;
    word : String;
    name : ArgumentName;
    noExtension : BOOLEAN;
    angle : BOOLEAN;
    hasArguments : BOOLEAN;
    unused : CARDINAL;

    (* Gets the name from what was in "<>", and whether there is a '-' in front. It ends at a
       space. Acorn: 0FB22 *)
    PROCEDURE GetName (VAR name : ARRAY OF CHAR; word : String);
    VAR
                i : CARDINAL;
                end : CARDINAL;
                unused : CARDINAL;
    BEGIN
                i := 0;
                WHILE word^ [i] = " " DO
                    INC (i)
                END;
                IF word^ [i] = "-" THEN
                    INC (i);
                    noExtension := TRUE
                ELSE
                    noExtension := FALSE
                END;
                end := i;
                IF FindS (word, " ", end) OR (i # 0) THEN
                    ExtractCC (word^, i, end, name)
                ELSE
                    CopySC (word, name)
                END
    END GetName;

    (* Adds the part of the line before the word, and then what is in the buffer. Acorn: 0FB83 *)
    PROCEDURE Add ();
    VAR
                text : String;
                i : CARDINAL;
                added : CARDINAL;
                oldOffset : CARDINAL;
                joined : String;
                room : CARDINAL;
                ch : CHAR;
    BEGIN
                added := 0;
                IF wordStart > done THEN
                    room := wordStart - done;
                    text := Strings.New (room);
                    CheckString (text);
                    IF text = NIL THEN
                        RETURN
                    END;
                    oldOffset := Offset;
                    Offset := done;
                    i := 0;
                    WHILE (Offset < wordStart) AND NextEscaped (ch) DO
                        text^ [i] := ch;
                        INC (i)
                    END;
                    Escaped := FALSE;
                    IF i < room THEN
                        joined := ExtractSS (text, 0, i);
                        Dispose (text);
                        text := joined
                    END;
                    Offset := oldOffset;
                    INC (added, i);
                    joined := ConcatSS (line, text);
                    DisposeString (text);
                    DisposeString (line);
                    line := joined;
                    CheckString (line)
                END;
                IF buffer [0] # 0C THEN
                    INC (added, LengthC (buffer));
                    text := ConcatSC (line, buffer);
                    DisposeString (line);
                    line := text;
                    CheckString (line)
                END;
                INC (total, added);
                IF total > (HIGH (result) + 1) THEN
                    FirstError := NoRoomForResult (ArgumentUserFacility)
                END
    END Add;

    (* Adds the values of a keyword, and its name if it has option P. One that is wrong is an
       error, and ends that. Acorn: 0FC55 *)
    PROCEDURE AddValues (keyword : KeywordP);
    VAR
                i : CARDINAL;
                dash : CARDINAL;
                length : CARDINAL;
                result : INTEGER;
                value : ValueR;
    BEGIN
                IF keyword^.Parsing.PresenceMatters AND keyword^.Present THEN
                    buffer [0] := "-";
                    IF keyword^.State THEN
                        buffer [1] := 0C
                    ELSE
                        buffer [1] := "N";
                        buffer [2] := "o";
                        buffer [3] := 0C
                    END;
                    ConcatCC (buffer, keyword^.Names^, buffer);
                    i := 0;
                    IF FindC (buffer, "=", i) THEN
                        buffer [i] := 0C
                    END;
                    IF (keyword^.Quantity # 0) AND (keyword^.Type # StateType) THEN
                        i := LengthC (buffer);
                        buffer [i] := " ";
                        buffer [i + 1] := 0C
                    END;
                    Add;
                    done := Offset
                END;
                IF (keyword^.Quantity = 0) OR (keyword^.Type = StateType) OR
                    keyword^.Parsing.PresenceMatters AND NOT keyword^.Present THEN
                    buffer [0] := 0C;
                    Add;
                    done := Offset
                ELSE
                    FOR i := 1 TO keyword^.Quantity DO
                        value := keyword^.Values.Array^ [i - 1];
                        IF value.Error < 0 THEN
                            FirstError := SetErrorInformation (value.Error, value.StringValue^);
                            RETURN
                        END;
                        CASE keyword^.Type OF
                            RestType .. StringType :
                                CopySC (value.StringValue, buffer)
                        |   FileType :
                                dash := 0;
                                IF noExtension AND FindS (value.StringValue, "-", dash) THEN
                                    ExtractCC (value.StringValue^, 0, dash, buffer)
                                ELSE
                                    CopySC (value.StringValue, buffer)
                                END
                        |   CardinalType :
                                result := CardinalToString (buffer, valueLength,
                                    value.CardinalValue,
                                    10)
                        |   IntegerType :
                                result := IntegerToString (buffer, valueLength, value.IntegerValue,
                                    10)
                        |   BooleanType :
                                result := BooleanToString (buffer, valueLength, value.BooleanValue)
                        END;
                        IF i < keyword^.Quantity THEN
                            length := LengthC (buffer);
                            IF length <= 255 THEN
                                IF keyword^.Type # LiteralType THEN
                                    buffer [length] := ",";
                                    INC (length)
                                END;
                                IF length <= 255 THEN
                                    buffer [length] := " ";
                                    INC (length)
                                END;
                                IF length <= 255 THEN
                                    buffer [length] := 0C
                                END
                            END
                        END;
                        Add;
                        done := Offset
                    END
                END
    END AddValues;

BEGIN
    line := CopyCS ("");
    total := 0;
    done := 0;
    FirstError := 0;
    CheckString (line);
    hasArguments := IsValid (arguments);
    WhoseText := ArgumentUserFacility;
    Select (text);
    REPEAT
        buffer [0] := 0C;
        SkipSpace;
        wordStart := Offset;
        angle := Peek (ch) AND (ch = "<");
        IF ReadWord (FALSE, ", <", word) THEN
            IF angle THEN
                SkipSpace;
                IF NOT Next (ch) OR (ch # ">") THEN
                    FirstError := UserError (34, "")
                ELSE
                    GetName (name, word);
                    IF hasArguments AND (FindArgument (arguments, name, ArgumentTypeSet{StateType, IntegerType,
                        CardinalType, BooleanType, FileType, RestType, LiteralType, StringType},
                        keyword) >= 0) THEN
                        IF noExtension AND (keyword^.Type # FileType) THEN
                            FirstError := KeyError (36, "")
                        END;
                        AddValues (keyword)
                    ELSIF NOT noExtension AND (GetGlobalString (buffer, valueLength, name) >= 0)
                        THEN
                        Add
                    ELSE
                        FirstError := UserError (33, name)
                    END;
                    done := Offset
                END
            END;
            DisposeString (word)
        END;
        SkipSpace;
        IF Next (ch) AND ((ch = ",") OR In (ch, Spaces)) THEN
        ELSE
            Back
        END
    UNTIL (ch = 0C) OR NOT Ok ();
    IF (FirstError < 0) AND (CARDINAL (FirstError) MOD 100000H = CARDINAL (UserError (19, "")) MOD
        100000H) THEN
        FirstError := 0
    END;
    IF Ok () THEN
        wordStart := Offset;
        buffer [0] := 0C;
        Add;
        IF Ok () THEN
            FirstError := GiveText (line, result, length)
        END
    END;
    DisposeString (line);
    RETURN FirstError
END SubstituteIn;

(* If there is an error, *arguments stays as it was. Acorn: 10073 *)
PROCEDURE DecodeInit( VAR DecodedArguments : DecodedInformation ;
                      KeyString : ARRAY OF CHAR ;
                      ArgumentString : ARRAY OF CHAR ) : INTEGER ;
BEGIN
    RETURN Decode (DecodedArguments, KeyString, ArgumentString)
END DecodeInit;

(* Works out the program's arguments, and does what the usual ones say. For help, calls the
   program's procedure "help" with the error stream as the output, and ends the program.
   "identity" is written if the user wants to know which version it is. Acorn: 10103 *)
PROCEDURE ArgumentInit(VAR DecodedArguments : DecodedInformation;
                       KeyString : ARRAY OF CHAR;
                       InputWanted : BOOLEAN;
                       OutputWanted : BOOLEAN;
                       Identification : ARRAY OF CHAR;
                       HelpProcedure  : PROC         ) : INTEGER;
VAR
    text : ARRAY [0..255] OF CHAR;
    keys : String;
    result : INTEGER;
    textLength : CARDINAL;
    length : CARDINAL;
    longer : String;

    (* Writes a message to the error stream, after the program's name. Acorn: 100B7 *)
    PROCEDURE WriteMessage (text : ARRAY OF CHAR);
    VAR
                length : CARDINAL;
                buffer : ARRAY [0..255] OF CHAR;
    BEGIN
                IF NOT Start () THEN
                ELSE
                    length := FileName (buffer);
                    Text (buffer);
                    Text (": ");
                    Text (text);
                    Line
                END
    END WriteMessage;

BEGIN
    keys := CopyCS (KeyString);
    longer := ConcatSC (keys, " ERRor/K[Error:] CONTrol/K[Control:]");
    DisposeString (keys);
    keys := longer;
    longer := ConcatSC (keys, " Abandon/S Confirm/S Force/S Verbose=Verbosity/K/N/C[3]");
    DisposeString (keys);
    keys := longer;
    IF InputWanted THEN
        longer := ConcatSC (keys, " INput=FROM[Input:]");
        DisposeString (keys);
        keys := longer
    END;
    IF OutputWanted THEN
        longer := ConcatSC (keys, " OUTput=TO/K[Output:]");
        DisposeString (keys);
        keys := longer
    END;
    longer := ConcatSC (keys, " IDentify/S HELP/S");
    DisposeString (keys);
    keys := longer;
    textLength := Arguments (text);
    IF keys = NIL THEN
        result := ErrorCode (HeapFacility, ORD (NotEnoughFreeStore), "")
    ELSE
        result := Decode (DecodedArguments, keys^, text);
        DisposeString (keys)
    END;
    IF result < 0 THEN
    ELSE
        result := GetStringArg (text, length, "Error", 1, DecodedArguments);
        IF result >= 0 THEN
            result := FindOutput (text);
            IF result >= 0 THEN
                result := SetErrorStream (CARDINAL (result))
            END;
            IF result < 0 THEN
                WriteMessage ("can't set error stream")
            END
        END;
        IF result >= 0 THEN
            result := GetStringArg (text, length, "Control", 1, DecodedArguments);
            IF result >= 0 THEN
                result := FindInput (text);
                IF result >= 0 THEN
                    result := SetControlStream (CARDINAL (result))
                END;
                IF result < 0 THEN
                    WriteMessage ("can't set control stream")
                END
            END
        END
    END;
    IF HelpRequired (DecodedArguments, result) THEN
        IF IdentifyRequired (DecodedArguments, result) THEN
            WriteMessage (Identification)
        END;
        result := SelectOutput (ErrorStream ());
        CallHelpProc (HelpProcedure);
        Stop (0)
    END;
    IF IdentifyRequired (DecodedArguments, result) THEN
        WriteMessage (Identification)
    END;
    IF result < 0 THEN
        RETURN result
    END;
    IF InputWanted THEN
        result := GetStringArg (text, length, "Input", 1, DecodedArguments);
        IF result >= 0 THEN
            result := FindInput (text);
            IF result >= 0 THEN
                result := SelectInput (CARDINAL (result))
            END;
            IF result < 0 THEN
                WriteMessage ("can't select input stream")
            END
        END
    END;
    IF result < 0 THEN
        RETURN result
    END;
    IF OutputWanted THEN
        result := GetStringArg (text, length, "Output", 1, DecodedArguments);
        IF result >= 0 THEN
            result := FindOutput (text);
            IF result >= 0 THEN
                result := SelectOutput (CARDINAL (result))
            END;
            IF result < 0 THEN
                WriteMessage ("can't select output stream")
            END
        END
    END;
    RETURN result
END ArgumentInit;

(* The same for option E only, with what is known about the file. Acorn: 1037B *)
PROCEDURE GetFileArg (VAR Value : ARRAY OF CHAR; VAR ValueLength : CARDINAL;
                      VAR Information : InfoRec; Keyword : ARRAY OF CHAR;
                      Index : CARDINAL; DecodedArguments : DecodedInformation) : INTEGER;
VAR
    result : INTEGER;
    value : ValueR;
BEGIN
    result := GetValue (DecodedArguments, Keyword, Index, ArgumentTypeSet{FileType}, value,
        Information);
    IF result < 0 THEN
        RETURN result
    END;
    RETURN GiveText (value.StringValue, Value, ValueLength)
END GetFileArg;

(* Gets the value of an argument with option E, L or R, or with no type. For a pattern, each
   file that matches it is a value. Acorn: 103E0 *)
PROCEDURE GetStringArg( VAR Arg : ARRAY OF CHAR ;
                        VAR ArgLength : CARDINAL ;
                        ArgumentName : ARRAY OF CHAR ;
                        Index : CARDINAL ;
                        DecodedArguments : DecodedInformation ) : INTEGER ;
VAR
    result : INTEGER;
    value : ValueR;
    noFile : InfoRec;
BEGIN
    result := GetValue (DecodedArguments, ArgumentName, Index, ArgumentTypeSet{FileType, RestType,
        LiteralType, StringType}, value, noFile);
    IF result < 0 THEN
        RETURN result
    END;
    RETURN GiveText (value.StringValue, Arg, ArgLength)
END GetStringArg;

(* Was its name given without "no"? Acorn: 1044B *)
PROCEDURE GetStateArg( VAR Arg : BOOLEAN ;
                       ArgumentName : ARRAY OF CHAR ;
                       DecodedArguments : DecodedInformation ) : INTEGER ;
VAR
    result : INTEGER;
    keyword : KeywordP;
BEGIN
    result := FindArgument (DecodedArguments, ArgumentName, ArgumentTypeSet{StateType,
        IntegerType, CardinalType, BooleanType, FileType, RestType, LiteralType, StringType}, keyword);
    IF result >= 0 THEN
        Arg := keyword^.State
    END;
    RETURN result
END GetStateArg;

(* Was its name given? Acorn: 10470 *)
PROCEDURE GetPresence( VAR Presence : BOOLEAN;
                       ArgumentName : ARRAY OF CHAR;
                       DecodedArguments : DecodedInformation ): INTEGER;
VAR
    result : INTEGER;
    keyword : KeywordP;
BEGIN
    result := FindArgument (DecodedArguments, ArgumentName, ArgumentTypeSet{StateType,
        IntegerType, CardinalType, BooleanType, FileType, RestType, LiteralType, StringType}, keyword);
    IF result >= 0 THEN
        Presence := keyword^.Present
    END;
    RETURN result
END GetPresence;

(* Acorn: 10495 *)
PROCEDURE GetIntegerArg( VAR Arg : INTEGER ;
                         ArgumentName : ARRAY OF CHAR ;
                         Index : CARDINAL ;
                         DecodedArguments : DecodedInformation ) : INTEGER ;
VAR
    result : INTEGER;
    value : ValueR;
    noFile : InfoRec;
BEGIN
    result := GetValue (DecodedArguments, ArgumentName, Index, ArgumentTypeSet{IntegerType}, value,
        noFile);
    IF result < 0 THEN
        RETURN result
    END;
    Arg := INTEGER (value.StringValue);
    RETURN result
END GetIntegerArg;

(* Acorn: 104F5 *)
PROCEDURE GetCardinalArg( VAR Arg : CARDINAL ;
                          ArgumentName : ARRAY OF CHAR ;
                          Index : CARDINAL ;
                          DecodedArguments : DecodedInformation ) : INTEGER ;
VAR
    result : INTEGER;
    value : ValueR;
    noFile : InfoRec;
BEGIN
    result := GetValue (DecodedArguments, ArgumentName, Index, ArgumentTypeSet{CardinalType},
        value, noFile);
    IF result < 0 THEN
        RETURN result
    END;
    Arg := CARDINAL (value.StringValue);
    RETURN result
END GetCardinalArg;

(* Acorn: 10555 *)
PROCEDURE GetBooleanArg( VAR Arg : BOOLEAN;
                         ArgumentName : ARRAY OF CHAR;
                         Index : CARDINAL;
                         DecodedArguments : DecodedInformation ) : INTEGER;
VAR
    result : INTEGER;
    value : ValueR;
    noFile : InfoRec;
BEGIN
    result := GetValue (DecodedArguments, ArgumentName, Index, ArgumentTypeSet{BooleanType}, value,
        noFile);
    IF result < 0 THEN
        RETURN result
    END;
    Arg := value.BooleanValue;
    RETURN result
END GetBooleanArg;

(* Those of a pattern for files are counted one by one. Acorn: 105B7 *)
PROCEDURE GetNumberOfValues( VAR Number : CARDINAL ;
                             ArgumentName : ARRAY OF CHAR ;
                             DecodedArguments : DecodedInformation ): INTEGER ;
VAR
    result : INTEGER;
    keyword : KeywordP;
BEGIN
    result := FindArgument (DecodedArguments, ArgumentName, ArgumentTypeSet{StateType,
        IntegerType, CardinalType, BooleanType, FileType, RestType, LiteralType, StringType}, keyword);
    IF result = 0 THEN
        IF keyword^.Present AND NOT keyword^.State THEN
            Number := 0
        ELSE
            Number := keyword^.Quantity
        END
    END;
    RETURN result
END GetNumberOfValues;

(* The arguments can be NIL. Then there are only global strings. Acorn: 105EE *)
PROCEDURE Substitute( VAR ResultString : ARRAY OF CHAR ;
                      VAR ResultLength : CARDINAL ;
                      Source : ARRAY OF CHAR ;
                      DecodedArguments : DecodedInformation ) : INTEGER ;
BEGIN
    RETURN SubstituteIn (ResultString, ResultLength, Source, DecodedArguments)
END Substitute;

(* Gives back what DecodeInit made. Acorn: 1060B *)
PROCEDURE DecodeEnd( DecodedArguments : DecodedInformation ) : INTEGER ;
BEGIN
    RETURN Forget (DecodedArguments)
END DecodeEnd;

BEGIN
    ValidPassword := "Keith";
    Initialise (Spaces, FALSE);
    Incl (Spaces, 32);
    Incl (Spaces, 9);
    Incl (Spaces, 10);
    Incl (Spaces, 13);
    Incl (Spaces, 12)
END DecodeArg.
