IMPLEMENTATION MODULE IO;

(* Streams and devices. A number of a stream is the address of its record.
   This is module 34 of Panos 1.40. *)

IMPORT IOSupport;
FROM SYSTEM IMPORT ADDRESS, ADR, WORD;
FROM Error IMPORT ErrorCode, Facility, IOFacilityErrors;
FROM Failures IMPORT InitialisationFails, Panic;
FROM IOSupport IMPORT AddAllDevices, GetTabStops, IOError, IOErrorAbout, SetTabStops, SplitName;
FROM Separators IMPORT Colon;
FROM Storage IMPORT ALLOCATE, DEALLOCATE;
FROM Store IMPORT SystemAllocateHere;
FROM Strings IMPORT ConcatCC, CopyCC, CopyCS, Dispose, LengthC;
FROM Utils IMPORT EqualIgnoringCase;

CONST
    Valid = 6D6A7321H; (* "!sjm", in a stream that is open *)
    Closed = 1237A6D6H;
    StreamsInSection = 8;

TYPE
    SectionPtr = POINTER TO Section;
    Section = RECORD
        Next : SectionPtr;
        Streams : ARRAY [0..StreamsInSection-1] OF StreamBlock;
    END;
    EnvironmentPtr = POINTER TO Environment;
    Environment = RECORD
        Outer : EnvironmentPtr; (* that of the program before *)
        Sections : SectionPtr;
        Input, Output, Control, Error : StreamBlockPtr; (* what the program before had selected *)
    END;

VAR
    EndError : INTEGER;
    StreamError : INTEGER;
    OperationError : INTEGER;
    Current : EnvironmentPtr;
    Starting : BOOLEAN;
    SelectedInput : StreamBlockPtr;
    SelectedOutput : StreamBlockPtr;
    SelectedControl : StreamBlockPtr;
    SelectedError : StreamBlockPtr;
    Null : StreamBlockPtr; (* the stream that is selected when nothing is *)
    Devices : DevicePtr;

(* Starts IO and the device drivers. The heap must be ready. If there is no room, Panos stops.
   Acorn: 0DBE4 *)
PROCEDURE Initialise;
BEGIN
    EndError := IOError (EndFile);
    StreamError := IOError (BadStreamNumber);
    OperationError := IOError (IllegalOperation);
    Current := NIL;
    Devices := NIL;
    IOSupport.Initialise;
    Starting := TRUE;
    IF PushEnvironment () < 0 THEN
        InitialisationFails ("IO", "failed to create I/O environment")
    END
END Initialise;

(* What a stream does that isn't open: it can only be closed. Acorn: 0DC25 *)
PROCEDURE NotOpen (stream : StreamBlockPtr; operation : StreamOperation; argument : WORD) :
    INTEGER;
BEGIN
    IF operation = IOClose THEN
        RETURN 0
    END;
    RETURN StreamError
END NotOpen;

(* Was the stream opened by the program that is running? Acorn: 0DC38 *)
PROCEDURE IsInEnvironment (stream : StreamBlockPtr) : BOOLEAN;
VAR
    other : StreamBlockPtr;
    number : CARDINAL;
BEGIN
    number := 0;
    REPEAT
        other := StreamByNumber (number);
        INC (number)
    UNTIL (other = NIL) OR (other = stream);
    RETURN other = stream
END IsInEnvironment;

(* Makes eight streams that aren't open. Returns NIL if there is no room. Acorn: 0DC5F *)
PROCEDURE NewSection () : SectionPtr;
VAR
    i : INTEGER;
    result : INTEGER;
    section : SectionPtr;
BEGIN
    result := SystemAllocateHere (section, 548);
    IF result < 0 THEN
        RETURN NIL
    ELSE
        WITH section^ DO
            Next := NIL;
            FOR i := 0 TO 7 DO
                WITH Streams [i] DO
                    Validity := 6D6A7321H;
                    Status := StreamStatus{Free};
                    Proc := NotOpen;
                    ObjectName.Length := 0;
                    PromptStream := INTEGER (Null)
                END
            END
        END;
        RETURN section
    END
END NewSection;

(* A program is about to run. Acorn: 0DCB3 *)
PROCEDURE PushEnvironment () : INTEGER;
VAR
    stream : StreamBlockPtr;
    unused : CARDINAL;
    new : EnvironmentPtr;
    unused3 : CARDINAL;
BEGIN
    ALLOCATE (new, 24);
    IF new = NIL THEN
        RETURN IOError (NoWorkspace)
    END;
    new^.Sections := NewSection ();
    IF new^.Sections = NIL THEN
        DEALLOCATE (new, 24);
        RETURN IOError (NoWorkspace)
    END;
    new^.Outer := Current;
    Current := new;
    WITH Current^ DO
        Input := SelectedInput;
        Output := SelectedOutput;
        Control := SelectedControl;
        Error := SelectedError
    END;
    IF Starting THEN
        Starting := FALSE;
        AddAllDevices;
        stream := StreamByNumber (0);
        WITH stream^ DO
            Status := StreamStatus{Protected};
            Proc := NotOpen
        END;
        Null := stream;
        SelectedInput := stream;
        SelectedOutput := stream;
        SelectedControl := stream;
        SelectedError := stream
    END;
    IOSupport.PushEnvironment;
    RETURN 0
END PushEnvironment;

(* A program has ended. Its streams are closed, and its devices are removed. Acorn: 0DD39 *)
PROCEDURE PopEnvironment;
VAR
    old : EnvironmentPtr;
    device : DevicePtr;
    next : DevicePtr;
    result : INTEGER;
    unused : CARDINAL;
    unused3 : CARDINAL;
BEGIN
    IF Current^.Outer = NIL THEN
        Panic ("IO.PopEnvironment fails - no saved environment")
    END;
    IOSupport.PopEnvironment;
    ReleaseAllStreams;
    device := Devices;
    WHILE device # NIL DO
        next := device^.Next;
        IF device^.Environment = Current THEN
            result := RemoveTheDevice (device^.Name, FALSE)
        END;
        device := next
    END;
    old := Current;
    Current := Current^.Outer;
    WITH old^ DO
        SelectedInput := Input;
        SelectedOutput := Output;
        SelectedControl := Control;
        SelectedError := Error
    END
END PopEnvironment;

(* Panos is about to end. Acorn: 0DD92 *)
PROCEDURE RemoveAllDevices;
VAR
    result : INTEGER;
BEGIN
    WHILE Devices # NIL DO
        result := RemoveTheDevice (Devices^.Name, TRUE)
    END
END RemoveAllDevices;

(* Returns one of the streams of the program that is running, or NIL. Acorn: 0DDAF *)
PROCEDURE StreamByNumber (number : CARDINAL) : StreamBlockPtr;
VAR
    section : SectionPtr;
    sections : CARDINAL;
    index : CARDINAL;
BEGIN
    sections := number DIV 8;
    index := number MOD 8;
    section := Current^.Sections;
    WHILE (sections # 0) AND (section # NIL) DO
        section := section^.Next;
        DEC (sections)
    END;
    IF section = NIL THEN
        RETURN NIL
    END;
    RETURN ADR (section^.Streams [index])
END StreamByNumber;

(* Finds a stream that isn't in use.

   FIXED (#44): if there is no room for another, this returns NIL, which FindStream looks for. It
   returned the null stream, which was then opened itself. Acorn: 0DDF5 *)
PROCEDURE NewStream () : StreamBlockPtr;
VAR
    i : CARDINAL;
    stream : StreamBlockPtr;
    section : SectionPtr;
    found : BOOLEAN;
BEGIN
    stream := NIL;
    section := Current^.Sections;
    found := FALSE;
    WHILE (section # NIL) AND NOT found DO
        WITH section^ DO
            i := 0;
            WHILE (i < 8) AND NOT found DO
                IF Free IN Streams [i].Status THEN
                    stream := ADR (Streams [i]);
                    WITH stream^ DO
                        Status := StreamStatus{Free};
                        Validity := 6D6A7321H;
                        Proc := NotOpen;
                        Param := WORD (0)
                    END;
                    found := TRUE
                END;
                INC (i)
            END
        END;
        IF (section^.Next = NIL) AND NOT found THEN
            section^.Next := NewSection ()
        END;
        section := section^.Next
    END;
    RETURN stream
END NewStream;

(* Closes a stream, unless it is protected. Acorn: 0DE76 *)
PROCEDURE ReleaseStream (stream : StreamBlockPtr) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := 0;
    WITH stream^ DO
        IF NOT (Protected IN Status) THEN
            result := Proc (stream, IOClose, 0);
            Validity := 1237A6D6H;
            Status := StreamStatus{Free};
            Proc := NotOpen;
            IF ObjectName.Length # 0 THEN
                Dispose (ObjectName.Data);
                ObjectName.Length := 0
            END;
            PromptStream := INTEGER (Null)
        END
    END;
    RETURN result
END ReleaseStream;

(* Closes every stream of the current environment. Errors are ignored. Acorn: 0DEB6 *)
PROCEDURE ReleaseAllStreams;
VAR
    stream : StreamBlockPtr;
    number : CARDINAL;
BEGIN
    number := 0;
    LOOP
        stream := StreamByNumber (number);
        IF stream = NIL THEN
            EXIT
        END;
        IF ReleaseStream (stream) < 0 THEN
        END;
        INC (number)
    END
END ReleaseAllStreams;

(* Finds a device, and the one before it in the list. Acorn: 0DED8 *)
PROCEDURE FindDevice (name : ARRAY OF CHAR; VAR before, found : DevicePtr) : BOOLEAN;
BEGIN
    found := Devices;
    before := NIL;
    WHILE (found # NIL) AND NOT EqualIgnoringCase (found^.Name, name) DO
        before := found;
        found := found^.Next
    END;
    RETURN found # NIL
END FindDevice;

(* Acorn: 0DF20 *)
PROCEDURE AddDevice(DName  : ARRAY OF CHAR;
                    DeviceProc : DevProc): INTEGER;
VAR
    device : DevicePtr;
    before : DevicePtr;
    result : INTEGER;
BEGIN
    IF LengthC (DName) > 10 THEN
        RETURN IOErrorAbout (BadDeviceName, DName)
    END;
    IF FindDevice (DName, before, device) AND (device^.Environment = Current) THEN
        RETURN IOErrorAbout (DuplicateDevice, DName)
    END;
    ALLOCATE (device, 28);
    IF device = NIL THEN
        RETURN IOError (NoWorkspace)
    END;
    WITH device^ DO
        Driver := DeviceProc;
        CopyCC (DName, Name);
        Environment := Current;
        Next := NIL
    END;
    result := DeviceProc (DevAdd, DName, "", NIL);
    IF result < 0 THEN
        DEALLOCATE (device, 28);
        RETURN result
    END;
    device^.Next := Devices;
    Devices := device;
    RETURN 0
END AddDevice;

(* What a stream does whose device has been removed. Its name isn't known if there was no room for
   that. Acorn: 0DFD1 *)
PROCEDURE DeviceGone (stream : StreamBlockPtr; operation : StreamOperation; argument : WORD) :
    INTEGER;
BEGIN
    IF stream^.ObjectName.Length = 0 THEN
        RETURN ErrorCode (IOFacility, 19, "")
    END;
    RETURN ErrorCode (IOFacility, 19, stream^.ObjectName.Data^)
END DeviceGone;

(* Removes a device of the current environment. The driver is told, but can't refuse. "name" can be
   the one in the device itself. Acorn: 0DFEA *)
PROCEDURE RemoveTheDevice (name : ARRAY OF CHAR; closeStreams : BOOLEAN) : INTEGER;
VAR
    device : DevicePtr;
    before : DevicePtr;
    stream : StreamBlockPtr;
    number : CARDINAL;
    result : INTEGER;
    ignored : INTEGER;
BEGIN
    IF FindDevice (name, before, device) AND (device^.Environment = Current) THEN
        IF closeStreams THEN
            number := 0;
            REPEAT
                stream := StreamByNumber (number);
                INC (number);
                IF stream^.DeviceID = device THEN
                    result := CloseStream (CARDINAL (stream));
                    stream^.Proc := DeviceGone
                END
            UNTIL stream = NIL
        END;
        IF before = NIL THEN
            Devices := device^.Next
        ELSE
            before^.Next := device^.Next
        END;
        ignored := device^.Driver (DevRemove, name, "", NIL);
        DEALLOCATE (device, 28);
        RETURN 0
    ELSE
        RETURN ErrorCode (IOFacility, 3, name)
    END
END RemoveTheDevice;

(* Acorn: 0E078 *)
PROCEDURE RemoveDevice(DName  : ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN RemoveTheDevice (DName, TRUE)
END RemoveDevice;

(* Opens a stream, or finds one of those that have a name of their own.

   FIXED (#75): if the heap has no room for the stream's name, it is opened without. The name was
   written at the start of memory. Acorn: 0E089 *)
PROCEDURE FindStream (name : ARRAY OF CHAR; mode : OpenType) : INTEGER;
VAR
    stream : StreamBlockPtr;
    ignored : INTEGER;
    device : DevicePtr;
    result : INTEGER;
    type : ARRAY [0..28] OF CHAR;
    path : ARRAY [0..133] OF CHAR;
    whole : ARRAY [0..163] OF CHAR;
    request : DevInterfaceR;
    isStream : BOOLEAN;
BEGIN
    result := SplitName (name, device, type, path, TRUE, isStream, TRUE, TRUE);
    IF result >= 0 THEN
        IF isStream THEN
            stream := StreamBlockPtr (result);
            IF (stream^.OpenMode # mode) AND (stream^.OpenMode # OpenUpdate) THEN
                result := OperationError
            END
        ELSE
            stream := NewStream ();
            IF stream = NIL THEN
                result := IOError (NotEnoughStreams)
            ELSE
                stream^.DeviceID := device;
                ConcatCC (type, Colon, whole);
                ConcatCC (whole, path, whole);
                WITH stream^ DO
                    ObjectName.Data := CopyCS (whole);
                    IF ObjectName.Data = NIL THEN
                        ObjectName.Length := 0
                    ELSE
                        ObjectName.Length := LengthC (whole)
                    END
                END;
                WITH request DO
                    Mode := mode;
                    StreamRef := stream
                END;
                result := stream^.DeviceID^.Driver (DevOpen, type, path, ADR (request));
                IF result < 0 THEN
                    ignored := ReleaseStream (stream)
                END
            END
        END
    END;
    IF result >= 0 THEN
        result := INTEGER (stream)
    END;
    RETURN result
END FindStream;

(* Acorn: 0E188 *)
PROCEDURE FindInput(Destination: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN FindStream (Destination, OpenIn)
END FindInput;

(* Acorn: 0E199 *)
PROCEDURE FindOutput(Destination: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN FindStream (Destination, OpenOut)
END FindOutput;

(* Acorn: 0E1AA *)
PROCEDURE FindUpdate(Destination: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN FindStream (Destination, OpenUpdate)
END FindUpdate;

(* Closes a stream. One that belongs to another environment stays open, but that isn't an error.
   FIXED (#45): if it was the control or error stream, there is none now. It was still remembered,
   and the next stream that was opened could take its place. Acorn: 0E1BB *)
PROCEDURE CloseStream(StreamNumber: CARDINAL): INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    ELSE
        IF IsInEnvironment (stream) THEN
            IF stream = SelectedInput THEN
                SelectedInput := Null
            END;
            IF stream = SelectedOutput THEN
                SelectedOutput := Null
            END;
            IF stream = SelectedControl THEN
                SelectedControl := Null
            END;
            IF stream = SelectedError THEN
                SelectedError := Null
            END;
            RETURN ReleaseStream (stream)
        END;
        RETURN 0
    END
END CloseStream;

(* FIXED (#46): when a stream is refused, the one before stays selected. It was lost. But a program
   can give back the error that InputStream and the others return when there is none. Then there is
   none again, though that is still an error. Acorn: 0E1F6 *)
PROCEDURE Select (mode : OpenType; StreamNumber : CARDINAL; VAR selected : StreamBlockPtr) :
    INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    IF INTEGER (StreamNumber) = IOError (NoStreamSelected) THEN
        selected := Null;
        RETURN StreamError
    END;
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    IF (stream^.OpenMode # mode) AND (stream^.OpenMode # OpenUpdate) AND (mode # OpenNull) THEN
        RETURN OperationError
    END;
    selected := stream;
    RETURN 0
END Select;

(* Acorn: 0E233 *)
PROCEDURE SelectInput(StreamNumber: CARDINAL): INTEGER;
BEGIN
    RETURN Select (OpenIn, StreamNumber, SelectedInput)
END SelectInput;

(* Acorn: 0E244 *)
PROCEDURE SelectOutput(StreamNumber: CARDINAL): INTEGER;
BEGIN
    RETURN Select (OpenOut, StreamNumber, SelectedOutput)
END SelectOutput;

(* Selects a stream for both. Acorn: 0E255 *)
PROCEDURE SelectUpdate(StreamNumber: CARDINAL): INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := Select (OpenUpdate, StreamNumber, SelectedInput);
    IF (result >= 0) OR (INTEGER (StreamNumber) = IOError (NoStreamSelected)) THEN
        SelectedOutput := SelectedInput
    END;
    RETURN result
END SelectUpdate;

(* Acorn: 0E26C *)
PROCEDURE SetControlStream(StreamNumber: CARDINAL): INTEGER;
BEGIN
    RETURN Select (OpenNull, StreamNumber, SelectedControl)
END SetControlStream;

(* Acorn: 0E27D *)
PROCEDURE SetErrorStream(StreamNumber: CARDINAL): INTEGER;
BEGIN
    RETURN Select (OpenNull, StreamNumber, SelectedError)
END SetErrorStream;

(* Returns a stream, or an error if it is the null one. Acorn: 0E28E *)
PROCEDURE UnlessNull (stream : StreamBlockPtr) : INTEGER;
BEGIN
    IF stream = Null THEN
        RETURN IOError (NoStreamSelected)
    END;
    RETURN INTEGER (stream)
END UnlessNull;

(* Acorn: 0E2A4 *)
PROCEDURE InputStream(): INTEGER;
BEGIN
    RETURN UnlessNull (SelectedInput)
END InputStream;

(* Acorn: 0E2B0 *)
PROCEDURE OutputStream(): INTEGER;
BEGIN
    RETURN UnlessNull (SelectedOutput)
END OutputStream;

(* Acorn: 0E2BC *)
PROCEDURE ControlStream(): INTEGER;
BEGIN
    RETURN UnlessNull (SelectedControl)
END ControlStream;

(* Acorn: 0E2C8 *)
PROCEDURE ErrorStream(): INTEGER;
BEGIN
    RETURN UnlessNull (SelectedError)
END ErrorStream;

(* Acorn: 0E2D4 *)
PROCEDURE WriteByte(TheByte: CARDINAL): INTEGER;
BEGIN
    RETURN SelectedOutput^.Proc (SelectedOutput, IOWrite, TheByte)
END WriteByte;

(* Acorn: 0E2E7 *)
PROCEDURE ReadByte(): INTEGER;
BEGIN
    RETURN SelectedInput^.Proc (SelectedInput, IORead, 0)
END ReadByte;

(* Returns the next byte, and leaves it to be read again. Acorn: 0E2F9 *)
PROCEDURE CurrentByte(): INTEGER;
BEGIN
    RETURN SelectedInput^.Proc (SelectedInput, IOCurrentByte, 0)
END CurrentByte;

(* Returns how many bytes a stream has read or written. FIXED (#36): it is none if the stream can't
   do that at all, or none is selected. The number that was asked for was left, as if all had been
   done. *)
PROCEDURE BytesDone (stream : StreamBlockPtr; result : INTEGER) : CARDINAL;
BEGIN
    IF (result = OperationError) OR (result = StreamError) THEN
        RETURN 0
    END;
    RETURN CARDINAL (stream^.Param)
END BytesDone;

(* Acorn: 0E30B *)
PROCEDURE BlockRead(VAR BytesInserted: CARDINAL;
                     BlockLength: CARDINAL; BufferAddress: ADDRESS): INTEGER;
VAR
    result : INTEGER;
BEGIN
    WITH SelectedInput^ DO
        Param := WORD (BlockLength);
        result := Proc (SelectedInput, IOBlockRead, BufferAddress);
        BytesInserted := BytesDone (SelectedInput, result)
    END;
    RETURN result
END BlockRead;

(* Acorn: 0E32B *)
PROCEDURE BlockWrite(VAR BytesWritten: CARDINAL;
                     BlockLength: CARDINAL; BufferAddress: ADDRESS): INTEGER;
VAR
    result : INTEGER;
BEGIN
    WITH SelectedOutput^ DO
        Param := WORD (BlockLength);
        result := Proc (SelectedOutput, IOBlockWrite, BufferAddress);
        BytesWritten := BytesDone (SelectedOutput, result)
    END;
    RETURN result
END BlockWrite;

(* Acorn: 0E34B *)
PROCEDURE SWriteByte(StreamNumber: CARDINAL; TheByte: CARDINAL): INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    RETURN stream^.Proc (stream, IOWrite, TheByte)
END SWriteByte;

(* Acorn: 0E36D *)
PROCEDURE SReadByte(StreamNumber: CARDINAL): INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    RETURN stream^.Proc (stream, IORead, 0)
END SReadByte;

(* Acorn: 0E38E *)
PROCEDURE SCurrentByte(StreamNumber: CARDINAL): INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    RETURN stream^.Proc (stream, IOCurrentByte, 0)
END SCurrentByte;

(* Acorn: 0E3AF *)
PROCEDURE SBlockRead(VAR BytesInserted: CARDINAL;
                     StreamNumber: CARDINAL; BlockLength: CARDINAL;
                     BufferAddress: ADDRESS): INTEGER;
VAR
    stream : StreamBlockPtr;
    result : INTEGER;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    ELSE
        stream^.Param := WORD (BlockLength);
        result := stream^.Proc (stream, IOBlockRead, BufferAddress);
        BytesInserted := BytesDone (stream, result);
        RETURN result
    END
END SBlockRead;

(* Acorn: 0E3DD *)
PROCEDURE SBlockWrite(VAR BytesWritten: CARDINAL;
                      StreamNumber: CARDINAL; BlockLength: CARDINAL;
                      BufferAddress: ADDRESS): INTEGER;
VAR
    stream : StreamBlockPtr;
    result : INTEGER;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    ELSE
        stream^.Param := WORD (BlockLength);
        result := stream^.Proc (stream, IOBlockWrite, BufferAddress);
        BytesWritten := BytesDone (stream, result);
        RETURN result
    END
END SBlockWrite;

(* Acorn: 0E40B *)
PROCEDURE GetFileOffset(VAR Offset: CARDINAL; StreamNumber: CARDINAL)
                        : INTEGER;
VAR
    stream : StreamBlockPtr;
    result : INTEGER;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    result := stream^.Proc (stream, IOReadPtr, 0);
    Offset := CARDINAL (stream^.Param);
    RETURN result
END GetFileOffset;

(* Acorn: 0E435 *)
PROCEDURE SetFileOffset(StreamNumber: CARDINAL; Offset: CARDINAL): INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    RETURN stream^.Proc (stream, IOWritePtr, Offset)
END SetFileOffset;

(* Finds how many bytes can be read without waiting. Acorn: 0E459 *)
PROCEDURE BytesOutstanding(VAR Available: CARDINAL;
                           StreamNumber: CARDINAL): INTEGER;
VAR
    stream : StreamBlockPtr;
    result : INTEGER;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    result := stream^.Proc (stream, IOBytesOutstanding, 0);
    Available := CARDINAL (stream^.Param);
    RETURN result
END BytesOutstanding;

(* Acorn: 0E483 *)
PROCEDURE FlushOutput(): INTEGER;
BEGIN
    RETURN SelectedOutput^.Proc (SelectedOutput, IOFlushOut, 0)
END FlushOutput;

(* Returns 1 at the end of the file, and 0 if there is more. It may have to read a byte to know,
   so at a keyboard it waits. Acorn: 0E495 *)
PROCEDURE EndOfFile(StreamNumber: CARDINAL): INTEGER;
VAR
    result : INTEGER;
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    ELSE
        IF FileEnd IN stream^.Status THEN
            RETURN 1
        END;
        result := SCurrentByte (StreamNumber);
        IF result < 0 THEN
            IF result = EndError THEN
                RETURN 1
            END;
            RETURN result
        END;
        RETURN 0
    END
END EndOfFile;

(* Acorn: 0E4D2 *)
PROCEDURE SFlushOutput(StreamNumber: CARDINAL): INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    RETURN stream^.Proc (stream, IOFlushOut, 0)
END SFlushOutput;

(* Tells about a device, or about the stream if it is a special name.

   FIXED (#47): for a special name, the stream's device tells the rest. Only the first three words
   were set. What a device doesn't know is 0, and not what was on the stack. Acorn: 0E4F3 *)
PROCEDURE FullDeviceType (VAR Capabilities : IOCapabilities; Name : ARRAY OF CHAR) : INTEGER;
VAR
    result : INTEGER;
    isStream : BOOLEAN;
    device : DevicePtr;
    path : ARRAY [0..133] OF CHAR;
    type : ARRAY [0..28] OF CHAR;
    request : DevInterfaceR;
    stream : StreamBlockPtr;
BEGIN
    WITH request.Capabilities DO
        LeafNameLength := 0;
        Reserved1 := 0;
        Reserved2 := 0;
        Reserved3 := 0;
        Reserved4 := 0;
        Reserved5 := 0;
        Reserved6 := 0
    END;
    result := SplitName (Name, device, type, path, TRUE, isStream, TRUE, TRUE);
    IF result >= 0 THEN
        IF isStream THEN
            stream := StreamBlockPtr (result);
            device := stream^.DeviceID;
            CopyCC (device^.Name, type);
            path [0] := 0C
        END;
        result := device^.Driver (DevCapabilities, type, path, ADR (request));
        IF result >= 0 THEN
            Capabilities := request.Capabilities;
            IF isStream THEN
                result := StreamType (Capabilities, CARDINAL (stream))
            END
        END
    END;
    RETURN result
END FullDeviceType;

(* Sets only the first three words. Acorn: 0E57B *)
PROCEDURE DeviceType(VAR Capabilities: IOCapabilities;
                        Name: ARRAY OF CHAR): INTEGER;
VAR
    capabilities : IOCapabilities;
    result : INTEGER;
BEGIN
    result := FullDeviceType (capabilities, Name);
    IF result < 0 THEN
        RETURN result
    ELSE
        Capabilities.Operations := capabilities.Operations;
        Capabilities.DeviceWidth := capabilities.DeviceWidth;
        Capabilities.DeviceHeight := capabilities.DeviceHeight;
        RETURN result
    END
END DeviceType;

(* The stream's procedure sets as much as it knows. Acorn: 0E5B3 *)
PROCEDURE FullStreamType (VAR Capabilities : IOCapabilities; StreamNumber : CARDINAL) :
                          INTEGER;
VAR
    stream : StreamBlockPtr;
BEGIN
    stream := StreamBlockPtr (StreamNumber);
    IF stream^.Validity # 6D6A7321H THEN
        RETURN StreamError
    END;
    RETURN stream^.Proc (stream, IOStreamData, ADR (Capabilities))
END FullStreamType;

(* Sets only the first three words. Acorn: 0E5D5 *)
PROCEDURE StreamType (VAR Capabilities : IOCapabilities; StreamNumber : CARDINAL) : INTEGER;
VAR
    result : INTEGER;
    capabilities : IOCapabilities;
BEGIN
    result := FullStreamType (capabilities, StreamNumber);
    IF result < 0 THEN
        RETURN result
    ELSE
        Capabilities.Operations := capabilities.Operations;
        Capabilities.DeviceWidth := capabilities.DeviceWidth;
        Capabilities.DeviceHeight := capabilities.DeviceHeight;
        RETURN result
    END
END StreamType;

(* Acorn: 0E60A *)
PROCEDURE SetTabs(TabString: ARRAY OF CHAR): INTEGER;
BEGIN
    RETURN SetTabStops (TabString)
END SetTabs;

(* Acorn: 0E619 *)
PROCEDURE GetTabs(VAR TabString: ARRAY OF CHAR;
                  VAR TabStringLength: CARDINAL): INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := GetTabStops (TabString);
    TabStringLength := LengthC (TabString);
    RETURN result
END GetTabs;

BEGIN

END IO.
