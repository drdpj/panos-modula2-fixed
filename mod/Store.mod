IMPLEMENTATION MODULE Store;

(* The heap, and the space for module tables. The heap is a chain of blocks, one after another,
   that covers all of its space. Each begins with a header, and its contents follow. The last is
   always free: it is the space that the heap can still grow into, up to the stack. The free
   blocks are also in a chain of their own, by address.
   This is module 11 of Panos 1.40. *)

FROM SYSTEM IMPORT ADDRESS, ADR, WORD;
FROM Debug IMPORT WriteDec, WriteHex, WriteS, Writeln;
FROM Error IMPORT ErrorCode, Facility;
FROM Failures IMPORT InitialisationFails, Panic;
FROM Fields IMPORT Extract, Insert;
FROM Loader IMPORT DeclarePanosData;
FROM Sets IMPORT Excl, In, Incl;

CONST
    StoreText = "Store";

CONST
    HeaderSize = 8;
    SmallestBlock = 12;
        (* What is left of a block is only made a block if it has room for this. *)
    RoomForStack = 8192;
    ModuleSize = 16; (* bytes in an entry of the module table *)
    HighestEnvironment = 8191;
    HighestTag = 1FFFFH;

TYPE
    HeaderPtr = POINTER TO Header;
    Header = RECORD
        Next : HeaderPtr; (* the next block, or NIL in the last one *)
        CASE BOOLEAN OF
            FALSE : NextFree : HeaderPtr (* in a free block *)
          | TRUE : Info : BITSET (* in a used one. Bit 0 is set, and bit 1 says that it belongs to
                Panos. 2 to 14: environment, 15 to 31: tag *)
        END
    END;
    MapPtr = POINTER TO ARRAY [0..128] OF BITSET;

VAR
    First : HeaderPtr;
    FreeChain : HeaderPtr; (* stands for the block before the first free one *)
    FreeHeader : Header;
    Top : ADDRESS;
    Size : CARDINAL;
    Environment : CARDINAL; (* how deep programs are nested *)
    LastTag : CARDINAL;
    CurrentTag : CARDINAL;
    LastSystemTag : CARDINAL;
    unused52 : CARDINAL;
    HeapEndIsSet : BOOLEAN;
    Limit : ADDRESS; (* the end that a program has set *)
    ModulesEnd : ADDRESS;
    ModulesBase : ADDRESS;
    Entries : CARDINAL;
    FirstFree : CARDINAL; (* no entry before this one is free *)
    Used : MapPtr; (* the entries that are in use *)

(* Describes the heap, and stops Panos. FAULT: the first message should be "*NStore failure!*N",
   but the last '*' is a '!'. Acorn: 01CF0 *)
PROCEDURE StoreCorrupted;
BEGIN
    WriteS ("*NStore failure!!N");
    DescribeUsedChain;
    Panic ("Store corrupted")
END StoreCorrupted;

(* Acorn: 01D0D *)
PROCEDURE StoreError (code : CARDINAL) : INTEGER;
BEGIN
    RETURN ErrorCode (HeapFacility, code, "")
END StoreError;

(* These get and set the fields of a block's header. Acorn: 01D21 *)
PROCEDURE SetUsed (VAR info : BITSET; used : BOOLEAN);
BEGIN
    IF used THEN
        INCL (info, 0)
    ELSE
        EXCL (info, 0)
    END
END SetUsed;

(* Acorn: 01D3F *)
PROCEDURE IsUsed (info : BITSET) : BOOLEAN;
BEGIN
    RETURN 0 IN info
END IsUsed;

(* Acorn: 01D52 *)
PROCEDURE SetSystem (VAR info : BITSET; system : BOOLEAN);
BEGIN
    IF system THEN
        INCL (info, 1)
    ELSE
        EXCL (info, 1)
    END
END SetSystem;

(* Acorn: 01D70 *)
PROCEDURE IsSystem (info : BITSET) : BOOLEAN;
BEGIN
    RETURN 1 IN info
END IsSystem;

(* Acorn: 01D83 *)
PROCEDURE SetTag (VAR info : BITSET; tag : CARDINAL);
BEGIN
    Insert (info, 15, 31, tag)
END SetTag;

(* Acorn: 01D9B *)
PROCEDURE TagOf (info : BITSET) : CARDINAL;
BEGIN
    RETURN Extract (info, 15, 31)
END TagOf;

(* Acorn: 01DAF *)
PROCEDURE SetEnvironment (VAR info : BITSET; environment : CARDINAL);
BEGIN
    Insert (info, 2, 14, environment)
END SetEnvironment;

(* Acorn: 01DC5 *)
PROCEDURE EnvironmentOf (info : BITSET) : CARDINAL;
BEGIN
    RETURN Extract (info, 2, 14)
END EnvironmentOf;

(* Begins an environment, for a program that is about to run. Acorn: 01DD7 *)
PROCEDURE PushEnvironment () : INTEGER;
VAR
    unused : CARDINAL;
BEGIN
    IF Environment < HighestEnvironment THEN
        INC (Environment);
        RETURN 0
    END;
    RETURN StoreError (0)
END PushEnvironment;

(* Gives back every block of the current environment, and returns to the one before.
   Acorn: 01DF2 *)
PROCEDURE PopEnvironment;
BEGIN
    IF Environment # 0 THEN
        DeallocateEnvironment;
        DEC (Environment)
    ELSE
        Panic ("Store.PopEnvironment fails")
    END
END PopEnvironment;

(* Calls a procedure for each block that the program in this environment has allocated. The name is
   ours. Acorn: 01E0F *)
PROCEDURE ForEachBlock (action : BlockAction; VAR argument : WORD);
VAR
    block : HeaderPtr;
    contents : CARDINAL;
BEGIN
    block := First;
    WHILE block # NIL DO
        IF IsUsed (block^.Info) AND (Environment = EnvironmentOf (block^.Info)) AND NOT IsSystem
            (block^.Info) THEN
            contents := CARDINAL (block) + HeaderSize;
            action (ADDRESS (contents), CARDINAL (block^.Next) - contents, argument)
        END;
        block := block^.Next
    END
END ForEachBlock;

(* The name is ours. Acorn: 01E5E *)
PROCEDURE GetNewSystemTag () : INTEGER;
BEGIN
    IF LastSystemTag < HighestTag THEN
        INC (LastSystemTag);
        RETURN LastSystemTag
    END;
    RETURN StoreError (2)
END GetNewSystemTag;

(* The name is ours. Acorn: 01E7A *)
PROCEDURE ReturnSystemTag (tag : CARDINAL) : INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := DeallocateTagged (tag, TRUE);
    IF (tag = LastSystemTag) AND (tag # 0) THEN
        DEC (LastSystemTag)
    END;
    RETURN result
END ReturnSystemTag;

(* Acorn: 01E98 *)
PROCEDURE GetNewTag(): INTEGER;
BEGIN
    IF LastTag < HighestTag THEN
        INC (LastTag);
        RETURN LastTag
    END;
    RETURN StoreError (2)
END GetNewTag;

(* Acorn: 01EB4 *)
PROCEDURE ReturnTag(Tag: HeapTag): INTEGER;
VAR
    result : INTEGER;
BEGIN
    result := DeallocateTagged (Tag, FALSE);
    IF (Tag = LastTag) AND (Tag # 0) THEN
        DEC (LastTag)
    END;
    RETURN result
END ReturnTag;

(* Sets the tag for later calls of Allocate, and returns the old one. Acorn: 01ED2 *)
PROCEDURE SetStoreTag(Tag: HeapTag ): INTEGER;
VAR
    old : CARDINAL;
BEGIN
    IF Tag <= LastTag THEN
        old := CurrentTag;
        CurrentTag := Tag;
        RETURN old
    END;
    RETURN StoreError (3)
END SetStoreTag;

(* Sets the address that the heap must not pass. Acorn: 01EEE *)
PROCEDURE SetHeapEnd(HeapEnd: ADDRESS): INTEGER;
BEGIN
    HeapEndIsSet := TRUE;
    Limit := HeapEnd;
    RETURN 0
END SetHeapEnd;

(* Lets the heap grow until it nears the stack. Acorn: 01EFE *)
PROCEDURE ResetHeapEnd(): INTEGER;
BEGIN
    HeapEndIsSet := FALSE;
    RETURN 0
END ResetHeapEnd;

(* Can the last block give up this many bytes and still stay below the limit? Acorn: 01F0A *)
PROCEDURE HasRoomToGrow (block : HeaderPtr; size : CARDINAL) : BOOLEAN;
VAR
    newEnd : ADDRESS;
BEGIN
    newEnd := ADDRESS (block) + size + HeaderSize;
    IF NOT HeapEndIsSet THEN
        RETURN CARDINAL (newEnd) + RoomForStack < CARDINAL (ADR (newEnd))
    ELSE
        RETURN newEnd <= Limit
    END
END HasRoomToGrow;

(* Acorn: 01F48 *)
PROCEDURE GetStoreInformation(VAR Info: HeapInformation): INTEGER;
BEGIN
    Measure (Info.Base, Info.Size, Info.Free, Info.SizeOfLargest);
    MeasureModules (Info.FreeModuleSpace, Info.LargestModuleSpace);
    RETURN 0
END GetStoreInformation;

(* Finds how many bytes are free in the heap, and how many are in its largest free block.
   Acorn: 01F69 *)
PROCEDURE Measure (VAR base, size, free, largest : CARDINAL);
VAR
    room : CARDINAL;
    block : HeaderPtr;
    next : HeaderPtr;
    onStack : CARDINAL;
BEGIN
    base := CARDINAL (First);
    size := CARDINAL (Top - base);
    block := First;
    largest := 0;
    free := 0;
    WHILE block # NIL DO
        next := block^.Next;
        IF 0 IN block^.Info THEN
            block := next
        ELSE
            IF next = NIL THEN
                room := CARDINAL (ADR (onStack)) - CARDINAL (block) - HeaderSize;
                IF room > RoomForStack + 1024 THEN
                    DEC (room, RoomForStack + 1024)
                ELSE
                    room := 0
                END
            ELSE
                room := ADDRESS (next) - ADDRESS (block) - HeaderSize
            END;
            INC (free, room);
            IF room > largest THEN
                largest := room
            END;
            block := next
        END
    END
END Measure;

(* Writes a description of the heap and of the space for module tables. Acorn: 01FE7 *)
PROCEDURE DescribeUsedChain;
VAR
    block : HeaderPtr;
    contents : ADDRESS;
    nextFree : HeaderPtr;
    freeBytes : CARDINAL;
    usedBytes : CARDINAL;
    usedBlocks : CARDINAL;
    freeBlocks : CARDINAL;
BEGIN
    DescribeModules;
    WriteS ("Main Store:*N");
    block := First;
    nextFree := FreeChain^.NextFree;
    freeBytes := 0;
    usedBytes := 0;
    usedBlocks := 0;
    freeBlocks := 0;
    LOOP
        IF block = NIL THEN
            EXIT
        END;
        contents := ADDRESS (block) + HeaderSize;
        IF block^.Next = NIL THEN
            WriteS ("Top of store at ");
            WriteHex (contents, 6);
            Writeln;
            EXIT
        END;
        WriteS ("Base=");
        WriteHex (contents, 6);
        IF ADDRESS (block^.Next) <= contents THEN
            WriteS (" CORRUPT, next=");
            WriteHex (block^.Next, 8);
            WriteS ("*N");
            EXIT
        END;
        WriteS (" Length=");
        WriteHex (ADDRESS (block^.Next) - contents, 6);
        IF IsUsed (block^.Info) THEN
            INC (usedBytes, ADDRESS (block^.Next) - contents);
            INC (usedBlocks);
            WriteS (" Used Env=");
            WriteDec (EnvironmentOf (block^.Info), 1);
            IF IsSystem (block^.Info) THEN
                WriteS (" System")
            END;
            Writeln
        ELSE
            INC (freeBytes, ADDRESS (block^.Next) - contents);
            INC (freeBlocks);
            WriteS (" Free*N");
            IF nextFree = block THEN
                nextFree := nextFree^.NextFree
            ELSE
                WriteS ("Free chain CORRUPT*N");
                EXIT
            END
        END;
        block := block^.Next
    END;
    WriteS ("Top of stack at ");
    WriteHex (ADR (freeBlocks), 6);
    WriteS ("*NFree memory within current bounds of heap: ");
    WriteDec (freeBytes, 1);
    WriteS (" bytes*NUsed memory within current bounds of heap: ");
    WriteDec (usedBytes, 1);
    WriteS (" bytes*NNumber of used fragments: ");
    WriteDec (usedBlocks, 1);
    WriteS ("*NNumber of free fragments: ");
    WriteDec (freeBlocks, 1);
    WriteS ("*N")
END DescribeUsedChain;

(* Acorn: 02158 *)
PROCEDURE RoundUp (VAR number : CARDINAL; unit : CARDINAL);
BEGIN
    INC (number, unit - 1);
    DEC (number, number MOD unit)
END RoundUp;

(* Acorn: 02176 *)
PROCEDURE RoundDown (VAR number : CARDINAL; unit : CARDINAL);
BEGIN
    DEC (number, number MOD unit)
END RoundDown;

(* Allocates a block with the given fields in its header. Sets *address to its contents, and
   returns its size, which may be more than was asked for. Acorn: 0218B *)
PROCEDURE AllocateBlock (VAR address : ADDRESS; size : CARDINAL; system : BOOLEAN;
                         tag, environment : CARDINAL) : INTEGER;
VAR
    odd : CARDINAL;
    block : HeaderPtr;
    allocated : CARDINAL;
    found : BOOLEAN;
    next : HeaderPtr;
    rest : HeaderPtr;
    freeBefore : HeaderPtr;
    available : CARDINAL;
    nextFree : HeaderPtr;
BEGIN
    IF size # 0 THEN
        odd := size MOD 4;
        IF odd # 0 THEN
            INC (size, 4 - odd)
        END;
        found := FALSE;
        freeBefore := FreeChain;
        block := freeBefore^.NextFree;
        REPEAT
            next := block^.Next;
            IF (next # NIL) AND (ADDRESS (next) <= ADDRESS (block)) THEN
                StoreCorrupted
            END;
            IF NOT (0 IN block^.Info) THEN
                IF next # NIL THEN
                    available := ADDRESS (next) - ADDRESS (block) - HeaderSize
                ELSE
                    available := Top - ADDRESS (block) - HeaderSize
                END;
                IF available >= size THEN
                    found := TRUE
                ELSE
                    freeBefore := block;
                    block := block^.NextFree
                END
            ELSE
                StoreCorrupted
            END
        UNTIL found OR (next = NIL);
        IF found THEN
            IF (next = NIL) AND NOT HasRoomToGrow (block, size) THEN
                RETURN StoreError (5)
            END;
            IF (next = NIL) OR (available - size >= HeaderSize + SmallestBlock) THEN
                rest := ADDRESS (block) + size + HeaderSize;
                rest^.Next := next;
                rest^.NextFree := block^.NextFree;
                block^.Next := rest;
                IF next = NIL THEN
                    CurrentHeapEnd := ADDRESS (rest) + HeaderSize
                END;
                nextFree := rest;
                allocated := size
            ELSE
                nextFree := block^.NextFree;
                allocated := available
            END;
            freeBefore^.NextFree := nextFree;
            SetUsed (block^.Info, TRUE);
            SetSystem (block^.Info, system);
            SetEnvironment (block^.Info, environment);
            SetTag (block^.Info, tag);
            address := ADDRESS (block) + HeaderSize;
            RETURN allocated
        ELSE
            RETURN StoreError (5)
        END
    END;
    RETURN StoreError (6)
END AllocateBlock;

(* The bytes to allocate for a size that a program gave. A negative size asks for that many or, if
   no free block has them, for as many as the largest has. Acorn: 022B3 *)
PROCEDURE SizeWanted (size : INTEGER) : CARDINAL;
VAR
    base : CARDINAL;
    most : CARDINAL;
    size2 : CARDINAL;
    free : CARDINAL;
    largest : CARDINAL;
BEGIN
    IF size < 0 THEN
        most := CARDINAL (ABS (size));
        Measure (base, size2, free, largest);
        IF most > largest THEN
            most := largest
        END;
        RETURN most
    END;
    RETURN size
END SizeWanted;

(* Allocates an entry, and returns its size. Acorn: 022E4 *)
PROCEDURE SystemAllocateModule (VAR address : ADDRESS) : INTEGER;
BEGIN
    RETURN AllocateModule (address)
END SystemAllocateModule;

(* Allocates a block for Panos that stays when programs end. Acorn: 022F1 *)
PROCEDURE SystemAllocate (VAR BlockAddress : ADDRESS; BytesRequired : INTEGER) : INTEGER;
BEGIN
    RETURN AllocateBlock (BlockAddress, SizeWanted (BytesRequired), TRUE, 0, 0)
END SystemAllocate;

(* Allocates a block for Panos that goes when the current program ends. The name is ours.
   Acorn: 0230B *)
PROCEDURE SystemAllocateHere (VAR BlockAddress : ADDRESS; BytesRequired : INTEGER) : INTEGER;
BEGIN
    RETURN AllocateBlock (BlockAddress, SizeWanted (BytesRequired), TRUE, 0, Environment)
END SystemAllocateHere;

(* The same, with a tag. The name is ours. Acorn: 02326 *)
PROCEDURE SystemAllocateWithTag (VAR BlockAddress : ADDRESS; BytesRequired : CARDINAL;
                                 SystemTag : HeapTag) : INTEGER;
BEGIN
    RETURN AllocateBlock (BlockAddress, BytesRequired, TRUE, SystemTag, Environment)
END SystemAllocateWithTag;

(* Allocates a block for a program, with the tag from SetStoreTag. Acorn: 0233E *)
PROCEDURE Allocate(VAR BlockAddress: ADDRESS;
                    Size            : INTEGER ): INTEGER;
BEGIN
    RETURN AllocateBlock (BlockAddress, SizeWanted (Size), FALSE, CurrentTag, Environment)
END Allocate;

(* Acorn: 0235A *)
PROCEDURE AllocateWithTag(VAR BlockAddress: ADDRESS;
                          BytesRequired    : CARDINAL;
                          UserTag          : HeapTag): INTEGER;
BEGIN
    RETURN AllocateBlock (BlockAddress, BytesRequired, FALSE, UserTag, Environment)
END AllocateWithTag;

(* Finds the block whose contents are at an address. Returns false if there is none, or if it is
   free, or if it belongs to a program and not to Panos, or the other way about. Acorn: 02372 *)
PROCEDURE FindBlock (address : ADDRESS; system : BOOLEAN;
                     VAR block, before, freeBefore : HeaderPtr) : BOOLEAN;
VAR
    next : HeaderPtr;
BEGIN
    block := address - HeaderSize;
    IF CARDINAL (block) MOD 4 = 0 THEN
        freeBefore := FreeChain;
        next := freeBefore^.NextFree;
        WHILE (next^.Next # NIL) AND (ADDRESS (next) < ADDRESS (block)) DO
            freeBefore := next;
            next := next^.NextFree
        END;
        IF freeBefore = FreeChain THEN
            before := NIL;
            next := First
        ELSE
            before := freeBefore;
            next := before^.Next
        END;
        LOOP
            IF next = block THEN
                RETURN IsUsed (next^.Info) AND (system = IsSystem (next^.Info))
            ELSIF next = NIL THEN
                RETURN FALSE
            ELSE
                before := next;
                next := next^.Next;
                IF (next # NIL) AND (ADDRESS (next) <= ADDRESS (before)) THEN
                    StoreCorrupted
                END
            END
        END
    ELSE
        RETURN FALSE
    END
END FindBlock;

(* Makes a block free, and joins it to the block on each side if that is free too. Returns the free
   block that it became part of. Acorn: 0241C *)
PROCEDURE Release (block, before, freeBefore : HeaderPtr) : HeaderPtr;
VAR
    released : HeaderPtr;
    next : HeaderPtr;
    nextFree : HeaderPtr;
BEGIN
    next := block^.Next;
    IF NOT IsUsed (next^.Info) THEN
        nextFree := next^.NextFree;
        block^.Next := next^.Next
    ELSE
        nextFree := freeBefore^.NextFree
    END;
    IF before = freeBefore THEN
        released := before;
        released^.Next := block^.Next
    ELSE
        released := block;
        freeBefore^.NextFree := released
    END;
    released^.NextFree := nextFree;
    IF released^.Next = NIL THEN
        CurrentHeapEnd := ADDRESS (released) + HeaderSize
    END;
    RETURN released
END Release;

(* Gives back a block of the heap, or a place for a module table, which is below it. Acorn: 0246D
   *)
PROCEDURE DeallocateBlock (address : ADDRESS; system : BOOLEAN) : INTEGER;
VAR
    block : HeaderPtr;
    before : HeaderPtr;
    freeBefore : HeaderPtr;
BEGIN
    IF address > ADDRESS (First) THEN
        IF FindBlock (address, system, block, before, freeBefore) THEN
            before := Release (block, before, freeBefore);
            RETURN 0
        END;
        RETURN StoreError (7)
    END;
    RETURN DeallocateModule (address, system)
END DeallocateBlock;

(* Acorn: 024AF *)
PROCEDURE Deallocate(BlockAddress: ADDRESS ): INTEGER;
BEGIN
    RETURN DeallocateBlock (BlockAddress, FALSE)
END Deallocate;

(* Gives back a block that belongs to Panos. If it can't, Panos stops. Acorn: 024BD *)
PROCEDURE SystemDeallocate (BlockAddress : ADDRESS);
BEGIN
    IF DeallocateBlock (BlockAddress, TRUE) < 0 THEN
        DescribeUsedChain;
        WriteS ("Failing address = ");
        WriteHex (BlockAddress, 8);
        Writeln;
        Panic ("Store.SystemDeallocate fails")
    END
END SystemDeallocate;

(* Gives back the blocks of the current environment that have a tag.

   FIXED (#61): a tag of Panos's own is compared with the highest of those. It was compared with
   the highest tag of the program, so that most blocks with such a tag were never given back.
   Acorn: 024F2 *)
PROCEDURE DeallocateTagged (tag : CARDINAL; system : BOOLEAN) : INTEGER;
VAR
    block : HeaderPtr;
    before : HeaderPtr;
    freeBefore : HeaderPtr;
BEGIN
    IF system AND (tag > LastSystemTag) OR NOT system AND (tag > LastTag) THEN
        RETURN StoreError (3)
    END;
    IF tag = 0 THEN
        RETURN 0
    END;
    before := NIL;
    freeBefore := FreeChain;
    block := First;
    WHILE block # NIL DO
        IF IsUsed (block^.Info) THEN
            IF (Environment = EnvironmentOf (block^.Info)) AND (tag = TagOf (block^.Info)) AND
                (system =
                IsSystem (block^.Info)) THEN
                freeBefore := Release (block, before, freeBefore);
                before := freeBefore;
                block := before^.Next
            ELSE
                before := block;
                block := block^.Next
            END
        ELSE
            freeBefore := block;
            before := block;
            block := block^.Next
        END
    END;
    RETURN 0
END DeallocateTagged;

(* Acorn: 0256E *)
PROCEDURE DeallocateGroup(Tag: HeapTag ): INTEGER;
BEGIN
    RETURN DeallocateTagged (Tag, FALSE)
END DeallocateGroup;

(* Gives back all the blocks of the current environment. Acorn: 0257C *)
PROCEDURE DeallocateEnvironment;
VAR
    block : HeaderPtr;
    before : HeaderPtr;
    freeBefore : HeaderPtr;
BEGIN
    before := NIL;
    freeBefore := FreeChain;
    block := First;
    WHILE block # NIL DO
        IF IsUsed (block^.Info) THEN
            IF Environment = EnvironmentOf (block^.Info) THEN
                freeBefore := Release (block, before, freeBefore);
                before := freeBefore;
                block := before^.Next
            ELSE
                before := block;
                block := block^.Next
            END
        ELSE
            freeBefore := block;
            before := block;
            block := block^.Next
        END
    END
END DeallocateEnvironment;

(* Finds the block at an address, and checks that "split" is a whole word inside it. Acorn: 025C7
   *)
PROCEDURE FindSplit (address, split : ADDRESS; system : BOOLEAN;
                     VAR block, before, freeBefore : HeaderPtr) : INTEGER;
BEGIN
    IF FindBlock (address, system, block, before, freeBefore) THEN
        IF (split >= address) AND (ADDRESS (block^.Next) >= split) AND (split MOD 4 = 0) THEN
            RETURN 0
        END;
        RETURN StoreError (8)
    END;
    RETURN StoreError (7)
END FindSplit;

(* Gives back the end of a block, from "split". If that is too small to be a block, and the next
   block is in use, nothing changes, but it is not an error.

   FAULT: when the next block is free, it moves down to "split". The free block before it should
       be
   told that in Info, but it is Next that is set. So any used blocks between the two drop out of
   the heap, and can be allocated again while they are in use. The free chain keeps the old
   address. Acorn: 02616 *)
PROCEDURE DeallocateEnd (address, split : ADDRESS; system : BOOLEAN) : INTEGER;
VAR
    rest : HeaderPtr;
    block : HeaderPtr;
    before : HeaderPtr;
    freeBefore : HeaderPtr;
    next : HeaderPtr;
    result : INTEGER;
    header : Header;
BEGIN
    IF address > ADDRESS (First) THEN
        result := FindSplit (address, split, system, block, before, freeBefore);
        IF result < 0 THEN
            RETURN result
        END;
        IF split > address THEN
            next := block^.Next;
            IF split + HeaderSize + SmallestBlock < ADDRESS (next) THEN
                rest := split;
                rest^.Next := next;
                block^.Next := rest;
                rest := Release (rest, block, freeBefore)
            ELSIF NOT IsUsed (next^.Info) THEN
                rest := split;
                header := next^;
                rest^ := header;
                freeBefore^.Next := rest;
                block^.Next := rest;
                IF rest^.Next = NIL THEN
                    CurrentHeapEnd := ADDRESS (rest) + HeaderSize
                END
            END;
            RETURN 0
        ELSE
            RETURN StoreError (6)
        END
    END;
    RETURN StoreError (10)
END DeallocateEnd;

(* Acorn: 026C9 *)
PROCEDURE DeallocateTop(BlockAddress: ADDRESS;
                        SplitAddress: ADDRESS): INTEGER;
BEGIN
    RETURN DeallocateEnd (BlockAddress, SplitAddress, FALSE)
END DeallocateTop;

(* Gives back the end of a block that belongs to Panos. "split" need not be a whole word: a word
   that is partly in use is kept. If it can't, Panos stops. Acorn: 026DA *)
PROCEDURE SystemDeallocateTop (BlockAddress, SplitAddress : ADDRESS);
BEGIN
    RoundUp (SplitAddress, 4);
    IF DeallocateEnd (BlockAddress, SplitAddress, TRUE) < 0 THEN
        Panic ("Store.SystemDeallocateTop fails")
    END
END SystemDeallocateTop;

(* Gives back the start of a block, up to "split", which is then the address of its contents. If
   the start is too small to be a block, the block before gets it. Acorn: 02701 *)
PROCEDURE DeallocateStart (address, split : ADDRESS; system : BOOLEAN) : INTEGER;
VAR
    rest : HeaderPtr;
    block : HeaderPtr;
    before : HeaderPtr;
    freeBefore : HeaderPtr;
    next : HeaderPtr;
    result : INTEGER;
    header : Header;
BEGIN
    IF address > ADDRESS (First) THEN
        result := FindSplit (address, split, system, block, before, freeBefore);
        IF result < 0 THEN
            RETURN result
        END;
        next := block^.Next;
        IF split < ADDRESS (next) THEN
            IF before # NIL THEN
                rest := HeaderPtr (CARDINAL (split) - HeaderSize);
                IF IsUsed (before^.Info) AND (address < ADDRESS (rest) - SmallestBlock) THEN
                    rest^ := block^;
                    block^.Next := rest;
                    rest := Release (block, before, freeBefore)
                ELSE
                    header := block^;
                    rest^ := header;
                    before^.Next := rest
                END;
                RETURN 0
            ELSE
                Panic ("Store: Who's splitting the bitmap?");
                RETURN -1
            END
        END;
        RETURN StoreError (6)
    ELSE
        RETURN StoreError (10)
    END
END DeallocateStart;

(* Acorn: 027BE *)
PROCEDURE DeallocateBottom(BlockAddress: ADDRESS;
                           SplitAddress: ADDRESS): INTEGER;
BEGIN
    RETURN DeallocateStart (BlockAddress, SplitAddress, FALSE)
END DeallocateBottom;

(* The same, for the start of a block. Acorn: 027CF *)
PROCEDURE SystemDeallocateBottom (BlockAddress, SplitAddress : ADDRESS);
BEGIN
    RoundDown (SplitAddress, 4);
    IF BlockAddress # SplitAddress THEN
        IF DeallocateStart (BlockAddress, SplitAddress, TRUE) < 0 THEN
            Panic ("Store.SystemDeallocateBottom fails")
        END
    END
END SystemDeallocateBottom;

(* Starts the heap, and the space for module tables. If the addresses aren't in order, or the heap
   has no room, Panos stops. FAULT: this does not reset the highest system tag. Panos only calls
   it once. Acorn: 027FC *)
PROCEDURE Initialise (firstModule, firstUserModule : CARDINAL; base, end : ADDRESS);
BEGIN
    RoundUp (firstModule, 16);
    RoundUp (base, 4);
    RoundDown (firstUserModule, 16);
    RoundDown (end, 4);
    IF (firstModule < firstUserModule) AND (firstUserModule <= CARDINAL (base)) AND (base < end)
        THEN
        First := base;
        First^.Next := NIL;
        First^.NextFree := HeaderPtr (0);
        FreeHeader.Next := First;
        FreeHeader.NextFree := First;
        FreeChain := ADR (FreeHeader);
        Top := end;
        Size := end - base;
        HeapEndIsSet := FALSE;
        Limit := base;
        LastTag := 0;
        CurrentTag := LastTag;
        Environment := 0;
        CurrentHeapEnd := base + HeaderSize;
        InitialiseModules (firstModule, firstUserModule);
        DeclarePanosData ("Store", "CurrentHeapEnd", ADR (CurrentHeapEnd))
    ELSE
        InitialisationFails (StoreText, "Bad arguments to Initialise")
    END
END Initialise;

(* The entry after a used one. It passes over 32 at once if the map shows that all are in use.
   Acorn: 028B0 *)
PROCEDURE AfterUsed (entry : CARDINAL) : CARDINAL;
BEGIN
    IF (entry MOD 32 = 0) AND (Used^ [entry DIV 32] = {0..31}) THEN
        RETURN entry + 32
    END;
    RETURN entry + 1
END AfterUsed;

(* The first free entry at or after this one, or entry_count. Acorn: 028E6 *)
PROCEDURE FindFreeEntry (entry : CARDINAL) : CARDINAL;
BEGIN
    WHILE entry < Entries DO
        IF In (entry, Used^) THEN
            entry := AfterUsed (entry)
        ELSE
            RETURN entry
        END
    END;
    RETURN Entries
END FindFreeEntry;

(* Allocates an entry, and returns its size. Acorn: 02918 *)
PROCEDURE AllocateModule (VAR address : ADDRESS) : INTEGER;
VAR
    entry : CARDINAL;
BEGIN
    entry := FirstFree;
    IF entry < Entries THEN
        Incl (Used^, entry);
        FirstFree := FindFreeEntry (entry + 1);
        address := ADDRESS (entry * ModuleSize + CARDINAL (ModulesBase));
        RETURN ModuleSize
    END;
    RETURN StoreError (9)
END AllocateModule;

(* Is there an entry at exactly this address? If so, sets *entry to its number. Acorn: 0295C *)
PROCEDURE FindEntry (address : ADDRESS; VAR entry : CARDINAL) : BOOLEAN;
VAR
    offset : ADDRESS;
BEGIN
    IF address >= ModulesBase THEN
        offset := address - ModulesBase;
        IF offset MOD ModuleSize = 0 THEN
            entry := offset DIV ModuleSize;
            RETURN entry < Entries
        END;
        RETURN FALSE
    END;
    RETURN FALSE
END FindEntry;

(* Gives back an entry. Only Panos can do that. Acorn: 0299F *)
PROCEDURE DeallocateModule (address : ADDRESS; system : BOOLEAN) : INTEGER;
VAR
    entry : CARDINAL;
BEGIN
    IF system AND FindEntry (address, entry) AND In (entry, Used^) THEN
        Excl (Used^, entry);
        IF entry < FirstFree THEN
            FirstFree := entry
        END;
        RETURN 0
    END;
    RETURN StoreError (7)
END DeallocateModule;

(* Finds how many bytes are free, and how many are in the largest free space. Acorn: 02A0C *)
PROCEDURE MeasureModules (VAR free, largest : CARDINAL);
VAR
    entry : CARDINAL;
    run : CARDINAL;
    total : CARDINAL;
    longest : CARDINAL;

    (* Ends a run of free entries. Acorn: 029ED *)
    PROCEDURE EndRun;
    BEGIN
            INC (total, run);
            IF run > longest THEN
                longest := run
            END;
            run := 0
    END EndRun;

BEGIN
    entry := FirstFree;
    run := 0;
    total := 0;
    longest := 0;
    WHILE entry < Entries DO
        IF In (entry, Used^) THEN
            EndRun;
            entry := AfterUsed (entry)
        ELSE
            INC (run);
            INC (entry)
        END
    END;
    EndRun;
    free := total * ModuleSize;
    largest := longest * ModuleSize
END MeasureModules;

(* Writes a line about each run of used or free entries. Acorn: 02AA1 *)
PROCEDURE DescribeModules;
VAR
    entry : CARDINAL;
    start : CARDINAL;

    (* Writes the address and length of a run. Acorn: 02A65 *)
    PROCEDURE DescribeRun (first, end : CARDINAL);
    BEGIN
            WriteS ("Base=");
            WriteHex (first * ModuleSize + ModulesBase, 6);
            WriteS (" Length=");
            WriteHex ((end - first) * ModuleSize, 6)
    END DescribeRun;

BEGIN
    WriteS ("Module Table:*N");
    entry := 0;
    WHILE entry < Entries DO
        start := entry;
        IF In (entry, Used^) THEN
            REPEAT
                INC (entry)
            UNTIL (entry >= Entries) OR NOT In (entry, Used^);
            DescribeRun (start, entry);
            WriteS (" Used*N")
        ELSE
            REPEAT
                INC (entry)
            UNTIL (entry >= Entries) OR In (entry, Used^);
            DescribeRun (start, entry);
            WriteS (" Free*N")
        END
    END
END DescribeModules;

(* Makes the map, with every entry free. The heap must be ready. If there is no room, Panos stops.
   Acorn: 02B28 *)
PROCEDURE InitialiseModules (base, end : ADDRESS);
VAR
    i : CARDINAL;
    words : CARDINAL;
    bytes : CARDINAL;
BEGIN
    ModulesEnd := end;
    ModulesBase := base;
    Entries := (ModulesEnd - ModulesBase) DIV ModuleSize;
    IF Entries # 0 THEN
        words := Entries DIV 32;
        IF Entries MOD 32 # 0 THEN
            INC (words)
        END;
        bytes := words * 4;
        IF SystemAllocate (Used, bytes) >= 0 THEN
            FOR i := 0 TO words - 1 DO
                Used^ [i] := {}
            END;
            FirstFree := 0
        ELSE
            InitialisationFails (StoreText, "can't allocate module table bitmap")
        END
    ELSE
        InitialisationFails (StoreText, "no space for module table")
    END
END InitialiseModules;

END Store.
