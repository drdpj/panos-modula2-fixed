IMPLEMENTATION MODULE Handler;

(* Errors that are signalled, and events. A procedure whose name begins with X signals its errors.
   Then the condition handler of the module that called it is asked to deal with the error. If
   it doesn't, that module's caller is asked, and so on. If none does, the error is reported and
   the program ends. An event is something like the Escape key. Its status says whether it is
   off, on, or signalled as an error too. A program can count events, have a variable set by
   one, or declare procedures that are called for it.
   This is module 32 of Panos 1.40. *)

IMPORT TrapHandler;
FROM SYSTEM IMPORT ADDRESS, ADR, WORD;
FROM Error IMPORT ErrorCode, Facility, GetErrorMessage;
FROM ErrorOutput IMPORT Char, Hex, Line, Number, Start, Text;
FROM Failures IMPORT InitialisationFails, Panic;
FROM Fields IMPORT Extract;
FROM Loader IMPORT ModuleEntryRef, ScanModules;
FROM ModuleCheck IMPORT IsAddress, IsModule;
FROM ModuleTable IMPORT ModulePointer;
FROM Signals IMPORT SystemSignal;
FROM Store IMPORT SystemAllocate, SystemAllocateHere, SystemDeallocate;
FROM Strings IMPORT CopyCC;
FROM SystemTypes IMPORT String;
FROM TrapHandler IMPORT CallConditionProc, CallEventProc, CallersModule, ControlEvent,
    EventsEnabled, EventsSignalled, FlushEvents, Resume, ReturnFromProgram, SetEventQueue,
    StartTraps;
FROM Utils IMPORT EqualIgnoringCase;

CONST
    HandlerText = "Handler";

CONST
    Handled = 1; (* what a condition handler returns if it did what it was asked to *)
    LastEvent = 11; (* Inside Panos they have the numbers 0 to 11. *)

TYPE
    CardinalPtr = POINTER TO CARDINAL;
    HandlerPtr = POINTER TO ConditionHandlerType;
    TextProc = PROCEDURE (ADDRESS, CARDINAL);
    (* What a module says about itself. Its address is two words before the module's links. *)
    DescriptionPtr = POINTER TO Description;
    DescriptionPtrPtr = POINTER TO DescriptionPtr;
    SectionsPtr = POINTER TO POINTER TO RECORD
        Words : ARRAY [0..1] OF ADDRESS;
        Code : ADDRESS;
    END;
    Description = RECORD
        Parts : BITSET; (* 0: it has a name, 1: it has sections *)
        Described : CARDINAL; (* It has been in a report. Without a description, that is in the
            third word before the links. *)
        Name : String; (* its length, and then its characters *)
        Unused : CARDINAL;
        Sections : SectionsPtr;
    END;
    EventPTR = POINTER TO EventRecord;
    EventRecord = RECORD
        EventProc : UserEventHandler;
        HandleOfEvent : CARDINAL;
        NextEvent : EventPTR; (* The last one points to the first. *)
    END;
    (* An address that isn't used is that of Unused, so that there is always something there. *)
    EventDef = RECORD
        LastHandler : EventPTR;
        Count1, Count2 : CardinalPtr;
        Set1 : CardinalPtr;
        Value1 : CARDINAL;
        Set2 : CardinalPtr;
        Value2 : CARDINAL;
    END;
    EventFramePTR = POINTER TO EventFrame;
    EventFrame = RECORD
        PreviousEventFrame : EventFramePTR;
        Enabled : BITSET; (* These are kept here while another program runs. *)
        Signalled : BITSET;
        Events : ARRAY [0..LastEvent] OF EventDef;
    END;
    EventState = (Off, On, SignalledState);
    EventName = ARRAY [0..12] OF CHAR;

VAR
    InEvent : BOOLEAN; (* a program's procedure for an event is running *)
    Signalling : BOOLEAN; (* an error is being dealt with *)
    RunnerModule : PointerToModuleRecord;
    Place : UsersEnvironmentPTR; (* These two are in the heap. *)
    Cause : UsersEnvironmentPTR;
    Programs : CARDINAL; (* how many are running, one inside another *)
    FirstFrame : EventFrame;
    CurrentFramePTR : EventFramePTR;
    Unused : CARDINAL;
    WaitingEvent : CARDINAL;
    EventNames : ARRAY [0..LastEvent] OF EventName;

(* Ends the program with an error. If a signalled event is waiting, that is the error instead. This
   doesn't return. Acorn: 0C7F8 *)
PROCEDURE Abandon (Result : INTEGER);
BEGIN
    IF Programs = 0 THEN
        Panic ("Handler.Abandon fails")
    ELSE
        InEvent := FALSE;
        Signalling := FALSE;
        IF EscapeSeen THEN
            Result := WaitingEventError ()
        END;
        ReturnFromProgram (Result)
    END
END Abandon;

(* An error that has been reported already has these bits clear. Acorn: 0C825 *)
PROCEDURE IsUnreported (error : INTEGER) : BOOLEAN;
BEGIN
    RETURN BITSET (error) * {28, 29, 30} = {}
END IsUnreported;

(* Acorn: 0C83F *)
PROCEDURE SetReported (VAR error : INTEGER);
BEGIN
    error := INTEGER (BITSET (error) * {0..27, 31})
END SetReported;

(* Returns NIL if there is none. Acorn: 0C854 *)
PROCEDURE DescriptionOf (module : ModulePointer) : DescriptionPtr;
VAR
    description : DescriptionPtr;
    entry : DescriptionPtrPtr;
BEGIN
    entry := module^.LinkBase - 8;
    description := entry^;
    IF description = DescriptionPtr(0) THEN
        RETURN NIL
    END;
    RETURN description
END DescriptionOf;

(* For a module without a condition handler. Acorn: 0C875 *)
PROCEDURE NoHandler (request : TypeCode; reason : INTEGER; VAR place, cause : UsersEnvironment) :
    INTEGER;
BEGIN
    RETURN 0
END NoHandler;

(* Finds the condition handler of the module that a place is in. Acorn: 0C87E *)
PROCEDURE ConditionHandlerOf (VAR handler : ConditionHandlerType; place : UsersEnvironmentPTR);
VAR
    itsModule : CARDINAL;
    found : ConditionHandlerType;
    entry : HandlerPtr;
BEGIN
    IF IsModule (ModulePointer (place^.Mod)) THEN
        entry := ADR (place^.Mod^.LinkTableBase^ [0]) - 4;
        found := entry^;
        itsModule := CARDINAL (found) MOD 10000H;
        IF (CARDINAL (found) # 0) AND ((itsModule = CARDINAL (place^.Mod)) OR IsModule
            (ModulePointer (itsModule))) THEN
            handler := found
        ELSE
            handler := NoHandler
        END
    ELSE
        handler := NoHandler
    END
END ConditionHandlerOf;

(* Finds the word that is set after a module has been described. Acorn: 0C8D4 *)
PROCEDURE ModuleDescribed (module : ModulePointer) : CardinalPtr;
VAR
    description : DescriptionPtr;
BEGIN
    description := DescriptionOf (module);
    IF description = NIL THEN
        RETURN module^.LinkBase - 12
    END;
    RETURN ADR (description^.Described)
END ModuleDescribed;

(* Acorn: 0C8F6 *)
PROCEDURE ForgetModule (module : ModuleEntryRef; VAR argument : WORD);
VAR
    described : CardinalPtr;
BEGIN
    IF NOT IsModule (ModulePointer (module)) THEN
    ELSE
        described := ModuleDescribed (ModulePointer (module));
        described^ := 0
    END
END ForgetModule;

(* Gets an error's message. If that gives another error, gets the message of that. Acorn: 0C912 *)
PROCEDURE GetMessage (VAR facility, interface, message : ARRAY OF CHAR; error : INTEGER);
VAR
    result : INTEGER;
    length : CARDINAL;
    length1 : CARDINAL;
    length2 : CARDINAL;
BEGIN
    result := GetErrorMessage (facility, length1, interface, length2, message, length, error);
    IF result >= 0 THEN
    ELSE
        result := GetErrorMessage (facility, length1, interface, length2, message, length,
            result);
        IF result < 0 THEN
            CopyCC ("Unknown error", message);
            interface [0] := 0C;
            facility [0] := 0C
        END
    END
END GetMessage;

(* Acorn: 0C981 *)
PROCEDURE HandlerError (code : CARDINAL);
BEGIN
    Abandon (ErrorCode (ExceptionFacility, code, ""))
END HandlerError;

(* Asks a condition handler to do something. NIL is for a module without one. If the handler gives
   an error, the program ends. Acorn: 0C999 *)
PROCEDURE Ask (handler : ConditionHandlerType; request : TypeCode; reason : INTEGER;
               place, cause : UsersEnvironmentPTR) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := CallConditionProc (handler, request, reason, place, cause);
    IF result < 0 THEN
        Abandon (result)
    END;
    RETURN result
END Ask;

(* Shows the error, or has the program show it. Acorn: 0CCE2 *)
PROCEDURE DiagnoseError (VAR error : INTEGER; cause : UsersEnvironmentPTR);
VAR
    result : INTEGER;
    place : UsersEnvironmentPTR;
    handler : ConditionHandlerType;

    (* Reports an error. For one of the processor's own, writes the registers too. A number that
       isn't negative came from the program, and only it knows what it means. Returns false if
       there is no error stream. Acorn: 0CC06 *)
    PROCEDURE Report (error : INTEGER; cause : UsersEnvironmentPTR) : BOOLEAN;
    VAR
        message : ARRAY [0..127] OF CHAR;
        facility : ARRAY [0..31] OF CHAR;
        interface : ARRAY [0..31] OF CHAR;

        (* Acorn: 0CA3C *)
        PROCEDURE WriteRegisters (place : UsersEnvironmentPTR);
        VAR
            result : CARDINAL;

            (* Writes one bit of the PSR. Acorn: 0C9BD *)
            PROCEDURE WriteFlag (name : CHAR; bit : CARDINAL);
            BEGIN
                Char (" ");
                Char (name);
                Char ("=");
                IF bit IN BITSET (place^.UserPSR) THEN
                    Char ("1")
                ELSE
                    Char ("0")
                END
            END WriteFlag;

            (* Writes a part of the floating point status register. Acorn: 0C9F9 *)
            PROCEDURE WriteFsrPart (name : ARRAY OF CHAR; low, high : CARDINAL);
            VAR
                field : CARDINAL;
                digits : CARDINAL;
            BEGIN
                Char (" ");
                Text (name);
                Char ("=");
                field := Extract (place^.FSR, low, high);
                digits := (ORD (high) - ORD (low)) DIV 4 + 1;
                Hex (field, digits)
            END WriteFsrPart;

        BEGIN
            Text ("Registers (in hexadecimal):");
            Line;
            Line;
            Text ("    PC:  ");
            Hex (CARDINAL (place^.PC), 8);
            Text ("    MOD:     ");
            Hex (CARDINAL (place^.Mod), 4);
            Text ("    SP:  ");
            Hex (CARDINAL (place^.SP1), 8);
            Text ("    FP:  ");
            Hex (CARDINAL (place^.FP), 8);
            Line;
            FOR result := 0 TO 7 DO
                Text ("    R");
                Char (CHAR (ORD ("0") + result));
                Text (":  ");
                Hex (CARDINAL (place^.Register [result]), 8);
                IF result MOD 4 = 3 THEN
                    Line
                END
            END;
            Text ("    PSR:");
            WriteFlag ("P", 10);
            WriteFlag ("N", 7);
            WriteFlag ("Z", 6);
            WriteFlag ("F", 5);
            WriteFlag ("L", 2);
            WriteFlag ("T", 1);
            WriteFlag ("C", 0);
            Line;
            FOR result := 0 TO 7 DO
                Text ("    F");
                Char (CHAR (ORD ("0") + result));
                Text (":  ");
                Hex (CARDINAL (place^.FPRegister [result]), 8);
                IF result MOD 4 = 3 THEN
                    Line
                END
            END;
            Text ("    FSR:");
            WriteFsrPart ("TT", 0, 2);
            WriteFsrPart ("UEN", 3, 3);
            WriteFsrPart ("UF", 4, 4);
            WriteFsrPart ("IEN", 5, 5);
            WriteFsrPart ("IF", 6, 6);
            WriteFsrPart ("RM", 7, 8);
            WriteFsrPart ("SWF", 9, 15);
            Line;
            Line
        END WriteRegisters;

    BEGIN
        IF NOT Start () THEN
            RETURN FALSE
        END;
        IF error >= 0 THEN
            Text ("Untrapped user signal, code = ");
            Number (error, 8);
            Line
        ELSE
            GetMessage (facility, interface, message, error);
            Text ("*** Exception: ");
            Text (message);
            Line;
            IF facility [0] # 0C THEN
                Text ("*** Detecting facility: ");
                Text (facility);
                IF interface [0] # 0C THEN
                    IF NOT EqualIgnoringCase (interface, facility) THEN
                        Text ("   Interface facility: ");
                        Text (interface)
                    END
                END;
                Line
            END;
            IF BITSET (error) * {20..27} # {} THEN
            ELSE
                WriteRegisters (cause)
            END
        END;
        RETURN TRUE
    END Report;

BEGIN
    place := Place;
    place^ := cause^;
    ConditionHandlerOf (handler, place);
    result := Ask (handler, Diagnose, error, place, cause);
    LOOP
        IF result = 1 THEN
            EXIT
        END;
        result := Ask (handler, Unwind, 0, place, NIL);
        IF result # 1 THEN
            EXIT
        ELSE
            IF place^.Mod = RunnerModule THEN
                result := 0;
                EXIT
            END;
            ConditionHandlerOf (handler, place);
            result := Ask (handler, DiagnosePassedOn, error, place, cause)
        END
    END;
    IF result = 1 THEN
        SetReported (error)
    ELSIF NOT Report (error, cause) THEN
    ELSE
        SetReported (error)
    END
END DiagnoseError;

(* Lists the calls that led to an error. Acorn: 0CE78 *)
PROCEDURE ListCalls (cause : UsersEnvironmentPTR);
VAR
    place : UsersEnvironmentPTR;
    handler : ConditionHandlerType;
    result : INTEGER;
    depth : CARDINAL;
    described : CardinalPtr;

    (* Clears those words of all modules. Acorn: 0CD7A *)
    PROCEDURE ForgetDescribed;
    VAR
        unused : BOOLEAN;
    BEGIN
        unused := FALSE;
        ScanModules (ForgetModule, unused)
    END ForgetDescribed;

    (* Writes a line of the list of calls. "depth" is 0 for the first. Acorn: 0CD8D *)
    PROCEDURE DescribePlace (depth : CARDINAL; place : UsersEnvironmentPTR);
    VAR
        description : DescriptionPtr;
        module : PointerToModuleRecord;
        code : ADDRESS;
        pc : CARDINAL;
        writeText : TextProc;
    BEGIN
        IF NOT Start () THEN
        ELSE
            IF depth = 0 THEN
                Text ("Executing at ")
            ELSE
                Text ("Called from ")
            END;
            Text ("PC: ");
            Number (CARDINAL (place^.PC), 6);
            module := place^.Mod;
            IF NOT IsModule (ModulePointer (module)) THEN
                Text (", MOD: ");
                Number (CARDINAL (module), 4);
                Text (" (invalid)")
            ELSE
                Text (" in module ");
                description := DescriptionOf (ModulePointer (module));
                IF (description = NIL) OR NOT (0 IN description^.Parts) OR (ORD
                    (description^.Name^ [0]) = 0) THEN
                    Number (CARDINAL (module), 4)
                ELSE
                    writeText := TextProc (Text);
                    writeText (ADR (description^.Name^ [1]), ORD (description^.Name^ [0]))
                END;
                IF (description # NIL) AND (1 IN description^.Parts) THEN
                    code := CARDINAL (description^.Sections^^.Code)
                ELSE
                    code := module^.ProgramBase
                END;
                pc := CARDINAL (place^.PC);
                IF pc < code THEN
                ELSE
                    Text (" (offset ");
                    Number (pc - code, 6);
                    Char (")")
                END
            END;
            Line
        END
    END DescribePlace;

BEGIN
    place := Place;
    place^ := cause^;
    depth := 0;
    ForgetDescribed;
    REPEAT
        ConditionHandlerOf (handler, place);
        result := Ask (handler, DescribeFrame, depth, place, NIL);
        IF result = 1 THEN
        ELSE
            DescribePlace (depth, place)
        END;
        IF NOT IsModule (ModulePointer (place^.Mod)) THEN
        ELSE
            described := ModuleDescribed (ModulePointer (place^.Mod));
            IF described^ # 0 THEN
            ELSE
                result := Ask (handler, DescribeModuleData, 0, place, NIL);
                described^ := 1
            END
        END;
        IF place^.Mod = RunnerModule THEN
            result := 0
        ELSE
            result := Ask (handler, Unwind, 0, place, NIL);
            INC (depth)
        END
    UNTIL (result # 1) OR (place^.Mod = RunnerModule)
END ListCalls;

(* The program can go on, as one of its handlers has dealt with the error.

   FIXED (#39): the program ends with an error if its program counter, stack pointer, frame pointer
   or module isn't known. This always went on, and then Resume stopped Panos. The fault was in the
   compiler: for a ">=" between sets, its branch looks at flags that the instruction before it
   doesn't set. Acorn: 0CF10 *)
PROCEDURE Continue (place : UsersEnvironmentPTR);
VAR
    unused : CARDINAL;
BEGIN
    IF RegisterSet {pc, sp1, fp, mod} - place^.Validity # RegisterSet {} THEN
        HandlerError (1)
    END;
    Signalling := FALSE;
    Resume (place)
END Continue;

(* Deals with an error that a program has signalled, or one of the processor's. It returns only if
   the program is to go on. Acorn: 0CF34 *)
PROCEDURE Signalled (error : INTEGER; cause : UsersEnvironmentPTR);
VAR
    place : UsersEnvironmentPTR;
    result : INTEGER;
    handler : ConditionHandlerType;
    where : UsersEnvironmentPTR;
BEGIN
    IF EscapeSeen THEN
        EndWithEvent
    END;
    IF Signalling THEN
        HandlerError (2)
    ELSE
        Signalling := TRUE
    END;
    IF InEvent THEN
        HandlerError (3)
    END;
    place := Place;
    where := Cause;
    where^ := cause^;
    place^ := where^;
    ConditionHandlerOf (handler, place);
    result := Ask (handler, Except, error, place, where);
    LOOP
        IF result = 1 THEN
            Continue (where)
        END;
        result := Ask (handler, Unwind, 0, place, NIL);
        IF (result # 1) OR (place^.Mod = RunnerModule) THEN
            EXIT
        END;
        ConditionHandlerOf (handler, place);
        result := Ask (handler, ExceptPassedOn, error, place, where)
    END;
    IF IsUnreported (error) THEN
    ELSE
        DiagnoseError (error, cause);
        ListCalls (cause)
    END;
    Abandon (error)
END Signalled;

(* The condition handler of Panos's own modules. An error that it can't deal with becomes the
   user's. Acorn: 0CFE9 *)
PROCEDURE PanosHandler (request : TypeCode; reason : INTEGER;
                        VAR place, cause : UsersEnvironment) : INTEGER;
VAR
    unused : CARDINAL;
    message : ARRAY [0..50] OF CHAR;
    ignored : ARRAY [0..1] OF CHAR;
BEGIN
    CASE request OF
        Init :
            RETURN 0
    |   Except :
            IF Programs = 0 THEN
                Panic ("Panos exception outside user program")
            END;
            GetMessage (ignored, ignored, message, reason);
            RETURN ErrorCode (reservedFacility, 0, message)
    |   ExceptPassedOn .. Unwind :
            Panic ("Exception mechanism failure")
    |   Stop :
            RETURN 0
    ELSE
        Panic ("Invalid condition handler call")
    END
END PanosHandler;

(* Makes an error say that it was this part of Handler that the caller used. Acorn: 0D084 *)
PROCEDURE ThroughErrors (error : INTEGER) : INTEGER;
BEGIN
    IF error >= 0 THEN
    ELSE
        error := INTEGER (BITSET (ORD (ExceptionFacility) * 100000H) + BITSET (error) * {0..19,
            28..31})
    END;
    RETURN error
END ThroughErrors;

(* Acorn: 0D0A8 *)
PROCEDURE InitialiseErrors;
BEGIN
    IF (SystemAllocate (Place, 92) < 0) OR (SystemAllocate (Cause, 92) < 0) THEN
        InitialisationFails (HandlerText, "workspace allocation failed")
    END;
    Programs := 0;
    Signalling := FALSE
END InitialiseErrors;

(* A program is about to run. Acorn: 0D0E1 *)
PROCEDURE PushErrors () : INTEGER;
BEGIN
    INC (Programs);
    RETURN 0
END PushErrors;

(* A program has ended. Acorn: 0D0ED *)
PROCEDURE PopErrors;
BEGIN
    IF Programs = 0 THEN
        Panic ("Handler.PopEnvironmentX fails")
    END;
    DEC (Programs)
END PopErrors;

(* Declares the condition handler of a module. Acorn: 0D107 *)
PROCEDURE DeclareFor (module : PointerToModuleRecord; handler : ConditionHandlerType) : INTEGER;
VAR
    entry : HandlerPtr;
BEGIN
    IF IsModule (ModulePointer (module)) THEN
        entry := HandlerPtr (CARDINAL (ADR (module^.LinkTableBase^ [0])) - 4);
        entry^ := handler;
        RETURN 0
    END;
    RETURN ErrorCode (ExceptionFacility, 4, "")
END DeclareFor;

(* Declares the condition handler of the module that calls this. Acorn: 0D137 *)
PROCEDURE DeclareConditionHandler (ConditionHandler : ConditionHandlerType) : INTEGER;
BEGIN
    RETURN DeclareFor (CallersModule (), ConditionHandler)
END DeclareConditionHandler;

(* Acorn: 0D147 *)
PROCEDURE XDeclareConditionHandler (ConditionHandler : ConditionHandlerType);
VAR
    result : INTEGER;
BEGIN
    result := DeclareFor (CallersModule (), ConditionHandler);
    IF result < 0 THEN
        SystemSignal (result, 1)
    END
END XDeclareConditionHandler;

(* Acorn: 0D163 *)
PROCEDURE Signal(Cause:INTEGER;Buffer:ADDRESS);
BEGIN
    TrapHandler.Signal (Cause, Buffer)
END Signal;

(* For a program that is looking at an error itself. Acorn: 0D172 *)
PROCEDURE CallHandler (Type : TypeCode; Parameter : INTEGER; VAR CurrentEnv : UsersEnvironment;
                       VAR ExceptEnv : UsersEnvironment) : INTEGER;
VAR
    handler : ConditionHandlerType;
    request : TypeCode;
BEGIN
    IF ORD (OtherRequest) < CARDINAL (Type) THEN
        request := OtherRequest
    ELSE
        request := Type
    END;
    ConditionHandlerOf (handler, ADR (CurrentEnv));
    RETURN CallConditionProc (handler, request, Parameter, ADR (CurrentEnv), ADR (ExceptEnv))
END CallHandler;

(* Finds the module that calls programs. That is where a list of calls ends. Acorn: 0D1A3 *)
PROCEDURE FindRunner;
BEGIN
    RunnerModule := PointerToModuleRecord (Extract (ReturnFromProgram, 0, 15))
END FindRunner;

(* Makes a frame where nothing is wanted. Acorn: 0D1B9 *)
PROCEDURE ClearEvents (VAR frame : EventFrame);
VAR
    i : CARDINAL;
BEGIN
    FOR i := 0 TO 11 DO
        WITH frame.Events [i] DO
            LastHandler := NIL;
            Count1 := ADR (Unused);
            Count2 := ADR (Unused);
            Set1 := ADR (Unused);
            Value1 := 0;
            Set2 := ADR (Unused);
            Value2 := 0
        END
    END
END ClearEvents;

(* Acorn: 0D201 *)
PROCEDURE InitialiseEvents (words : CARDINAL);
VAR
    result : INTEGER;
    queue : ADDRESS;
    unused : CARDINAL;
BEGIN
    IF (8 <= words) AND (words <= 10000) THEN
    ELSE
        InitialisationFails (HandlerText, "Event queue size outside bounds")
    END;
    result := SystemAllocate (queue, words * 4);
    IF result < 0 THEN
        InitialisationFails (HandlerText, "event queue allocation failed")
    END;
    InEvent := FALSE;
    FirstFrame.PreviousEventFrame := NIL;
    FirstFrame.Signalled := {};
    FirstFrame.Enabled := {};
    ClearEvents (FirstFrame);
    CurrentFramePTR := ADR (FirstFrame);
    SetEventQueue (queue, words)
END InitialiseEvents;

(* Makes an error of Store look as if it came through Handler's events. Acorn: 0D276 *)
PROCEDURE ThroughEvents (error : INTEGER) : INTEGER;
BEGIN
    IF error >= 0 THEN
    ELSE
        error := INTEGER (BITSET (ORD (EventFacility) * 100000H) + BITSET (error) * {0..19,
            28..31})
    END;
    RETURN error
END ThroughEvents;

(* Acorn: 0D29C *)
PROCEDURE EventError (code : CARDINAL) : INTEGER;
BEGIN
    RETURN ErrorCode (EventFacility, code, "")
END EventError;

(* Gets the number of an event inside Panos. Acorn: 0D2B3 *)
PROCEDURE EventNumber (VAR number : CARDINAL; event : CARDINAL) : INTEGER;
BEGIN
    IF event <= 9 THEN
        number := event
    ELSIF event = 128 THEN
        number := 10
    ELSIF event = 255 THEN
        number := 11
    ELSE
        RETURN EventError (0)
    END;
    RETURN 0
END EventNumber;

(* Gives a program its own frame. The status of each event stays as it was.

   FIXED (#40): the new frame's record of the status is set too. EventStatus gave whatever was in
   the store, until each status had been set again. Acorn: 0D2F3 *)
PROCEDURE PushEvents () : INTEGER;
VAR
    new : EventFramePTR;
    result : INTEGER;
    unused : CARDINAL;
BEGIN
    result := SystemAllocateHere (new, 348);
    IF result < 0 THEN
        RETURN ThroughEvents (result)
    ELSE
        ClearEvents (new^);
        new^.PreviousEventFrame := CurrentFramePTR;
        CurrentFramePTR^.Signalled := EventsSignalled ();
        CurrentFramePTR^.Enabled := EventsEnabled ();
        new^.Signalled := CurrentFramePTR^.Signalled;
        new^.Enabled := CurrentFramePTR^.Enabled;
        CurrentFramePTR := new;
        RETURN 0
    END
END PushEvents;

(* Gives back all the handlers of an event. Acorn: 0D32D *)
PROCEDURE RemoveAll (VAR last : EventPTR);
VAR
    next : EventPTR;
    event : EventPTR;
    unused : CARDINAL;
BEGIN
    next := last;
    WHILE next # NIL DO
        event := next;
        IF next^.NextEvent = last THEN
            next := NIL
        ELSE
            next := next^.NextEvent
        END;
        SystemDeallocate (event)
    END;
    last := NIL
END RemoveAll;

(* Goes back to the program before. If an event is waiting that isn't an error for it, does only
   what this program wants done for it. The frame goes with the rest of the ended program's
   store. Acorn: 0D35B *)
PROCEDURE PopEvents;
VAR
    ended : EventFramePTR;
    event : CARDINAL;
    enabled : BITSET;
    toFlush : BITSET;
    wasEnabled : BITSET;
    wasSignalled : BITSET;
    signalled : BITSET;
    unused : CARDINAL;
BEGIN
    ended := CurrentFramePTR;
    IF CurrentFramePTR^.PreviousEventFrame = NIL THEN
        Panic ("Handler.PopEnvironmentV fails")
    END;
    CurrentFramePTR := CurrentFramePTR^.PreviousEventFrame;
    enabled := CurrentFramePTR^.Enabled;
    signalled := CurrentFramePTR^.Signalled;
    wasEnabled := ended^.Enabled;
    wasSignalled := ended^.Signalled;
    toFlush := {};
    FOR event := 0 TO 11 DO
        IF event IN signalled THEN
            ControlEvent (event, 2);
            IF NOT (event IN wasSignalled) THEN
                INCL (toFlush, event)
            END
        ELSIF event IN enabled THEN
            ControlEvent (event, 1)
        ELSE
            ControlEvent (event, 0);
            INCL (toFlush, event)
        END
    END;
    IF toFlush # {} THEN
        FlushEvents (toFlush)
    END;
    IF EscapeSeen THEN
        IF WaitingEvent IN signalled THEN
        ELSE
            IF WaitingEvent IN enabled THEN
                WITH CurrentFramePTR^.Events [WaitingEvent] DO
                    Set1^ := Value1;
                    Set2^ := Value2
                END
            END;
            EscapeSeen := FALSE
        END
    END;
    InEvent := FALSE
END PopEvents;

(* The handlers of an event are in a circle, and what is kept is the last. Acorn: 0D44D *)
PROCEDURE AddLast (new : EventPTR; VAR last : EventPTR);
BEGIN
    IF last = NIL THEN
        new^.NextEvent := new
    ELSE
        new^.NextEvent := last^.NextEvent;
        last^.NextEvent := new
    END;
    last := new
END AddLast;

(* Puts a handler in the circle, after the last. Acorn: 0D472 *)
PROCEDURE AddFirst (new : EventPTR; VAR last : EventPTR);
BEGIN
    IF last = NIL THEN
        new^.NextEvent := new;
        last := new
    ELSE
        new^.NextEvent := last^.NextEvent;
        last^.NextEvent := new
    END
END AddFirst;

(* Has an event change a variable, or stops that. Returns the count for VARIABLE_TAKE.

   FIXED (#41): a wrong action is noticed first. If the address was wrong too, only that was
   reported.
   Acorn: 0D4BC *)
PROCEDURE ControlEventVariable (Event : CARDINAL; Action : CARDINAL; Variable : ADDRESS;
                                Value : CARDINAL) : INTEGER;
VAR
    result : INTEGER;
    number : CARDINAL;
    count : CARDINAL;
    none : CardinalPtr;

    (* Acorn: 0D497 *)
    PROCEDURE CheckAddress (address : ADDRESS) : INTEGER;
    BEGIN
        IF IsAddress (CARDINAL (address)) AND (address MOD 4 = 0) THEN
            RETURN 0
        END;
        RETURN EventError (5)
    END CheckAddress;

BEGIN
    result := EventNumber (number, Event);
    IF result < 0 THEN
        RETURN result
    ELSIF Action > 4 THEN
        RETURN EventError (1)
    END;
    result := CheckAddress (Variable);
    IF result < 0 THEN
        RETURN result
    END;
    none := ADR (Unused);
    WITH CurrentFramePTR^.Events [number] DO
        CASE Action OF
            0 :
                IF Set1 = none THEN
                    Value1 := Value;
                    Set1 := Variable
                ELSIF Set2 = none THEN
                    Value2 := Value;
                    Set2 := Variable
                ELSE
                    RETURN EventError (7)
                END;
                RETURN 0
        |   1 :
                IF Count1 = none THEN
                    Count1 := Variable
                ELSIF Count2 = none THEN
                    Count2 := Variable
                ELSE
                    RETURN EventError (7)
                END;
                RETURN 0
        |   2 :
                IF Set1 = Variable THEN
                    Set1 := none
                ELSIF Set2 = Variable THEN
                    Set2 := none
                ELSE
                    RETURN EventError (6)
                END;
                RETURN 0
        |   3 :
                IF Count1 = Variable THEN
                    Count1 := none
                ELSIF Count2 = Variable THEN
                    Count2 := none
                ELSE
                    RETURN EventError (6)
                END;
                RETURN 0
        |   4 :
                IF Count1 = Variable THEN
                    count := Count1^;
                    IF count > 7FFFFFFFH THEN
                        count := 7FFFFFFFH
                    END;
                    DEC (Count1^, count);
                    RETURN count
                ELSIF Count2 = Variable THEN
                    count := Count2^;
                    IF count > 7FFFFFFFH THEN
                        count := 7FFFFFFFH
                    END;
                    DEC (Count2^, count);
                    RETURN count
                ELSE
                    RETURN EventError (6)
                END
        END
    END;
    RETURN EventError (1)
END ControlEventVariable;

(* Acorn: 0D5EA *)
PROCEDURE XControlEventVariable (Event : CARDINAL; Action : CARDINAL; Variable : ADDRESS;
                                 Value : CARDINAL) : CARDINAL;
VAR
    result : INTEGER;
BEGIN
    result := ControlEventVariable (Event, Action, Variable, Value);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END;
    RETURN result
END XControlEventVariable;

(* Has a procedure called for an event. It is given the number in "handle", so that one
   procedure can have several uses. FIXED (#42): if the action is wrong, the 12 bytes of store
   are given back. They were lost.
   Acorn: 0D60D *)
PROCEDURE DeclareEventHandler (NewHandler : UserEventHandler;
                                Event:CARDINAL;
                                Action:CARDINAL;
                                Handle:CARDINAL):INTEGER;
VAR
    new : EventPTR;
    number : CARDINAL;
    result : INTEGER;
BEGIN
    result := EventNumber (number, Event);
    IF result < 0 THEN
        RETURN result
    END;
    result := SystemAllocateHere (new, 12);
    IF result < 0 THEN
        RETURN ThroughEvents (result)
    END;
    new^.EventProc := NewHandler;
    new^.HandleOfEvent := Handle;
    WITH CurrentFramePTR^.Events [number] DO
        CASE Action OF
            0 :
                AddLast (new, LastHandler)
        |   1 :
                AddFirst (new, LastHandler)
        |   2 :
                RemoveAll (LastHandler);
                AddFirst (new, LastHandler)
        ELSE
            SystemDeallocate (new);
            RETURN EventError (1)
        END
    END;
    RETURN 0
END DeclareEventHandler;

(* Acorn: 0D68C *)
PROCEDURE XDeclareEventHandler (NewHandler : UserEventHandler; Event : CARDINAL; Action :
    CARDINAL;
                                Handle : CARDINAL);
VAR
    result : INTEGER;
BEGIN
    result := DeclareEventHandler (NewHandler, Event, Action, Handle);
    IF result < 0 THEN
        SystemSignal (result, 4)
    END
END XDeclareEventHandler;

(* Acorn: 0D6AD *)
PROCEDURE RemoveEventHandler (Handler : UserEventHandler;
                                Event:CARDINAL;
                                Handle:CARDINAL):INTEGER;
VAR
    number : CARDINAL;
    result : INTEGER;
    found : BOOLEAN;
    event : EventPTR;
    first : EventPTR;
    before : EventPTR;
    last : EventPTR;
    next : EventPTR;
BEGIN
    result := EventNumber (number, Event);
    IF result < 0 THEN
        RETURN result
    END;
    last := CurrentFramePTR^.Events [number].LastHandler;
    found := FALSE;
    IF last = NIL THEN
    ELSE
        first := last^.NextEvent;
        before := last;
        event := first;
        LOOP
            next := event^.NextEvent;
            IF (event^.HandleOfEvent = Handle) AND (CARDINAL (event^.EventProc) = CARDINAL
                (Handler)) THEN
                IF before = event THEN
                    CurrentFramePTR^.Events [number].LastHandler := NIL
                ELSE
                    before^.NextEvent := event^.NextEvent;
                    IF event = last THEN
                        CurrentFramePTR^.Events [number].LastHandler := before
                    END
                END;
                SystemDeallocate (event);
                found := TRUE;
                EXIT
            ELSE
                before := event;
                event := next;
                IF event = first THEN
                    EXIT
                END
            END
        END
    END;
    IF NOT found THEN
        RETURN EventError (2)
    END;
    IF result < 0 THEN
        RETURN ThroughEvents (result)
    ELSE
        RETURN 0
    END
END RemoveEventHandler;

(* Acorn: 0D764 *)
PROCEDURE XRemoveEventHandler (Handler : UserEventHandler; Event : CARDINAL; Handle : CARDINAL);
VAR
    result : INTEGER;
BEGIN
    result := RemoveEventHandler (Handler, Event, Handle);
    IF result < 0 THEN
        SystemSignal (result, 3)
    END
END XRemoveEventHandler;

(* Acorn: 0D782 *)
PROCEDURE StatusOf (number : CARDINAL) : CARDINAL;
BEGIN
    IF NOT (number IN CurrentFramePTR^.Enabled) THEN
        RETURN 0
    END;
    IF NOT (number IN CurrentFramePTR^.Signalled) THEN
        RETURN 1
    END;
    RETURN 2
END StatusOf;

(* Acorn: 0D7B3 *)
PROCEDURE EventStatus(Event:CARDINAL):INTEGER;
VAR
    number : CARDINAL;
    result : INTEGER;
BEGIN
    result := EventNumber (number, Event);
    IF result < 0 THEN
        RETURN result
    END;
    RETURN StatusOf (number)
END EventStatus;

(* Acorn: 0D7CF *)
PROCEDURE XEventStatus(Event:CARDINAL):INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := EventStatus (Event);
    IF result < 0 THEN
        SystemSignal (result, 1)
    END;
    RETURN result
END XEventStatus;

(* Returns the old status. Acorn: 0D7E9 *)
PROCEDURE SetEventStatus (Event : CARDINAL; Enable : CARDINAL) : INTEGER;
VAR
    number : CARDINAL;
    result : INTEGER;
    old : CARDINAL;
BEGIN
    result := EventNumber (number, Event);
    IF result < 0 THEN
        RETURN result
    END;
    IF Enable > ORD (SignalledState) THEN
        RETURN EventError (4)
    END;
    old := StatusOf (number);
    CASE EventState (Enable) OF
        Off :
            EXCL (CurrentFramePTR^.Enabled, number);
            EXCL (CurrentFramePTR^.Signalled, number)
    |   On :
            INCL (CurrentFramePTR^.Enabled, number);
            EXCL (CurrentFramePTR^.Signalled, number)
    |   SignalledState :
            INCL (CurrentFramePTR^.Enabled, number);
            INCL (CurrentFramePTR^.Signalled, number)
    END;
    ControlEvent (number, Enable);
    RETURN old
END SetEventStatus;

(* Acorn: 0D8A6 *)
PROCEDURE XSetEventStatus (Event : CARDINAL; Enable : CARDINAL) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := SetEventStatus (Event, Enable);
    IF result < 0 THEN
        SystemSignal (result, 2)
    END;
    RETURN result
END XSetEventStatus;

(* Where the variable is that says so. Acorn: 0D8C3 *)
PROCEDURE EventWaiting () : ADDRESS;
BEGIN
    RETURN ADR (EscapeSeen)
END EventWaiting;

(* The error for the event that is waiting, with its name. Acorn: 0D8CD *)
PROCEDURE WaitingEventError () : INTEGER;
BEGIN
    IF NOT EscapeSeen THEN
        Panic ("Handler fatal event error")
    END;
    RETURN ErrorCode (EventFacility, 3, EventNames [WaitingEvent])
END WaitingEventError;

(* Acorn: 0D8FC *)
PROCEDURE EndWithEvent;
BEGIN
    Abandon (WaitingEventError ())
END EndWithEvent;

(* Acorn: 0D909 *)
PROCEDURE EventEnds (event : CARDINAL);
BEGIN
    WaitingEvent := event;
    EscapeSeen := TRUE;
    Abandon (WaitingEventError ())
END EventEnds;

(* An event has happened. This is called in an interrupt. "event" is its number inside Panos.
   Returns whether ServeEvents should be called for it too. Acorn: 0D91D *)
PROCEDURE EventHappened (event : CARDINAL) : BOOLEAN;
VAR
    ends : BOOLEAN;
BEGIN
    ends := FALSE;
    WITH CurrentFramePTR^ DO
        IF event IN Signalled THEN
            IF EscapeSeen THEN
            ELSE
                WaitingEvent := event;
                EscapeSeen := TRUE;
                ends := TRUE
            END
        END;
        WITH Events [event] DO
            Set1^ := Value1;
            IF TRUE THEN (* always true: only this gives Acorn's registers after it *)
                Set2^ := Value2
            END;
            INC (Count1^);
            INC (Count2^);
            RETURN (LastHandler # NIL) OR ends
        END
    END
END EventHappened;

(* Deals with the events that have happened, and then waits for more. This doesn't return. One that
   is signalled as an error ends the program. Acorn: 0D97F *)
PROCEDURE ServeEvents (interrupted : UsersEnvironmentPTR);
VAR
    handler : EventPTR;
    enabled : BITSET;
    event : CARDINAL;
    last : EventPTR;
    a : CARDINAL;
    x : CARDINAL;
    y : CARDINAL;
BEGIN
    LOOP
        InEvent := FALSE;
        enabled := CurrentFramePTR^.Enabled;
        REPEAT
            IF EscapeSeen THEN
                EndWithEvent
            END;
            event := TrapHandler.NextEvent (a, x, y, interrupted)
        UNTIL event IN enabled;
        IF event IN CurrentFramePTR^.Signalled THEN
            WaitingEvent := event;
            EscapeSeen := TRUE
        END;
        IF EscapeSeen THEN
            EndWithEvent
        END;
        InEvent := TRUE;
        last := CurrentFramePTR^.Events [event].LastHandler;
        IF last = NIL THEN
        ELSE
            handler := last;
            REPEAT
                handler := handler^.NextEvent;
                CallEventProc (handler^.EventProc, a, x, y, handler^.HandleOfEvent, interrupted)
            UNTIL handler = last
        END
    END
END ServeEvents;

(* The error for the event that is waiting, with its name. Acorn: 0DA09 *)
PROCEDURE InitialiseNames;
BEGIN
    EventNames [0] := "Buffer empty";
    EventNames [1] := "Buffer full";
    EventNames [2] := "Key interrupt";
    EventNames [3] := "ADC done";
    EventNames [4] := "TV frame sync";
    EventNames [5] := "Timer done";
    EventNames [6] := "Escape";
    EventNames [7] := "RS423 error";
    EventNames [8] := "Net error";
    EventNames [9] := "User event";
    EventNames [10] := "Events lost";
    EventNames [11] := "Other event";
    EscapeSeen := FALSE
END InitialiseNames;

(* Acorn: 0DA87 *)
PROCEDURE Initialise (size : CARDINAL);
BEGIN
    StartTraps;
    InitialiseEvents (size);
    InitialiseErrors
END Initialise;

(* A program is about to run. Acorn: 0DA98 *)
PROCEDURE PushEnvironment () : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := PushEvents ();
    IF result < 0 THEN
        RETURN result
    END;
    result := PushErrors ();
    IF result < 0 THEN
        PopEvents;
        RETURN result
    END;
    RETURN 0
END PushEnvironment;

(* A program has ended. Acorn: 0DABC *)
PROCEDURE PopEnvironment;
BEGIN
    PopErrors;
    PopEvents
END PopEnvironment;

BEGIN
    FindRunner;
    InitialiseNames;
    EscapeSeen := FALSE;
    EscapeError := ErrorCode (EventFacility, 3, "");
    Signalling := FALSE;
    InEvent := FALSE
END Handler.
