IMPLEMENTATION MODULE Command;

(* Panos's command line: it reads commands, and obeys those of its own.
   This is module 39 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, WORD;
FROM CharCodes IMPORT CapitalCh;
FROM Convert IMPORT CardinalToString, StringToBoolean, StringToCardinal, StringToInteger;
FROM Debug IMPORT RawWrch, UseWrch;
FROM DecodeArg IMPORT ArgumentInit, DecodeEnd, DecodeInit, DecodedInformation, GetCardinalArg,
    GetFileArg, GetNumberOfValues, GetPresence, GetStateArg, GetStringArg, Substitute;
FROM Error IMPORT ClearErrorInformationCache, ErrorCode, Facility, GetErrorMessage;
FROM Failures IMPORT InitialisationFails;
FROM Fields IMPORT Extract, Insert;
FROM File IMPORT AllLikeDFS, CreateFile, DeleteFile, GetFileInformation, GetWorkingDirectory,
    InfoRec, LoadFile, OSFileArray, PanosNames, SetFileInformation, SetWorkingDirectory,
    StoreFileAddress;
FROM GlobalString IMPORT DeleteGlobalString, GetGlobalString, SetGlobalString;
FROM HostFiles IMPORT UseOneDrive;
FROM IO IMPORT CloseStream, ControlStream, CurrentByte, ErrorStream, FindInput, FindOutput,
    FindUpdate, InputStream, OutputStream, ReadByte, SBlockWrite, SReadByte, SWriteByte,
    SelectInput, SelectOutput, SetControlStream, SetErrorStream;
FROM Program IMPORT Execute, ObeyFile, RunFile, SetKnownCommandsPath, SwitchRequired,
    VerbosityRequired;
FROM Signals IMPORT SystemSignal;
FROM Store IMPORT DescribeUsedChain;
FROM Strings IMPORT ConcatCC, CopyCC, ExtractCC, FindC, LengthC;
FROM TimeAndDate IMPORT TimeStamp;
FROM TrapHandler IMPORT CallCommandProc, SetProcDebug;
FROM Utils IMPORT AddExtension, EqualIgnoringCase, ExtractElement;
FROM XDecodeArg IMPORT XGetStateArg;
FROM XIO IMPORT XBlockWrite, XCloseStream, XFindInput, XInputStream, XSelectInput, XWriteByte;

TYPE
    CommandName = ARRAY [0..50] OF CHAR;
    FileName = ARRAY [0..79] OF CHAR;
    Identification = ARRAY [0..127] OF CHAR;
    FileNames = ARRAY [1..4] OF FileName;
    FileInfos = ARRAY [1..4] OF InfoRec;
    CommandNames = ARRAY [0..10] OF CommandName;
    StreamProc = PROCEDURE (CARDINAL) : INTEGER;

VAR
    Interactive : BOOLEAN; (* the user is typing, and it isn't a command file *)
    Finished : BOOLEAN; (* there are no more lines to obey *)
    LineResult : INTEGER; (* of the line that is being obeyed *)
    FilesArguments : DecodedInformation; (* those of the command file, or NIL *)
    DebugStream : CARDINAL;
    JustDot : ARRAY [0..1] OF CHAR;

(* Acorn: 1160C *)
PROCEDURE WriteDebug (c : WORD);
BEGIN
    IF SWriteByte (DebugStream, CARDINAL (c)) < 0 THEN
    END
END WriteDebug;

(* These say nothing if they fail. Acorn: 1161F *)
PROCEDURE PutChar (c : WORD);
VAR
    result : INTEGER;
BEGIN
    result := SWriteByte (ErrorStream (), CARDINAL (c))
END PutChar;

(* Acorn: 11632 *)
PROCEDURE Put (text : ARRAY OF CHAR);
VAR
    result : INTEGER;
    written : CARDINAL;
BEGIN
    result := SBlockWrite (written, ErrorStream (), LengthC (text), ADR (text [0]))
END Put;

(* Acorn: 11653 *)
PROCEDURE PutLine (text : ARRAY OF CHAR);
BEGIN
    Put (text);
    PutChar (10)
END PutLine;

(* Acorn: 11668 *)
PROCEDURE Error (code : CARDINAL) : INTEGER;
BEGIN
    RETURN ErrorCode (CliFacility, code, "")
END Error;

(* Acorn: 1167E *)
PROCEDURE ErrorAbout (code : CARDINAL; text : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (CliFacility, code, text)
END ErrorAbout;

(* Reports an error, and makes it the result of the line. If there was one already, the lower
   number is kept. Acorn: 11694 *)
PROCEDURE Check (result : INTEGER);
BEGIN
    IF result < LineResult THEN
        LineResult := Report (result)
    END
END Check;

(* Writes the message of an error, unless that has been done already. Returns the error, changed
   to say that it has. Acorn: 116E5 *)
PROCEDURE Report (error : INTEGER) : INTEGER;
VAR
    detector : ARRAY [0..20] OF CHAR;
    interested : ARRAY [0..20] OF CHAR;
    message : ARRAY [0..79] OF CHAR;
    length : CARDINAL;
    length2 : CARDINAL;
    length3 : CARDINAL;
    ignored : INTEGER;
    unused : CARDINAL;

    (* Acorn: 116A9 *)
    PROCEDURE PutNumber (number : CARDINAL);
    BEGIN
            IF number >= 10 THEN
                PutNumber (number DIV 10)
            END;
            PutChar (number MOD 10 + ORD ("0"))
    END PutNumber;

BEGIN
    IF error >= 0 THEN
    ELSIF Extract (error, 28, 30) = 0 THEN
    ELSE
        IF error >= -511 THEN
            Put ("+++ Error -");
            PutNumber (-error)
        ELSE
            ignored := GetErrorMessage (detector, length, interested, length2, message, length3, error);
            Put ("+++ ");
            PutLine (message);
            Put ("+++ Detected by module ");
            Put (detector)
        END;
        PutLine ("");
        Insert (error, 28, 30, 0)
    END;
    RETURN error
END Report;

(* Reads a line from the input. The end of a command file isn't an error, but there are no more
   lines to obey. When the user is typing, it is, or it may be Escape. Then nothing more can be
   read from that stream, so another is opened. Acorn: 117A4 *)
PROCEDURE ReadLine (VAR line : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    i : CARDINAL;
BEGIN
    i := 0;
    LOOP
        result := ReadByte ();
        IF result = 126 THEN
            IF CurrentByte () = 10 THEN
                result := ReadByte ()
            ELSIF i <= HIGH (line) THEN
                line [i] := "~";
                INC (i)
            END
        ELSIF (result < 0) OR (result = 10) THEN
            EXIT
        ELSIF i <= HIGH (line) THEN
            line [i] := CHAR (result);
            INC (i)
        END
    END;
    IF i <= HIGH (line) THEN
        line [i] := 0C
    END;
    IF result < 0 THEN
        IF NOT Interactive THEN
            Finished := TRUE;
            result := 0
        ELSE
            XCloseStream (XInputStream ());
            XSelectInput (XFindInput ("kb:"))
        END
    END;
    RETURN result
END ReadLine;

(* The help of a command file is in its lines that begin with ".Help". This is called if the user
   asks for it. Acorn: 11830 *)
PROCEDURE ShowFilesHelp ();
VAR
    buffer : ARRAY [0..254] OF CHAR;
BEGIN
    WHILE NOT Finished AND (ReadLine (buffer) >= 0) DO
        IF TakeWord (".Help", FALSE, buffer) THEN
            XBlockWrite (LengthC (buffer), ADR (buffer [0]));
            XWriteByte (10)
        END
    END;
    Finished := FALSE
END ShowFilesHelp;

(* If a line begins with this word, such as ".key", takes it off the line, perhaps with the spaces
   after it. If not, the line stays as it was. Acorn: 11889 *)
PROCEDURE TakeWord (word : ARRAY OF CHAR; takeSpaces : BOOLEAN; VAR line : ARRAY OF CHAR) :
    BOOLEAN;
VAR
    length : CARDINAL;
    last : CARDINAL;
    i : CARDINAL;
    j : CARDINAL;
    ch : CHAR;
BEGIN
    IF line [0] = "$" THEN
        i := 1
    ELSE
        i := 0
    END;
    last := HIGH (line);
    LOOP
        IF i > last THEN
            RETURN FALSE
        END;
        ch := line [i];
        IF ch = 0C THEN
            RETURN FALSE
        END;
        IF (ch # " ") AND (ch # 11C) THEN
            EXIT
        END;
        INC (i)
    END;
    IF ch # "." THEN
        RETURN FALSE
    END;
    j := 0;
    length := LengthC (word);
    REPEAT
        IF (i > last) OR (CapitalCh (line [i]) # CapitalCh (word [j])) THEN
            RETURN FALSE
        END;
        INC (i);
        INC (j)
    UNTIL j = length;
    IF i <= last THEN
        ch := line [i];
        IF (ch # 0C) AND (ch # " ") AND (ch # 11C) THEN
            RETURN FALSE
        END
    END;
    IF takeSpaces THEN
        WHILE (i <= last) AND ((line [i] = " ") OR (line [i] = 11C)) DO
            INC (i)
        END
    END;
    j := 0;
    WHILE (i <= last) AND (line [i] # 0C) DO
        line [j] := line [i];
        INC (i);
        INC (j)
    END;
    line [j] := 0C;
    RETURN TRUE
END TakeWord;

(* Obeys a command file. The result is that of the last line. Acorn: 1197A *)
PROCEDURE Obey (VAR Result : INTEGER; information : ADDRESS;
                FileName, ProcedureName, ProgramName, ArgumentString : ARRAY OF CHAR) : INTEGER;
VAR
    stream : INTEGER;
    oldArguments : DecodedInformation;
    newArguments : DecodedInformation;
    oldFinished : BOOLEAN;
    length : CARDINAL;
    oldResult : INTEGER;
    result : INTEGER;
    identification : Identification;
    path : ARRAY [0..127] OF CHAR;
    line : ARRAY [0..255] OF CHAR;
    oldInteractive : BOOLEAN;
    ignored : INTEGER;
    unused : CARDINAL;

    (* The same without a report. Acorn: 11969 *)
    PROCEDURE CheckQuietly (result : INTEGER);
    BEGIN
            IF result < LineResult THEN
                LineResult := result
            END
    END CheckQuietly;

BEGIN
    AddExtension (FileName, "-cmd", path);
    oldResult := LineResult;
    oldArguments := FilesArguments;
    oldFinished := Finished;
    oldInteractive := Interactive;
    Interactive := FALSE;
    LineResult := 0;
    stream := FindInput (path);
    CheckQuietly (stream);
    IF LineResult < 0 THEN
    ELSE
        CheckQuietly (SelectInput (stream));
        CheckQuietly (ReadLine (line));
        IF TakeWord (".Identify", TRUE, line) THEN
            length := LengthC (line);
            IF length > 128 THEN
                line [128] := 0C
            END;
            CopyCC (line, identification);
            CheckQuietly (ReadLine (line))
        ELSE
            identification := "Command file"
        END;
        IF LineResult < 0 THEN
        ELSE
            IF TakeWord (".key", TRUE, line) THEN
                CheckQuietly (ArgumentInit (newArguments, line, FALSE, TRUE, identification, ShowFilesHelp));
                FilesArguments := newArguments
            ELSE
                CheckQuietly (ArgumentInit (newArguments, "Arguments/L", FALSE, TRUE, identification,
                    ShowFilesHelp));
                FilesArguments := newArguments;
                IF LineResult >= 0 THEN
                    CheckQuietly (InterpretString (line))
                END
            END;
            IF (LineResult < 0) AND IsStoppedBy (LineResult) THEN
            ELSE
                LineResult := InterpretCommands ()
            END;
            IF IsShown () THEN
                Put ("[[[ End of command file '");
                Put (FileName);
                PutLine ("' ]]]")
            END;
            ignored := DecodeEnd (FilesArguments)
        END
    END;
    FilesArguments := oldArguments;
    Interactive := oldInteractive;
    Finished := oldFinished;
    result := LineResult;
    LineResult := oldResult;
    RETURN result
END Obey;

(* Obeys a command file, as a program. If the program is ended by Stop, as it is after "-help",
   that comes back to here. What was being obeyed before goes on as it was.

   FIXED (#1): Result is set too, as those who call this look at it. After a command file that ended
   well it was whatever had been on the stack. Acorn: 11B3A *)
PROCEDURE ObeyCommands (VAR Result : INTEGER; information : ADDRESS;
                        FileName, ProcedureName, ProgramName, ArgumentString : ARRAY OF CHAR) :
                            INTEGER;
BEGIN
    Result := CallCommandProc (Obey, Result, information, FileName, ProcedureName, ProgramName,
        ArgumentString);
    RETURN Result
END ObeyCommands;

    (* Are the lines of a command file shown? The file's own argument "Verbose" says so, or the
       global string CLI$Echo, or how much programs say. Acorn: 11B66 *)
    PROCEDURE IsShown () : BOOLEAN;
    VAR
        given : BOOLEAN;
        shown : BOOLEAN;
        result : INTEGER;
        length : CARDINAL;
        buffer : ARRAY [0..19] OF CHAR;
    BEGIN
        IF (GetPresence (given, "Verbose", FilesArguments) >= 0) AND given THEN
            result := GetStateArg (shown, "Verbose", FilesArguments);
            IF result < 0 THEN
                shown := FALSE
            END
        ELSIF GetGlobalString (buffer, length, "CLI$Echo") >= 0 THEN
            IF StringToBoolean (shown, buffer) >= 0 THEN
            ELSE
                shown := FALSE
            END
        ELSE
            shown := VerbosityRequired (FilesArguments) >= 3
        END;
        RETURN shown
    END IsShown;

    (* Does this result stop a command file? Only the codes are compared, without the facility.
       With the usual CLI$Stop an error of Panos does, and so does a program's own from -512 to
       -64, but one from -63 to -1 doesn't. If CLI$Stop is 0, nothing does. Acorn: 11C5A *)
    PROCEDURE IsStoppedBy (result : INTEGER) : BOOLEAN;
    VAR
        stop : INTEGER;
        code : CARDINAL;
        stopCode : CARDINAL;

        (* The number in the global string CLI$Stop, which can be negative. Acorn: 11BF6 *)
        PROCEDURE StopCode () : INTEGER;
        VAR
                code : INTEGER;
                positive : CARDINAL;
                length : CARDINAL;
                buffer : ARRAY [0..34] OF CHAR;
        BEGIN
                IF GetGlobalString (buffer, length, "CLI$Stop") >= 0 THEN
                    IF buffer [0] = "-" THEN
                        IF StringToInteger (code, buffer) >= 0 THEN
                            RETURN code
                        END
                    ELSIF StringToCardinal (positive, buffer) >= 0 THEN
                        RETURN positive
                    END
                END;
                RETURN -64
        END StopCode;

    BEGIN
        IF result >= 0 THEN
            RETURN FALSE
        ELSE
            stop := StopCode ();
            stopCode := Extract (stop, 0, 8);
            code := Extract (result, 0, 8);
            IF (code > stopCode) OR (stop = 0) THEN
                RETURN FALSE
            END;
            RETURN TRUE
        END
    END IsStoppedBy;

    (* Reads lines from the input and obeys them, until the end of a file, an error that stops it,
       or ".quit". Returns the result of the last one. Acorn: 11C99 *)
    PROCEDURE InterpretCommands() : INTEGER;
    VAR
        length : CARDINAL;
        angle : CARDINAL;
        backslash : CARDINAL;
        buffer : ARRAY [0..254] OF CHAR;
        unused : CARDINAL;
        given : BOOLEAN;
    BEGIN
        Finished := FALSE;
        LOOP
            LineResult := 0;
            ClearErrorInformationCache;
            IF Interactive THEN
                IF GetGlobalString (buffer, length, "CLI$Prompt") >= 0 THEN
                    angle := 0;
                    backslash := 0;
                    IF (FindC (buffer, "<", angle) OR FindC (buffer, "\", backslash)) AND (Substitute
                        (buffer,
                        length, buffer, DecodedInformation (NIL)) >= 0) THEN
                    END;
                    Put (buffer)
                END
            END;
            Check (ReadLine (buffer));
            IF LineResult < 0 THEN
                SetResultCode (LineResult)
            ELSIF NOT Finished THEN
                Check (InterpretString (buffer))
            END;
            IF Finished THEN
                EXIT
            END;
            IF (LineResult < 0) AND NOT Interactive THEN
                IF (GetPresence (given, "Abandon", FilesArguments) >= 0) AND given THEN
                    IF XGetStateArg ("Abandon", FilesArguments) THEN
                        EXIT
                    END
                ELSIF IsStoppedBy (LineResult) THEN
                    EXIT
                END
            END
        END;
        RETURN LineResult
    END InterpretCommands;

    (* Divides a line into the name of a command and its arguments. Returns false if there is
       nothing in it. Acorn: 11DA8 *)
    PROCEDURE Divide (line : ARRAY OF CHAR; VAR name : ARRAY OF CHAR; VAR arguments : ARRAY OF
                  CHAR) : BOOLEAN;
    VAR
        i : CARDINAL;
        length : CARDINAL;
    BEGIN
        i := 0;
        IF ExtractElement (line, i, name) THEN
            length := LengthC (line);
            WHILE (i < length) AND ((line [i] = " ") OR (line [i] = 11C)) DO
                INC (i)
            END;
            ExtractCC (line, i, length, arguments);
            RETURN TRUE
        END;
        RETURN FALSE
    END Divide;

    (* Obeys a line. In a command file it must begin with a '$'. A report of an error is written,
       and the result is put in CLI$ResultCode too. FAULT: an error in "<name>" is reported only
       for a line of a command file that is shown. If it isn't, or the user is typing, the line is
       obeyed with "<name>" as it is. Acorn: 12D3C *)
    PROCEDURE InterpretString( Line : ARRAY OF CHAR ) : INTEGER;
    VAR
        result : INTEGER;
        programResult : INTEGER;
        length : CARDINAL;
        typedLength : CARDINAL;
        angle : CARDINAL;
        backslash : CARDINAL;
        oldInteractive : BOOLEAN;
        oldFinished : BOOLEAN;
        typedName : CommandName;
        text : ARRAY [0..254] OF CHAR;
        name : ARRAY [0..254] OF CHAR;
        commandArguments : ARRAY [0..254] OF CHAR;
        unused : ARRAY [0..255] OF CHAR;

        (* Acorn: 11E0A *)
        PROCEDURE Set (arguments : ARRAY OF CHAR);
        VAR
                decoded : DecodedInformation;
                name : ARRAY [0..62] OF CHAR;
                value : ARRAY [0..254] OF CHAR;
                length : CARDINAL;
        BEGIN
                Check (DecodeInit (decoded, "Name/A,Value/A/L", arguments));
                IF LineResult < 0 THEN
                ELSE
                    Check (GetStringArg (name, length, "Name", 1, decoded));
                    Check (GetStringArg (value, length, "Value", 1, decoded));
                    IF LineResult >= 0 THEN
                        Check (SetGlobalString (name, value))
                    END;
                    Check (DecodeEnd (decoded))
                END
        END Set;

        (* Acorn: 11E9F *)
        PROCEDURE Delete (arguments : ARRAY OF CHAR);
        VAR
                decoded : DecodedInformation;
                name : ARRAY [0..62] OF CHAR;
                length : CARDINAL;
        BEGIN
                Check (DecodeInit (decoded, "Name/A", arguments));
                IF LineResult < 0 THEN
                ELSE
                    Check (GetStringArg (name, length, "Name", 1, decoded));
                    IF LineResult < 0 THEN
                    ELSE
                        Check (DeleteGlobalString (name))
                    END;
                    Check (DecodeEnd (decoded))
                END
        END Delete;

        (* Acorn: 11F0A *)
        PROCEDURE ShowDirectory;
        VAR
                buffer : ARRAY [0..254] OF CHAR;
                length : CARDINAL;
        BEGIN
                Check (GetWorkingDirectory (buffer, length));
                IF LineResult < 0 THEN
                ELSE
                    PutLine (buffer)
                END
        END ShowDirectory;

        (* The same, from the global string. Acorn: 11F3E *)
        PROCEDURE UsePath;
        VAR
                buffer : ARRAY [0..254] OF CHAR;
                length : CARDINAL;
        BEGIN
                IF GetGlobalString (buffer, length, "CLI$Path") < 0 THEN
                    Check (ErrorCode (ControlFacility, 3, ""))
                ELSE
                    Check (SetKnownCommandsPath (buffer))
                END
        END UsePath;

        (* Sets the directories where programs are looked for. Acorn: 11F8D *)
        PROCEDURE SetPath (arguments : ARRAY OF CHAR);
        VAR
                decoded : DecodedInformation;
                length : CARDINAL;
                buffer : ARRAY [0..254] OF CHAR;
        BEGIN
                Check (DecodeInit (decoded, "Path/A/L", arguments));
                IF LineResult < 0 THEN
                ELSE
                    Check (GetStringArg (buffer, length, "Path", 1, decoded));
                    IF LineResult < 0 THEN
                    ELSE
                        Check (SetGlobalString ("CLI$Path", buffer));
                        IF LineResult < 0 THEN
                        ELSE
                            Check (SetKnownCommandsPath (buffer))
                        END
                    END;
                    Check (DecodeEnd (decoded))
                END
        END SetPath;

        (* Acorn: 12017 *)
        PROCEDURE Cache (arguments : ARRAY OF CHAR);
        VAR
                decoded : DecodedInformation;
                names : FileNames;
                target : ARRAY [0..63] OF CHAR;
                length : CARDINAL;
                i : CARDINAL;
                j : CARDINAL;
                total : CARDINAL;
                count : CARDINAL;
                targets : CARDINAL;
                result : INTEGER;
                ignored : INTEGER;
                infos : FileInfos;
                info : InfoRec;
                address : ADDRESS;
                room : CARDINAL;
                force : BOOLEAN;
                ch : CHAR;
        BEGIN
                Check (DecodeInit (decoded, "FILE/E/4 As/1 Force/S", arguments));
                IF LineResult >= 0 THEN
                    Check (GetNumberOfValues (count, "FILE", decoded));
                    i := 0;
                    total := 0;
                    REPEAT
                        INC (i);
                        Check (GetFileArg (names [i], length, infos [i], "file", i, decoded));
                        IF LineResult >= 0 THEN
                            IF length <= 79 THEN
                                names [i] [length] := 0C
                            END;
                            INC (total, infos [i].params [2])
                        END
                    UNTIL (LineResult < 0) OR (i = count);
                    IF LineResult >= 0 THEN
                        Check (GetNumberOfValues (targets, "as", decoded));
                        IF LineResult >= 0 THEN
                            IF targets = 0 THEN
                                length := LengthC (names [1]);
                                j := length;
                                LOOP
                                    IF j = 0 THEN
                                        EXIT
                                    END;
                                    DEC (j);
                                    ch := names [1] [j];
                                    IF (ch = ".") OR (ch = ":") THEN
                                        INC (j);
                                        EXIT
                                    END
                                END;
                                ExtractCC (names [1], j, length, target)
                            ELSE
                                Check (GetStringArg (target, length, "as", 1, decoded))
                            END;
                            IF LineResult >= 0 THEN
                                ConcatCC ("Store:", target, target);
                                force := SwitchRequired ("Force", decoded, FALSE);
                                IF force THEN
                                    result := GetFileInformation (info.params, info.stamp, target);
                                    IF result >= 1 THEN
                                        Insert (info.params [3], 0, 3, 7);
                                        ignored := SetFileInformation (target, info.params,
                                            info.stamp);
                                        Check (DeleteFile (target))
                                    ELSE
                                        LineResult := 0
                                    END
                                END;
                                IF LineResult >= 0 THEN
                                    Check (CreateFile (target, total));
                                    IF LineResult >= 0 THEN
                                        Check (SetFileInformation (target, infos [1].params,
                                            infos
                                            [1].stamp));
                                        IF LineResult >= 0 THEN
                                            Check (StoreFileAddress (address, room, target));
                                            i := 0;
                                            WHILE (LineResult >= 0) AND (i < count) DO
                                                INC (i);
                                                length := infos [i].params [2];
                                                Check (LoadFile (names [i], room, address));
                                                DEC (room, length);
                                                INC (address, length)
                                            END
                                        END;
                                        IF LineResult < 0 THEN
                                            ignored := DeleteFile (target)
                                        END
                                    END
                                END
                            END
                        END
                    END;
                    Check (DecodeEnd (decoded))
                END
        END Cache;

        (* Writes its arguments, each as a line. If they make no sense as arguments, writes the
           whole text to the error stream as it is. Acorn: 122AE *)
        PROCEDURE Echo (VAR arguments : ARRAY OF CHAR);
        VAR
                decoded : DecodedInformation;
                i : CARDINAL;
                lines : CARDINAL;
                chars : CARDINAL;
                stream : CARDINAL;
                value : CARDINAL;
                ended : BOOLEAN;
                endLast : BOOLEAN;
                given : BOOLEAN;
                lineFeed : BOOLEAN;
                return : BOOLEAN;
                length : CARDINAL;
                result : INTEGER;
                written : CARDINAL;
                buffer : ARRAY [0..255] OF CHAR;
                output : ARRAY [0..79] OF CHAR;
        BEGIN
                result := DecodeInit (decoded,
                    "NL=Line/L/? Chars/K/C/? TERMinate/S CR/S LF/S TO=OUTput/K[OUTPUT:]",
                        arguments);
                IF result < 0 THEN
                    PutLine (arguments)
                ELSE
                    Check (GetNumberOfValues (lines, "Line", decoded));
                    IF LineResult >= 0 THEN
                        Check (GetPresence (ended, "TERMinate", decoded));
                        IF LineResult >= 0 THEN
                            IF ended THEN
                                Check (GetStateArg (endLast, "TERMinate", decoded))
                            ELSE
                                endLast := TRUE
                            END
                        END
                    END;
                    IF LineResult >= 0 THEN
                        Check (GetStateArg (return, "CR", decoded))
                    END;
                    IF LineResult >= 0 THEN
                        Check (GetPresence (given, "LF", decoded));
                        IF LineResult >= 0 THEN
                            IF given THEN
                                Check (GetStateArg (lineFeed, "LF", decoded))
                            ELSE
                                lineFeed := TRUE
                            END
                        END
                    END;
                    IF LineResult >= 0 THEN
                        Check (GetNumberOfValues (chars, "Chars", decoded))
                    END;
                    IF LineResult >= 0 THEN
                        IF chars > 256 THEN
                            chars := 256
                        END;
                        Check (GetStringArg (output, length, "TO", 1, decoded))
                    END;
                    IF LineResult >= 0 THEN
                        IF length < 80 THEN
                            output [length] := 0C
                        END;
                        result := FindOutput (output);
                        Check (result)
                    END;
                    IF LineResult >= 0 THEN
                        stream := result;
                        i := 0;
                        WHILE (LineResult >= 0) AND (i < chars) DO
                            INC (i);
                            Check (GetCardinalArg (value, "Chars", i, decoded));
                            buffer [i - 1] := CHAR (value MOD 256)
                        END;
                        i := 0;
                        WHILE (LineResult >= 0) AND (i < chars) DO
                            INC (i);
                            Check (SWriteByte (stream, ORD (buffer [i - 1])))
                        END;
                        i := 0;
                        WHILE (LineResult >= 0) AND (i < lines) DO
                            INC (i);
                            Check (GetStringArg (buffer, length, "Line", i, decoded));
                            IF LineResult >= 0 THEN
                                Check (SBlockWrite (written, stream, length, ADR (buffer [0])));
                                IF (LineResult >= 0) AND ((i < lines) OR endLast) THEN
                                    IF return THEN
                                        Check (SWriteByte (stream, 13))
                                    END;
                                    IF (LineResult >= 0) AND lineFeed THEN
                                        Check (SWriteByte (stream, 10))
                                    END
                                END
                            END
                        END;
                        result := OutputStream ();
                        IF (result < 0) OR (stream # CARDINAL (result)) THEN
                            result := ErrorStream ();
                            IF (result < 0) OR (stream # CARDINAL (result)) THEN
                                Check (CloseStream (stream))
                            END
                        END
                    END;
                    Check (DecodeEnd (decoded))
                END
        END Echo;

        (* Sends the messages of Debug to a stream, or back to the screen. Acorn: 12514 *)
        PROCEDURE SetDebug (arguments : ARRAY OF CHAR);
        VAR
                result : INTEGER;
        BEGIN
                IF LengthC (arguments) = 0 THEN
                    IF CloseStream (DebugStream) < 0 THEN
                    END;
                    DebugStream := 0;
                    UseWrch (RawWrch)
                ELSE
                    result := FindOutput (arguments);
                    Check (result);
                    IF result < 0 THEN
                    ELSE
                        IF CloseStream (DebugStream) < 0 THEN
                        END;
                        DebugStream := result;
                        UseWrch (WriteDebug)
                    END
                END
        END SetDebug;

        (* Sets how much is reported of the calls that programs make. Acorn: 12568 *)
        PROCEDURE SetCallDebug (arguments : ARRAY OF CHAR);
        VAR
                level : CARDINAL;
                decoded : DecodedInformation;
        BEGIN
                Check (DecodeInit (decoded, "Level/C[1]", arguments));
                IF LineResult < 0 THEN
                ELSE
                    Check (GetCardinalArg (level, "Level", 1, decoded));
                    IF LineResult < 0 THEN
                    ELSE
                        SetProcDebug (level)
                    END;
                    Check (DecodeEnd (decoded))
                END
        END SetCallDebug;

        (* Waits for Return, from the keyboard or another stream. Acorn: 125BA *)
        PROCEDURE Wait (arguments : ARRAY OF CHAR);
        VAR
                decoded : DecodedInformation;
                result : INTEGER;
                stream : INTEGER;
                other : INTEGER;
                length : CARDINAL;
                opened : INTEGER;
                unused : CARDINAL;
                unused2 : CARDINAL;
                buffer : ARRAY [0..123] OF CHAR;
        BEGIN
                Check (DecodeInit (decoded, "CONTrol/K[KB:]", arguments));
                IF LineResult < 0 THEN
                ELSE
                    Check (GetStringArg (buffer, length, "control", 1, decoded));
                    IF LineResult < 0 THEN
                    ELSE
                        opened := FindInput (buffer);
                        Check (opened);
                        IF LineResult < 0 THEN
                        ELSE
                            stream := opened;
                            REPEAT
                                result := SReadByte (stream)
                            UNTIL (result < 0) OR (result = 10) OR (result = 13);
                            other := InputStream ();
                            IF (other < 0) OR (other # opened) THEN
                                other := ControlStream ();
                                IF (other < 0) OR (other # opened) THEN
                                    Check (CloseStream (stream))
                                END
                            END;
                            Check (result)
                        END
                    END;
                    Check (DecodeEnd (decoded))
                END
        END Wait;

        (* Lists these commands, except those for finding faults. In a command file it does
           nothing, as the lines with ".help" there are for the file's own help. Acorn: 12676 *)
        PROCEDURE ShowHelp (arguments : ARRAY OF CHAR);
        BEGIN
                IF NOT Interactive THEN
                ELSE
                    PutLine ("Command Interpreter V1.28");
                    PutLine ("Commands built-in to the command interpreter are:");
                    PutLine ("");
                    PutLine ("  .quit                     : Exit command interpreter");
                    PutLine ("  .set  <Name> <Value>      : Set global variable");
                    PutLine ("  .delete <Name>            : Delete global variable");
                    PutLine ("  .swd  <Path>              : Set working directory");
                    PutLine ("  .pwd                      : Print working directory");
                    PutLine ("  .obey <File> <ArgList>    : Execute command file");
                    PutLine ("  .run  <File> <ArgList>    : Run a relocatable image");
                    PutLine ("  .path <SearchPath>        : Specify program search path");
                    PutLine
                        ("  .cache <File(s)> [<Name>] : Load/concatenate file(s) to file in store:");
                    PutLine ("  .singleFloppy             : Map drives 1/3/5 to 0/2/4 (for ACW)");
                    PutLine ("  .dualFloppy               : Cancels effect of .singleFloppy");
                    PutLine ("  .compatible               : Make Panos 1.4 compatible with 1.10");
                    PutLine ("  .wait                     : Wait for <return>");
                    PutLine ("  .echo <Message>           : Print message");
                    PutLine ("  .help                     : Print this text")
                END
        END ShowHelp;

        (* Obeys a command that begins with a '.'. A '.' alone is for a remark. Acorn: 1286A *)
        PROCEDURE BuiltIn (name : ARRAY OF CHAR; arguments : ARRAY OF CHAR);
            (* Runs a program or a command file, whose arguments have no '-' in front if they are
               text for it.  FIXED (#3): the name of a file with more than 124 characters is
               reported as an error. This used the X procedures, which signal it. When the user is
               typing there is no program to signal it to, and Panos stopped. Acorn: 12749 *)
            PROCEDURE StartFile (kind : CHAR; arguments : ARRAY OF CHAR);
            VAR
                        decoded : DecodedInformation;
                        name : ARRAY [0..123] OF CHAR;
                        file : ARRAY [0..123] OF CHAR;
                        length : CARDINAL;
                        hasName : BOOLEAN;
                        programResult : INTEGER;
                        oldFinished : BOOLEAN;
                        oldInteractive : BOOLEAN;
            BEGIN
                        oldFinished := Finished;
                        oldInteractive := Interactive;
                        Interactive := TRUE;
                        Check (DecodeInit (decoded, "NAME/K, FILEname/A, ARGUMENTS/R['']", arguments));
                        IF LineResult < 0 THEN
                        ELSE
                            Check (GetStringArg (file, length, "FILEname", 1, decoded));
                            Check (GetStringArg (arguments, length, "ARGUMENTS", 1, decoded));
                            Check (GetPresence (hasName, "NAME", decoded));
                            IF hasName THEN
                                Check (GetStringArg (name, length, "NAME", 1, decoded))
                            ELSE
                                CopyCC (file, name)
                            END;
                            IF LineResult < 0 THEN
                            ELSIF kind = "O" THEN
                                Check (ObeyFile (programResult, file, name, arguments))
                            ELSE
                                Check (RunFile (programResult, file, name, arguments))
                            END;
                            IF LineResult >= 0 THEN
                                Check (programResult)
                            END;
                            Check (DecodeEnd (decoded))
                        END;
                        Finished := oldFinished;
                        Interactive := oldInteractive
            END StartFile;

        BEGIN
                IF name [1] = 0C THEN
                ELSIF EqualIgnoringCase (".Set", name) THEN
                    Set (arguments)
                ELSIF EqualIgnoringCase (".Swd", name) THEN
                    Check (SetWorkingDirectory (arguments))
                ELSIF EqualIgnoringCase (".Pwd", name) THEN
                    ShowDirectory
                ELSIF EqualIgnoringCase (".Obey", name) THEN
                    StartFile ("O", arguments)
                ELSIF EqualIgnoringCase (".Run", name) THEN
                    StartFile ("R", arguments)
                ELSIF EqualIgnoringCase (".Echo", name) THEN
                    Echo (arguments)
                ELSIF EqualIgnoringCase (".Delete", name) THEN
                    Delete (arguments)
                ELSIF EqualIgnoringCase (".Path", name) THEN
                    SetPath (arguments)
                ELSIF EqualIgnoringCase (".Newcommand", name) THEN
                    UsePath
                ELSIF EqualIgnoringCase (".Wait", name) THEN
                    Wait (arguments)
                ELSIF EqualIgnoringCase (".Help", name) THEN
                    ShowHelp (arguments)
                ELSIF EqualIgnoringCase (".StoreChains", name) THEN
                    DescribeUsedChain
                ELSIF EqualIgnoringCase (".Debug", name) THEN
                    SetDebug (arguments)
                ELSIF EqualIgnoringCase (".ProcDebug", name) THEN
                    SetCallDebug (arguments)
                ELSIF EqualIgnoringCase (".Cache", name) THEN
                    Cache (arguments)
                ELSIF EqualIgnoringCase (".SingleFloppy", name) THEN
                    UseOneDrive (TRUE)
                ELSIF EqualIgnoringCase (".DualFloppy", name) THEN
                    UseOneDrive (FALSE)
                ELSIF EqualIgnoringCase (".Compatible", name) THEN
                    AllLikeDFS := TRUE
                ELSIF EqualIgnoringCase (".NonPanosFS", name) THEN
                    PanosNames := FALSE
                ELSIF EqualIgnoringCase (".Quit", name) THEN
                    Finished := TRUE
                ELSE
                    Check (ErrorCode (CliFacility, 5, name))
                END
        END BuiltIn;

        (* Replaces the name of a command with what it is an alias for, and its arguments with
           the new ones, until it isn't an alias. A name that has been replaced already isn't
           replaced again, so that "Alias$dir" can use "dir" itself. If the arguments don't suit
           the key string of an alias, that is reported, and LineResult says so.

           FIXED (#4): if the new line is empty, so is the name, and nothing is done. The name was
           left as part of the alias's key, and that was run.
           Acorn: 12B39 *)
        PROCEDURE ExpandAliases (VAR name : ARRAY OF CHAR; VAR arguments : ARRAY OF CHAR) :
            INTEGER;
        VAR
                buffer : ARRAY [0..254] OF CHAR;
                seen : CommandNames;
                line : ARRAY [0..254] OF CHAR;
                length : CARDINAL;
                i : CARDINAL;
                text : ARRAY [0..254] OF CHAR;
                decoded : DecodedInformation;
                j : CARDINAL;
        BEGIN
                FOR j := 0 TO 10 DO
                    CopyCC (name, seen [j]);
                    i := 0;
                    WHILE i < j DO
                        IF EqualIgnoringCase (name, seen [i]) THEN
                            RETURN 0
                        END;
                        INC (i)
                    END;
                    ConcatCC ("Alias$", name, buffer);
                    IF GetGlobalString (line, length, buffer) < 0 THEN
                        RETURN 0
                    END;
                    IF (line [0] = ".") AND Divide (line, buffer, name) AND
                        EqualIgnoringCase
                        (".Key", buffer) THEN
                        i := 0;
                        IF FindC (line, "~", i) THEN
                            ExtractCC (line, i + 1, length, text);
                            ExtractCC (line, 5, i, line);
                            Check (DecodeInit (decoded, line, arguments));
                            Check (Substitute (line, length, text, decoded));
                            Check (DecodeEnd (decoded))
                        ELSE
                            RETURN ErrorAbout (3, seen [j])
                        END
                    ELSE
                        line [length] := " ";
                        line [length + 1] := 0C;
                        ConcatCC (line, arguments, line)
                    END;
                    IF VerbosityRequired (FilesArguments) >= 10 THEN
                        Put ("Aliased => ");
                        PutLine (line)
                    END;
                    IF NOT Divide (line, name, commandArguments) THEN
                        name [0] := 0C;
                        RETURN 0
                    END
                END;
                RETURN ErrorAbout (2, seen [0])
        END ExpandAliases;

    BEGIN
        typedLength := LengthC (Line);
        length := typedLength;
        LineResult := 0;
        angle := 0;
        backslash := 0;
        IF (typedLength # 0) AND (FindC (Line, "<", angle) OR FindC (Line, "\", backslash)) THEN
            result := Substitute (text, length, Line, FilesArguments);
            IF result >= 0 THEN
            ELSE
                length := typedLength;
                CopyCC (Line, text);
                IF TakeWord (JustDot, FALSE, Line) THEN
                    result := 0
                END
            END
        ELSE
            CopyCC (Line, text);
            result := 0
        END;
        IF NOT Interactive AND IsShown () THEN
            IF TakeWord (".Help", FALSE, text) THEN
                length := 0
            ELSE
                PutLine (text);
                Check (result)
            END
        END;
        IF length # 0 THEN
            IF NOT Interactive THEN
                IF text [0] = "$" THEN
                    text [0] := " "
                ELSE
                    Finished := TRUE;
                    RETURN Error (1)
                END
            END;
            IF (LineResult >= 0) AND Divide (text, name, commandArguments) THEN
                IF LengthC (name) > 50 THEN
                    RETURN Error (4)
                END;
                IF name [0] = "." THEN
                    BuiltIn (name, commandArguments)
                ELSE
                    CopyCC (name, typedName);
                    Check (ExpandAliases (name, commandArguments));
                    IF LineResult >= 0 THEN
                        IF name [0] = "." THEN
                            BuiltIn (name, commandArguments)
                        ELSIF name [0] # 0C THEN
                            oldFinished := Finished;
                            oldInteractive := Interactive;
                            Interactive := TRUE;
                            Check (Execute (programResult, name, typedName, commandArguments));
                            IF LineResult < 0 THEN
                            ELSE
                                Check (programResult)
                            END;
                            Interactive := oldInteractive;
                            Finished := oldFinished
                        END
                    END
                END
            END;
            SetResultCode (LineResult)
        END;
        RETURN LineResult
    END InterpretString;

    (* Puts a result in the global string that is for it. Acorn: 12F53 *)
    PROCEDURE SetResultCode (result : INTEGER);
    VAR
        buffer : ARRAY [0..10] OF CHAR;
        length : CARDINAL;
        ignored : INTEGER;
    BEGIN
        IF CardinalToString (buffer, length, result, 16) >= 0 THEN
            ignored := SetGlobalString ("CLI$ResultCode", buffer)
        END
    END SetResultCode;

    (* Acorn: 12F93 *)
    PROCEDURE XInterpretString( Line : ARRAY OF CHAR );
    VAR
        result : INTEGER;
    BEGIN
        result := InterpretString (Line);
        IF result < 0 THEN
            SystemSignal (result, 2)
        END
    END XInterpretString;

    (* Acorn: 12FAF *)
    PROCEDURE XInterpretCommands();
    VAR
        result : INTEGER;
    BEGIN
        result := InterpretCommands ();
        IF result < 0 THEN
            SystemSignal (LineResult, 0)
        END
    END XInterpretCommands;

    (* Opens the streams for the screen and the keyboard, sets the global strings, and obeys !Panos. Then obeys what
   the user types. Acorn: 1308A *)
    PROCEDURE Start ();
    VAR
        ignored : INTEGER;

        (* Obeys a command file if there is one with this name. Acorn: 12FC6 *)
        PROCEDURE ObeyIfThere (name : ARRAY OF CHAR) : BOOLEAN;
        VAR
                line : ARRAY [0..47] OF CHAR;
                result : INTEGER;
                block : OSFileArray;
                stamp : TimeStamp;
        BEGIN
                IF GetFileInformation (block, stamp, name) # 1 THEN
                    RETURN FALSE
                END;
                ConcatCC (".Obey ", name, line);
                ConcatCC (line, " -NoVerbose", line);
                result := InterpretString (line);
                RETURN TRUE
        END ObeyIfThere;

        (* If something fails here, Panos can't start. Acorn: 1303C *)
        PROCEDURE MustOpen (action : StreamProc; stream : INTEGER);
        BEGIN
                IF stream >= 0 THEN
                    stream := action (stream)
                END;
                IF stream < 0 THEN
                    InitialisationFails ("Command", "I/O setup failure")
                END
        END MustOpen;

        (* If something fails here, Panos can't start. Acorn: 13068 *)
        PROCEDURE MustWork (result : INTEGER);
        BEGIN
                Check (result);
                IF result < 0 THEN
                    InitialisationFails ("Command", "- ")
                END
        END MustWork;

    BEGIN
        MustOpen (SelectInput, FindUpdate ("tt:"));
        MustOpen (SelectOutput, FindOutput ("vdu:"));
        MustOpen (SetErrorStream, FindOutput ("vdu:"));
        MustOpen (SetControlStream, FindUpdate ("tt:"));
        LineResult := 0;
        MustWork (SetGlobalString ("CLI$Prompt", "-> "));
        MustWork (SetGlobalString ("CLI$Stop", "-64"));
        MustWork (SetGlobalString ("CLI$ResultCode", "16_4"));
        Interactive := TRUE;
        IF ObeyIfThere ("!Debug-") THEN
        ELSE
            IF InterpretString (".Debug null:") < 0 THEN
            END;
            IF ObeyIfThere ("!Panos-") THEN
            ELSIF ObeyIfThere ("$.!Panos-") THEN
            END
        END;
        ignored := InterpretCommands ()
    END Start;

BEGIN
    FilesArguments := DecodedInformation (NIL);
    DebugStream := 0;
    JustDot [0] := ".";
    JustDot [1] := 0C
END Command.
