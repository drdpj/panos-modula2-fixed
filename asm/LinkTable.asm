; LinkTable - the names that programs can use to find Panos's procedures, and how their calls get there.
;
; This is module 52 of Panos 1.40. In 0.12 it was much the same, but a program called Panos's procedures
; directly. In 1.40 it gets the address of something else, so that Panos knows about each call:
;
; - A call has a number, N. What a program gets for it looks like the descriptor of a procedure, in a
;   module at FakeModules + N MOD 16 with an offset of FakeCode + N DIV 16.
; - There are only zeros at FakeModules. So whichever module this is, its code, its links and its data
;   are at 0. The program goes to the address FakeCode + N DIV 16.
; - The bytes at FakeCode are all 22 hex, so from any of them the 32016 sees the instruction CXP #x22. That
;   calls what entry #x22 of the table of links says. The table is at 0, so the entry is at #x88. It has the
;   descriptor of TrapHandler.Intercept.
; - Intercept works out N from the PC and MOD that were kept for the return. Procs has the real
;   descriptor for each number, and Words the size of its parameters.
;
; Area 1, Procs, at Acorn: 17C58
; Area 6, CodeCells, at Acorn: 180C8
; Area 7, DataCells, at Acorn: 18B28
; Area 8, ModCells, at Acorn: 18CA8
; Area 3, Words, at Acorn: 18F74
; Area 4, StartNames, at Acorn: 19090
; Area 5, Names, at Acorn: 173BE
; Area 9, Data, at Acorn: 1CD20

        MODULE  LinkTable

        EXPORTC _LinkTable
        EXPORTC Table
        EXPORTC ImageEnd
        EXPORTC ProcTable
        IMPORTC TrapHandler_Intercept = 'TrapHandler'.'Intercept'
        IMPORT  Image_End = 'EndOfPanos'       ; in SYSTEM

NIL             EQU     #x80000000

; Where things are at the bottom of memory
InterceptLink   EQU     #x88
PCBounds        EQU     #x300           ; for CHECKD: the highest and the lowest PC of a call
MODBounds       EQU     #x308           ; the same for its MOD
LastCall        EQU     #x310           ; the highest number of a call
FakeModules     EQU     #x314
FakeCode        EQU     #x333
MODsPerPC       EQU     16
CodeBytes       EQU     20
CXP_Code        EQU     #x22            ; the first byte of the instruction, and here the second too

; The assembler puts all but the first two kinds in its file the other way round, and the linker keeps that
; order.
        AREADEF Code, [CODE, READ], DOUBLE
        AREADEF Data, [DATA], DOUBLE
        AREADEF Procs, [DATA, READ], DOUBLE
        AREADEF ModCells, [DATA, READ], DOUBLE
        AREADEF DataCells, [DATA, READ], DOUBLE
        AREADEF CodeCells, [DATA, READ], DOUBLE
        AREADEF Names, [DATA, READ, PIC], BYTE
        AREADEF StartNames, [DATA, READ], BYTE
        AREADEF Words, [DATA, READ], BYTE

        EXPORT  LinkTable_Procs
        EXPORT  LinkTable_Words

        AREA    Data
        DCD     0                       ; nothing uses this
NoData                                  ; what the names data and debug lead to
        DCD     0

        AREA    Procs
LinkTable_Procs

        AREA    Words
LinkTable_Words

        AREA    StartNames
NameOfDebug
        DCS     "debug"
NameOfData
        DCS     "data"

ModChain        SET     NIL             ; the last cell of each list
CodeChain       SET     NIL
DataChain       SET     NIL
FakeMOD         SET     FakeModules     ; the descriptor for the next call
FakePC          SET     FakeCode

;------------------------------------------------------------------------------
; The first word of a cell in a list: where the one before it is.
        MACRO
        Next    %Chain
        ADDRESS %Chain.
%Chain. SET     $-4
        MEND

; A name in the lists. With these quotes, its length comes first.
        MACRO
        Name    %String, %Label
        AREA    Names
%Label.
        DCS     "%String."
        MEND

; Gives a call the next number.
        MACRO
        NextNumber
FakeMOD SET     FakeMOD+1
  IF FakeMOD = FakeModules+MODsPerPC
FakeMOD SET     FakeModules
FakePC  SET     FakePC+1
  FI
        MEND

; Puts what a program gets for the call with this number in a cell, and where it goes in Procs.
        MACRO
        Entry   %Module, %Proc, %Words
        AREA    CodeCells
        DCW     FakeMOD, FakePC
        AREA    Procs
        CDESC   %Module._%Proc.
        AREA    Words
        DCB     %Words.
        NextNumber
        MEND

; The names after this are those of one module.
        MACRO
        StartModule %Module
CodeChain SET   NIL
DataChain SET   NIL
        AREA    DataCells
        Next    DataChain
        ADDRESS NameOfData
        ADDRESS NoData
        Next    DataChain
        ADDRESS NameOfDebug
        ADDRESS NoData
        MEND

; Two calls of a procedure: one that returns its errors, and one that signals them. Words is the size of the
; parameters. Its place in Panos is Proc of Module, or the one with this name.
        MACRO
        TwoCalls %Name, %Words, %Module, %XWords, %XModule
        IMPORTC %Module._%Name. = '%Module.'.'%Name.'
        IMPORTC %XModule._X%Name. = '%XModule.'.'X%Name.'
        Name    %Name., N_%Module._%Name.
        AREA    CodeCells
        Next    CodeChain
        ADDRESS N_%Module._%Name.
        Entry   %Module., %Name., %Words.
        Entry   %XModule., X%Name., %XWords.
        MEND

; A procedure that has no errors, so its two calls are the same.
        MACRO
        OneCall %Name, %Words, %Module
        IMPORTC %Module._%Name. = '%Module.'.'%Name.'
        Name    %Name., N_%Module._%Name.
        AREA    CodeCells
        Next    CodeChain
        ADDRESS N_%Module._%Name.
        DCW     FakeMOD, FakePC
        Entry   %Module., %Name., %Words.
        MEND

; The end of a module's names. The last is that of its start, which does nothing.
        MACRO
        EndModule %Module
        AREA    StartNames
S_%Module.
        DCS     "_%Module."
        AREA    CodeCells
        Next    CodeChain
        ADDRESS S_%Module.
        CDESC   Nothing
        CDESC   Nothing
        Name    %Module., M_%Module.
        AREA    ModCells
        Next    ModChain
        ADDRESS M_%Module.
        ADDRESS DataChain
        ADDRESS CodeChain
        MEND

;------------------------------------------------------------------------------
; The calls, in the order of their numbers, with the sizes of their parameters.
        StartModule Error
        TwoCalls    GetErrorMessage, 10, Error, 9, Error
        OneCall     SetErrorInformation, 3, Error
        TwoCalls    GetErrorInformation, 4, Error, 3, Error
        OneCall     ClearErrorInformationCache, 0, Error
        EndModule   Error

        StartModule DecodeArg
        TwoCalls    ArgumentInit, 8, DecodeArg, 7, XDecodeArg
        TwoCalls    DecodeInit, 5, DecodeArg, 4, XDecodeArg
        TwoCalls    GetStringArg, 7, DecodeArg, 6, XDecodeArg
        TwoCalls    GetFileArg, 8, DecodeArg, 7, XDecodeArg
        TwoCalls    GetStateArg, 4, DecodeArg, 3, XDecodeArg
        TwoCalls    GetBooleanArg, 5, DecodeArg, 4, XDecodeArg
        TwoCalls    GetIntegerArg, 5, DecodeArg, 4, XDecodeArg
        TwoCalls    GetCardinalArg, 5, DecodeArg, 4, XDecodeArg
        TwoCalls    GetNumberOfValues, 4, DecodeArg, 3, XDecodeArg
        TwoCalls    GetPresence, 4, DecodeArg, 3, XDecodeArg
        TwoCalls    Substitute, 6, DecodeArg, 5, XDecodeArg
        TwoCalls    DecodeEnd, 1, DecodeArg, 1, XDecodeArg
        EndModule   DecodeArg

        StartModule Dump
        TwoCalls    Dump, 4, Dump, 4, Dump
        EndModule   Dump

        StartModule Convert
        TwoCalls    StringToInteger, 3, Convert, 2, Convert
        TwoCalls    StringToCardinal, 3, Convert, 2, Convert
        TwoCalls    IntegerToString, 5, Convert, 4, Convert
        TwoCalls    CardinalToString, 5, Convert, 4, Convert
        TwoCalls    BooleanToString, 4, Convert, 3, Convert
        TwoCalls    StringToBoolean, 3, Convert, 2, Convert
        EndModule   Convert

        StartModule Store
        TwoCalls    Allocate, 2, Store, 1, XStore
        TwoCalls    AllocateWithTag, 3, Store, 2, XStore
        TwoCalls    SetStoreTag, 1, Store, 1, XStore
        TwoCalls    Deallocate, 1, Store, 1, XStore
        TwoCalls    DeallocateGroup, 1, Store, 1, XStore
        TwoCalls    GetNewTag, 0, Store, 0, XStore
        TwoCalls    ReturnTag, 1, Store, 1, XStore
        TwoCalls    DeallocateTop, 2, Store, 2, XStore
        TwoCalls    DeallocateBottom, 2, Store, 2, XStore
        TwoCalls    SetHeapEnd, 1, Store, 1, XStore
        TwoCalls    ResetHeapEnd, 0, Store, 0, XStore
        TwoCalls    GetStoreInformation, 1, Store, 1, XStore
        EndModule   Store

        StartModule IO
        TwoCalls    FindInput, 2, IO, 2, XIO
        TwoCalls    FindOutput, 2, IO, 2, XIO
        TwoCalls    FindUpdate, 2, IO, 2, XIO
        TwoCalls    CloseStream, 1, IO, 1, XIO
        TwoCalls    SelectInput, 1, IO, 1, XIO
        TwoCalls    SelectOutput, 1, IO, 1, XIO
        TwoCalls    SelectUpdate, 1, IO, 1, XIO
        TwoCalls    SetErrorStream, 1, IO, 1, XIO
        TwoCalls    SetControlStream, 1, IO, 1, XIO
        TwoCalls    InputStream, 0, IO, 0, XIO
        TwoCalls    OutputStream, 0, IO, 0, XIO
        TwoCalls    ErrorStream, 0, IO, 0, XIO
        TwoCalls    ControlStream, 0, IO, 0, XIO
        TwoCalls    WriteByte, 1, IO, 1, XIO
        TwoCalls    ReadByte, 0, IO, 0, XIO
        TwoCalls    CurrentByte, 0, IO, 0, XIO
        TwoCalls    BlockRead, 3, IO, 2, XIO
        TwoCalls    BlockWrite, 3, IO, 2, XIO
        TwoCalls    SWriteByte, 2, IO, 2, XIO
        TwoCalls    SReadByte, 1, IO, 1, XIO
        TwoCalls    SCurrentByte, 1, IO, 1, XIO
        TwoCalls    SBlockRead, 4, IO, 3, XIO
        TwoCalls    SBlockWrite, 4, IO, 3, XIO
        TwoCalls    GetFileOffset, 2, IO, 1, XIO
        TwoCalls    SetFileOffset, 2, IO, 2, XIO
        TwoCalls    BytesOutstanding, 2, IO, 1, XIO
        TwoCalls    EndOfFile, 1, IO, 1, XIO
        TwoCalls    FlushOutput, 0, IO, 0, XIO
        TwoCalls    SFlushOutput, 1, IO, 1, XIO
        TwoCalls    DeviceType, 3, IO, 3, XIO
        TwoCalls    FullDeviceType, 3, IO, 3, XIO
        TwoCalls    StreamType, 2, IO, 2, XIO
        TwoCalls    FullStreamType, 2, IO, 2, XIO
        TwoCalls    SetTabs, 2, IO, 2, XIO
        TwoCalls    GetTabs, 3, IO, 2, XIO
        TwoCalls    AddDevice, 3, IO, 3, XIO
        TwoCalls    RemoveDevice, 2, IO, 2, XIO
        EndModule   IO

        StartModule File
        TwoCalls    GetDateStamp, 3, File, 3, XFile
        TwoCalls    SetDateStamp, 3, File, 3, XFile
        TwoCalls    Touch, 2, File, 2, XFile
        TwoCalls    RenameFile, 4, File, 4, XFile
        TwoCalls    DeleteFile, 2, File, 2, XFile
        TwoCalls    PhysicalFileName, 8, File, 7, XFile
        TwoCalls    SetWorkingDirectory, 2, File, 2, XFile
        TwoCalls    GetWorkingDirectory, 3, File, 2, XFile
        TwoCalls    LoadFile, 4, File, 4, XFile
        TwoCalls    SaveFile, 4, File, 4, XFile
        TwoCalls    PhysicalDirRead, 4, File, 4, XFile
        TwoCalls    PhysicalDirReadWithInfo, 4, File, 4, XFile
        TwoCalls    StoreFileAddress, 4, File, 3, XFile
; FIXED (#82): the second number was 6, so the last parameter was never passed on, and stayed on the stack.
        TwoCalls    InitDirRead, 7, File, 7, XFile
        TwoCalls    GetDirEntry, 6, File, 5, XFile
        TwoCalls    EndDirRead, 1, File, 1, XFile
        OneCall     IsWild, 2, File
        TwoCalls    FileReplace, 9, File, 8, XFile
        TwoCalls    Expand, 5, File, 5, XFile
        TwoCalls    ExpandWithInfo, 5, File, 5, XFile
        TwoCalls    GetFileInformation, 4, File, 4, XFile
        TwoCalls    SetFileInformation, 4, File, 4, XFile
        TwoCalls    CreateFile, 3, File, 3, XFile
        TwoCalls    CreateDirectory, 2, File, 2, XFile
        TwoCalls    Logon, 4, File, 4, XFile
        TwoCalls    Logoff, 4, File, 4, XFile
        EndModule   File

        StartModule Loader
        TwoCalls    DeclareProc, 6, Loader, 6, Loader
        TwoCalls    DeclareData, 5, Loader, 5, Loader
        EndModule   Loader

        StartModule Random
        OneCall     Random, 0, Random
        OneCall     SetRandomSeed, 1, Random
        EndModule   Random

        StartModule TimeAndDate
        TwoCalls    BinaryTime, 1, TimeAndDate, 1, TimeAndDate
        TwoCalls    SetBinaryTime, 1, TimeAndDate, 1, TimeAndDate
        TwoCalls    BinaryTimeOfStandardTime, 3, TimeAndDate, 3, TimeAndDate
        TwoCalls    BinaryTimeOfTextualTime, 3, TimeAndDate, 3, TimeAndDate
        TwoCalls    StandardTimeOfBinaryTime, 4, TimeAndDate, 3, TimeAndDate
        TwoCalls    TextualTimeOfBinaryTime, 4, TimeAndDate, 3, TimeAndDate
        TwoCalls    Time, 3, TimeAndDate, 2, TimeAndDate
        TwoCalls    StandardTime, 3, TimeAndDate, 2, TimeAndDate
        TwoCalls    Date, 3, TimeAndDate, 2, TimeAndDate
        TwoCalls    TimeAndDate, 3, TimeAndDate, 2, TimeAndDate
        EndModule   TimeAndDate

        StartModule Handler
        OneCall     Signal, 2, Handler
        OneCall     CallHandler, 4, Handler
        TwoCalls    DeclareConditionHandler, 1, Handler, 1, Handler
        TwoCalls    DeclareEventHandler, 4, Handler, 4, Handler
        TwoCalls    RemoveEventHandler, 3, Handler, 3, Handler
        TwoCalls    EventStatus, 1, Handler, 1, Handler
        TwoCalls    SetEventStatus, 2, Handler, 2, Handler
        TwoCalls    ControlEventVariable, 4, Handler, 4, Handler
        EndModule   Handler

        StartModule GlobalString
        TwoCalls    SetGlobalString, 4, GlobalString, 4, GlobalString
        TwoCalls    GetGlobalString, 5, GlobalString, 4, GlobalString
        TwoCalls    DeleteGlobalString, 2, GlobalString, 2, GlobalString
; FIXED (#83): the second number was 3, so the last parameter was never passed on, and stayed on the stack.
        TwoCalls    GetGlobalStringName, 4, GlobalString, 4, GlobalString
        EndModule   GlobalString

        StartModule Program
        TwoCalls    Call, 6, Program, 6, Program
        TwoCalls    Run, 4, Program, 4, Program
        TwoCalls    Obey, 4, Program, 4, Program
        TwoCalls    Invoke, 4, Program, 4, Program
        TwoCalls    CallRunOrObey, 6, Program, 6, Program
        TwoCalls    CallProcedure, 9, Program, 8, Program
        TwoCalls    RunFile, 7, Program, 6, Program
        TwoCalls    ObeyFile, 7, Program, 6, Program
        TwoCalls    Execute, 7, Program, 6, Program
        TwoCalls    SetKnownCommandsPath, 2, Program, 2, Program
        OneCall     Stop, 1, Program
        OneCall     Name, 2, Program
        OneCall     FileName, 2, Program
        OneCall     Arguments, 2, Program
        OneCall     Verbosity, 0, Program
        OneCall     IdentifyRequired, 2, Program
        OneCall     HelpRequired, 2, Program
        OneCall     SwitchRequired, 4, Program
        OneCall     VerbosityRequired, 1, Program
        EndModule   Program

        StartModule Command
        TwoCalls    InterpretString, 2, Command, 2, Command
        TwoCalls    InterpretCommands, 0, Command, 0, Command
        EndModule   Command

        StartModule Wild
        TwoCalls    Match, 5, Wild, 4, Wild
        TwoCalls    Replace, 9, Wild, 8, Wild
        EndModule   Wild

        StartModule BBC
        TwoCalls    OSByte, 6, BBC, 5, BBC
        TwoCalls    OSWord, 2, BBC, 2, BBC
        TwoCalls    OSFile, 4, BBC, 4, BBC
        EndModule   BBC

        AREA    Code

;------------------------------------------------------------------------------
; The start of each module, for a program that calls it.
; Acorn: 18E20
Nothing
        RXP     0

;------------------------------------------------------------------------------
; The module's start. It puts what calls need at the bottom of memory.
; Acorn: 18E22
_LinkTable
        ENTER   [], 0
        ADDR    @FakeModules, R1
        ADDR    1(R1), R2
        MOVQB   =0, 0(R1)
        ADDR    @FakeCode-FakeModules-1, R0
        MOVSB
        ADDR    @FakeCode, R1
        ADDR    1(R1), R2
        MOVB    =CXP_Code, 0(R1)
        ADDR    @CodeBytes-2, R0
        MOVSB
        ADDR    TrapHandler_Intercept, @InterceptLink
        ADDR    @FakeCode+2, @PCBounds+4
        ADDR    @FakeCode+CodeBytes-1, @PCBounds
        ADDR    @FakeModules, @MODBounds+4
        ADDR    @FakeModules+MODsPerPC-1, @MODBounds
        ADDR    @(FakePC-FakeCode)*MODsPerPC+FakeMOD-FakeModules-1, @LastCall
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; PROCEDURE Table () : ModuleListP;
; Acorn: 18E6E
Table
        ENTER   [], 0
        ADDR    ModChain, R0
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; PROCEDURE ImageEnd () : ADDRESS;
; Nothing in Panos 1.40 calls this or the next one.
; Acorn: 18E7A
ImageEnd
        ENTER   [], 0
        ADDR    Image_End, R0
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; PROCEDURE ProcTable () : ADDRESS;
; Acorn: 18E85
ProcTable
        ENTER   [], 0
        ADDR    LinkTable_Procs, R0
        EXIT    []
        RXP     0

        END
