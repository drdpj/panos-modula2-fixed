IMPLEMENTATION MODULE Wild;

(* Names with wild characters. A * stands for any characters, or none, and a ? for one of them.
   This is module 49 of Panos 1.40. *)

FROM CharCodes IMPORT CapitalCh;
FROM Error IMPORT ErrorCode, Facility, NoRoomForResult, WildFacilityErrors;
FROM Signals IMPORT SystemSignal;
FROM Strings IMPORT FindC, LengthC;

CONST
    MostStars = 10;

TYPE
    Places = ARRAY [0..MostStars] OF CARDINAL; (* The first is not used. *)
    MatchRecord = RECORD
        Matched : BOOLEAN;
        InPattern : Places; (* where each * is *)
        InName : Places; (* where what it stands for begins *)
        Length : Places; (* how many characters that has *)
        Stars : CARDINAL;
    END;

(* The name is ours. Acorn: 16548 *)
PROCEDURE WildError (error : WildFacilityErrors) : INTEGER;
BEGIN
    RETURN ErrorCode (WildFacility, ORD (error), "")
END WildError;

(* The same, about a name. The name is ours. Acorn: 1655E *)
PROCEDURE WildErrorAbout (error : WildFacilityErrors; info : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (WildFacility, ORD (error), info)
END WildErrorAbout;

(* Compares a name with a pattern, and notes what each * stands for. When two characters differ, it
   goes back to the last * and lets that stand for one more. Acorn: 16574 *)
PROCEDURE Compare (wild, name : ARRAY OF CHAR; VAR match : MatchRecord) : INTEGER;
VAR
    length : CARDINAL;
    nameLength : CARDINAL;
    stars : CARDINAL;
    i : CARDINAL;
    j : CARDINAL;
    ch : CHAR;
    stuck : BOOLEAN;
BEGIN
    length := LengthC (wild);
    nameLength := LengthC (name);
    stars := 0;
    j := 0;
    LOOP
        IF j = length THEN
            EXIT
        END;
        IF wild [j] = "*" THEN
            INC (stars)
        END;
        INC (j)
    END;
    IF stars > 10 THEN
        RETURN WildErrorAbout (TooManyStarFields, wild)
    END;
    j := 0;
    i := 0;
    match.Stars := 0;
    WHILE i # nameLength DO
        stuck := j = length;
        IF NOT stuck THEN
            ch := wild [j];
            IF ch = "*" THEN
                INC (match.Stars);
                match.InPattern [match.Stars] := j;
                match.InName [match.Stars] := i;
                match.Length [match.Stars] := 0;
                INC (j)
            ELSIF (ch = "?") OR (CapitalCh (ch) = CapitalCh (name [i])) THEN
                INC (j);
                INC (i)
            ELSE
                stuck := TRUE
            END
        END;
        WHILE stuck AND (match.Stars # 0) DO
            i := match.InName [match.Stars] + match.Length [match.Stars];
            IF i # nameLength THEN
                stuck := FALSE;
                INC (match.Length [match.Stars]);
                j := match.InPattern [match.Stars] + 1;
                INC (i)
            ELSE
                DEC (match.Stars)
            END
        END;
        IF stuck THEN
            match.Matched := FALSE;
            RETURN 0
        END
    END;
    IF j = length THEN
        match.Matched := TRUE
    ELSIF (j = length - 1) AND (wild [j] = "*") THEN (* a last * that stands for nothing *)
        INC (match.Stars);
        match.InPattern [match.Stars] := j;
        match.InName [match.Stars] := nameLength;
        match.Length [match.Stars] := 0;
        match.Matched := TRUE
    ELSE
        match.Matched := FALSE
    END;
    RETURN 0
END Compare;

(* Sets match to whether a name matches a pattern. Acorn: 1669F *)
PROCEDURE Match (VAR match : BOOLEAN;
                     wild  : ARRAY OF CHAR;
                     name  : ARRAY OF CHAR): INTEGER;
VAR
    record : MatchRecord;
    result : INTEGER;
BEGIN
    result := Compare (wild, name, record);
    match := record.Matched;
    RETURN result
END Match;

(* Acorn: 166CC *)
PROCEDURE XMatch (wild : ARRAY OF CHAR;
                  name : ARRAY OF CHAR): BOOLEAN;
VAR
    matched : BOOLEAN;
    result : INTEGER;
BEGIN
    result := Match (matched, wild, name);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN matched
END XMatch;

(* Makes a new name from one that matches the old pattern: what each '*' and '?' stood for is put
   in the new pattern. So "*-old", "Hello-old" and "*-new" make "Hello-new".

   FIXED (#79): if the new name just fits, no zero byte is written after the end of the array.

   FIXED (#80): if a '*' at the end of the old pattern stands for nothing, Compare now makes a
   record of it. Without that the length was one too many, and memory could be overwritten.

   FIXED (#81): a '?' after a '*' gets the right character. This looked at the record before the
   right one.
   Acorn: 166F3 *)
PROCEDURE Replace (VAR Result : ARRAY OF CHAR; VAR ResultLength : CARDINAL; Old : ARRAY OF CHAR;
                   Name : ARRAY OF CHAR; New : ARRAY OF CHAR) : INTEGER;
VAR
    length : CARDINAL;
    newLength : CARDINAL;
    i : CARDINAL;
    j : CARDINAL;
    k : CARDINAL;
    oldMarks : CARDINAL;
    oldStars : CARDINAL;
    newMarks : CARDINAL;
    newStars : CARDINAL;
    from : CARDINAL;
    to : CARDINAL;
    unused : CARDINAL;
    inName : CARDINAL;
    inResult : CARDINAL;
    match : MatchRecord;
    result : INTEGER;
    unused2 : CARDINAL;
    unused3 : CARDINAL;
    start : CARDINAL;
    found : BOOLEAN;
BEGIN
    length := LengthC (Old);
    newLength := LengthC (New);
    oldMarks := 0;
    oldStars := 0;
    newMarks := 0;
    newStars := 0;
    IF length # 0 THEN
        FOR i := 0 TO length - 1 DO
            IF Old [i] = "?" THEN
                INC (oldMarks)
            ELSIF Old [i] = "*" THEN
                INC (oldStars)
            END
        END
    END;
    IF newLength # 0 THEN
        FOR from := 0 TO newLength - 1 DO
            IF New [from] = "?" THEN
                INC (newMarks)
            ELSIF New [from] = "*" THEN
                INC (newStars)
            END
        END
    END;
    IF (oldMarks # newMarks) OR (oldStars # newStars) THEN
        RETURN WildErrorAbout (InconsistentStarFields, New)
    END;
    result := Compare (Old, Name, match);
    IF result < 0 THEN
        RETURN result
    END;
    IF match.Matched # TRUE THEN
        RETURN WildErrorAbout (NoMatch, Name)
    END;
    ResultLength := newLength - match.Stars;
    FOR j := 1 TO match.Stars DO
        INC (ResultLength, match.Length [j])
    END;
    IF ResultLength > (HIGH (Result) + 1) THEN
        RETURN NoRoomForResult (WildFacility)
    END;
    j := 0;
    from := 0;
    to := 0;
    WHILE from < newLength DO
        IF New [from] = "*" THEN
            INC (j);
            start := match.InName [j];
            IF match.Length [j] # 0 THEN
                FOR k := start TO start + match.Length [j] - 1 DO
                    Result [to] := Name [k];
                    INC (to)
                END
            END;
            INC (from)
        ELSE
            Result [to] := New [from];
            INC (from);
            INC (to)
        END
    END;
    IF to <= HIGH (Result) THEN (* there is room for a zero *)
        Result [to] := 0C
    END;
    j := 0;
    inName := 0;
    inResult := 0;
    i := 0;
    WHILE i < length DO
        IF Old [i] = "*" THEN
            INC (j);
            inName := match.InName [j] + match.Length [j]
        ELSIF Old [i] = "?" THEN
            found := FindC (Result, "?", inResult);
            Result [inResult] := Name [inName];
            INC (inResult);
            INC (inName)
        ELSE
            INC (inName)
        END;
        INC (i)
    END;
    RETURN 0
END Replace;

(* Returns the length. Acorn: 168F0 *)
PROCEDURE XReplace (VAR Result : ARRAY OF CHAR; Old : ARRAY OF CHAR; Name : ARRAY OF CHAR;
                    New : ARRAY OF CHAR) : CARDINAL;
VAR
    length : CARDINAL;
    result : INTEGER;
BEGIN
    result := Replace (Result, length, Old, Name, New);
    IF result < 0 THEN
        SystemSignal (result, 8)
    END;
    RETURN length
END XReplace;

BEGIN

END Wild.
