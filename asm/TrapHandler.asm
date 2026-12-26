; TrapHandler - what takes traps and events, runs programs, and gets their calls to Panos's procedures.
;
; This is module 29 of Panos 1.40. The assembler module DirtyHandler of 0.12 did some of this. Most names
; are ours.
;
; Panos runs in user mode, on the program's stack or on one of its own. To get to supervisor mode and back
; it has SVCs of its own, 100 to 105, whose code is here.
;
; Area 5, Tables, at Acorn: 17BFC
; Area 3, TrapSpace, at Acorn: 1CD90
; Area 4, EventSpace, at Acorn: 1DD90

        MODULE  TrapHandler

        EXPORTC _TrapHandler
        EXPORTC Intercept
        EXPORTC StartTraps
        EXPORTC LeavePanos
        EXPORTC CallersModule
        EXPORTC CallersThirdWord
        EXPORTC SetProcDebug
        EXPORTC CallHelpProc
        EXPORTC CallNameProc
        EXPORTC CallPlainProc
        EXPORTC CallInfoProc
        EXPORTC CallFoundProc
        EXPORTC RunProgram
        EXPORTC CallCommandProc
        EXPORTC ReturnFromProgram
        EXPORTC Resume
        EXPORTC SignalError
        EXPORTC Signal
        EXPORTC CallConditionProc
        EXPORTC SetEventQueue
        EXPORTC ControlEvent
        EXPORTC EventsEnabled
        EXPORTC EventsSignalled
        EXPORTC FlushEvents
        EXPORTC NextEvent
        EXPORTC CallEventProc

        IMPORTC Handler_EventHappened = 'Handler'.'EventHappened'
        IMPORTC Handler_ServeEvents = 'Handler'.'ServeEvents'
        IMPORTC Handler_Signalled = 'Handler'.'Signalled'
        IMPORTC Handler_EventWaiting = 'Handler'.'EventWaiting'
        IMPORTC Failures_NoStart = 'Failures'.'InitialisationFails'
        IMPORTC Failures_Panic = 'Failures'.'Panic'
        IMPORTC Debug_WriteS = 'Debug'.'WriteS'
        IMPORTC Debug_WriteH = 'Debug'.'WriteH'
        IMPORT  LinkTable_Procs
        IMPORT  LinkTable_Words
        IMPORT  EndOfPanos                      ; in SYSTEM

; A program's environment: the type UsersEnvironment of Handler
E_Validity      EQU     0
E_PC            EQU     4
E_SP            EQU     8
E_FP            EQU     12
E_PSR           EQU     16
E_MOD           EQU     20
E_R0            EQU     24
E_R1            EQU     28
E_R2            EQU     32
E_R3            EQU     36
E_R4            EQU     40
E_R5            EQU     44
E_R6            EQU     48
E_R7            EQU     52
E_F0            EQU     56
E_F2            EQU     64
E_F4            EQU     72
E_F6            EQU     80
E_FSR           EQU     88

; The stack in Event
V_Y             EQU     12
V_X             EQU     16
V_event         EQU     20
V_kind          EQU     21                      ; ours, in bytes that aren't used
V_serve         EQU     22
V_MOD           EQU     28
V_PSR           EQU     30

; What LinkTable puts at the bottom of memory
PCBounds        EQU     #x300                   ; the highest and the lowest PC of a call
MODBounds       EQU     #x308                   ; the same for its MOD
LastCall        EQU     #x310

; Panos's own SVCs
S_ToProgram     EQU     100
S_GoOn          EQU     101
S_Next          EQU     102
S_Flush         EQU     103
S_Signal        EQU     104
S_StopTrace     EQU     105

; The kernel's
K_Byte          EQU     6                       ; OSBYTE
K_End           EQU     17
K_SetEvent      EQU     30                      ; R2 is the procedure for event R1
K_SetTraps      EQU     40                      ; R1 is the table of traps
K_Privilege     EQU     55

; The parameters of a call, after Intercept's frame
I_words         EQU     12

        AREADEF code_frame, [CODE, READ, PIC], DOUBLE
        AREADEF data_frame, [DATA], DOUBLE
        AREADEF Tables, [DATA, READ], DOUBLE
        AREADEF EventSpace, [DATA], DOUBLE      ; the assembler puts these two the other way round
        AREADEF TrapSpace, [DATA], DOUBLE

        AREA    TrapSpace
TrapStore
        ALLOCB  4096
        AREA    EventSpace
EventStore
        ALLOCB  3072

        AREA    data_frame
        EXPORT  data
data
        DEFSB   data
        DCD     0, 0, 0
InPanos         EQU     12                      ; 0 while a program runs
        DCW     1
TraceToGive     EQU     14                      ; the T and P flags of a program that called Panos
        DCW     0
Spare           EQU     16                      ; nothing uses this, but it is kept with the next
        DCW     0
Calling         EQU     18                      ; what is running: 0 for a program, 1 for one of its
        DCW     -3                              ; procedures, -1 for one for events, -2 a condition handler
EventWaiting    EQU     20                      ; where Handler says that an event is an error
        DCD     0
ProcSP          EQU     24                      ; SP when a program's procedure was called
        DCD     0
ProgramSP       EQU     28                      ; the same for a program
        DCD     0
ProgramEnd      EQU     32                      ; where to go when it ends
        DCD     0
OldR0           EQU     36                      ; the program's, when it called Panos
        DCD     0
OldR1           EQU     40
        DCD     0
EventsOn        EQU     44                      ; a bit for each kind
        DCW     0
EventsAsErrors  EQU     46
        DCW     0
QueueFree       EQU     48                      ; in long words
        DCW     0
QueueSize       EQU     50
        DCW     0
Queue           EQU     52
        DCD     0
QueueBytes      EQU     56
        DCD     0
QueueIn         EQU     60                      ; where the next goes, from the queue's start
        DCD     0
QueueOut        EQU     64
        DCD     0
Pulses          EQU     68                      ; how many of the screen's events wait
        DCD     0
Lost            EQU     72                      ; how many events didn't fit
        DCD     0
EventStack      EQU     76                      ; the ends of these two
        DCD     0
KernelSP        EQU     80
        DCD     0
DebugLevel      EQU     84                      ; not 0 to show each call
        DCD     0
TrapStack       EQU     88
        DCD     0
Message         EQU     92
        DCS     "Exception (xxx) in supervisor mode: PC=........, MOD=...."
        DCB     0, 0
M_cause         EQU     104
M_PC            EQU     132
M_MOD           EQU     146
ProcTable       EQU     152                     ; LinkTable's
        DCD     0
ImageEnd        EQU     156                     ; nothing uses this
        DCD     0
WordTable       EQU     160
        DCD     0

        AREA    Tables
FirstTraps                                      ; while Panos starts
        CDESC   Ignore                          ; NVI
        CDESC   Ignore                          ; NMI
        CDESC   FirstTrap                       ; ABT
        CDESC   FirstTrap                       ; FPU
        CDESC   FirstTrap                       ; ILL
        CDESC   FirstSVC                        ; SVC
        CDESC   FirstTrap                       ; DVZ
        CDESC   FirstTrap                       ; FLG
        CDESC   FirstTrap                       ; BPT
        CDESC   FirstTrap                       ; TRC
        CDESC   FirstTrap                       ; UND
Traps                                           ; and after that
        CDESC   Ignore
        CDESC   Ignore
        CDESC   TrapABT
        CDESC   TrapFPU
        CDESC   TrapILL
        CDESC   TrapSVC
        CDESC   TrapDVZ
        CDESC   TrapFLG
        CDESC   TrapBPT
        CDESC   TrapTRC
        CDESC   TrapUND
EventDescriptor
        CDESC   Event

        AREA    code_frame

;------------------------------------------------------------------------------
; An event. The processor is in supervisor mode, and events are off.
; Its kind is its number, up to 9, or 11 for any other. Kind 10 says that events are lost. If the program is
; running, and isn't in a procedure that Panos has called, the event is dealt with at once.
; FIXED (#85): the kinds 10 and 11 are the same as in Handler. They were the other way round.
; FIXED (#86): an event only goes in the queue if EventHappened says so. The answer was kept in the wrong place,
; and every event that was turned on went in.
; FIXED (#87): when the queue is full, the newest events are lost, and counted. They went over the oldest.
; FIXED (#115): the screen's event is in the queue only once, with a count. The count was always 0, and each
; took a place.
; Acorn: 0B1EC
Event
        MOVD    R1, TOS
        MOVB    V_event(SP), R1
        CMPB    R1, =9
        BLS     E_known
        MOVB    =11, R1
E_known
        MOVB    R1, V_kind(SP)
        TBITB   R1, EventsOn(SB)
        BFS     E_wanted
E_queue
        CMPW    QueueFree(SB), QueueSize(SB)    ; is anything in the queue?
        BNE     E_serve
        MOVD    TOS, R1
        ADJSPB  =-20
        NOP                                     ; (the 32016 needs this before RETT)
        RETT    0
E_wanted
        SAVE    [R0, R2, R3]
        MOVZBD  R1, TOS
        CXP     Handler_EventHappened
        MOVB    R0, V_serve+12(SP)              ; the three registers are still on the stack
        RESTORE [R0, R2, R3]
        MOVZBD  V_kind(SP), R1
        CMPQB   =4, R1                          ; the screen: only counted if the queue has one
        BNE     E_noPulse
        CMPQD   =0, Pulses(SB)
        BEQ     E_noPulse
        ADDQD   =1, Pulses(SB)
        BISPSRW =#x800
        BR      E_serve
E_noPulse
        CMPQB   =0, V_serve(SP)
        BEQ     E_queue                         ; nothing waits for it
        CMPQW   =1, QueueFree(SB)
        BLO     E_store
        BHI     E_lose                          ; no places at all
        TBITB   =10, EventsOn(SB)               ; one place: use it to say that some are lost
        BFC     E_store
        CMPQD   =0, Lost(SB)
        BNE     E_store
        ADDQW   =-1, QueueFree(SB)
        MOVD    QueueIn(SB), R1
        MOVD    R1, TOS
        ADDQD   =4, R1
        MODD    QueueBytes(SB), R1
        MOVD    R1, QueueIn(SB)
        MOVD    TOS, R1
        ADDD    Queue(SB), R1
        MOVZWD  =#xFFFF800A, 0(R1)
        BR      E_count
E_lose
        CMPQD   =0, Lost(SB)                    ; only counted if the queue has the event that says so
        BEQ     E_lost
E_count
        ADDQD   =1, Lost(SB)
E_lost
        MOVB    =10, V_kind(SP)
        BISPSRW =#x800
        BR      E_serve
E_store
        CMPQB   =4, V_kind(SP)
        BNE     E_place
        MOVQD   =1, Pulses(SB)                  ; the first of the screen's
E_place
        ADDQW   =-1, QueueFree(SB)              ; a long word in the queue: kind, number, X, Y
        MOVD    QueueIn(SB), R1
        MOVD    R1, TOS
        ADDQD   =4, R1
        MODD    QueueBytes(SB), R1
        MOVD    R1, QueueIn(SB)
        MOVD    TOS, R1
        ADDD    Queue(SB), R1
        BISPSRW =#x800
        MOVB    V_kind(SP), 0(R1)
        MOVB    V_event(SP), 1(R1)
        MOVB    V_X(SP), 2(R1)
        MOVB    V_Y(SP), 3(R1)
E_serve
        CMPQW   =0, InPanos(SB)
        BNE     E_done
        TBITB   =8, V_PSR(SP)                   ; in supervisor mode, it has to wait
        BFC     E_done
        CMPW    V_MOD(SP), EventDescriptor      ; so it has if the PC is in this module
        BEQ     E_done
        CHECKW  R1, @MODBounds, V_MOD(SP)       ; or in LinkTable's bytes for calls
        BFC     E_done
        CMPW    Calling(SB), =0                 ; in a procedure that Panos has called,
        BEQ     E_now
        TBITB   V_kind(SP), EventsAsErrors(SB)  ; only those that are errors go on
        BFC     E_done
E_now
        ADDR    -92(EventStack(SB)), R1         ; where the event stack will have the place
        MOVD    TOS, E_R1(R1)
        ADJSPB  =-20                            ; drops the kernel's call and Y, X, number
        SPRD    FP, E_FP(R1)
        MOVD    TOS, E_PC(R1)
        MOVZWD  TOS, E_MOD(R1)
        ANDW    =#x4FF, TOS
        MOVW    TOS, E_PSR(R1)
        BSR     SaveRegisters
        BISPSRW =#x300                          ; to user mode and the program's stack
        ADDR    TOS, E_SP(R1)
        MOVD    =#x3FFFFF, E_Validity(R1)
        LPRD    SP, R1                          ; and then to the event stack
        MOVD    R1, TOS
        MOVQW   =1, InPanos(SB)
        CXP     Handler_ServeEvents             ; this doesn't return: it ends with SVC 101
E_done
        MOVD    TOS, R1
        ADJSPB  =-20
        NOP
        RETT    0

;------------------------------------------------------------------------------
; SVC 101: goes on with a program. R1 has the address of its environment, which can be that of another
; place. If it has no flags, they are 0.
; Acorn: 0B30C
GoOn
        MOVD    TOS, R1
        ADJSPB  =-8                             ; drops where the SVC was
        TBITB   =3, E_Validity(R1)
        BFS     G_flags
        MOVQW   =0, R0
        BR      G_ready
G_flags
        MOVW    E_PSR(R1), R0
        ANDW    =#x4FF, R0
G_ready
        ORW     =#xB00, R0                      ; user mode, its own stack, and events on
        MOVW    R0, TOS
        MOVW    E_MOD(R1), TOS
        MOVD    E_PC(R1), TOS
        LPRD    FP, E_FP(R1)
        BISPSRW =#x200
        LPRD    SP, E_SP(R1)
        BICPSRW =#x200
        BSR     LoadRegisters
        CMPQW   =0, Calling(SB)
        BNE     G_go
        BICPSRW =#x800
        CMPW    QueueFree(SB), QueueSize(SB)    ; events that came while Panos was busy
        BNE     G_events
G_go
        MOVD    E_R1(R1), R1
        MOVQW   =0, InPanos(SB)
        RETT    0
G_events
        BISPSRW =#x800
        ADJSPB  =-8
        BISPSRW =#x200
        LPRD    SP, EventStack(SB)
        ADJSPB  =92
        ADDR    TOS, R2
        MOVD    R2, TOS
        ADDR    @#x17, R0
        MOVSD
        LPRD    FP, =0
        BISPSRW =#xB00
        CXP     Handler_ServeEvents

;------------------------------------------------------------------------------
; Gets all the registers but SP, FP and R1 from the environment at R1. Acorn: 0B37E
LoadRegisters
        MOVD    E_R0(R1), R0
        MOVD    E_R2(R1), R2
        MOVD    E_R3(R1), R3
        MOVD    E_R4(R1), R4
        MOVD    E_R5(R1), R5
        MOVD    E_R6(R1), R6
        MOVD    E_R7(R1), R7
        MOVL    E_F0(R1), F0
        MOVL    E_F2(R1), F2
        MOVL    E_F4(R1), F4
        MOVL    E_F6(R1), F6
        LFSR    E_FSR(R1)
        RET     0

;------------------------------------------------------------------------------
; SVC 103: forgets the events that R1 has a bit for. Going from the newest to the oldest, it closes the gaps.
; Acorn: 0B3AD
Flush
        ENTER   [R0, R1, R2, R3, R4, R5, R6], 0
        MOVD    4(FP), R6                       ; R1, which is still on the stack
        BICPSRW =#x800
        MOVZWD  QueueSize(SB), R0
        SUBW    QueueFree(SB), R0
        MOVD    QueueIn(SB), R1
        BISPSRW =#x800
        ADDQD   =1, R0                          ; one more than are in the queue, for ACBD
        MOVD    QueueBytes(SB), R3
        MOVD    R1, R2
        MOVD    Queue(SB), R4
        MOVQD   =0, R5
        BR      F_next
F_look
        TBITB   R4[R1:B], R6                    ; is it one of these?
        BFS     F_drop
        ADDQD   =-4, R2
        ADDD    R3, R2
        MODD    R3, R2
        MOVD    R4[R1:B], R4[R2:B]
        ADDQD   =-1, R5                         ; one that stays
F_drop
        ADDQD   =1, R5
F_next
        ADDQD   =-4, R1
        ADDD    R3, R1
        MODD    R3, R1
        ACBD    =-1, R0, F_look
        BICPSRW =#x800
        MOVD    R2, QueueOut(SB)
        ADDW    R5, QueueFree(SB)
        TBITD   =4, R6
        BFC     F_noPulse
        MOVQD   =0, Pulses(SB)
F_noPulse
        TBITD   =10, R6
        BFC     F_done
        MOVQD   =0, Lost(SB)                    ; what says that some are lost has gone too
F_done
        BISPSRW =#x800
        EXIT    [R0, R1, R2, R3, R4, R5, R6]
F_back
        MOVD    TOS, R1
        RETT    0

;------------------------------------------------------------------------------
; SVC 102: gives Handler the next event, or goes on with the program, whose environment is at R1, if there is
; none. R0 has the event's kind, and R1, R2 and R3 its number, X and Y.
; Acorn: 0B406
Next
        MOVD    TOS, R1
        BSR     LoadRegisters                   ; the program's, in case there is none
        BICPSRW =#x800
        CMPW    QueueFree(SB), QueueSize(SB)
        BNE     N_event
        MOVW    =#xB00, 6(SP)                   ; user mode, its own stack, and events on
        TBITB   =3, E_Validity(R1)
        BFC     N_noFlags
        ORW     E_PSR(R1), 6(SP)
N_noFlags
        MOVW    E_MOD(R1), 4(SP)
        MOVD    E_PC(R1), 0(SP)
        LPRD    FP, E_FP(R1)
        BISPSRW =#x200
        LPRD    SP, E_SP(R1)
        BICPSRW =#x200
        MOVD    E_R1(R1), R1
        MOVQW   =0, InPanos(SB)
        RETT    0
N_event
        MOVD    QueueOut(SB), R1
        MOVD    R1, TOS
        ADDQD   =4, R1
        MODD    QueueBytes(SB), R1
        MOVD    R1, QueueOut(SB)
        MOVD    TOS, R1
        ADDD    Queue(SB), R1
        ADDQW   =1, QueueFree(SB)
        MOVD    0(R1), TOS
        MOVZBD  TOS, R0
N_case
        CASEB   N_places[R0:B]
N_places
        DCB     N_plain-N_case
        DCB     N_plain-N_case
        DCB     N_plain-N_case
        DCB     N_plain-N_case
        DCB     N_pulses-N_case
        DCB     N_plain-N_case
        DCB     N_plain-N_case
        DCB     N_plain-N_case
        DCB     N_plain-N_case
        DCB     N_plain-N_case
        DCB     N_lost-N_case
        DCB     N_plain-N_case
N_lost
        MOVD    Lost(SB), R2                    ; some are lost: R2 is how many
        MOVQD   =0, Lost(SB)
        BISPSRW =#x800
        MOVZBD  TOS, R1
        ADJSPB  =-2
        RETT    0
N_pulses
        MOVD    Pulses(SB), R2                  ; those of the screen: R2 is how many
        MOVQD   =0, Pulses(SB)
        BISPSRW =#x800
        MOVD    R0, R1
        MOVQD   =0, R3
        ADJSPB  =-3
        NOP
        RETT    0
N_plain
        BISPSRW =#x800
        MOVZBD  TOS, R1
        MOVZBD  TOS, R2
        MOVZBD  TOS, R3
        NOP
        RETT    0

;------------------------------------------------------------------------------
; SVC 100: goes to a program. R3 has the address of three words: its SP, FP and PC. R2 has its MOD, and
; flags to add in its other half. If events are waiting, they come first.
; Acorn: 0B4AA
ToProgram
        MOVD    TOS, R1
        MOVD    8(R3), 0(SP)
        MOVW    R2, 4(SP)
        ORD     R2, 4(SP)
        LPRD    FP, 4(R3)
        BISPSRW =#x200
        LPRD    SP, 0(R3)
        BICPSRW =#xA00
        CMPW    QueueFree(SB), QueueSize(SB)
        BEQ     P_go
        CMPQW   =0, Calling(SB)                 ; the program itself
        BEQ     P_events
        CMPQB   =0, 0(EventWaiting(SB))         ; one of its procedures: is there an error for it?
        BEQ     P_go
P_events
        BISPSRW =#x800
        ADDR    -92(EventStack(SB)), R2
        MOVD    R1, E_R1(R2)
        MOVD    R0, E_R0(R2)
        ADDR    0(FP), E_FP(R2)
        BISPSRW =#x200
        ADDR    TOS, E_SP(R2)
        BICPSRW =#x200
        MOVD    TOS, E_PC(R2)
        MOVZWD  TOS, E_MOD(R2)
        MOVZWD  TOS, E_PSR(R2)
        MOVD    R4, E_R4(R2)
        MOVD    R5, E_R5(R2)
        MOVD    R6, E_R6(R2)
        MOVD    R7, E_R7(R2)
        ADDR    @#x1E7F, E_Validity(R2)         ; all but the floating-point registers
        BISPSRW =#xB00
        LPRD    SP, R2
        MOVD    R2, TOS
        CXP     Handler_ServeEvents
P_go
        MOVQW   =0, InPanos(SB)
        NOP
        RETT    0

;------------------------------------------------------------------------------
; SVC 104: signals error R1 for the environment at R2. Handler works on the trap stack, in user mode.
; Acorn: 0B522
SignalNow
        MOVD    R2, R1
        ADDR    -92(TrapStack(SB)), R2
        MOVD    R2, R3
        ADDR    @#x17, R0
        MOVSD
        MOVD    TOS, R1
        ADJSPB  =-8
        BISPSRW =#x200
        LPRD    SP, R3
        MOVD    R3, TOS
        MOVD    R1, TOS
        BISPSRW =#x900
        MOVQW   =1, InPanos(SB)
        CXP     Handler_Signalled

;------------------------------------------------------------------------------
; SVC 105: Panos goes on without tracing, when a program has ended. Acorn: 0B54A
StopTrace
        MOVD    TOS, R1
        BICW    =#x402, 6(SP)                   ; T and P
        NOP
        RETT    0

;------------------------------------------------------------------------------
; An interrupt that nothing uses. Acorn: 0B554
Ignore
        RETT    0

;------------------------------------------------------------------------------
; An SVC while Panos starts. The only one that is expected is the SVC 105 in StartTraps. After it, traps
; come to the other procedures here.
; Acorn: 0B556
FirstSVC
        CMPB    1(0(SP)), =105
        BEQ     TakeTraps
; Any other trap while Panos starts. Acorn: 0B55D
FirstTrap
        MOVZBD  FirstText, TOS
        ADDR    FirstText+1, TOS
        MOVZBD  FirstWhere, TOS
        ADDR    FirstWhere+1, TOS
        CXP     Failures_NoStart
FirstText
        DCS     "unexpected exception", 0
FirstWhere
        DCS     "MCHandler", 0
TakeTraps
        ADDQD   =2, TOS
        ADDR    8(SP), KernelSP(SB)             ; the kernel's stack, as it is without this
        SAVE    [R0, R1, R2, R3, R4, R5, R6, R7]
        ADDR    Traps, R1
        SVC                                     ; the table of traps
        DCB     K_SetTraps
        ADDR    @#x4, R0
T_next
        MOVZBD  KeptCalls-1[R0:B], R1
        MOVQB   =1, R2
        SVC                                     ; only for supervisor mode from now on
        DCB     K_Privilege
        ACBD    =-1, R0, T_next
        RESTORE [R0, R1, R2, R3, R4, R5, R6, R7]
        RETT    0
; The kernel's calls that a program may not make
KeptCalls
        DCB     #x33
        DCB     #x28
        DCB     #x11
        DCB     #x20

;------------------------------------------------------------------------------
; The processor's traps, with a number for each. Acorn: 0B5B4 to 0B5D3
TrapABT
        MOVQD   =2, TOS
        BR      Trap
TrapFPU
        MOVQD   =3, TOS
        BR      Trap
TrapILL
        MOVQD   =4, TOS
        BR      Trap
TrapDVZ
        MOVQD   =6, TOS
        BR      Trap
TrapFLG
        MOVQD   =7, TOS
        BR      Trap
TrapBPT
        ADDR    @#x8, TOS
        BR      Trap
TrapUND
        ADDR    @#xA, TOS
        BR      Trap

;------------------------------------------------------------------------------
; A trace trap. If a program that is being traced has just called Panos, tracing stops until Panos goes back
; to it.
; Acorn: 0B5D9
TrapTRC
        MOVD    R0, TOS
        ADDR    2(4(SP)), R0                    ; the PC, after a CXP
        CHECKD  R0, @PCBounds, R0
        BFS     R_program
        CHECKW  R0, @MODBounds, 8(SP)
        BFS     R_program
        BICW    =#x402, 10(SP)                  ; T and P
        MOVW    =#x402, TraceToGive(SB)
        MOVD    TOS, R0
        RETT    0
R_program
        MOVD    TOS, R0
        ADDR    @#x9, TOS
        BR      Trap

;------------------------------------------------------------------------------
; The numbers of Panos's own SVCs: the highest and the lowest
OurCalls
        DCD     #x69
        DCD     #x64
; A program's SVC. Those of Panos go to where they are done, and any other is a trap.
; Acorn: 0B60C
TrapSVC
        MOVD    R1, TOS
        MOVZBD  1(4(SP)), R1                    ; the call's number, after the SVC
        CMPQB   =0, R1
        BNE     S_number
        MOVB    R0, R1                          ; or in R0, if that is 0
S_number
        MOVD    R0, TOS
        MOVD    R1, R0
        CHECKD  R1, OurCalls, R0
        BFS     S_other
        MOVD    TOS, R0
        ADDQD   =2, 4(SP)
S_case
        CASEW   S_places[R1:W]
S_places
        DCW     ToProgram-S_case
        DCW     GoOn-S_case
        DCW     Next-S_case
        DCW     Flush-S_case
        DCW     SignalNow-S_case
        DCW     StopTrace-S_case
S_other
        MOVD    R0, R1                          ; SVC 17 with the right two numbers ends Panos
        MOVD    TOS, R0
        CMPB    =17, R1
        BNE     S_trap
        CMPD    0(SP), =#x1D3E5A7D
        BNE     S_trap
        CMPD    R2, =#xD2E4A6D8
        BNE     S_trap
        ADDR    @#x11, R1
        MOVQB   =1, R2
        SVC
        DCB     K_Privilege
        CMPQD   =0, KernelSP(SB)
        BNE     S_leave
        ADJSPB  =-12
        BR      S_end
S_leave
        LPRD    SP, KernelSP(SB)
S_end
        SVC
        DCB     K_End
        BPT
S_trap
        MOVD    TOS, R1
        MOVQD   =5, TOS
        BR      Trap

;------------------------------------------------------------------------------
; A trap. Its number is on the stack. In supervisor mode, it is a mistake in Panos.
; Acorn: 0B671
Trap
        TBITB   =8, 10(SP)
        BFS     UserTrap
        MOVD    TOS, R1
T_cause
        MOVD    CauseNames-8[R1:D], M_cause(SB)
        ADDR    @#x20, R1
        ADDR    M_PC(SB), R2
        MOVD    0(SP), R3
        BSR     Hex
        ADDR    @#x10, R1
        ADDR    M_MOD(SB), R2
        MOVW    4(SP), R3
        BSR     Hex
        MOVZBD  Message(SB), TOS
        ADDR    Message+1(SB), TOS
        CXP     Failures_Panic
CauseNames
        DCB     'ABT)'
        DCB     'FPU)'
        DCB     'ILL)'
        DCB     'SVC)'
        DCB     'DVZ)'
        DCB     'FLG)'
        DCB     'BPT)'
        DCB     'TRC)'
        DCB     'UND)'

;------------------------------------------------------------------------------
; Writes a number in hexadecimal. R1 is how many bits, R2 where to write, and R3 the number. Acorn: 0B6C7
Hex
        ADDR    -4(R1), R4
        EXTB    R4, R3, R0, 4
        ADDB    =48, R0
        CMPB    R0, =57
        BLS     H_digit
        ADDQB   =7, R0
H_digit
        MOVB    R0, 0(R2)
        ADDQD   =1, R2
        ACBD    =-4, R1, Hex
        RET     0

;------------------------------------------------------------------------------
; A trap in a program is signalled as an error, whose code has the trap's number. Acorn: 0B6E2
UserTrap
        ORD     =#xF0000E00, TOS
        MOVD    R1, TOS                         ; R1's old value is below the trap's number
        ADDR    -92(TrapStack(SB)), R1
        MOVD    TOS, E_R1(R1)
        BSR     SaveRegisters
        MOVD    TOS, R2
        MOVD    TOS, E_PC(R1)
        MOVZWD  TOS, E_MOD(R1)
        ANDW    =#x4FF, TOS
        MOVZWD  TOS, E_PSR(R1)
        SPRD    FP, E_FP(R1)
        BISPSRW =#x200
        ADDR    TOS, E_SP(R1)
        LPRD    SP, R1
        MOVD    R1, TOS
        MOVD    R2, TOS
        LPRD    FP, =0
        BISPSRW =#xB00
        MOVQW   =1, InPanos(SB)
        CXP     Handler_Signalled

;------------------------------------------------------------------------------
; Keeps the registers in the environment at R1, but not PC, SP, FP, PSR, MOD and R1. Acorn: 0B725
SaveRegisters
        SFSR    E_FSR(R1)
        MOVL    F0, E_F0(R1)
        MOVL    F2, E_F2(R1)
        MOVL    F4, E_F4(R1)
        MOVL    F6, E_F6(R1)
        MOVD    R0, E_R0(R1)
        MOVD    R2, E_R2(R1)
        MOVD    R3, E_R3(R1)
        MOVD    R4, E_R4(R1)
        MOVD    R5, E_R5(R1)
        MOVD    R6, E_R6(R1)
        MOVD    R7, E_R7(R1)
        RET     0

;------------------------------------------------------------------------------
; What was called isn't one of Panos's calls. Acorn: 0B754
BadCall
        MOVZBD  BadCallText, TOS
        ADDR    BadCallText+1, TOS
        CXP     Failures_Panic
BadCallText
        DCS     "Call to Intercept from invalid state"

;------------------------------------------------------------------------------
; Every call of Panos by a program comes here: see LinkTable. The stack has two return addresses: that of the
; CXP among LinkTable's bytes, which tells the call's number, and the program's.
; Acorn: 0B782
Intercept
        MOVQW   =1, InPanos(SB)
        MOVD    R0, OldR0(SB)
        MOVD    R1, OldR1(SB)
        SPRW    UPSR, 14(SP)                    ; the flags, beside the program's MOD
        ORW     TraceToGive(SB), 14(SP)         ; and T and P, if it is traced
        MOVQW   =0, TraceToGive(SB)
        CHECKD  R0, @PCBounds, TOS              ; which byte
        BFS     BadCall
        MOVQW   =0, 2(SP)
        CHECKD  R1, @MODBounds, TOS             ; which of the 16 modules
        BFS     BadCall
        ADDD    R0, R0                          ; times 16
        ADDD    R0, R0
        ADDD    R0, R0
        ADDD    R0, R0
        ADDD    R0, R1
        CMPD    R1, @LastCall
        BHI     BadCall
        CMPQW   =0, DebugLevel(SB)              ; is each call to be shown?
        BEQ     I_call
        SAVE    [R0, R1, R2, R3]
        MOVZBD  CallText, TOS
        ADDR    CallText+1, TOS
        CXP     Debug_WriteS
        RESTORE [R0, R1, R2, R3]
        BR      I_number
CallText
        DCS     "Call #", 0
I_number
        SAVE    [R0, R1, R2, R3]
        MOVD    R1, TOS
        CXP     Debug_WriteH
        RESTORE [R0, R1, R2, R3]
        SAVE    [R0, R1, R2, R3]
        MOVZBD  DotsText, TOS
        ADDR    DotsText+1, TOS
        CXP     Debug_WriteS
        RESTORE [R0, R1, R2, R3]
        BR      I_call
DotsText
        DCS     "...", 0
; The parameters are copied to a stack that is a multiple of 4
I_call
        ENTER   [], 8
        ADDR    TOS, R0
        ANDB    =3, R0
        ADJSPB  R0
        MOVZBD  0(WordTable(SB))[R1:B], R0
        ADDR    I_words(FP)[R0:D], -4(FP)
I_case
        CASEB   I_places[R0:B]
I_places
        DCB     I_go-I_case
        DCB     I_push1-I_case
        DCB     I_push2-I_case
        DCB     I_push3-I_case
        DCB     I_push4-I_case
        DCB     I_push5-I_case
        DCB     I_push6-I_case
        DCB     I_push7-I_case
        DCB     I_push8-I_case
        DCB     I_push9-I_case
        DCB     I_push10-I_case
        DCB     I_push11-I_case
        DCB     I_push12-I_case
        DCB     I_push13-I_case
        DCB     I_push14-I_case
        DCB     I_push15-I_case
I_push15
        MOVD    68(FP), TOS
I_push14
        MOVD    64(FP), TOS
I_push13
        MOVD    60(FP), TOS
I_push12
        MOVD    56(FP), TOS
I_push11
        MOVD    52(FP), TOS
I_push10
        MOVD    48(FP), TOS
I_push9
        MOVD    44(FP), TOS
I_push8
        MOVD    40(FP), TOS
I_push7
        MOVD    36(FP), TOS
I_push6
        MOVD    32(FP), TOS
I_push5
        MOVD    28(FP), TOS
I_push4
        MOVD    24(FP), TOS
I_push3
        MOVD    20(FP), TOS
I_push2
        MOVD    16(FP), TOS
I_push1
        MOVD    12(FP), TOS
I_go
        CXPD    0(ProcTable(SB))[R1:D]          ; R1 is still the number
        MOVD    8(FP), R2                       ; the program's MOD and flags
        ADDR    -4(FP), R3                      ; its SP, FP and PC
        CMPQW   =0, DebugLevel(SB)
        BEQ     I_back
        SAVE    [R0, R1, R2, R3]
        MOVZBD  BackText, TOS
        ADDR    BackText+1, TOS
        CXP     Debug_WriteS
        RESTORE [R0, R1, R2, R3]
        BR      I_back
BackText
        DCS     "...returning*2AN", 0
I_back
        SVC
        DCB     S_ToProgram

;------------------------------------------------------------------------------
; PROCEDURE StartTraps; From here on, traps and events come to this module.
; Acorn: 0B87E
StartTraps
        ENTER   [], 0
        ADDR    EventStore+3072, EventStack(SB)
        ADDR    TrapStore+4096, TrapStack(SB)
        ADDR    LinkTable_Procs, ProcTable(SB)
        ADDR    EndOfPanos, ImageEnd(SB)
        ADDR    LinkTable_Words, WordTable(SB)
        ADDR    @#xA, R3
A_next
        ADDR    -1(R3), R1
        MOVD    EventDescriptor, R2
        SVC                                     ; for events 9 to 0
        DCB     K_SetEvent
        ACBD    =-1, R3, A_next
        ADDR    @#xFF, R1
        MOVD    EventDescriptor, R2
        SVC                                     ; and 255
        DCB     K_SetEvent
        SVC
        DCB     S_StopTrace
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; Leaves Panos. The numbers tell TrapSVC that it is not a program's SVC 17. Nothing calls this.
; Acorn: 0B8C2
LeavePanos
        ENTER   [], 0
        MOVD    =#x1D3E5A7D, R1
        MOVD    =#xD2E4A6D8, R2
        SVC
        DCB     K_End
        BPT

;------------------------------------------------------------------------------
; PROCEDURE CallersModule () : PointerToModuleRecord;
; The module that called the procedure that calls this.
; Acorn: 0B8D4
CallersModule
        ENTER   [], 0
        MOVD    0(0(FP)), R0
        MOVZWD  8(R0), R0
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; PROCEDURE CallersThirdWord () : ADDRESS;
; What a program had on its stack above the two words of parameters of the procedure that calls this. That is found
; through Intercept's frame. It isn't in Acorn's program: see Program.Name.
CallersThirdWord
        ENTER   [], 0
        MOVD    0(0(FP)), R0
        MOVD    I_words+8(R0), R0
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; PROCEDURE SetProcDebug (Level : CARDINAL); Acorn: 0B8E3
SetProcDebug
        ENTER   [], 0
        MOVW    12(FP), DebugLevel(SB)
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; R3 has the address of an array of characters as a parameter: its address and size. Makes the size that of
; what is before a zero.
; Acorn: 0B8EF
TrimText
        MOVD    0(R3), R1
        MOVD    4(R3), R0
        MOVQD   =0, R4
        SKPSB   [U]
        SUBD    R0, 4(R3)
        RET     0

;------------------------------------------------------------------------------
; PROCEDURE CallHelpProc (Proc : PROC);
; This, and those after it, call a procedure that a program has given. What Panos has to know when it gets
; back, or if the program is ended in there, is kept on the stack and in ProcSP.
; Acorn: 0B8FF
CallHelpProc
        ENTER   [R4, R5, R6, R7], 0
        ADDR    12(FP), R1
        MOVW    Spare(SB), TOS
        MOVW    Calling(SB), TOS
        MOVQW   =1, Calling(SB)
        ADDR    0(FP), TOS
        MOVD    ProcSP(SB), TOS
        ADDR    TOS, ProcSP(SB)
        LPRB    FP, =0                          ; the last of the frames
        ADDR    TOS, R5                         ; makes SP a multiple of 4
        ANDB    =3, R5
        ADJSPB  R5
        MOVQW   =0, InPanos(SB)
        CXPD    0(R1)
        LPRD    SP, ProcSP(SB)
        MOVD    TOS, ProcSP(SB)
        LPRD    FP, TOS
        MOVW    TOS, Calling(SB)
        MOVW    TOS, Spare(SB)
        MOVQW   =1, InPanos(SB)
        EXIT    [R4, R5, R6, R7]
        RXP     4

;------------------------------------------------------------------------------
; PROCEDURE CallNameProc (Proc : ProcessProc; Name : ARRAY OF CHAR; Arg : WORD) : INTEGER;
; Acorn: 0B93C
CallNameProc
CallPlainProc                                   ; another name for it
        ENTER   [R4, R5, R6, R7], 0
        ADDR    16(FP), R3
        BSR     TrimText
        ADDR    12(FP), R1
        MOVW    Spare(SB), TOS
        MOVW    Calling(SB), TOS
        MOVQW   =1, Calling(SB)
        ADDR    0(FP), TOS
        MOVD    ProcSP(SB), TOS
        ADDR    TOS, ProcSP(SB)
        LPRB    FP, =0
        ADDR    TOS, R5
        ANDB    =3, R5
        ADJSPB  R5
        MOVD    12(R1), TOS
        MOVD    8(R1), TOS
        MOVD    4(R1), TOS
        MOVQW   =0, InPanos(SB)
        CXPD    0(R1)
        LPRD    SP, ProcSP(SB)
        MOVD    TOS, ProcSP(SB)
        LPRD    FP, TOS
        MOVW    TOS, Calling(SB)
        MOVW    TOS, Spare(SB)
        MOVQW   =1, InPanos(SB)
        EXIT    [R4, R5, R6, R7]
        RXP     16

;------------------------------------------------------------------------------
; PROCEDURE CallInfoProc (Proc : InfoProc; Name : ARRAY OF CHAR; VAR Info : InfoRec; Arg : WORD) : INTEGER;
; Acorn: 0B988
CallInfoProc
CallFoundProc                                   ; another name for it
        ENTER   [R4, R5, R6, R7], 0
        ADDR    16(FP), R3
        BSR     TrimText
        ADDR    12(FP), R1
        MOVW    Spare(SB), TOS
        MOVW    Calling(SB), TOS
        MOVQW   =1, Calling(SB)
        ADDR    0(FP), TOS
        MOVD    ProcSP(SB), TOS
        ADDR    TOS, ProcSP(SB)
        LPRB    FP, =0
        ADDR    TOS, R5
        ANDB    =3, R5
        ADJSPB  R5
        ADJSPB  =16
        MOVMD   4(R1), TOS, 4
        MOVQW   =0, InPanos(SB)
        CXPD    0(R1)
        LPRD    SP, ProcSP(SB)
        MOVD    TOS, ProcSP(SB)
        LPRD    FP, TOS
        MOVW    TOS, Calling(SB)
        MOVW    TOS, Spare(SB)
        MOVQW   =1, InPanos(SB)
        EXIT    [R4, R5, R6, R7]
        RXP     16                              ; FAULT: there are 20 bytes of parameters

;------------------------------------------------------------------------------
; PROCEDURE RunProgram (Entry : CARDINAL; ProgramName, FileName, Arguments : ARRAY OF CHAR) : INTEGER;
; Returns when the program ends, or when ReturnFromProgram is called.
; Acorn: 0B9D3
RunProgram
        ENTER   [R4, R5, R6, R7], 8
        CMPQW   =-2, Calling(SB)                ; not from a condition handler
        BEQ     X_unsafe
        CMPQW   =-1, Calling(SB)                ; or from a procedure for an event
        BNE     X_run
X_unsafe
        MOVZBD  UnsafeText, TOS
        ADDR    UnsafeText+1, TOS
        CXP     Failures_Panic
UnsafeText
        DCS     "Unsafe call to CallProgram", 0
X_run
        ADDR    16(FP), R3
        BSR     TrimText
        ADDR    24(FP), R3
        BSR     TrimText
        ADDR    32(FP), R3
        BSR     TrimText
        ADDR    12(FP), R1
        MOVW    Spare(SB), TOS
        MOVW    Calling(SB), TOS
        MOVQW   =0, Calling(SB)
        ADDR    0(FP), TOS
        MOVD    ProgramEnd(SB), TOS
        ADDR    X_end, ProgramEnd(SB)
        MOVD    ProcSP(SB), TOS
        MOVD    ProgramSP(SB), TOS
        ADDR    TOS, ProgramSP(SB)
        ADDR    TOS, R5
        ANDB    =3, R5
        ADJSPB  R5
        MOVD    16(R1), TOS
        MOVD    12(R1), TOS
        MOVD    8(R1), TOS
        MOVD    4(R1), TOS
        MOVD    24(R1), TOS
        MOVD    20(R1), TOS
        SPRD    MOD, TOS
        ADDR    X_end, TOS
        ADDR    TOS, R2
        ADJSPB  =92                             ; an environment for its start
        MOVD    R2, 8(SP)
        MOVQD   =0, 12(SP)
        MOVZWD  0(R1), R2
        MOVZWD  2(R1), R3
        ADDD    8(R2), R3
        MOVD    R2, 20(SP)
        MOVD    R3, 4(SP)
        MOVQD   =0, 16(SP)
        ADDR    @#x1F, 0(SP)
        ADDR    TOS, TOS
        CXP     Resume
X_end
        SVC
        DCB     S_StopTrace
        MOVQW   =1, InPanos(SB)
        LPRD    SP, ProgramSP(SB)
        MOVD    TOS, ProgramSP(SB)
        MOVD    TOS, ProcSP(SB)
        MOVD    TOS, ProgramEnd(SB)
        LPRD    FP, TOS
        MOVW    TOS, Calling(SB)
        MOVW    TOS, Spare(SB)
        EXIT    [R4, R5, R6, R7]
        RXP     28

;------------------------------------------------------------------------------
; PROCEDURE CallCommandProc (Proc : CommandProc; VAR Result : INTEGER; Information : ADDRESS;
;                            FileName, ProcedureName, ProgramName, ArgumentString : ARRAY OF CHAR) :
;                            INTEGER;
; Like RunProgram, but for a procedure of Panos that deals with a command file.
; Acorn: 0BA99
CallCommandProc
        ENTER   [R4, R5, R6, R7], 0
        MOVD    ProgramEnd(SB), TOS
        SPRD    FP, TOS
        MOVD    ProgramSP(SB), TOS
        ADDR    TOS, ProgramSP(SB)
        ADDR    O_end, ProgramEnd(SB)
        ADDR    16(FP), R1
        ADJSPB  =40
        ADDR    TOS, R2
        ADDR    @#xA, R0
        MOVSD
        CXPD    12(FP)
O_end
        LPRD    SP, ProgramSP(SB)
        MOVD    TOS, ProgramSP(SB)
        LPRD    FP, TOS
        MOVD    TOS, ProgramEnd(SB)
        EXIT    [R4, R5, R6, R7]
        RXP     44

;------------------------------------------------------------------------------
; PROCEDURE ReturnFromProgram (Result : INTEGER); This doesn't return.
; Acorn: 0BACB
ReturnFromProgram
        MOVD    12(FP), R0
        CMPQD   =0, ProgramEnd(SB)
        BEQ     Q_none
        JUMP    0(ProgramEnd(SB))
Q_none
        MOVZBD  AbandonText, TOS
        ADDR    AbandonText+1, TOS
        CXP     Failures_Panic
AbandonText
        DCS     "MCHandler.Abandon fails"

;------------------------------------------------------------------------------
; PROCEDURE Resume (Env : UsersEnvironmentPTR); This doesn't return.
; Copies the environment to the stack, with 0 for each field that it doesn't have. It must have PC, SP, FP
; and MOD.
; Acorn: 0BAF8
Resume
        ENTER   [], 0
        MOVD    12(FP), R1
        MOVD    0(R1), R0
        ADDR    @#x17, R2
        ANDD    R2, R0
        CMPD    R2, R0
        BNE     Z_bad
        ADDR    @#x16, R3
Z_next
        ADDQD   =-1, R3
        MOVQD   =0, TOS
        TBITD   R3, 0(R1)
        BFC     Z_unset
        MOVD    4(R1)[R3:D], 0(SP)
Z_unset
        CMPQD   =0, R3
        BNE     Z_next
        MOVD    0(R1), TOS
        ADDR    TOS, R1
        MOVQD   =0, R2
        MOVQW   =-1, R2
        ANDD    R2, E_MOD(R1)
        ANDD    R2, E_FSR(R1)
        ANDD    =#x4FF, E_PSR(R1)
        SVC
        DCB     S_GoOn
Z_bad
        MOVZBD  ReloadText, TOS
        ADDR    ReloadText+1, TOS
        CXP     Failures_Panic
ReloadText
        DCS     "ReloadMCEnv fails", 0

;------------------------------------------------------------------------------
; PROCEDURE SignalError (Error : INTEGER; NumberOfDoubles : CARDINAL); This doesn't return.
; It is for an error in a call that a program made. The program's place is in the frame that Intercept made,
; which is two frames up. NumberOfDoubles isn't used now.
; Acorn: 0BB54
SignalError
        ENTER   [], 88
        ADDR    TOS, R2
        MOVQD   =0, TOS
        ADDR    TOS, R1
        ADDR    @#x16, R0
        MOVSD
        ADDR    TOS, R2
        MOVD    0(0(FP)), R0
        MOVD    0(R0), R0
        MOVD    0(R0), E_FP(R2)
        MOVD    4(R0), E_PC(R2)
        MOVZWD  8(R0), E_MOD(R2)
        MOVD    -4(R0), E_SP(R2)
        ADDR    @#x17, E_Validity(R2)
        MOVD    12(FP), R1
        SVC
        DCB     S_Signal

;------------------------------------------------------------------------------
; PROCEDURE Signal (Cause : INTEGER; Buffer : ADDRESS);
; A program signals an error of its own. If the top four bits of Cause are 14, Buffer goes in R1.
; Acorn: 0BB87
Signal
        ENTER   [], 96
        MOVD    R2, -4(FP)
        ADDR    TOS, R1
        MOVQD   =0, 0(R1)
        ADDR    4(R1), R2
        ADDR    @#x16, R0
        MOVSD
        ADDR    TOS, R1
        MOVD    OldR1(SB), E_R1(R1)
        MOVD    OldR0(SB), R0
        MOVD    -4(FP), R2
        BSR     SaveRegisters
        MOVD    0(0(FP)), R0
        MOVD    0(R0), E_FP(R1)
        MOVD    4(R0), E_PC(R1)
        MOVZWD  8(R0), E_MOD(R1)
        MOVZWD  10(R0), E_PSR(R1)
        MOVD    -4(R0), E_SP(R1)
        EXTSB   15(FP), R0, 4, 4
        CMPB    =14, R0
        BNE     J_ready
        MOVD    16(FP), E_R1(R1)
J_ready
        MOVD    =#x3FFFFF, E_Validity(R1)
        MOVD    R1, R2
        MOVD    12(FP), R1
        SVC
        DCB     S_Signal

;------------------------------------------------------------------------------
; PROCEDURE CallConditionProc (Proc : ConditionHandlerType; Action : TypeCode; Parameter : INTEGER;
;                              CurrentEnv, ExceptEnv : UsersEnvironmentPTR) : INTEGER;
; For Init and Stop, the handler runs as a program does, so it can be ended.
; Acorn: 0BBE1
CallConditionProc
        ENTER   [R4, R5, R6, R7], 0
        CMPQD   =0, 16(FP)
        BEQ     K_program
        CMPQD   =1, 16(FP)
        BEQ     K_program
        ADDR    12(FP), R1
        MOVW    Spare(SB), TOS
        MOVW    Calling(SB), TOS
        MOVQW   =-2, Calling(SB)
        ADDR    0(FP), TOS
        MOVD    ProcSP(SB), TOS
        ADDR    TOS, ProcSP(SB)
        LPRB    FP, =0
        ADDR    TOS, R5
        ANDB    =3, R5
        ADJSPB  R5
        ADJSPB  =16
        MOVMD   4(R1), TOS, 4
        MOVQW   =0, InPanos(SB)
        CXPD    0(R1)
        LPRD    SP, ProcSP(SB)
        MOVD    TOS, ProcSP(SB)
        LPRD    FP, TOS
        MOVW    TOS, Calling(SB)
        MOVW    TOS, Spare(SB)
        MOVQW   =1, InPanos(SB)
        BR      K_done
K_program
        ADDR    12(FP), R1
        MOVW    Spare(SB), TOS
        MOVW    Calling(SB), TOS
        MOVQW   =0, Calling(SB)
        ADDR    0(FP), TOS
        MOVD    ProgramEnd(SB), TOS
        ADDR    K_end, ProgramEnd(SB)
        MOVD    ProcSP(SB), TOS
        MOVD    ProgramSP(SB), TOS
        ADDR    TOS, ProgramSP(SB)
        ADDR    TOS, R5
        ANDB    =3, R5
        ADJSPB  R5
        ADJSPB  =16
        MOVMD   4(R1), TOS, 4
        SPRD    MOD, TOS
        ADDR    K_end, TOS
        MOVZWD  0(R1), R2
        MOVZWD  2(R1), R3
        ADDD    8(R2), R3
        ADDR    TOS, R4
        MOVD    R3, TOS
        MOVQD   =0, TOS
        MOVD    R4, TOS
        ADDR    TOS, R3
        SVC
        DCB     S_ToProgram
K_end
        MOVQW   =1, InPanos(SB)
        LPRD    SP, ProgramSP(SB)
        MOVD    TOS, ProgramSP(SB)
        MOVD    TOS, ProcSP(SB)
        MOVD    TOS, ProgramEnd(SB)
        LPRD    FP, TOS
        MOVW    TOS, Calling(SB)
        MOVW    TOS, Spare(SB)
K_done
        EXIT    [R4, R5, R6, R7]
        RXP     20

;------------------------------------------------------------------------------
; PROCEDURE SetEventQueue (Queue : ADDRESS; Words : CARDINAL); Acorn: 0BC96
SetEventQueue
        ENTER   [], 0
        MOVD    12(FP), Queue(SB)
        MOVD    16(FP), R0
        MOVW    R0, QueueSize(SB)
        MOVW    R0, QueueFree(SB)
        ASHD    =2, R0
        MOVD    R0, QueueBytes(SB)
        EXIT    []
        RXP     8

;------------------------------------------------------------------------------
; PROCEDURE ControlEvent (Event : CARDINAL; Status : CARDINAL);
; The status is 0 for off, 1 for on, or 2 for signalled as an error.
; Acorn: 0BCB1
ControlEvent
        ENTER   [], 0
        MOVD    12(FP), R2
        MOVD    16(FP), R3
C_case
        CASEB   C_places[R3:B]
C_places
        DCB     C_off-C_case
        DCB     C_on-C_case
        DCB     C_error-C_case
C_off
        CBITD   R2, EventsAsErrors(SB)
        CBITD   R2, EventsOn(SB)
        MOVB    =13, R1
        BR      C_tell
C_on
        SBITD   R2, EventsOn(SB)
        CBITD   R2, EventsAsErrors(SB)
        MOVB    =14, R1
        BR      C_tell
C_error
        SBITD   R2, EventsOn(SB)
        SBITD   R2, EventsAsErrors(SB)
        MOVB    =14, R1
C_tell
        CMPB    R2, =9
        BHI     C_done
        MOVQD   =0, R3                          ; the operating system's events, by OSBYTE
        SVC
        DCB     K_Byte
C_done
        EXIT    []
        RXP     8

;------------------------------------------------------------------------------
; PROCEDURE EventsEnabled () : BITSET; Acorn: 0BCF3
EventsEnabled
        ENTER   [], 0
        MOVZWD  EventsOn(SB), R0
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; PROCEDURE EventsSignalled () : BITSET; Acorn: 0BCFE
EventsSignalled
        ENTER   [], 0
        MOVZWD  EventsAsErrors(SB), R0
        EXIT    []
        RXP     0

;------------------------------------------------------------------------------
; PROCEDURE FlushEvents (Events : BITSET); Acorn: 0BD09
FlushEvents
        ENTER   [R4, R5, R6, R7], 0
        MOVD    12(FP), R1
        SVC
        DCB     S_Flush
        EXIT    [R4, R5, R6, R7]
        RXP     4

;------------------------------------------------------------------------------
; PROCEDURE NextEvent (VAR A, X, Y : CARDINAL; Env : UsersEnvironmentPTR) : CARDINAL; Acorn: 0BD15
NextEvent
        ENTER   [R4, R5, R6, R7], 0
        MOVD    24(FP), R1
        SVC
        DCB     S_Next
        MOVD    R1, 0(12(FP))
        MOVD    R2, 0(16(FP))
        MOVD    R3, 0(20(FP))
        EXIT    [R4, R5, R6, R7]
        RXP     16

;------------------------------------------------------------------------------
; PROCEDURE CallEventProc (Proc : UserEventHandler; A, X, Y : CARDINAL; Handle : CARDINAL;
;                          Env : UsersEnvironmentPTR);
; Acorn: 0BD2D
CallEventProc
        ENTER   [R4, R5, R6, R7], 0
        ADDR    12(FP), R1
        MOVW    Spare(SB), TOS
        MOVW    Calling(SB), TOS
        MOVQW   =-1, Calling(SB)
        ADDR    0(FP), TOS
        MOVD    ProcSP(SB), TOS
        ADDR    TOS, ProcSP(SB)
        LPRB    FP, =0
        ADDR    TOS, R5
        ANDB    =3, R5
        ADJSPB  R5
        MOVD    20(R1), TOS
        ADJSPB  =16
        MOVMD   4(R1), TOS, 4
        MOVQW   =0, InPanos(SB)
        CXPD    0(R1)
        LPRD    SP, ProcSP(SB)
        MOVD    TOS, ProcSP(SB)
        LPRD    FP, TOS
        MOVW    TOS, Calling(SB)
        MOVW    TOS, Spare(SB)
        MOVQW   =1, InPanos(SB)
        EXIT    [R4, R5, R6, R7]
        RXP     24

;------------------------------------------------------------------------------
; The module's start. Acorn: 0BD75
_TrapHandler
        ENTER   [], 0
        CXP     Handler_EventWaiting
        MOVD    R0, EventWaiting(SB)
        ADDR    FirstTraps, R1
        SVC
        DCB     K_SetTraps
        EXIT    []
        RXP     0
        DCB     #x00

        END
