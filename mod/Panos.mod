IMPLEMENTATION MODULE Panos;

(* The main module of Panos: starts each part of it, and obeys commands until the user leaves.
   This is module 2 of Panos 1.40. *)

IMPORT Handler;
IMPORT HostFiles;
IMPORT IO;
IMPORT Store;
FROM SYSTEM IMPORT ADR;
FROM BBC IMPORT OSByte, OSWord;
FROM Command IMPORT Start;
FROM Debug IMPORT RawWrch, UseWrch, WriteS;
FROM Error IMPORT LoadTexts;
FROM GlobalString IMPORT Initialise;
FROM IO IMPORT RemoveAllDevices;
FROM ModuleTable IMPORT Bounds, BoundsPointer;
FROM PanosVersion IMPORT Version;
FROM TimeAndDate IMPORT BinaryTimeOfParts, IsSet, SetBinaryTime, TimeStamp;

CONST
    ReadMastersClock = 14;
    Master = 3; (* what OSBYTE 0 says that the machine is *)

TYPE
    ClockBlock = ARRAY [0..31] OF CHAR;
        (* two digits in each: year, month, day, weekday, hour... *)

VAR
    bounds : BoundsPointer;

(* Sets the clock from that of a Master, if this is one. OSWORD 14 gives the parts of the time as
   pairs of decimal digits.

   FIXED (#54): the year is given without its century, so 26 was taken as 1926. BinaryTimeOfParts
   finds the century now. The name is ours.
   Acorn: 00000 *)
PROCEDURE SetClockFromMaster;
VAR
    i : CARDINAL;
    x : CARDINAL;
    y : CARDINAL;
    carry : BOOLEAN;
    pair : CARDINAL;
    result : INTEGER;
    block : ClockBlock;
    stamp : TimeStamp;
BEGIN
    result := OSByte (x, y, carry, 0, 1, 0);
    IF (result < 0) OR (x # Master) THEN
    ELSE
        block [0] := 1C;
        result := OSWord (ReadMastersClock, ADR (block [0]));
        IF result < 0 THEN
        ELSE
            FOR i := 0 TO 6 DO
                pair := ORD (block [i]);
                block [i] := CHAR (pair DIV 16 * 10 + pair MOD 16)
            END;
            result := BinaryTimeOfParts (stamp, ORD (block [0]), ORD (block [1]), ORD (block [2]),
                ORD (block [4]), ORD (block [5]), ORD (block [6]), 0);
            IF result < 0 THEN
            ELSE
                result := SetBinaryTime (stamp)
            END
        END
    END
END SetClockFromMaster;

BEGIN
    WriteS ("*PPanos ");
    WriteS (Version);
    WriteS (" (c) Acorn 1986*N");
    bounds := Bounds ();
    Store.Initialise (bounds^.FirstModule, bounds^.FirstUserModule, bounds^.StoreBase,
        bounds^.StoreEnd);
    HostFiles.Initialise;
    IO.Initialise;
    LoadTexts;
    Handler.Initialise (bounds^.HandlerSize);
    Initialise (bounds^.GlobalStringSize);
    IF IsSet () THEN
    ELSE
        SetClockFromMaster
    END;
    Start;
    UseWrch (RawWrch);
    WriteS ("*NLeaving Panos*N");
    RemoveAllDevices
END Panos.
