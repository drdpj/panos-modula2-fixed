IMPLEMENTATION MODULE TimeAndDate;

(* Times and dates. A time stamp counts hundredths of a second since the start of 1900.
   This is module 7 of Panos 1.40. *)

FROM SYSTEM IMPORT ADR, TKCALL;
FROM CharCodes IMPORT CapitalCh;
FROM Error IMPORT ErrorCode, Facility, NoRoomForResult, TimeFacilityErrors;
FROM Signals IMPORT SystemSignal;
FROM Strings IMPORT CopyCC, ExtractCC, LengthC;

CONST
    AllMonths = "JanFebMarAprMayJunJulAugSepOctNovDec";
    FirstYear = 10; (* years count from 1900 *)
    LastYear = 199; (* 2100 won't be a leap year, and GetTime takes every fourth year as one *)
    FirstYearOf1900s = 80; (* of those with two digits *)

TYPE
    TIME = RECORD
        Year, Month, Day, Hour, Minute, Second, CentiSecond : CARDINAL;
    END;
    MonthNames = ARRAY [0..35] OF CHAR; (* three letters for each *)
    Writer = PROCEDURE (VAR ARRAY OF CHAR, TIME);

VAR
    DaysBefore : ARRAY [0..12] OF CARDINAL; (* up to the end of each month *)
    Month : CARDINAL;

(* Acorn: 00BCC *)
PROCEDURE TimeError (code : TimeFacilityErrors) : INTEGER;
BEGIN
    RETURN ErrorCode (TimeFacility, ORD (code), "")
END TimeError;

(* Writes the last two digits of a number. Acorn: 00BE0 *)
PROCEDURE Plant2 (VAR v : ARRAY OF CHAR; i : CARDINAL; val : CARDINAL);
BEGIN
    v [i] := CHAR (val DIV 10 MOD 10 + ORD ("0"));
    v [i + 1] := CHAR (val MOD 10 + ORD ("0"))
END Plant2;

(* Reads two digits. Returns FALSE if they aren't digits. Acorn: 00C1E *)
PROCEDURE Get2 (v : ARRAY OF CHAR; i : CARDINAL; VAR res : CARDINAL) : BOOLEAN;
VAR
    units : INTEGER;
    tens : INTEGER;
BEGIN
    tens := ORD (v [i]) - ORD ("0");
    units := ORD (v [i + 1]) - ORD ("0");
    IF (tens >= 0) AND (tens <= 9) AND (units >= 0) AND (units <= 9) THEN
        res := CARDINAL (tens) * 10 + CARDINAL (units);
        RETURN TRUE
    END;
    RETURN FALSE
END Get2;

(* Finds the century of a year that has two digits: 80 to 99 are 19xx, and 00 to 79 are 20xx. A
   year after those, counted from 1900, is left as it is. Not in Acorn's: see ValidTime *)
PROCEDURE FullYear (year : CARDINAL) : CARDINAL;
BEGIN
    IF year < FirstYearOf1900s THEN
        RETURN year + 100
    END;
    RETURN year
END FullYear;

(* Is there such a time? The year is from 1900, and those from 1910 to 2099 are accepted.

   FIXED (#77): a day of 0 is refused. It was accepted.

   FIXED (#78): no year after 1999 was accepted, though a time stamp has room for them. Years with
   two digits were all 19xx: see FullYear.
   Acorn: 00C75 *)
PROCEDURE ValidTime (tim : TIME) : BOOLEAN;
VAR
    days : CARDINAL;
BEGIN
    IF (FirstYear <= tim.Year) AND (tim.Year <= LastYear) AND (1 <= tim.Month) AND (tim.Month <= 12)
        THEN
        IF tim.Month = 2 THEN
            IF tim.Year MOD 4 = 0 THEN
                days := 29
            ELSE
                days := 28
            END
        ELSE
            days := ORD (tim.Month IN {1, 3, 5, 7, 8, 10, 12}) + 30
        END;
        RETURN (1 <= tim.Day) AND (tim.Day <= days) AND (tim.Hour < 24) AND (tim.Minute < 60) AND
            (tim.Second < 60) AND (tim.CentiSecond < 100)
    END;
    RETURN FALSE
END ValidTime;

(* Acorn: 00D3F *)
PROCEDURE ValidTimeStamp (ts : TimeStamp) : BOOLEAN;
VAR
    tim : TIME;
BEGIN
    GetTime (ts, tim);
    RETURN ValidTime (tim)
END ValidTimeStamp;

(* Acorn: 00D5F *)
PROCEDURE ReadBBCTime (VAR t : TimeStamp);
VAR
    result : INTEGER;
BEGIN
    t.MS := 0;
    result := TKCALL (7, 1, ADR (t))
END ReadBBCTime;

(* Acorn: 00D7D *)
PROCEDURE SetBBCTime (t : TimeStamp);
VAR
    result : INTEGER;
BEGIN
    result := TKCALL (7, 2, ADR (t))
END SetBBCTime;

(* Works out the parts of a time stamp. Acorn: 00D97 *)
PROCEDURE GetTime (SYSTime : TimeStamp; VAR tim : TIME);
VAR
    units : CARDINAL;
    seconds : CARDINAL;
    minutes : CARDINAL;
    days : CARDINAL;
    rest : CARDINAL;
    year : CARDINAL;
    day : CARDINAL;
    i : CARDINAL;
    leap : BOOLEAN;
BEGIN
    units := SYSTime.LS DIV 256 + SYSTime.MS * 10000H * 256;
    seconds := (units MOD 33750 * 256 + SYSTime.LS MOD 256) DIV 100;
    minutes := seconds DIV 60;
    tim.Hour := minutes DIV 60;
    tim.Minute := minutes MOD 60;
    tim.Second := seconds MOD 60;
    tim.CentiSecond := (SYSTime.MS MOD 100 * 96 + SYSTime.LS MOD 100) MOD 100 * 100 DIV 100;
    days := units DIV 33750;
    IF days < 1460 THEN
        day := days MOD 365 + 1;
        year := days DIV 365;
        leap := FALSE
    ELSE
        rest := days - 1460;
        day := rest MOD 1461 + 1;
        year := rest DIV 1461 * 4 + 4;
        leap := day <= 366;
        IF NOT leap THEN
            INC (year);
            DEC (day, 366);
            INC (year, (day - 1) DIV 365);
            day := (day - 1) MOD 365 + 1
        END
    END;
    tim.Year := year;
    IF leap AND (day = 60) THEN
        tim.Month := 2;
        tim.Day := 29
    ELSE
        IF leap AND (day > 60) THEN
            DEC (day)
        END;
        i := 1;
        WHILE day > DaysBefore [i] DO
            INC (i)
        END;
        DEC (day, DaysBefore [i - 1]);
        tim.Month := i;
        tim.Day := day
    END
END GetTime;

(* Makes a time stamp from its parts. Acorn: 00F55 *)
PROCEDURE PutTime (tim : TIME; VAR ts : TimeStamp);
VAR
    days : CARDINAL;
    units : CARDINAL;
    centiseconds : CARDINAL;
BEGIN
    WITH tim DO
        days := Year * 365 + DaysBefore [Month - 1] + (Day - 1) + Year DIV 4;
        IF (Month < 3) AND (Year MOD 4 = 0) AND (Year # 0) THEN
            DEC (days)
        END;
        centiseconds := (Second + (Minute + Hour * 60) * 60) * 100 + CentiSecond;
        units := days * 33750 + centiseconds DIV 256;
        ts.MS := units DIV 1000000H;
        ts.LS := units MOD 1000000H * 256 + centiseconds MOD 256
    END
END PutTime;

(* Reads the clock. Even if it hasn't been set, and this fails, *stamp is changed. Acorn: 00FFC *)
PROCEDURE BinaryTime (VAR ts: TimeStamp): INTEGER;
BEGIN
    ReadBBCTime (ts);
    IF NOT ValidTimeStamp (ts) THEN
        RETURN TimeError (TimeNotSet)
    END;
    RETURN 0
END BinaryTime;

(* Acorn: 01019 *)
PROCEDURE SetBinaryTime (ts: TimeStamp): INTEGER;
BEGIN
    IF NOT ValidTimeStamp (ts) THEN
        RETURN TimeError (InvalidBinaryTime)
    END;
    SetBBCTime (ts);
    RETURN 0
END SetBinaryTime;

(* The century can be 19 or 20. It could only be 19 before #78. Acorn: 01036 *)
PROCEDURE BinaryTimeOfStandardTime (VAR ts: TimeStamp;
                                    stime: ARRAY OF CHAR): INTEGER;
VAR
    tim : TIME;
    century : CARDINAL;
BEGIN
    IF (LengthC (stime) < 22) OR NOT Get2 (stime, 0, century) OR (century < 19) OR (century > 20) OR
        NOT Get2 (stime, 2, tim.Year) OR NOT Get2 (stime, 5, tim.Month) OR NOT Get2 (stime, 8,
        tim.Day) OR NOT Get2 (stime, 11, tim.Hour) OR NOT Get2 (stime, 14, tim.Minute) OR NOT Get2
        (stime, 17, tim.Second) OR NOT Get2 (stime, 20, tim.CentiSecond) THEN
        RETURN TimeError (BadTimeString)
    END;
    INC (tim.Year, (century - 19) * 100);
    IF NOT ValidTime (tim) THEN
        RETURN TimeError (BadTimeString)
    END;
    PutTime (tim, ts);
    RETURN 0
END BinaryTimeOfStandardTime;

(* FullYear says which century the year is in. Acorn: 011C2 *)
PROCEDURE BinaryTimeOfTextualTime (VAR ts: TimeStamp;
                                   ttime: ARRAY OF CHAR): INTEGER;
VAR
    tim : TIME;

    (* Reads the first three letters of a month, in capitals or not. Acorn: 01148 *)
    PROCEDURE GetMonth (names : MonthNames; s : ARRAY OF CHAR; i : CARDINAL; VAR month : CARDINAL)
        : BOOLEAN;
    VAR
        j : CARDINAL;
        same : BOOLEAN;
        letters : ARRAY [0..3] OF CHAR;
    BEGIN
        FOR j := 0 TO 2 DO
            letters [j] := CapitalCh (s [i + j])
        END;
        month := 0;
        REPEAT
            j := 0;
            REPEAT
                same := letters [j] = CAP (names [month * 3 + j]);
                INC (j)
            UNTIL NOT same OR (j > 2);
            INC (month)
        UNTIL same OR (month > 11);
        RETURN same
    END GetMonth;

BEGIN
    tim.CentiSecond := 0;
    IF (LengthC (ttime) < 18) OR NOT Get2 (ttime, 0, tim.Day) OR NOT GetMonth (AllMonths, ttime,
        3, tim.Month) OR NOT Get2 (ttime, 7, tim.Year) OR NOT Get2 (ttime, 10, tim.Hour) OR
        NOT Get2 (ttime, 13, tim.Minute) OR NOT Get2 (ttime, 16, tim.Second) THEN
        RETURN TimeError (BadTimeString)
    END;
    tim.Year := FullYear (tim.Year);
    IF NOT ValidTime (tim) THEN
        RETURN TimeError (BadTimeString)
    END;
    PutTime (tim, ts);
    RETURN 0
END BinaryTimeOfTextualTime;

(* The numbers are written over an example, which has everything between them. The century was
   always 19 before #78. Acorn: 01289 *)
PROCEDURE WriteStandard (VAR text : ARRAY OF CHAR; tim : TIME);
BEGIN
    CopyCC ("1985-02-17 11:23:12.14", text);
    Plant2 (text, 0, tim.Year DIV 100 + 19);
    Plant2 (text, 2, tim.Year);
    Plant2 (text, 5, tim.Month);
    Plant2 (text, 8, tim.Day);
    Plant2 (text, 11, tim.Hour);
    Plant2 (text, 14, tim.Minute);
    Plant2 (text, 17, tim.Second);
    Plant2 (text, 20, tim.CentiSecond)
END WriteStandard;

(* Acorn: 0133C *)
PROCEDURE WriteTextual (VAR text : ARRAY OF CHAR; tim : TIME);

    (* Copies three letters of names. Acorn: 01308 *)
    PROCEDURE PutMonth (names : MonthNames; VAR text : ARRAY OF CHAR; first : CARDINAL);
    BEGIN
        text [3] := names [first + 0];
        text [4] := names [first + 1];
        text [5] := names [first + 2]
    END PutMonth;

BEGIN
    CopyCC ("16 May 84 20:54:19", text);
    Plant2 (text, 0, tim.Day);
    PutMonth (AllMonths, text, (tim.Month - 1) * 3);
    Plant2 (text, 7, tim.Year);
    Plant2 (text, 10, tim.Hour);
    Plant2 (text, 13, tim.Minute);
    Plant2 (text, 16, tim.Second)
END WriteTextual;

(* Writes a time, and gives the characters of it from "from" up to but not including "to". "error"
   is the code to use if the time stamp isn't valid. Acorn: 013BA *)
PROCEDURE GiveText (VAR text : ARRAY OF CHAR; VAR length : CARDINAL; ts : TimeStamp;
                    error : TimeFacilityErrors; Write : Writer; from, to : CARDINAL) : INTEGER;
VAR
    tim : TIME;
    buffer : ARRAY [0..22] OF CHAR;
BEGIN
    GetTime (ts, tim);
    IF NOT ValidTime (tim) THEN
        RETURN TimeError (error)
    END;
    IF (HIGH (text) + 1) < to - from THEN
        RETURN NoRoomForResult (TimeFacility)
    END;
    Write (buffer, tim);
    ExtractCC (buffer, from, to, text);
    length := to - from;
    RETURN 0
END GiveText;

(* Acorn: 01434 *)
PROCEDURE StandardTimeOfBinaryTime (VAR stime      : ARRAY OF CHAR;
                                    VAR stimelength: CARDINAL;
                                    ts             : TimeStamp): INTEGER;
BEGIN
    RETURN GiveText (stime, stimelength, ts, InvalidBinaryTime, WriteStandard, 0, 22)
END StandardTimeOfBinaryTime;

(* Acorn: 01456 *)
PROCEDURE TextualTimeOfBinaryTime (VAR stime      : ARRAY OF CHAR;
                                   VAR stimelength: CARDINAL;
                                   ts             : TimeStamp): INTEGER;
BEGIN
    RETURN GiveText (stime, stimelength, ts, InvalidBinaryTime, WriteTextual, 0, 18)
END TextualTimeOfBinaryTime;

(* The time now, as "1985-02-17 11:23:12.14". Acorn: 01478 *)
PROCEDURE StandardTime (VAR thetime: ARRAY OF CHAR;
                        VAR length : CARDINAL): INTEGER;
VAR
    stamp : TimeStamp;
BEGIN
    ReadBBCTime (stamp);
    RETURN GiveText (thetime, length, stamp, TimeNotSet, WriteStandard, 0, 22)
END StandardTime;

(* The time now, as "20:54:19". Acorn: 014AB *)
PROCEDURE Time (VAR thetime: ARRAY OF CHAR;
                VAR length : CARDINAL): INTEGER;
VAR
    stamp : TimeStamp;
BEGIN
    ReadBBCTime (stamp);
    RETURN GiveText (thetime, length, stamp, TimeNotSet, WriteTextual, 10, 18)
END Time;

(* The date now, as "16 May 84". Acorn: 014E0 *)
PROCEDURE Date (VAR thedate: ARRAY OF CHAR;
                VAR length : CARDINAL): INTEGER;
VAR
    stamp : TimeStamp;
BEGIN
    ReadBBCTime (stamp);
    RETURN GiveText (thedate, length, stamp, TimeNotSet, WriteTextual, 0, 9)
END Date;

(* The time and date now, as "16 May 84 20:54:19". Acorn: 01513 *)
PROCEDURE TimeAndDate (VAR thetimeanddate: ARRAY OF CHAR;
                       VAR length        : CARDINAL): INTEGER;
VAR
    stamp : TimeStamp;
BEGIN
    ReadBBCTime (stamp);
    RETURN GiveText (thetimeanddate, length, stamp, TimeNotSet, WriteTextual, 0, 18)
END TimeAndDate;

(* Acorn: 01546 *)
PROCEDURE XBinaryTime (VAR ts: TimeStamp);
VAR
    result : INTEGER;
BEGIN
    result := BinaryTime (ts);
    IF result < 0 THEN
        SystemSignal (result, 1)
    END
END XBinaryTime;

(* Acorn: 0155E *)
PROCEDURE XSetBinaryTime (ts: TimeStamp);
VAR
    result : INTEGER;
BEGIN
    result := SetBinaryTime (ts);
    IF result < 0 THEN
        SystemSignal (result, 1)
    END
END XSetBinaryTime;

(* Acorn: 01576 *)
PROCEDURE XBinaryTimeOfStandardTime (VAR ts: TimeStamp;
                                     stime: ARRAY OF CHAR);
VAR
    result : INTEGER;
BEGIN
    result := BinaryTimeOfStandardTime (ts, stime);
    IF result < 0 THEN
        SystemSignal (result, 3)
    END
END XBinaryTimeOfStandardTime;

(* Acorn: 01594 *)
PROCEDURE XBinaryTimeOfTextualTime (VAR ts: TimeStamp;
                                    ttime: ARRAY OF CHAR);
VAR
    result : INTEGER;
BEGIN
    result := BinaryTimeOfTextualTime (ts, ttime);
    IF result < 0 THEN
        SystemSignal (result, 3)
    END
END XBinaryTimeOfTextualTime;

(* Acorn: 015B2 *)
PROCEDURE XStandardTimeOfBinaryTime (VAR stime: ARRAY OF CHAR;
                                     ts        : TimeStamp): CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := StandardTimeOfBinaryTime (stime, length, ts);
    IF result < 0 THEN
        SystemSignal (result, 3)
    END;
    RETURN length
END XStandardTimeOfBinaryTime;

(* Acorn: 015D6 *)
PROCEDURE XTextualTimeOfBinaryTime (VAR stime: ARRAY OF CHAR;
                                    ts        : TimeStamp): CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := TextualTimeOfBinaryTime (stime, length, ts);
    IF result < 0 THEN
        SystemSignal (result, 3)
    END;
    RETURN length
END XTextualTimeOfBinaryTime;

(* Acorn: 015FA *)
PROCEDURE XTime (VAR thetime: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := Time (thetime, length);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN length
END XTime;

(* Acorn: 0161B *)
PROCEDURE XStandardTime (VAR thetime: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := StandardTime (thetime, length);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN length
END XStandardTime;

(* Acorn: 0163C *)
PROCEDURE XDate (VAR thedate: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := Date (thedate, length);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN length
END XDate;

(* Acorn: 0165D *)
PROCEDURE XTimeAndDate (VAR thetimeanddate: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
    length : CARDINAL;
BEGIN
    result := TimeAndDate (thetimeanddate, length);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN length
END XTimeAndDate;

(* Has the clock been set? The name is ours. Acorn: 0167E *)
PROCEDURE IsSet () : BOOLEAN;
VAR
    stamp : TimeStamp;
BEGIN
    ReadBBCTime (stamp);
    RETURN ValidTimeStamp (stamp)
END IsSet;

(* Makes a time stamp from the parts of a time. The year is from 1900, or has two digits: see
   FullYear.

   FIXED (#54): the year from a Master's clock has two digits, so 26 was taken as 1926. The name is
   ours.
   Acorn: 0169B *)
PROCEDURE BinaryTimeOfParts (VAR ts : TimeStamp;
                             year, month, day, hour, minute, second, hundredth : CARDINAL) :
                                 INTEGER;
VAR
    tim : TIME;
BEGIN
    tim.Year := FullYear (year);
    tim.Month := month;
    tim.Day := day;
    tim.Hour := hour;
    tim.Minute := minute;
    tim.Second := second;
    tim.CentiSecond := hundredth;
    IF NOT ValidTime (tim) THEN
        RETURN TimeError (InvalidBinaryTime)
    END;
    PutTime (tim, ts);
    RETURN 0
END BinaryTimeOfParts;

BEGIN
    DaysBefore [0] := 0;
    DaysBefore [1] := 31;
    DaysBefore [2] := 59;
    FOR Month := 3 TO 12 DO
        DaysBefore [Month] := DaysBefore [Month - 1] + 30 + ORD (Month IN {1, 3, 5, 7, 8, 10, 12})
    END
END TimeAndDate.
