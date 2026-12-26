IMPLEMENTATION MODULE Program;

(* Running programs, and what a program can find out about itself. A program is given three texts:
   its own name, the name of the file that it came from, and what the user typed after its name.
   Its file can be a relocatable image, "prog-rif", which the Loader runs, or a command file,
   "prog-cmd", which Command obeys. What a program ended with can be an error of its own. So the
   newer procedures keep that apart from an error that stopped it from being run.
   This is module 37 of Panos 1.40. *)

IMPORT Handler;
IMPORT IO;
IMPORT Loader;
IMPORT Random;
IMPORT Store;
FROM SYSTEM IMPORT ADDRESS, ADR;
FROM Command IMPORT ObeyCommands;
FROM Convert IMPORT StringToBoolean, StringToCardinal;
FROM DecodeArg IMPORT DecodedInformation, GetCardinalArg, GetPresence, GetStateArg;
FROM Error IMPORT ErrorCode, Facility, NoRoomForResult;
FROM Failures IMPORT Panic;
FROM Fields IMPORT Insert;
FROM File IMPORT GetFileInformation, OSFileArray;
FROM GlobalString IMPORT GetGlobalString;
FROM Handler IMPORT Abandon, EscapeError, EscapeSeen;
FROM IO IMPORT CloseStream, FindInput, SReadByte, STRING;
FROM Loader IMPORT RunImage;
FROM Separators IMPORT Dot;
FROM Signals IMPORT SystemSignal;
FROM Store IMPORT SystemAllocateHere;
FROM Strings IMPORT ConcatCC, CopyCC, LengthC;
FROM TimeAndDate IMPORT TimeStamp;
FROM TrapHandler IMPORT CallersThirdWord;
FROM Utils IMPORT ExtractElement, FourChars, HasExtension;

TYPE
    ActionProc = PROCEDURE (VAR INTEGER, ADDRESS, ARRAY OF CHAR, ARRAY OF CHAR, ARRAY OF CHAR,
                            ARRAY OF CHAR) : INTEGER;
    FullName = ARRAY [0..163] OF CHAR;
    EnvironmentPtr = POINTER TO Environment;
    Environment = RECORD
        Pushed : EnvironmentPtr; (* that of the program that ran this one *)
        ProgramName : STRING;
        FileName : STRING;
        ArgumentString : STRING;
    END;

VAR
    HelpError : INTEGER;
    IdentifyError : INTEGER;
    EitherError : INTEGER;
    Current : EnvironmentPtr;
    CurrentCommands : ARRAY [0..255] OF CHAR; (* the path for programs *)

(* An error of Program's own. Acorn: 10B08 *)
PROCEDURE ControlError (code : CARDINAL) : INTEGER;
BEGIN
    RETURN ErrorCode (ControlFacility, code, "")
END ControlError;

(* An error of Program's own. Acorn: 10B1E *)
PROCEDURE ControlErrorAbout (code : CARDINAL; text : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ErrorCode (ControlFacility, code, text)
END ControlErrorAbout;

(* Makes an error say that it was a procedure of Program that the caller used. A result that isn't
   an error stays as it is. Acorn: 10B34 *)
PROCEDURE ThroughProgram (error : INTEGER) : INTEGER;
BEGIN
    IF error >= 0 THEN
    ELSE
        Insert (error, 20, 27, 10)
    END;
    RETURN error
END ThroughProgram;

(* Remembers the texts of a program that is about to run. Acorn: 10B56 *)
PROCEDURE PushEnvironment (VAR progName, file, argString : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    block : EnvironmentPtr;
BEGIN
    result := SystemAllocateHere (block, 28);
    IF result < 0 THEN
    ELSE
        WITH block^ DO
            Pushed := Current;
            ProgramName.Data := ADR (progName [0]);
            ProgramName.Length := LengthC (progName);
            FileName.Data := ADR (file [0]);
            FileName.Length := LengthC (file);
            ArgumentString.Data := ADR (argString [0]);
            ArgumentString.Length := LengthC (argString)
        END;
        Current := block
    END;
    RETURN result
END PushEnvironment;

(* A program has ended. Acorn: 10BB2 *)
PROCEDURE PopEnvironment;
BEGIN
    IF Current = NIL THEN
        Panic ("Program.PopEnvironment fails")
    END;
    Current := Current^.Pushed
END PopEnvironment;

(* Runs a program in an environment of its own. If an event has ended it, the result is the error
   for that. "procedure" is always empty, as programs can't be entered at one. Acorn: 10BF1 *)
PROCEDURE Perform (action : ActionProc; VAR ended : INTEGER; information : ADDRESS;
                   file, procedure, progName, argString : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;

    (* Keeps the first error. Returns true if there is none yet. Acorn: 10BCE *)
    PROCEDURE CheckOk (thisError : INTEGER) : BOOLEAN;
    BEGIN
        IF (result >= 0) AND (thisError < 0) THEN
            result := thisError
        END;
        RETURN result >= 0
    END CheckOk;

BEGIN
    result := 0;
    IF CheckOk (Store.PushEnvironment ()) THEN
        IF CheckOk (Random.PushEnvironment ()) THEN
            IF CheckOk (IO.PushEnvironment ()) THEN
                IF CheckOk (PushEnvironment (progName, file, argString)) THEN
                    IF CheckOk (Handler.PushEnvironment ()) THEN
                        IF CheckOk (Loader.PushEnvironment ()) THEN
                            result := action (ended, information, file, procedure, progName,
                                argString);
                            Loader.PopEnvironment
                        END;
                        Handler.PopEnvironment
                    END;
                    PopEnvironment
                END;
                IO.PopEnvironment
            END;
            Random.PopEnvironment
        END;
        Store.PopEnvironment
    END;
    IF (result >= 0) AND EscapeSeen THEN
        result := EscapeError
    END;
    RETURN result
END Perform;

(* Runs a relocatable image. Acorn: 10CDF *)
PROCEDURE RunFile (VAR Result : INTEGER; FileName : ARRAY OF CHAR; ProgramName : ARRAY OF CHAR;
                   ArgumentString : ARRAY OF CHAR) : INTEGER;
VAR
    error : INTEGER;
BEGIN
    error := Perform (RunImage, Result, NIL, FileName, "", ProgramName, ArgumentString);
    IF error < 0 THEN
        Result := 0
    END;
    RETURN ThroughProgram (error)
END RunFile;

(* Returns what the program ended with. Acorn: 10D19 *)
PROCEDURE XRunFile (FileName : ARRAY OF CHAR; ProgramName : ARRAY OF CHAR;
                    ArgumentString : ARRAY OF CHAR) : CARDINAL;
VAR
    error : INTEGER;
    result : INTEGER;
BEGIN
    error := RunFile (result, FileName, ProgramName, ArgumentString);
    IF error < 0 THEN
        SystemSignal (error, 6)
    END;
    RETURN result
END XRunFile;

(* Obeys a command file. Acorn: 10D46 *)
PROCEDURE ObeyFile (VAR Result : INTEGER; FileName : ARRAY OF CHAR; ProgramName : ARRAY OF CHAR;
                    ArgumentString : ARRAY OF CHAR) : INTEGER;
VAR
    error : INTEGER;
BEGIN
    error := Perform (ObeyCommands, Result, NIL, FileName, "", ProgramName, ArgumentString);
    IF error < 0 THEN
        Result := 0
    END;
    RETURN ThroughProgram (error)
END ObeyFile;

(* Returns what the program ended with. Acorn: 10D80 *)
PROCEDURE XObeyFile (FileName : ARRAY OF CHAR; ProgramName : ARRAY OF CHAR;
                     ArgumentString : ARRAY OF CHAR) : CARDINAL;
VAR
    result : INTEGER;
    error : INTEGER;
BEGIN
    error := ObeyFile (result, FileName, ProgramName, ArgumentString);
    IF error < 0 THEN
        SystemSignal (error, 6)
    END;
    RETURN result
END XObeyFile;

(* Acorn: 10DAD *)
PROCEDURE CallProcedure (VAR Result : INTEGER; FileName : ARRAY OF CHAR; ProcedureName : ARRAY OF
    CHAR;
                         ProgramName : ARRAY OF CHAR; ArgumentString : ARRAY OF CHAR) : INTEGER;
BEGIN
    RETURN ControlError (6)
END CallProcedure;

(* Returns what the program ended with. Acorn: 10DB8 *)
PROCEDURE XCallProcedure (FileName : ARRAY OF CHAR; ProcedureName : ARRAY OF CHAR;
                          ProgramName : ARRAY OF CHAR;
                          ArgumentString : ARRAY OF CHAR) : CARDINAL;
VAR
    error : INTEGER;
    result : INTEGER;
BEGIN
    error := CallProcedure (result, FileName, ProcedureName, ProgramName, ArgumentString);
    IF error < 0 THEN
        SystemSignal (error, 8)
    END;
    RETURN result
END XCallProcedure;

(* Acorn: 10DED *)
PROCEDURE Call(FileName: ARRAY OF CHAR;
                ProcedureName: ARRAY OF CHAR;
                ArgumentString: ARRAY OF CHAR): INTEGER;
VAR
    error : INTEGER;
    result : INTEGER;
BEGIN
    error := CallProcedure (result, FileName, ProcedureName, ProcedureName, ArgumentString);
    IF error >= 0 THEN
        error := result
    END;
    RETURN error
END Call;

(* Acorn: 10E1C *)
PROCEDURE XCall(FileName: ARRAY OF CHAR;
                 ProcedureName: ARRAY OF CHAR;
                 ArgumentString: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
BEGIN
    result := Call (FileName, ProcedureName, ArgumentString);
    IF result < 0 THEN
        SystemSignal (result, 6)
    END;
    RETURN result
END XCall;

(* The same, but the program has the name of its file, and what it ended with is returned.
   Acorn: 10E45 *)
PROCEDURE Run(ProgramName: ARRAY OF CHAR;
               ArgumentString: ARRAY OF CHAR): INTEGER;
VAR
    error : INTEGER;
    result : INTEGER;
BEGIN
    error := RunFile (result, ProgramName, ProgramName, ArgumentString);
    IF error >= 0 THEN
        error := result
    END;
    RETURN error
END Run;

(* Returns what the program ended with. A program that ends with an error signals it again here.
   FIXED (#58): this returns after a program that ended well. There was no RETURN, and then the
   compiler's last instruction stops the caller. Acorn: 10E6E *)
PROCEDURE XRun(ProgramName: ARRAY OF CHAR;
                ArgumentString: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
BEGIN
    result := Run (ProgramName, ArgumentString);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN result
END XRun;

(* Acorn: 10E92 *)
PROCEDURE Obey(CommandFileName: ARRAY OF CHAR;
                ArgumentString: ARRAY OF CHAR): INTEGER;
VAR
    error : INTEGER;
    result : INTEGER;
BEGIN
    error := ObeyFile (result, CommandFileName, CommandFileName, ArgumentString);
    IF error >= 0 THEN
        error := result
    END;
    RETURN error
END Obey;

(* Acorn: 10EBB *)
PROCEDURE XObey(CommandFileName: ARRAY OF CHAR;
                 ArgumentString: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
BEGIN
    result := Obey (CommandFileName, ArgumentString);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN result
END XObey;

(* Finds a program and runs it. A name without a directory is looked for in each directory of
   the path. If "file" is somewhere, but it can't be run, the search ends there. Acorn: 11083 *)
PROCEDURE Execute (VAR Result : INTEGER; FileName : ARRAY OF CHAR; ProgramName : ARRAY OF CHAR;
                   ArgumentString : ARRAY OF CHAR) : INTEGER;
VAR
    error : INTEGER;
    ch : CHAR;
    i : CARDINAL;
    length : CARDINAL;
    full : FullName;

    (* Runs the program with this name in the file system. With an extension, the file can be of
       either kind. Without one, tries first for "name-cmd" and then for "name-rif", and believes
       them. Returns false if there is no such file.

       FIXED (#59): "error" is now cleared first. The caller hasn't set it, so this could fail
       without running anything.
       Acorn: 10F3E *)
    PROCEDURE RunIfFound (file : ARRAY OF CHAR; VAR error : INTEGER; VAR ended : INTEGER) :
        BOOLEAN;
    VAR
        information : OSFileArray;
        action : ActionProc;
        full : FullName;
        extension : FourChars;
        stream : INTEGER;
        first : INTEGER;

        (* Is there a file with this name and extension? Sets "full" to its name. Acorn: 10EDE *)
        PROCEDURE IsFile (name, extension : ARRAY OF CHAR; VAR full : FullName;
                          VAR information : OSFileArray) : BOOLEAN;
        VAR
            stamp : TimeStamp;
        BEGIN
            IF LengthC (extension) # 0 THEN
                ConcatCC (name, extension, full)
            ELSE
                CopyCC (name, full)
            END;
            RETURN GetFileInformation (information, stamp, full) = 1
        END IsFile;

    BEGIN
        error := 0;
        IF HasExtension (file, extension) THEN
            IF IsFile (file, "", full, information) THEN
                error := FindInput (full);
                IF error < 0 THEN
                ELSE
                    stream := CARDINAL (error);
                    error := 0;
                    first := SReadByte (stream);
                    IF first = 36 THEN
                        action := ObeyCommands
                    ELSIF first = 128 THEN
                        action := RunImage
                    ELSE
                        error := ControlErrorAbout (5, full)
                    END;
                    IF CloseStream (stream) < 0 THEN
                        Panic ("Program - failed to close file")
                    END
                END
            ELSE
                RETURN FALSE
            END
        ELSE
            IF IsFile (file, "-cmd", full, information) THEN
                action := ObeyCommands
            ELSIF IsFile (file, "-rif", full, information) THEN
                action := RunImage
            ELSE
                RETURN FALSE
            END
        END;
        IF error < 0 THEN
            error := ThroughProgram (error)
        ELSE
            error := Perform (action, ended, ADR (information), full, "", ProgramName,
                ArgumentString)
        END;
        RETURN TRUE
    END RunIfFound;

BEGIN
    length := LengthC (FileName);
    IF length = 0 THEN
        RETURN ErrorCode (FileFacility, 12, "")
    END;
    FOR i := 1 TO length DO
        ch := FileName [i - 1];
        IF (ch = "$") OR (ch = ":") OR (ch = "&") OR (ch = "@") THEN
            IF RunIfFound (FileName, error, Result) THEN
                RETURN error
            END;
            RETURN ControlErrorAbout (2, FileName)
        END
    END;
    IF CurrentCommands [0] = 0C THEN
        RETURN ControlError (0)
    END;
    i := 0;
    WHILE ExtractElement (CurrentCommands, i, full) DO
        ch := full [LengthC (full) - 1];
        IF (ch # ".") AND (ch # ":") THEN
            ConcatCC (full, Dot, full)
        END;
        ConcatCC (full, FileName, full);
        IF RunIfFound (full, error, Result) THEN
            RETURN error
        END
    END;
    RETURN ControlErrorAbout (2, FileName)
END Execute;

(* Returns what the program ended with. Acorn: 111AB *)
PROCEDURE XExecute (FileName : ARRAY OF CHAR; ProgramName : ARRAY OF CHAR;
                    ArgumentString : ARRAY OF CHAR) : CARDINAL;
VAR
    error : INTEGER;
    result : INTEGER;
BEGIN
    error := Execute (result, FileName, ProgramName, ArgumentString);
    IF error < 0 THEN
        SystemSignal (error, 6)
    END;
    RETURN result
END XExecute;

(* The same, but what the program ended with is returned. Acorn: 111D8 *)
PROCEDURE CallRunOrObey (ProgramName : ARRAY OF CHAR; FileName : ARRAY OF CHAR;
                         ArgumentString : ARRAY OF CHAR) : INTEGER;
VAR
    error : INTEGER;
    result : INTEGER;
BEGIN
    error := Execute (result, FileName, ProgramName, ArgumentString);
    IF error >= 0 THEN
        error := result
    END;
    RETURN error
END CallRunOrObey;

(* Acorn: 11201 *)
PROCEDURE XCallRunOrObey (ProgramName : ARRAY OF CHAR; FileName : ARRAY OF CHAR;
                          ArgumentString : ARRAY OF CHAR) : CARDINAL;
VAR
    result : INTEGER;
BEGIN
    result := CallRunOrObey (ProgramName, FileName, ArgumentString);
    IF result < 0 THEN
        SystemSignal (result, 6)
    END;
    RETURN result
END XCallRunOrObey;

(* The same, for a program that has the name of its file. Acorn: 1122A *)
PROCEDURE Invoke(Name: ARRAY OF CHAR;
                  ArgumentString: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN CallRunOrObey (Name, Name, ArgumentString)
END Invoke;

(* Acorn: 11245 *)
PROCEDURE XInvoke(Name: ARRAY OF CHAR;
                   ArgumentString: ARRAY OF CHAR): CARDINAL;
VAR
    result : INTEGER;
BEGIN
    result := Invoke (Name, ArgumentString);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN result
END XInvoke;

(* Ends the program. This doesn't return. Acorn: 11268 *)
PROCEDURE Stop(Result: INTEGER);
BEGIN
    Abandon (Result);
    Panic ("Program.Stop fails")
END Stop;

(* Copies a text and returns its length. Acorn: 1127F *)
PROCEDURE Copy (text : STRING; VAR to : ARRAY OF CHAR) : INTEGER;
VAR
    i : CARDINAL;
    count : CARDINAL;
BEGIN
    count := HIGH (to) + 1;
    IF count < text.Length THEN
        RETURN NoRoomForResult (ControlFacility)
    ELSE
        FOR i := 1 TO text.Length DO
            to [i - 1] := text.Data^ [i - 1]
        END;
        IF text.Length < count THEN
            to [text.Length] := 0C
        END;
        RETURN text.Length
    END
END Copy;

(* Gets what the user typed after the program's name. Acorn: 112DE *)
PROCEDURE Arguments(VAR ArgumentString: ARRAY OF CHAR): CARDINAL;
VAR
    length : INTEGER;
BEGIN
    length := Copy (Current^.ArgumentString, ArgumentString);
    IF length < 0 THEN
        length := 0
    END;
    RETURN length
END Arguments;

(* FIXED (#109): the start of a C program gives this a third parameter, for the length, and then
   puts a zero in its buffer at that length. It was never set, so the zero could go anywhere, also
   into Panos. This finds that call by the size of the buffer, and by where the length is after
   it, and sets the length. Acorn: 112FB *)
PROCEDURE Name(VAR ProgramName: ARRAY OF CHAR): CARDINAL;
CONST
    BufferOfC = 255;
    LengthOfC = 272; (* from the start of the buffer *)
VAR
    length : INTEGER;
    third : POINTER TO CARDINAL;
BEGIN
    length := Copy (Current^.ProgramName, ProgramName);
    IF length < 0 THEN
        length := 0
    END;
    third := CallersThirdWord ();
    IF (HIGH (ProgramName) = BufferOfC - 1) AND
        (ADDRESS (third) = ADR (ProgramName [0]) + LengthOfC) THEN
        third^ := length
    END;
    RETURN length
END Name;

(* Gets the name of the file that the program came from. Acorn: 11318 *)
PROCEDURE FileName(VAR ProgramName: ARRAY OF CHAR): CARDINAL;
VAR
    length : INTEGER;
BEGIN
    length := Copy (Current^.FileName, ProgramName);
    IF length < 0 THEN
        length := 0
    END;
    RETURN length
END FileName;

(* Acorn: 11335 *)
PROCEDURE SetKnownCommandsPath(DirectoryName: ARRAY OF CHAR): INTEGER;
BEGIN
    IF LengthC (DirectoryName) > 256 THEN
        RETURN ControlError (8)
    END;
    CopyCC (DirectoryName, CurrentCommands);
    RETURN 0
END SetKnownCommandsPath;

(* Acorn: 11366 *)
PROCEDURE XSetKnownCommandsPath(DirectoryName: ARRAY OF CHAR);
VAR
    result : INTEGER;
BEGIN
    result := SetKnownCommandsPath (DirectoryName);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END
END XSetKnownCommandsPath;

(* How much should the program say? With "-noverbose" that is nothing. Acorn: 11381 *)
PROCEDURE VerbosityRequired( Handle : DecodedInformation) : CARDINAL ;
VAR
    number : CARDINAL;
    text : ARRAY [0..35] OF CHAR;
    length : CARDINAL;
    state : BOOLEAN;
    present : BOOLEAN;
BEGIN
    present := FALSE;
    state := FALSE;
    IF GetPresence (present, "Verbose", Handle) < 0 THEN
        present := FALSE
    END;
    IF GetStateArg (state, "Verbose", Handle) < 0 THEN
        state := FALSE
    END;
    IF present THEN
        IF state THEN
            IF GetCardinalArg (number, "Verbose", 1, Handle) >= 0 THEN
                RETURN number
            END
        ELSE
            RETURN 0
        END
    ELSIF GetGlobalString (text, length, "Program$Verbosity") >= 0 THEN
        IF StringToCardinal (number, text) >= 0 THEN
            RETURN number
        END
    END;
    RETURN 3
END VerbosityRequired;

(* The same without any arguments. Acorn: 1142C *)
PROCEDURE Verbosity(): INTEGER;
BEGIN
    RETURN VerbosityRequired (DecodedInformation (NIL))
END Verbosity;

(* Was this keyword given? Acorn: 11438 *)
PROCEDURE SwitchRequired( SwitchName : ARRAY OF CHAR;
                        Handle : DecodedInformation ;
                        Default : BOOLEAN ) : BOOLEAN ;
VAR
    state : BOOLEAN;
    present : BOOLEAN;
    name : ARRAY [0..40] OF CHAR;
    length : CARDINAL;
    value : BOOLEAN;
BEGIN
    IF GetPresence (present, SwitchName, Handle) < 0 THEN
        present := FALSE
    END;
    IF GetStateArg (state, SwitchName, Handle) < 0 THEN
        state := FALSE
    END;
    IF present THEN
        RETURN state
    END;
    ConcatCC ("Program$", SwitchName, name);
    IF GetGlobalString (name, length, name) >= 0 THEN
        name [length] := 0C;
        IF StringToBoolean (value, name) >= 0 THEN
            RETURN value
        END
    END;
    RETURN Default
END SwitchRequired;

(* Acorn: 114D5 *)
PROCEDURE HelpRequired(Handle: DecodedInformation;
                        Error: INTEGER): BOOLEAN;
BEGIN
    IF (Error < 0) AND ((Error = HelpError) OR (Error = EitherError)) THEN
        RETURN TRUE
    END;
    RETURN SwitchRequired ("Help", Handle, FALSE)
END HelpRequired;

(* Should the program say which version it is? Acorn: 114FF *)
PROCEDURE IdentifyRequired(Handle: DecodedInformation;
                            Error: INTEGER): BOOLEAN;
BEGIN
    IF (Error < 0) AND ((Error = IdentifyError) OR (Error = EitherError)) THEN
        RETURN TRUE
    END;
    RETURN SwitchRequired ("Identify", Handle, FALSE)
END IdentifyRequired;

BEGIN
    Current := NIL;
    CurrentCommands [0] := 0C;
    HelpError := ErrorCode (ArgumentUserFacility, 31, "");
    IdentifyError := ErrorCode (ArgumentUserFacility, 32, "");
    EitherError := ErrorCode (ArgumentUserFacility, 21, "")
END Program.
