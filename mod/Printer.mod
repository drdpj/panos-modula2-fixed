IMPLEMENTATION MODULE Printer;

(* The devices lp:, rawlp: and printer:, which are the BBC Micro's printer, or one on a network.
   This is module 43 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, REGISTER, TKCALL, WORD;
FROM Econet IMPORT CloseReceive, NoReply, OpenReceive, ParseStation, ReceiveBlock, Transmit,
    WaitForReply;
FROM Error IMPORT BBCError, FileFacilityErrors, IOFacilityErrors;
FROM File IMPORT FileError, FileErrorAbout;
FROM Handler IMPORT EscapeError, EscapeSeen;
FROM IO IMPORT CapabilitiesPtr, DevInterfaceP, DeviceOperation, IOCapabilities, OpenType,
    OperationBits, OperationBitsSet, StreamBlockPtr, StreamOperation, StreamStatus,
    StreamStatusBits;
FROM IOSupport IMPORT IOError, IsTab, OSByte;
FROM Strings IMPORT CopyCC, ExtractCC, FindC, LengthC;
FROM SystemTypes IMPORT String;
FROM Utils IMPORT Capitalize, EqualIgnoringCase;

CONST
    BufferSize = 100;

TYPE
    SpoolerName = ARRAY [0..30] OF CHAR;
    Reply = RECORD (* from a machine that has a printer *)
        Handle : CARDINAL;
        Answer : ARRAY [0..2] OF CHAR;
    END;
    ByteBlock = RECORD (* for OSWORD *)
        Address : ADDRESS;
        Byte : CHAR;
    END;

VAR
    Buffer : ARRAY [0..BufferSize-1] OF CHAR;
    Used : CARDINAL;
    InUse : BOOLEAN;
    Raw : BOOLEAN;
    Column : CARDINAL;
    SinceEscape : CARDINAL; (* characters *)
    Spooler : SpoolerName;

(* FIXED (#55): if the network's printer server can't be set, that is an error. It wasn't noticed,
   as TKCALL gives a CARDINAL. And if a printer was found by its name, the result was never set, so
   that could look like an error. Acorn: 13BFF *)
PROCEDURE PrinterDriver (operation : DeviceOperation; name, data : ARRAY OF CHAR;
                         interface : DevInterfaceP) : INTEGER;
VAR
    i : INTEGER;
    ignored : INTEGER;
    result : INTEGER;
    place : CARDINAL;
    server : SpoolerName;
    length : CARDINAL;
    network : CARDINAL;
    station : CARDINAL;
    number : ARRAY [0..3] OF CHAR;
    wanted : ARRAY [0..7] OF CHAR;
    isName : BOOLEAN;
    replies : ARRAY [1..20] OF Reply;
    unused : CARDINAL;
    unused2 : CARDINAL;
    status : CARDINAL;
    count : CARDINAL;
    control : ARRAY [0..15] OF CHAR;
    byte : ByteBlock;

    (* Makes ready for the answer of a machine that has a printer. Acorn: 13BCC *)
    PROCEDURE Listen (VAR answer : ARRAY OF CHAR) : CARDINAL;
    VAR
            block : ReceiveBlock;
    BEGIN
            block.Station := 0;
            block.Network := 0;
            block.Port := 158;
            block.Buffer := ADR (answer [0]);
            block.Length := LengthC (answer);
            RETURN OpenReceive (block)
    END Listen;

BEGIN
    place := 0;
    IF FindC (name, "#", place) THEN
        ExtractCC (name, place + 1, LengthC (name), server);
        name [place] := 0C;
        Capitalize (server);
        IF NOT EqualIgnoringCase (server, Spooler) THEN
            CopyCC (server, Spooler);
            place := 0;
            isName := FALSE;
            WHILE (place <= 30) AND NOT isName AND (Spooler [place] # 0C) DO
                isName := (Spooler [place] > "9") OR (Spooler [place] < ".");
                INC (place)
            END;
            IF isName THEN
                length := LengthC (server);
                FOR place := 0 TO 5 DO
                    IF length < place + 1 THEN
                        wanted [place] := " "
                    ELSE
                        wanted [place] := server [place]
                    END
                END;
                count := 0;
                REPEAT
                    INC (count);
                    replies [count].Handle := Listen (replies [count].Answer)
                UNTIL CARDINAL (replies [count].Handle) = 0;
                DEC (count);
                wanted [6] := 1C;
                wanted [7] := 0C;
                IF Transmit (0, 159, wanted, 8) = 0 THEN
                    station := 0;
                    FOR i := 1 TO count DO
                        status := WaitForReply (replies [i].Handle, 1000);
                        IF status # NoReply THEN
                            control [0] := CHAR (replies [i].Handle);
                            ignored := TKCALL (7, 17, ADR (control [0]));
                            IF ((replies [i].Answer [0] = 0C) OR (replies [i].Answer [0] = 3C))
                                AND (station = 0) THEN
                                station := ORD (control [3]);
                                network := ORD (control [4])
                            END
                        ELSE
                            CloseReceive (replies [i].Handle)
                        END
                    END;
                    IF station = 0 THEN
                        result := FileErrorAbout (BadNetworkID, server)
                    ELSE
                        result := 0
                    END
                ELSE
                    FOR i := 1 TO count DO
                        CloseReceive (replies [i].Handle)
                    END;
                    result := FileError (36)
                END
            ELSE
                result := ParseStation (Spooler, network, station)
            END;
            number [0] := 3C;
            number [1] := CHAR (station);
            number [2] := CHAR (network);
            ignored := TKCALL (7, 19, ADR (number [0]));
            status := REGISTER (1);
            IF ignored < 0 THEN
                result := BBCError (status)
            END;
            IF result < 0 THEN
                Spooler [0] := 0C;
                RETURN result
            END
        END
    END;
    result := 0;
    CASE operation OF
        DevAdd :
            Initialise
    |   DevOpen :
            result := OpenStream (interface^.Mode, name, data, interface^.StreamRef)
    |   DevSaveFile :
            result := StartPrinter ();
            IF result >= 0 THEN
                Raw := EqualIgnoringCase ("rawlp", name);
                WITH interface^.Buffer DO
                    IF Length # 0 THEN
                        place := 0;
                        IF CARDINAL (Data) >= 0FFFF0000H THEN
                            byte.Address := ADR (Data^ [0]);
                            WHILE (place <= Length - 1) AND (result >= 0) DO
                                ignored := TKCALL (7, 5, ADR (byte));
                                result := Put (byte.Byte);
                                INC (place);
                                INC (byte.Address)
                            END
                        ELSE
                            WHILE (place <= Length - 1) AND (result >= 0) DO
                                result := Put (Data^ [place]);
                                INC (place)
                            END
                        END;
                        IF result >= 0 THEN
                            result := Flush ()
                        END
                    END
                END;
                StopPrinter
            END
    |   DevCapabilities :
            result := Describe (name, data, interface^.Capabilities)
    |   DevRemove, DevLogon, DevLogoff :
    ELSE
        result := IOError (IllegalOperation)
    END;
    RETURN result
END PrinterDriver;

(* Acorn: 13FE4 *)
PROCEDURE Initialise;
BEGIN
    Used := 0;
    InUse := FALSE;
    Column := 0;
    SinceEscape := 0
END Initialise;

(* A program is about to run, or has ended. Acorn: 13FF7 *)
PROCEDURE PushEnvironment;
VAR
    result : INTEGER;
BEGIN
    result := Flush ()
END PushEnvironment;

(* A program is about to run, or has ended. Acorn: 14003 *)
PROCEDURE PopEnvironment;
VAR
    result : INTEGER;
BEGIN
    result := Flush ()
END PopEnvironment;

(* Puts a character in the buffer. A new line needs a return too. Acorn: 1400F *)
PROCEDURE Put (ch : CHAR) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    IF ch = 12C THEN
        result := Put (15C);
        IF result < 0 THEN
            RETURN result
        END
    END;
    IF Used >= 100 THEN
        result := Flush ();
        IF result < 0 THEN
            RETURN result
        END
    END;
    Buffer [Used] := ch;
    INC (Used);
    RETURN 0
END Put;

(* Prints what is in the buffer. After 20 characters it looks for Escape, which ends the printing.

   FIXED (#56): a tab can take the count past 20. Then it never looked again.

   FIXED (#57): it sees Escape. It asked the BBC Micro, in a way that never gives an error.
   Acorn: 1404B *)
PROCEDURE Flush () : INTEGER;
VAR
    ignored : INTEGER;
    ch : CHAR;
    i : CARDINAL;
    result : INTEGER;
BEGIN
    result := 0;
    OSByte (3, 26);
    i := 0;
    WHILE (i < Used) AND (result >= 0) DO
        ch := Buffer [i];
        INC (i);
        IF NOT Raw AND (ch = 11C) THEN
            REPEAT
                ignored := TKCALL (1, 32);
                INC (Column);
                INC (SinceEscape)
            UNTIL IsTab (Column)
        ELSE
            ignored := TKCALL (1, CARDINAL (ch));
            IF ch = 12C THEN
                Column := 0
            ELSE
                INC (Column)
            END;
            INC (SinceEscape)
        END;
        IF SinceEscape >= 20 THEN
            SinceEscape := 0;
            IF EscapeSeen THEN
                result := EscapeError
            END
        END
    END;
    Used := 0;
    OSByte (3, 4);
    RETURN result
END Flush;

(* Turns the printer on. Acorn: 140F2 *)
PROCEDURE StartPrinter () : INTEGER;
VAR
    result : INTEGER;
    other : INTEGER;
    streams : CARDINAL;
BEGIN
    IF InUse THEN
        RETURN IOError (PrinterInUse)
    END;
    other := TKCALL (6, 3, 0);
    streams := REGISTER (2);
    result := TKCALL (1, 2);
    other := TKCALL (6, 0, 1);
    IF (result < 0) OR (other < 0) THEN
        result := IOError (PrinterNotAvailable)
    END;
    other := TKCALL (6, 3, streams);
    IF result >= 0 THEN
        InUse := TRUE
    END;
    RETURN result
END StartPrinter;

(* Acorn: 14166 *)
PROCEDURE StopPrinter;
VAR
    ignored : INTEGER;
    streams : CARDINAL;
    unused : CARDINAL;
BEGIN
    ignored := TKCALL (6, 3, 0);
    streams := REGISTER (2);
    ignored := TKCALL (1, 3);
    ignored := TKCALL (6, 3, streams);
    InUse := FALSE
END StopPrinter;

(* Acorn: 141A5 *)
PROCEDURE OpenStream (mode : OpenType; name, data : ARRAY OF CHAR; stream : StreamBlockPtr) :
    INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := 0;
    IF mode # OpenOut THEN
        result := IOError (BadOpenType)
    ELSE
        result := StartPrinter ();
        IF result >= 0 THEN
            WITH stream^ DO
                Proc := PrinterStream;
                OpenMode := OpenOut;
                IF EqualIgnoringCase ("rawlp", name) THEN
                    Raw := TRUE;
                    Status := StreamStatus{UserFlag}
                ELSE
                    Raw := FALSE;
                    Status := StreamStatus{}
                END
            END
        END
    END;
    RETURN result
END OpenStream;

(* Acorn: 141F3 *)
PROCEDURE Describe (name, data : ARRAY OF CHAR; VAR capabilities : IOCapabilities) : INTEGER;
BEGIN
    IF EqualIgnoringCase ("rawlp", name) THEN
        capabilities.Operations := OperationBitsSet{OPOutput}
    ELSE
        capabilities.Operations := OperationBitsSet{OPOutput, OPFiltered}
    END;
    capabilities.LeafNameLength := 15;
    capabilities.DeviceWidth := 132;
    capabilities.DeviceHeight := 66;
    RETURN 0
END Describe;

(* Acorn: 1422C *)
PROCEDURE PrinterStream (stream : StreamBlockPtr; operation : StreamOperation; argument : WORD) :
    INTEGER;
VAR
    result : INTEGER;
    i : CARDINAL;
    text : String;
    capabilities : CapabilitiesPtr;
BEGIN
    result := 0;
    CASE operation OF
        IOStreamData :
            capabilities := CapabilitiesPtr (argument);
            WITH capabilities^ DO
                IF UserFlag IN stream^.Status THEN
                    Operations := OperationBitsSet{OPOutput}
                ELSE
                    Operations := OperationBitsSet{OPOutput, OPFiltered}
                END;
                DeviceWidth := 132;
                DeviceHeight := 66
            END
    |   IOFlushOut :
            result := Flush ()
    |   IOClose :
            result := Flush ();
            StopPrinter
    |   IOWrite :
            result := Put (CHAR (argument));
            IF (result >= 0) AND (CHAR (argument) = 12C) THEN
                result := Flush ()
            END
    |   IOBlockWrite :
            WITH stream^ DO
                i := 0;
                text := String (argument);
                WHILE (i < CARDINAL (Param)) AND (result >= 0) DO
                    result := Put (text^ [i]);
                    INC (i)
                END
            END
    ELSE
        result := IOError (IllegalOperation)
    END;
    RETURN result
END PrinterStream;

BEGIN
    Spooler [0] := 0C
END Printer.
