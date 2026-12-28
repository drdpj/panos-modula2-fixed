IMPLEMENTATION MODULE Econet;

(* The Econet: messages to every machine, the numbers of stations, and the file server's time.
   This is module 42 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, REGISTER, TKCALL;
FROM Error IMPORT FileFacilityErrors;
FROM File IMPORT FileErrorAbout;
FROM Strings IMPORT FindC, LengthC;
FROM TimeAndDate IMPORT BinaryTimeOfParts, SetBinaryTime, TimeStamp;

CONST
    NotClaimed = 255; (* what the BBC Micro gives if nothing answers an OSBYTE *)

TYPE
    Text = ARRAY [0..7] OF CHAR;

VAR
    OwnNetwork : CARDINAL;

(* Sends up to 8 bytes to every machine. Returns 0, or what went wrong.

   FIXED (#24): this fails if there is no Econet. Nothing answers the OSBYTE then, so bit 7 of the
   answer stays set, and this never ended.
   Acorn: 13778 *)
PROCEDURE Transmit (control, port : CARDINAL; data : ARRAY OF CHAR; length : CARDINAL) : INTEGER;
VAR
    i : INTEGER;
    block : ARRAY [0..11] OF CHAR;
    status : CARDINAL;
    result : INTEGER;
BEGIN
    block [1] := CHAR (port);
    block [2] := CHAR (255);
    block [3] := CHAR (255);
    FOR i := 4 TO 11 DO
        block [i] := " "
    END;
    IF length > 8 THEN
        length := 8
    END;
    FOR i := 1 TO length DO
        block [3 + i] := CHAR (ORD (data [i - 1]))
    END;
    REPEAT
        block [0] := CHAR (128 + control);
        result := TKCALL (7, 16, ADR (block [0]))
    UNTIL block [0] # 0C;
    REPEAT
        result := TKCALL (6, 50, 0);
        status := REGISTER (2)
    UNTIL NOT (7 IN BITSET (status)) OR (status = NotClaimed);
    IF 6 IN BITSET (status) THEN
        RETURN status MOD 8 + 1
    END;
    RETURN 0
END Transmit;

(* Makes ready for a message, and returns a number for it. Acorn: 13828 *)
PROCEDURE OpenReceive (block : ReceiveBlock) : CARDINAL;
VAR
    end : ADDRESS;
    control : ARRAY [0..15] OF CHAR;
    result : INTEGER;
    unused : CARDINAL;
BEGIN
    WITH block DO
    end := Buffer + Length;
        control [0] := 0C;
        control [1] := 177C;
        control [2] := CHAR (Port);
        control [3] := CHAR (Station);
        control [4] := CHAR (Network);
        control [5] := CHAR (Buffer MOD 256);
        control [6] := CHAR (Buffer DIV 256 MOD 256);
        control [7] := CHAR (Buffer DIV 10000H MOD 256);
        control [8] := CHAR (Buffer DIV 1000000H MOD 256);
        control [9] := CHAR (end MOD 256);
        control [10] := CHAR (end DIV 256 MOD 256);
        control [11] := CHAR (end DIV 10000H MOD 256);
        control [12] := CHAR (end DIV 1000000H MOD 256);
        result := TKCALL (7, 17, ADR (control [0]), control [4])
    END;
    RETURN ORD (control [0])
END OpenReceive;

(* Looks up to so many times whether the message has come. Acorn: 138EB *)
PROCEDURE WaitForReply (handle, tries : CARDINAL) : CARDINAL;
VAR
    status : CARDINAL;
    result : INTEGER;
BEGIN
    REPEAT
        DEC (tries);
        result := TKCALL (6, 51, handle);
        status := REGISTER (2)
    UNTIL (status # NoReply) OR (tries = 0);
    RETURN status
END WaitForReply;

(* Acorn: 1391F *)
PROCEDURE CloseReceive (handle : CARDINAL);
VAR
    result : INTEGER;
BEGIN
    result := TKCALL (6, 52, handle)
END CloseReceive;

(* Finds out the number of the network that this machine is on. Acorn: 1393B *)
PROCEDURE FindOwnNetwork;
VAR
    text : Text;
    handle : CARDINAL;
    status : CARDINAL;
    block : ReceiveBlock;
    unused : CARDINAL;
    unused2 : CARDINAL;
BEGIN
    block.Station := 0;
    block.Network := 0;
    block.Port := 156;
    block.Buffer := ADR (text);
    block.Length := 2;
    handle := OpenReceive (block);
    text := "BRIDGE";
    text [6] := CHAR (156);
    text [7] := 0C;
    IF Transmit (2, 156, text, 8) # 0 THEN
        OwnNetwork := 0
    ELSE
        status := WaitForReply (handle, 300);
        CloseReceive (handle);
        IF status = NoReply THEN
            OwnNetwork := 0
        ELSE
            OwnNetwork := ORD (text [0])
        END
    END
END FindOwnNetwork;

(* Reads "network.station", or only a station. A network of 0 is our own. Acorn: 13A6B *)
PROCEDURE ParseStation (text : ARRAY OF CHAR; VAR network, station : CARDINAL) : INTEGER;
VAR
    result : INTEGER;
    dot : CARDINAL;

    (* Reads a part of the text as a number. Acorn: 139C1 *)
    PROCEDURE Number (first, last : CARDINAL) : INTEGER;
    VAR
            i : CARDINAL;
            value : INTEGER;
            begun : BOOLEAN;
    BEGIN
            value := 0;
            begun := FALSE;
            FOR i := first TO last DO
                IF (text [i] > "9") OR (text [i] < "0") THEN
                    IF (text [i] = "/") OR (text [i] = " ") THEN
                        RETURN value
                    END;
                    RETURN FileErrorAbout (BadNetworkID, text)
                END;
                IF text [i] = " " THEN
                    IF begun THEN
                        RETURN value
                    END
                ELSE
                    begun := TRUE;
                    value := value * 10 + INTEGER (ORD (text [i]) - 48)
                END
            END;
            RETURN value
    END Number;

BEGIN
    result := 0;
    dot := 0;
    IF FindC (text, ".", dot) THEN
        IF dot = 0 THEN
            RETURN FileErrorAbout (BadNetworkID, text)
        END;
        result := Number (0, dot - 1);
        IF result < 0 THEN
            RETURN result
        END;
        network := CARDINAL (result);
        IF network = OwnNetwork THEN
            network := 0
        END;
        INC (dot)
    ELSE
        network := 0;
        dot := 0
    END;
    IF result >= 0 THEN
        result := Number (dot, LengthC (text) - 1);
        IF result > 0 THEN
            station := CARDINAL (result)
        ELSE
            RETURN FileErrorAbout (BadNetworkID, text)
        END
    END;
    RETURN result
END ParseStation;

(* Acorn: 13B07 *)
PROCEDURE HasEconet () : BOOLEAN;
BEGIN
    IF 0 = CARDINAL (Transmit (0, 225, "..hello?", 8)) THEN
        RETURN TRUE
    END;
    RETURN FALSE
END HasEconet;

(* FIXED (#25): the year is 1981 and seven bits. Later file servers put the highest three above the
   day, and others leave those as 0. Only the other four were used, so it couldn't be after 1996.
   Acorn: 13B2E *)
PROCEDURE SetTimeFromServer;
VAR
    i : CARDINAL;
    result : INTEGER;
    buffer : ARRAY [0..127] OF CHAR;
    stamp : TimeStamp;
BEGIN
    FOR i := 0 TO 8 DO
        buffer [i] := 0C
    END;
    buffer [1] := 5C;
    buffer [3] := 20C;
    result := TKCALL (7, 20, ADR (buffer [0]));
    IF ORD (buffer [3]) = 0 THEN
        result := BinaryTimeOfParts (stamp, ORD (buffer [4]) DIV 32 * 16 + ORD (buffer [5]) DIV 16 +
            81, ORD (buffer [5]) MOD 16, ORD (buffer [4]) MOD 32, ORD (buffer [6]), ORD (buffer
            [7]), ORD (buffer [8]), 0);
        IF result >= 0 THEN
            result := SetBinaryTime (stamp)
        END
    END
END SetTimeFromServer;

BEGIN
    OwnNetwork := 0
END Econet.
