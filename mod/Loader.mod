IMPLEMENTATION MODULE Loader;

(* Loads relocatable images, "prog-rif", and links them to Panos. A program can call Panos's
   procedures, and use some of its variables, by the names of a module and of something in it. A
   program can also give names to things of its own, for the programs that it runs.
   This is module 19 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, WORD;
FROM Blocks IMPORT CopyBytes, CopyWords, EqualTexts;
FROM Error IMPORT ErrorCode, Facility, SetErrorInformation;
FROM Failures IMPORT InitialisationFails, Panic;
FROM Fields IMPORT Insert;
FROM File IMPORT GetFileInformation, LoadFile, OSFileArray, StoreFileAddress;
FROM Handler IMPORT ConditionHandlerType, Escape, EscapeSeen, SetEventStatus, TypeCode,
    UsersEnvironmentPTR;
FROM LinkTable IMPORT ByteString, ByteStringRef, CodeListP, DataListP, ModuleListP, Table;
FROM Signals IMPORT SystemSignal;
FROM Store IMPORT SystemAllocate, SystemAllocateHere, SystemAllocateModule, SystemDeallocate,
    SystemDeallocateBottom, SystemDeallocateTop;
FROM Strings IMPORT LengthC;
FROM SystemTypes IMPORT String;
FROM TimeAndDate IMPORT TimeStamp;
FROM TrapHandler IMPORT CallConditionProc, RunProgram;
FROM Utils IMPORT AddExtension;

CONST
    ExtraSpace = 0;
    RelocMagic = 22331480H;
    HeaderSize = 32 * 4;
    ModuleEntrySize = 16;
    MaxModules = 4096;
    SpaceAlign = 16; (* Every section begins at a multiple of this *)
    MinImageSize = 156;

TYPE
    RelocKind = (Constant, CodeItem, PureSection, ReadSection, WriteSection, UninitSection,
        SymbolicCode, SymbolicData);
    ImageKind = (ProgramImage, NoEscapeImage, DriverImage, SystemImage);
    CardinalRef = POINTER TO CARDINAL;
    HandlerRef = POINTER TO ConditionHandlerType;
    FileArrayRef = POINTER TO OSFileArray;
    VectorRef = POINTER TO ARRAY [0..16383] OF CARDINAL;
    ModuleTableRef = POINTER TO ARRAY [1..MaxModules] OF ModuleEntry;
    SectionList = ARRAY [PureSection..UninitSection] OF CARDINAL;
    ImageHeaderRef = POINTER TO ImageHeader;
    ImageHeader = RECORD
        Magic : CARDINAL;
        EntryPoint : CARDINAL;
        ModuleTableEntries : CARDINAL;
        LinkTableEntries : CARDINAL;
        CodeItemRelocs : CARDINAL;
        PureSectionRelocs : CARDINAL;
        ReadSectionRelocs : CARDINAL;
        WriteSectionRelocs : CARDINAL;
        UninitSectionRelocs : CARDINAL;
        SymbolicCodeRelocs : CARDINAL;
        SymbolicDataRelocs : CARDINAL;
        StringTableSize : CARDINAL;
        PureSectionSize : CARDINAL;
        ReadSectionSize : CARDINAL;
        WriteSectionSize : CARDINAL;
        UninitSectionSize : CARDINAL;
        Kind : CARDINAL;
            (* 0: a program, 1: one that Escape doesn't stop, 2: a driver, 3: Panos *)
        Reserved : ARRAY [17..31] OF CARDINAL;
    END;
    ProgramPtr = POINTER TO Program;
    Program = RECORD
        ModuleChain : ModuleEntryRef;
        ModuleCount : CARDINAL;
        SeparateUninit : BOOLEAN; (* the uninitialised section is in a block of its own *)
        InStore : BOOLEAN; (* the code is still in a file of the device store: *)
        Sections : SectionTable;
        Stack : ADDRESS;
        Entry : CARDINAL;
        Previous : ProgramPtr; (* the one that ran this one *)
    END;

VAR
    PanosModules : ModuleListP;
    Current : ProgramPtr;
    ProgramModules : ModuleListP; (* what programs have declared *)
    InvalidImageError : INTEGER;
    ModuleError : INTEGER; (* not found *)
    CodeError : INTEGER;
    DataError : INTEGER;
    BadNameError : INTEGER;
    NotFileError : INTEGER;
    StringLimit : CARDINAL; (* These four are about the image that is being loaded. *)
    ModuleCount : CARDINAL;
    StringTable : CARDINAL;
    ModuleTable : ModuleTableRef;

(* Makes an error that says which name it is about. Acorn: 033C0 *)
PROCEDURE NameError (code : INTEGER; name : ByteStringRef) : INTEGER;
VAR
    length : CARDINAL;
    text : ARRAY [0..255] OF CHAR;
    unused : CARDINAL;
BEGIN
    length := ORD (name^ [0]);
    CopyBytes (length, ADR (name^ [1]), ADR (text [0]));
    text [length] := 0C;
    RETURN SetErrorInformation (code, text)
END NameError;

(* Acorn: 033F4 *)
PROCEDURE LoaderError (code : CARDINAL) : INTEGER;
BEGIN
    RETURN ErrorCode (LoaderFacility, code, "")
END LoaderError;

(* Makes an error say that it was a procedure of Loader that the caller used. Acorn: 03408 *)
PROCEDURE ThroughLoader (error : INTEGER) : INTEGER;
BEGIN
    IF error >= 0 THEN
    ELSE
        Insert (error, 20, 27, 4)
    END;
    RETURN error
END ThroughLoader;

(* Looks for a module in a list, and says whether it is there. Acorn: 03428 *)
PROCEDURE FindModule (list : ModuleListP; name : ByteStringRef; VAR module : ModuleListP) :
    BOOLEAN;
VAR
    next : ModuleListP;
    its : ByteStringRef;
    found : BOOLEAN;
BEGIN
    found := FALSE;
    next := list;
    WHILE NOT found AND (next # NIL) DO
        its := next^.Name;
        IF (name^ [0] = its^ [0]) AND (name^ [1] = its^ [1]) AND EqualTexts (name, its) THEN
            found := TRUE
        ELSE
            next := next^.Next
        END
    END;
    module := next;
    RETURN found
END FindModule;

(* Puts a length in front of a name. Acorn: 0346A *)
PROCEDURE MakeName (name : ARRAY OF CHAR; length : CARDINAL; VAR text : ByteString);
BEGIN
    text [0] := CHAR (length);
    CopyBytes (length, ADR (name [0]), ADR (text [1]))
END MakeName;

(* Makes a module for the names of a program. Acorn: 03485 *)
PROCEDURE NewModule (name : ARRAY OF CHAR; length : CARDINAL; VAR module : ModuleListP) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := SystemAllocate (module, 17 + length);
    IF result >= 0 THEN
        module^.Name := ByteStringRef (CARDINAL (module) + 16);
        MakeName (name, length, module^.Name^);
        module^.DataList := NIL;
        module^.CodeList := NIL
    END;
    RETURN result
END NewModule;

(* Makes the record of a name that is no procedure's. Those of Panos don't say which program made
   them. Acorn: 034CF *)
PROCEDURE NewData (name : ARRAY OF CHAR; length : CARDINAL; ofPanos : BOOLEAN; value : CARDINAL;
                   VAR data : DataListP) : INTEGER;
VAR
    size : CARDINAL;
    result : INTEGER;
BEGIN
    IF ofPanos THEN
        size := 12
    ELSE
        size := 16
    END;
    result := SystemAllocate (data, size + 1 + length);
    IF result >= 0 THEN
        data^.Name := ByteStringRef (CARDINAL (data) + size);
        MakeName (name, length, data^.Name^);
        data^.Value := value;
        IF NOT ofPanos THEN
            data^.Program := Current
        END
    END;
    RETURN result
END NewData;

(* The same, for a procedure. Acorn: 03529 *)
PROCEDURE NewCode (name : ARRAY OF CHAR; length : CARDINAL; proc, xproc : PROC;
                   VAR code : CodeListP) : INTEGER;
VAR
    result : INTEGER;
    unused : CARDINAL;
BEGIN
    result := SystemAllocate (code, 21 + length);
    IF result >= 0 THEN
        code^.Name := ByteStringRef (CARDINAL (code) + 20);
        MakeName (name, length, code^.Name^);
        code^.Proc := CARDINAL (proc);
        code^.XProc := CARDINAL (xproc);
        code^.Program := Current
    END;
    RETURN result
END NewCode;

(* Finds the length of a name, which ends at a zero or at the end of its array. Returns false if it
   isn't a good one: it is empty, or has a character that can't be printed. Acorn: 03577 *)
PROCEDURE IsName (name : ARRAY OF CHAR; VAR length : CARDINAL) : BOOLEAN;
VAR
    ch : CHAR;
    i : CARDINAL;
BEGIN
    i := 0;
    LOOP
        IF i > HIGH (name) THEN
            EXIT
        END;
        ch := name [i];
        IF ch = 0C THEN
            EXIT
        END;
        IF (" " <= ch) AND (ch <= "~") THEN
            INC (i)
        ELSE
            length := 0;
            RETURN FALSE
        END
    END;
    length := i;
    RETURN i # 0
END IsName;

(* Gives a variable of Panos a name, in one of Panos's own modules. The name of this is ours.
   Acorn: 035D9 *)
PROCEDURE DeclarePanosData (ModName, SymName : ARRAY OF CHAR; Value : ADDRESS);
VAR
    symLength : CARDINAL;
    modLength : CARDINAL;
    module : ModuleListP;
    data : DataListP;
    text : ByteString;
    result : INTEGER;

    (* Panos can't start without this. Acorn: 035C2 *)
    PROCEDURE Fail (cause : ARRAY OF CHAR);
    BEGIN
        InitialisationFails ("Loader (DeclarePANOSData)", cause)
    END Fail;

BEGIN
    IF NOT IsName (ModName, modLength) OR NOT IsName (SymName, symLength) THEN
        Fail ("bad name")
    END;
    MakeName (ModName, modLength, text);
    IF NOT FindModule (PanosModules, ADR (text [0]), module) THEN
        Fail ("module not found")
    END;
    result := NewData (SymName, symLength, TRUE, CARDINAL (Value), data);
    IF result < 0 THEN
        Fail ("no room for symbol")
    END;
    data^.Next := module^.DataList;
    module^.DataList := data
END DeclarePanosData;

(* Finds a module that a program has named, or makes one.

   FIXED (#48): a name of more than 255 characters is an error. It didn't fit in the buffer, and
   overwrote the stack. Acorn: 03674 *)
PROCEDURE FindOrMakeModule (VAR name : ARRAY OF CHAR; length : CARDINAL; VAR module : ModuleListP)
    : INTEGER;
VAR
    text : ByteString;
    result : INTEGER;
BEGIN
    IF length > 255 THEN (* the length has to fit in a byte *)
        result := BadNameError
    ELSE
        MakeName (name, length, text);
        IF FindModule (ProgramModules, ADR (text [0]), module) THEN
            result := 0
        ELSE
            result := NewModule (name, length, module);
            IF result >= 0 THEN
                module^.Next := ProgramModules;
                ProgramModules := module
            END
        END
    END;
    RETURN result
END FindOrMakeModule;

(* Gives something of a program a name. The value is usually an address. Acorn: 036CF *)
PROCEDURE DeclareData (ModName, SymName : ARRAY OF CHAR;
                                Value : ADDRESS) : INTEGER;
VAR
    result : INTEGER;
    modLength : CARDINAL;
    symLength : CARDINAL;
    module : ModuleListP;
    data : DataListP;
BEGIN
    IF NOT IsName (ModName, modLength) OR NOT IsName (SymName, symLength) THEN
        result := BadNameError
    ELSE
        result := FindOrMakeModule (ModName, modLength, module);
        IF result >= 0 THEN
            result := NewData (SymName, symLength, FALSE, CARDINAL (Value), data);
            IF result >= 0 THEN
                data^.Next := module^.DataList;
                module^.DataList := data;
                result := 0
            END
        END
    END;
    RETURN result
END DeclareData;

(* Acorn: 0374F *)
PROCEDURE XDeclareData(ModName, SymName : ARRAY OF CHAR; Value : ADDRESS);
VAR
    result : INTEGER;
BEGIN
    result := DeclareData (ModName, SymName, Value);
    IF result < 0 THEN
        SystemSignal (result, 5)
    END
END XDeclareData;

(* Gives a program's procedure a name, and another that signals its errors the same name with an
   X. Either can be 0. Acorn: 03773 *)
PROCEDURE DeclareProc (ModName, SymName : ARRAY OF CHAR;
                                Proc, XProc : PROC) : INTEGER;
VAR
    result : INTEGER;
    modLength : CARDINAL;
    symLength : CARDINAL;
    module : ModuleListP;
    code : CodeListP;
BEGIN
    IF NOT IsName (ModName, modLength) OR NOT IsName (SymName, symLength) THEN
        result := BadNameError
    ELSE
        result := FindOrMakeModule (ModName, modLength, module);
        IF result >= 0 THEN
            result := NewCode (SymName, symLength, Proc, XProc, code);
            IF result >= 0 THEN
                code^.Next := module^.CodeList;
                module^.CodeList := code;
                result := 0
            END
        END
    END;
    RETURN result
END DeclareProc;

(* Acorn: 037F4 *)
PROCEDURE XDeclareProc (ModName, SymName : ARRAY OF CHAR;
                                Proc, XProc : PROC);
VAR
    result : INTEGER;
BEGIN
    result := DeclareProc (ModName, SymName, Proc, XProc);
    IF result < 0 THEN
        SystemSignal (result, 6)
    END
END XDeclareProc;

(* Looks for a procedure's name in a module, and says whether it is there. *)
PROCEDURE FindCodeName (name : ByteStringRef; module : ModuleListP; VAR code : CodeListP) :
    BOOLEAN;
VAR
    its : ByteStringRef;
    found : BOOLEAN;
BEGIN
    code := module^.CodeList;
    found := FALSE;
    WHILE NOT found AND (code # NIL) DO
        its := code^.Name;
        IF (name^ [0] = its^ [0]) AND (name^ [1] = its^ [1]) AND EqualTexts (name, its) THEN
            found := TRUE
        ELSE
            code := code^.Next
        END
    END;
    RETURN found
END FindCodeName;

(* Finds a procedure in a module. A name that begins with X is that of the one that signals its
   errors, if there is one.

   FIXED (#49): if there isn't, it is looked for as it is. A procedure whose own name begins
   with X could only be found with another X in front, and if it was declared with one that
   signals. Acorn: 0381B *)
PROCEDURE FindCode (name : ByteStringRef; module : ModuleListP; VAR proc : CARDINAL) : BOOLEAN;
VAR
    code : CodeListP;
    wanted : ByteStringRef;
    found : BOOLEAN;
BEGIN
    IF name^ [1] = "X" THEN
        wanted := ADR (name^ [1]);
        wanted^ [0] := CHAR (ORD (name^ [0]) - 1); (* its length, where the X was *)
        found := FindCodeName (wanted, module, code);
        wanted^ [0] := "X";
        IF found AND (code^.XProc # 0) THEN
            proc := code^.XProc;
            RETURN TRUE
        END
    END;
    IF FindCodeName (name, module, code) AND (code^.Proc # 0) THEN
        proc := code^.Proc;
        RETURN TRUE
    END;
    RETURN FALSE
END FindCode;

(* A module of a program and one of Panos can have the same name. Then both are looked in.
   Acorn: 038B9 *)
PROCEDURE FindProcedure (modName, symName : ByteStringRef; VAR proc : CARDINAL) : INTEGER;
VAR
    found : BOOLEAN;
    known : BOOLEAN;
    module : ModuleListP;
    unused : CARDINAL;
BEGIN
    known := FALSE;
    found := FALSE;
    IF FindModule (ProgramModules, modName, module) THEN
        known := TRUE;
        IF FindCode (symName, module, proc) THEN
            found := TRUE
        ELSIF FindModule (PanosModules, modName, module) THEN
            found := FindCode (symName, module, proc)
        END
    ELSIF FindModule (PanosModules, modName, module) THEN
        known := TRUE;
        found := FindCode (symName, module, proc)
    END;
    IF found THEN
        RETURN 0
    END;
    IF known THEN
        RETURN NameError (CodeError, symName)
    END;
    RETURN NameError (ModuleError, modName)
END FindProcedure;

(* Nothing in 1.4 uses this. FIXED (#50): a name of more than 255 characters is an error. It
   didn't fit in the buffer. Acorn: 03944 *)
PROCEDURE FindNamedProcedure (ModName, SymName : ARRAY OF CHAR; VAR Proc : CARDINAL) : INTEGER;
VAR
    modText : ByteString;
    symText : ByteString;
BEGIN
    IF (LengthC (ModName) > 255) OR (LengthC (SymName) > 255) THEN
        RETURN BadNameError
    END;
    MakeName (ModName, LengthC (ModName), modText);
    MakeName (SymName, LengthC (SymName), symText);
    RETURN FindProcedure (ADR (modText [0]), ADR (symText [0]), Proc)
END FindNamedProcedure;

(* The place in memory where a procedure begins. Its number has that of its module in the lower
   half, and in the upper half how far it is from the start of the module's code.

   FIXED (#51): the start is fetched before it is added to. In one expression, the compiler takes
   it from the wrong register, so the address was wrong.
   Acorn: 03997 *)
PROCEDURE CodeAddress (proc : CARDINAL) : CARDINAL;
VAR
    value : CARDINAL;
    module : ModuleEntryRef;
    start : CARDINAL;
BEGIN
    value := proc;
    module := ModuleEntryRef (value MOD 10000H);
    start := CARDINAL (module^.CodeBase);
    RETURN start + value DIV 10000H
END CodeAddress;

(* If the name is a procedure's, the value is where its code begins. Acorn: 039B4 *)
PROCEDURE FindSymbol (name : ByteStringRef; module : ModuleListP; VAR value : CARDINAL) : BOOLEAN;
VAR
    data : DataListP;
    found : BOOLEAN;
    proc : CARDINAL;
BEGIN
    data := module^.DataList;
    found := FALSE;
    WHILE NOT found AND (data # NIL) DO
        IF (data^.Name^ [0] = name^ [0]) AND EqualTexts (name, data^.Name) THEN
            found := TRUE
        ELSE
            data := data^.Next
        END
    END;
    IF found THEN
        value := data^.Value;
        RETURN TRUE
    ELSE
        IF FindCode (name, module, proc) THEN
            value := CodeAddress (proc);
            RETURN TRUE
        END;
        RETURN FALSE
    END
END FindSymbol;

(* A module of a program and one of Panos can have the same name. Then both are looked in.
   Acorn: 03A1A *)
PROCEDURE FindDataItem (modName, symName : ByteStringRef; VAR value : CARDINAL) : INTEGER;
VAR
    found : BOOLEAN;
    known : BOOLEAN;
    module : ModuleListP;
BEGIN
    known := FALSE;
    found := FALSE;
    IF FindModule (ProgramModules, modName, module) THEN
        known := TRUE;
        IF FindSymbol (symName, module, value) THEN
            found := TRUE
        ELSIF FindModule (PanosModules, modName, module) THEN
            found := FindSymbol (symName, module, value)
        END
    ELSIF FindModule (PanosModules, modName, module) THEN
        known := TRUE;
        found := FindSymbol (symName, module, value)
    END;
    IF found THEN
        RETURN 0
    END;
    IF known THEN
        RETURN NameError (DataError, symName)
    END;
    RETURN NameError (ModuleError, modName)
END FindDataItem;

(* Tells the modules of a program that it is about to start, or that it has ended. Entries that
   have the same links are one module, which is told once. If a module can't start, the ones
   after it won't be told of the end, and nor will that one. Acorn: 03AA5 *)
PROCEDURE CallHandlers (program : ProgramPtr; action : TypeCode) : INTEGER;
VAR
    module : ModuleEntryRef;
    handler : HandlerRef;
    i : CARDINAL;
    result : INTEGER;
    links : ADDRESS;
    unused : CARDINAL;
BEGIN
    module := program^.ModuleChain;
    i := 0;
    WHILE i < program^.ModuleCount DO
        handler := module^.LinkBase - 4;
        IF CARDINAL (handler^) = 0 THEN
        ELSE
            result := CallConditionProc (handler^, action, 0, UsersEnvironmentPTR (0), UsersEnvironmentPTR (0));
            IF (action = Init) AND (result < 0) THEN
                program^.ModuleCount := i;
                RETURN result
            END
        END;
        links := module^.LinkBase;
        REPEAT
            module := module^.Next;
            INC (i)
        UNTIL (i >= program^.ModuleCount) OR (module^.LinkBase # links)
    END;
    RETURN 0
END CallHandlers;

(* Runs the program in a file. If its name has no extension, that is "-rif". Acorn: 044F5 *)
PROCEDURE RunImage (VAR Result : INTEGER; information : ADDRESS;
                    FileName, ProcedureName, ProgramName, ArgumentString : ARRAY OF CHAR) :
                        INTEGER;
VAR
    result : INTEGER;
    address : CARDINAL;
    length : CARDINAL;
    entry : CARDINAL;
    kind : CARDINAL;
    onStack : CARDINAL;

    (* Acorn: 03B00 *)
    PROCEDURE RoundUp (n, grain : CARDINAL) : CARDINAL;
    BEGIN
        RETURN (n + grain - 1) DIV grain * grain
    END RoundUp;

    (* Loads the file, unless it is one of the device store:, which is in memory already. Returns
       1 for one of those. Acorn: 03B1B *)
    PROCEDURE LoadTheFile (name : ARRAY OF CHAR; VAR address : CARDINAL; VAR length : CARDINAL) :
        INTEGER;
    VAR
        result : INTEGER;
        known : FileArrayRef;
        space : CARDINAL;
        unused : CARDINAL;
        catalogue : OSFileArray;
        stamp : TimeStamp;
        block : ADDRESS;
        fullName : ARRAY [0..163] OF CHAR;
    BEGIN
        AddExtension (name, "-rif", fullName);
        result := StoreFileAddress (address, length, fullName);
        IF result >= 0 THEN
            RETURN 1
        END;
        IF information # NIL THEN
            known := information;
            catalogue := known^
        ELSE
            result := GetFileInformation (catalogue, stamp, fullName);
            IF result < 0 THEN
                RETURN result
            ELSIF result # 1 THEN
                RETURN NotFileError
            END
        END;
        length := catalogue [2];
        space := length + ExtraSpace + SpaceAlign - 1;
        result := SystemAllocateHere (block, space);
    IF result < 0 THEN RETURN result ELSE
            address := RoundUp (CARDINAL (block), SpaceAlign);
            IF address # CARDINAL (block) THEN
                SystemDeallocateBottom (block, ADDRESS (address))
            END;
            result := LoadFile (fullName, length, ADDRESS (address));
    IF result < 0 THEN RETURN result END; RETURN 0 END
    END LoadTheFile;

    (* Makes a program from an image that has been loaded, so that it can be run. If that can't be
       done, what has been allocated goes when the environment does. Acorn: 040FD *)
    PROCEDURE RelocateImage (base, length : CARDINAL; inStore : BOOLEAN; VAR entry : CARDINAL;
                             VAR kind : CARDINAL) : INTEGER;
    VAR
        nextItem : String; (* where GetNibble is *)
        evenNibble : BOOLEAN;
        nibbles : CARDINAL;
        stringTable : CARDINAL;
        imageModules : ModuleTableRef;
        header : ImageHeaderRef;
        sectionBase : SectionList;
        sectionSize : SectionList;
        modulesHow : CARDINAL;
        linksHow : CARDINAL;
        places : CARDINAL;
        prefix : CARDINAL;
        modulesSize : CARDINAL;
        imageSize : CARDINAL;
        entryPoint : CARDINAL;
        links : VectorRef;
        separateUninit : BOOLEAN;
        toCopy : CARDINAL;
        section : RelocKind;
        i : CARDINAL;
        writeEnd : CARDINAL;
        used : CARDINAL;
        exactFit : BOOLEAN;
        linksOffset : CARDINAL;
        now : CARDINAL;
        firstPlace : CARDINAL;
        lastPlace : CARDINAL;
        result : INTEGER;

        (* Begins a list of numbers of 4 bits at a place in the file. Acorn: 03C03 *)
        PROCEDURE SetItemPosition (offset : CARDINAL);
        BEGIN
            nextItem := String (base + offset);
            evenNibble := TRUE
        END SetItemPosition;

        (* Gets one of a list of numbers of 4 bits. Acorn: 03C19 *)
        PROCEDURE GetNibble () : CARDINAL;
        VAR
            byte : String;
        BEGIN
            IF evenNibble THEN
                byte := nextItem;
                nibbles := ORD (byte^ [0]);
                evenNibble := FALSE;
                RETURN nibbles MOD 16
            END;
            nextItem := String (CARDINAL (nextItem) + 1);
            evenNibble := TRUE;
            RETURN nibbles DIV 16
        END GetNibble;

        (* Acorn: 03D0C *)
        PROCEDURE RelocateItem (VAR item : CARDINAL; how : RelocKind) : INTEGER;
        VAR
            number : CARDINAL;

            (* Finds the names that a word is about. Its lower half says where one is, and its
               upper half where its module's is.

               FIXED (#52): all of a name has to be among the image's names. Only where it began
               was checked, and nothing was if the image had no names. Acorn: 03C54 *)
            PROCEDURE SplitSymbol (descriptor : CARDINAL; VAR symbol, module : ByteStringRef) :
                INTEGER;
            VAR
                symbolAt : CARDINAL;
                moduleAt : CARDINAL;

                PROCEDURE IsInside (at : CARDINAL) : BOOLEAN;
                VAR
                    name : ByteStringRef;
                BEGIN
                    IF at >= StringLimit THEN
                        RETURN FALSE
                    END;
                    name := ByteStringRef (StringTable + at);
                    RETURN at + ORD (name^ [0]) < StringLimit
                END IsInside;

            BEGIN
                symbolAt := descriptor MOD 10000H * 4;
                moduleAt := descriptor DIV 10000H * 4;
                IF NOT IsInside (symbolAt) OR NOT IsInside (moduleAt) THEN
                    RETURN InvalidImageError
                END;
                symbol := ByteStringRef (StringTable + symbolAt);
                module := ByteStringRef (StringTable + moduleAt);
                RETURN 0
            END SplitSymbol;

            (* Puts what two names stand for in place of a word that says where they are.
               Acorn: 03C9A *)
            PROCEDURE GetCodeSymbol (VAR item : CARDINAL) : INTEGER;
            VAR
                symbol : ByteStringRef;
                module : ByteStringRef;
                proc : CARDINAL;
                result : INTEGER;
            BEGIN
                result := SplitSymbol (item, symbol, module);
                IF result < 0 THEN
                    RETURN result
                END;
                result := FindProcedure (module, symbol, proc);
                IF result < 0 THEN
                    RETURN result
                END;
                item := proc;
                RETURN 0
            END GetCodeSymbol;

            (* Puts what two names stand for in place of a word that says where they are.
               Acorn: 03CD3 *)
            PROCEDURE GetDataSymbol (VAR item : CARDINAL) : INTEGER;
            VAR
                symbol : ByteStringRef;
                module : ByteStringRef;
                value : CARDINAL;
                result : INTEGER;
            BEGIN
                result := SplitSymbol (item, symbol, module);
                IF result < 0 THEN
                    RETURN result
                END;
                result := FindDataItem (module, symbol, value);
                IF result < 0 THEN
                    RETURN result
                END;
                item := value;
                RETURN 0
            END GetDataSymbol;

        BEGIN
            CASE how OF
                Constant :
                    RETURN 0
            |   CodeItem :
                    number := CARDINAL (BITSET (item) * {0..15});
                    IF (number # 0) AND (number <= ModuleCount) THEN
                        item := CARDINAL (BITSET (item) * {16..31} + BITSET (ModuleTable^
                            [number].Next));
                        RETURN 0
                    ELSE
                        RETURN InvalidImageError
                    END
            |   PureSection .. UninitSection :
                    INC (item, sectionBase [how]);
                    RETURN 0
            |   SymbolicCode :
                    RETURN GetCodeSymbol (item)
            |   SymbolicData :
                    RETURN GetDataSymbol (item)
            END;
            RETURN InvalidImageError
        END RelocateItem;

        (* Makes the real entry of each module from the one in the image. The fourth word isn't
           the image's to use, so it must not be relocated. Acorn: 03DA3 *)
        PROCEDURE RelocateModules () : INTEGER;
        VAR
            i : CARDINAL;
            old : VectorRef;
            word : CARDINAL;
            how : CARDINAL;
            result : INTEGER;
            count : CARDINAL;
            new : VectorRef;
        BEGIN
            SetItemPosition (128);
            count := header^.ModuleTableEntries;
            FOR i := 1 TO count DO
                old := ADR (imageModules^ [i]);
                new := VectorRef (old^ [3]);
                FOR word := 0 TO 3 DO
                    how := GetNibble ();
                    IF how > ORD (SymbolicData) THEN
                        RETURN InvalidImageError
                    END;
                    IF word = 3 THEN
                        IF how # ORD (Constant) THEN
                            RETURN InvalidImageError
                        END
                    ELSE
                        new^ [word] := CARDINAL (ADDRESS (old^ [word]));
                        result := RelocateItem (new^ [word], RelocKind (how));
                        IF result < 0 THEN
                            RETURN result
                        END
                    END
                END
            END;
            RETURN 0
        END RelocateModules;

        (* The link tables have the addresses of everything outside a module that it uses. "links"
           is where they are now. Acorn: 03E38 *)
        PROCEDURE RelocateLinks (offset : CARDINAL; links : VectorRef) : INTEGER;
        VAR
            result : INTEGER;
            nibbleWords : VectorRef;
            i : CARDINAL;
            number : CARDINAL;
            lastLink : CARDINAL;
            left : CARDINAL;
            eight : CARDINAL;
            words : CARDINAL;
            item : CARDINAL;
            how : RelocKind;
        BEGIN
            nibbleWords := VectorRef (base + offset);
            i := 0;
            lastLink := header^.LinkTableEntries - 1;
            left := 0;
            words := 0;
            REPEAT
                IF left = 0 THEN
                    eight := nibbleWords^ [words];
                    INC (words);
                    left := 8
                END;
                how := RelocKind (eight MOD 16);
                eight := eight DIV 16;
                DEC (left);
                CASE how OF
                    CodeItem :
                        item := links^ [i];
                        number := CARDINAL (BITSET (item) * {0..15});
                        IF (number = 0) OR (number > ModuleCount) THEN
                            RETURN InvalidImageError
                        END;
                        links^ [i] := CARDINAL (BITSET (item) * {16..31} + BITSET (ModuleTable^
                            [number].Next))
                |   PureSection .. UninitSection :
                        INC (links^ [i], sectionBase [RelocKind (how)])
                |   SymbolicCode, SymbolicData :
                        result := RelocateItem (links^ [i], RelocKind (how));
                        IF result < 0 THEN
                            RETURN result
                        END
                |   Constant :
                ELSE
                    RETURN InvalidImageError
                END;
                INC (i)
            UNTIL i > lastLink;
            RETURN 0
        END RelocateLinks;

        (* Relocates the other words. "first" and "last" say where they can be in the file, and
           "now" where the file's start would be in memory. The code can't have such words, as it
           may be shared. Acorn: 03F26 *)
        PROCEDURE RelocatePlaces (counts, places : VectorRef; now, first, last : CARDINAL) :
            INTEGER;
        VAR
            place : CARDINAL;
            how : CARDINAL;
            result : INTEGER;
            count : CARDINAL;
            old : CARDINAL;
            item : CardinalRef;
            i : CARDINAL;
            by : CARDINAL;
            number : CARDINAL;
            next : CARDINAL;
        BEGIN
            next := 0;
            count := counts^ [0];
            FOR i := 1 TO count DO
                place := places^ [next];
                INC (next);
                IF (place < first) OR (place > last) THEN
                    RETURN InvalidImageError
                END;
                item := CardinalRef (now + place);
                old := item^;
                number := CARDINAL (BITSET (old) * {0..15});
                IF (number = 0) OR (number > ModuleCount) THEN
                    RETURN InvalidImageError
                END;
                item^ := CARDINAL (BITSET (old) * {16..31} + BITSET (ModuleTable^ [number].Next))
            END;
            FOR how := 2 TO 5 DO
                count := counts^ [how - 1];
                by := sectionBase [RelocKind (how)];
                FOR i := 1 TO count DO
                    place := places^ [next];
                    INC (next);
                    IF (place < first) OR (place > last) THEN
                        RETURN InvalidImageError
                    END;
                    item := CardinalRef (now + place);
                    INC (item^, by)
                END
            END;
            FOR how := 6 TO 7 DO
                count := counts^ [how - 1];
                FOR i := 1 TO count DO
                    place := places^ [next];
                    INC (next);
                    IF (place < first) OR (place > last) THEN
                        RETURN InvalidImageError
                    ELSE
                        item := CardinalRef (now + place);
                        result := RelocateItem (item^, RelocKind (how));
                        IF result < 0 THEN
                            RETURN result
                        END
                    END
                END
            END;
            RETURN 0
        END RelocatePlaces;

        (* Allocates the real entries of the modules, and puts them in the list of the program.
           The image's own table is told where each one is. Acorn: 0405D *)
        PROCEDURE AllocateModules (count : CARDINAL) : INTEGER;
        VAR
            i : CARDINAL;
            result : INTEGER;
            entry : ModuleEntryRef;
            before : ModuleEntryRef;
        BEGIN
            FOR i := 1 TO count DO
                result := SystemAllocateModule (entry);
                IF result < 0 THEN
                    RETURN result
                ELSE
                    imageModules^ [i].Next := entry;
                    IF i = 1 THEN
                        Current^.ModuleChain := entry
                    ELSE
                        before^.Next := entry
                    END;
                    entry^.Next := NIL;
                    before := entry
                END
            END;
            RETURN 0
        END AllocateModules;

        (* Acorn: 040B1 *)
        PROCEDURE CopySections (size, offset, to : CARDINAL);
        BEGIN
            CopyWords (size DIV 4, base + offset, to)
        END CopySections;

        (* Acorn: 040CF *)
        PROCEDURE Clear (start, size : CARDINAL);
        VAR
            firstWord : CardinalRef;
        BEGIN
            IF size # 0 THEN
                firstWord := CardinalRef (start);
                firstWord^ := 0;
                IF size > 4 THEN
                    CopyWords (size DIV 4 - 1, start, start + 4)
                END
            END
        END Clear;

    BEGIN
        IF (length MOD 4 # 0) OR (length < MinImageSize) THEN
            RETURN InvalidImageError
        END;
        header := ImageHeaderRef (base);
        WITH header^ DO
            IF (Magic # RelocMagic) OR (ModuleTableEntries = 0) OR (ModuleTableEntries >
                MaxModules) OR (LinkTableEntries < 4) OR (ReadSectionSize MOD 4 # 0) OR
                (StringTableSize MOD 4 # 0) OR (Kind > ORD (SystemImage)) THEN
                RETURN InvalidImageError
            END;
            modulesHow := RoundUp (ModuleTableEntries, 2) * 2;
            linksHow := RoundUp (LinkTableEntries, 8) DIV 2;
            places := (CodeItemRelocs + PureSectionRelocs + ReadSectionRelocs + WriteSectionRelocs
                + UninitSectionRelocs + SymbolicCodeRelocs + SymbolicDataRelocs) * 4;
            prefix := HeaderSize + modulesHow + linksHow + places + StringTableSize;
            modulesSize := ModuleTableEntries * ModuleEntrySize;
            stringTable := prefix + base - StringTableSize;
            imageModules := ModuleTableRef (base + prefix);
            StringLimit := StringTableSize;
            ModuleCount := ModuleTableEntries;
            StringTable := stringTable;
            ModuleTable := imageModules;
            sectionSize [PureSection] := RoundUp (PureSectionSize, SpaceAlign);
            sectionSize [ReadSection] := RoundUp (LinkTableEntries * 4 + ReadSectionSize,
                SpaceAlign);
            sectionSize [WriteSection] := RoundUp (WriteSectionSize, SpaceAlign);
            linksOffset := prefix + modulesSize + sectionSize [PureSection] + ReadSectionSize;
            imageSize := prefix + modulesSize + sectionSize [PureSection] + sectionSize
                [ReadSection] + sectionSize [WriteSection];
            IF imageSize # length THEN
                RETURN InvalidImageError
            END;
            result := AllocateModules (ModuleTableEntries);
            IF result < 0 THEN
                RETURN result
            END;
            IF inStore THEN
                sectionBase [PureSection] := base + prefix + modulesSize;
                toCopy := sectionSize [ReadSection] + sectionSize [WriteSection];
                result := SystemAllocateHere (sectionBase [ReadSection], toCopy);
                IF result < 0 THEN
                    RETURN result
                END;
                sectionBase [WriteSection] := sectionBase [ReadSection] + sectionSize
                    [ReadSection];
                sectionSize [UninitSection] := RoundUp (UninitSectionSize, 4);
                separateUninit := sectionSize [UninitSection] # 0;
                IF separateUninit THEN
                    result := SystemAllocateHere (sectionBase [UninitSection], sectionSize
                        [UninitSection]);
                    IF result < 0 THEN
                        RETURN result
                    END
                ELSE
                    sectionBase [UninitSection] := 0
                END;
                exactFit := TRUE;
                CopySections (toCopy, prefix + modulesSize + sectionSize [PureSection],
                    sectionBase [ReadSection])
            ELSE
                sectionBase [PureSection] := base;
                sectionBase [ReadSection] := sectionBase [PureSection] + sectionSize
                    [PureSection];
                sectionBase [WriteSection] := sectionBase [ReadSection] + sectionSize
                    [ReadSection];
                writeEnd := sectionBase [WriteSection] + sectionSize [WriteSection];
                toCopy := sectionSize [PureSection] + sectionSize [ReadSection] + sectionSize
                    [WriteSection];
                sectionSize [UninitSection] := RoundUp (UninitSectionSize, 4);
                separateUninit := toCopy + sectionSize [UninitSection] > length;
                exactFit := toCopy + sectionSize [UninitSection] = length;
                IF separateUninit THEN
                    result := SystemAllocateHere (sectionBase [UninitSection], sectionSize
                        [UninitSection]);
                    IF result < 0 THEN
                        RETURN result
                    END;
                    used := writeEnd
                ELSE
                    sectionBase [UninitSection] := writeEnd;
                    used := writeEnd + sectionSize [UninitSection]
                END
            END;
            result := RelocateModules ();
            IF result < 0 THEN
                RETURN result
            END;
            IF inStore THEN
                links := VectorRef (sectionBase [ReadSection] + ReadSectionSize)
            ELSE
                links := VectorRef (base + linksOffset)
            END;
            result := RelocateLinks (HeaderSize + modulesHow, links);
            IF result < 0 THEN
                RETURN result
            END;
            firstPlace := prefix + modulesSize + sectionSize [PureSection];
            lastPlace := imageSize - 4;
            IF inStore THEN
                now := sectionBase [ReadSection] - firstPlace
            ELSE
                now := base
            END;
            (* FIXED (#53): this result was lost, so a program could run when it was only partly
               linked. *)
            result := RelocatePlaces (ADR (CodeItemRelocs), VectorRef (base + HeaderSize +
                modulesHow + linksHow), now, firstPlace, lastPlace);
            IF result < 0 THEN
                RETURN result
            END;
            entryPoint := EntryPoint;
            result := RelocateItem (entryPoint, CodeItem);
            IF result < 0 THEN
                RETURN result
            END;
            entry := entryPoint;
            kind := Kind;
            IF Current = NIL THEN
                Panic ("Loader.Run fails - environment inconsistent")
            ELSE
                Current^.ModuleCount := ModuleTableEntries;
                Current^.SeparateUninit := separateUninit;
                Current^.InStore := inStore;
                section := PureSection;
                i := 0;
                LOOP
                    WITH Current^.Sections [i] DO
                        Address := sectionBase [section];
                        Size := sectionSize [section]
                    END;
                    IF section = UninitSection THEN
                        EXIT
                    END;
                    INC (section);
                    INC (i)
                END
            END
        END;
        IF inStore THEN
        ELSE
            CopySections (toCopy, prefix + modulesSize, sectionBase [PureSection])
        END;
        Clear (sectionBase [UninitSection], sectionSize [UninitSection]);
        IF exactFit THEN
        ELSE
            SystemDeallocateTop (base, used)
        END;
        RETURN 0
    END RelocateImage;

BEGIN
    result := LoadTheFile (FileName, address, length);
    IF result < 0 THEN
    ELSE
        result := RelocateImage (address, length, result > 0, entry, kind);
        IF result < 0 THEN
        ELSE
            Current^.Stack := ADR (onStack);
            Current^.Entry := entry;
            CASE kind OF
                0 :
                    result := SetEventStatus (Escape, 2)
            |   1 :
                    result := SetEventStatus (Escape, 0)
            |   3 :
                    result := LoaderError (6)
            |   2 :
                    result := LoaderError (7)
            ELSE
                Panic ("Loader fails - image type inconsistent")
            END;
            IF result < 0 THEN
            ELSE
                result := CallHandlers (Current, Init);
                IF result < 0 THEN
                ELSE
                    Result := RunProgram (entry, ProgramName, FileName, ArgumentString);
                    result := 0
                END
            END
        END
    END;
    result := ThroughLoader (result);
    RETURN result
END RunImage;

(* Makes room to say what there is of a program that is about to be loaded. InStore isn't set
   until it is known. Acorn: 045C2 *)
PROCEDURE PushEnvironment () : INTEGER;
VAR
    i : CARDINAL;
    new : ProgramPtr;
    result : INTEGER;
BEGIN
    result := SystemAllocateHere (new, 60);
    IF result < 0 THEN
        RETURN result
    ELSE
        new^.Previous := Current;
        new^.ModuleChain := NIL;
        new^.ModuleCount := 0;
        new^.SeparateUninit := FALSE;
        FOR i := 0 TO 3 DO
            WITH new^.Sections [i] DO
                Address := NIL;
                Size := 0
            END
        END;
        new^.Stack := NIL;
        new^.Entry := 0;
        Current := new;
        RETURN 0
    END
END PushEnvironment;

(* Forgets the newest program. Its modules are told that it has ended, but not if an event has
   ended it. Its other store goes with Store's environment. Acorn: 04612 *)
PROCEDURE PopEnvironment;
VAR
    ignored : INTEGER;
    ended : ProgramPtr;
BEGIN
    IF Current = NIL THEN
        Panic ("Loader.PopEnvironment fails")
    END;
    IF EscapeSeen THEN
    ELSE
        ignored := CallHandlers (Current, Stop)
    END;
    ended := Current;
    Current := ended^.Previous;
    ForgetProgram (ended)
END PopEnvironment;

(* Forgets what a program has declared, and gives back the entries of its modules. Acorn: 0464A *)
PROCEDURE ForgetProgram (VAR program : ProgramPtr);
BEGIN
    FreeModules (program^.ModuleChain);
    ForgetNames (ProgramModules, program)
END ForgetProgram;

(* Gives back the entries of a program's modules. Acorn: 04663 *)
PROCEDURE FreeModules (module : ModuleEntryRef);
VAR
    freed : ModuleEntryRef;
BEGIN
    WHILE module # NIL DO
        freed := module;
        module := freed^.Next;
        SystemDeallocate (freed)
    END
END FreeModules;

(* Forgets all that a program has declared. A module goes too, when there is nothing left in it.
   Acorn: 0467D *)
PROCEDURE ForgetNames (VAR module : ModuleListP; program : ProgramPtr);
VAR
    freed : ModuleListP;
BEGIN
    IF module # NIL THEN
        ForgetNames (module^.Next, program);
        ForgetData (module^.DataList, program);
        ForgetCode (module^.CodeList, program);
        IF (module^.DataList = NIL) AND (module^.CodeList = NIL) THEN
            freed := module;
            module := module^.Next;
            SystemDeallocate (freed)
        END
    END
END ForgetNames;

(* Acorn: 046BE *)
PROCEDURE ForgetData (VAR data : DataListP; program : ProgramPtr);
VAR
    freed : DataListP;
BEGIN
    IF data # NIL THEN
        ForgetData (data^.Next, program);
        IF data^.Program = program THEN
            freed := data;
            data := data^.Next;
            SystemDeallocate (freed)
        END
    END
END ForgetData;

(* Acorn: 046E9 *)
PROCEDURE ForgetCode (VAR code : CodeListP; program : ProgramPtr);
VAR
    freed : CodeListP;
BEGIN
    IF code # NIL THEN
        ForgetCode (code^.Next, program);
        IF code^.Program = program THEN
            freed := code;
            code := code^.Next;
            SystemDeallocate (freed)
        END
    END
END ForgetCode;

(* Calls a procedure for every module of the program that is running. Acorn: 04714 *)
PROCEDURE ScanModules (action : ModuleAction; VAR argument : WORD);
VAR
    module : ModuleEntryRef;
BEGIN
    IF Current = NIL THEN
        Panic ("Loader.ScanModuleTableEntries fails")
    END;
    module := Current^.ModuleChain;
    WHILE module # NIL DO
        action (module, argument);
        module := module^.Next
    END
END ScanModules;

(* Acorn: 04743 *)
PROCEDURE GetProgramInfo (VAR information : ProgramInfo);
BEGIN
    IF Current = NIL THEN
        Panic ("Loader.GetProgramInfo fails")
    END;
    information.Sections := Current^.Sections;
    information.Stack := Current^.Stack;
    information.Entry := Current^.Entry
END GetProgramInfo;

BEGIN
    PanosModules := Table ();
    Current := NIL;
    ProgramModules := NIL;
    InvalidImageError := LoaderError (0);
    ModuleError := LoaderError (1);
    CodeError := LoaderError (2);
    DataError := LoaderError (3);
    BadNameError := LoaderError (4);
    NotFileError := LoaderError (5)
END Loader.
