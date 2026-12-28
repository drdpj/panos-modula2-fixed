(* This is module 13 of Panos 1.40. The source is Acorn's own, from the library of its Editor of 1985. *)

IMPLEMENTATION MODULE Debug ;

FROM SYSTEM IMPORT TKCALL , REGISTER , ADDRESS , WORD ;
FROM Strings IMPORT LengthC ;
FROM CharCodes IMPORT CapitalCh ;
FROM TKCalls IMPORT TKwrch , TKbyte ;

VAR
   WrchProc                : PROCWORD ;

(* ========================================================================= *)

(* Acorn: 02C50 *)
PROCEDURE RawWrch( Ch : WORD ) ;
VAR
   Junk           : INTEGER ;
BEGIN
   Junk := TKCALL( TKwrch , Ch ) ;
END RawWrch ;

(* Write the character to the serial port, by putting it in the buffer for that. Nothing uses it.
   Acorn: 02C68 *)
PROCEDURE SerialWrch( Ch : WORD ) ;
CONST
   InsertInBuffer         = 138 ;
   SerialOutput           = 2 ;
VAR
   Junk           : INTEGER ;
BEGIN
   REPEAT
      Junk := TKCALL( TKbyte , InsertInBuffer , SerialOutput , Ch ) ;
   UNTIL NOT ( 0 IN BITSET( REGISTER( 8 ) ) ) ;
END SerialWrch ;

(* Acorn: 02C90 *)
PROCEDURE Wrch( Ch : WORD ) ;
BEGIN
   WrchProc( Ch ) ;
END Wrch ;

(* Acorn: 02C9D *)
PROCEDURE Writeln ;
BEGIN
   WrchProc( 13 ) ;
   WrchProc( 10 ) ;
   FlushTR1Fifo ;
END Writeln ;

(* Acorn: 02D60 *)
PROCEDURE WriteText( CharArray : ARRAY OF CHAR ; Interpret : BOOLEAN ) ;

VAR
   I , Length          : CARDINAL ;
   Ch                  : CHAR ;

   (* Acorn: 02CB4 *)
   PROCEDURE HexVal( Ch : CHAR ) : INTEGER ;
   BEGIN
      IF ( '0' <= Ch ) AND ( Ch <= '9' ) THEN
         RETURN( ORD( Ch ) - ORD( '0' ) ) ;
      END (* if *) ;
      IF ( 'A' <= Ch ) AND ( Ch <= 'F' ) THEN
         RETURN( ORD( Ch ) - ORD( 'A' ) + 10 ) ;
      END (* if *) ;
      IF ( 'a' <= Ch ) AND ( Ch <= 'f' ) THEN
         RETURN( ORD( Ch ) - ORD( 'a' ) + 10 ) ;
      END (* if *) ;
      RETURN( -1 ) ;
   END HexVal ;

   (* Acorn: 02D0E *)
   PROCEDURE HexChars( Ch1 , Ch2 : CHAR ) ;
   VAR
      Value1 , Value2  : INTEGER ;
   BEGIN
      Value1 := HexVal( Ch1 ) ;
      Value2 := HexVal( Ch2 ) ;
      IF ( Value1 < 0 ) OR ( Value2 < 0 ) THEN
         WrchProc( '*' ) ;
         WrchProc( 'X' ) ;
         WrchProc( Ch1 ) ;
         WrchProc( Ch2 ) ;
      ELSE
         WrchProc( Value1 * 16 + Value2 ) ;
      END (* if *) ;
   END HexChars ;

BEGIN
   Length := LengthC( CharArray ) ;
   I := 0 ;
   WHILE I < Length DO
      Ch := CharArray[ I ] ;
      INC( I ) ;
      IF ( Ch = '*' ) AND ( I < Length ) AND Interpret THEN
         Ch := CharArray[ I ] ;
         INC( I ) ;
         CASE CapitalCh( Ch ) OF
         'N' : WrchProc( 15C ) ;
               WrchProc( 12C ) ;
      |  'S' : WrchProc( ' ' ) ;
      |  'R' , 'C' : WrchProc( 15C ) ;
      |  'T' : WrchProc( ' ' ) ;
               WrchProc( ' ' ) ;
               WrchProc( ' ' ) ;
      |  'P' : WrchProc( 14C ) ;
      (* FIXED (#8): these two were the wrong way round. *)
      |  '"' : WrchProc( '"' ) ;
      |  "'" : WrchProc( "'" ) ;
      |  'X' : IF ( I + 1 ) < Length THEN
                  HexChars( CharArray[ I ] , CharArray[ I+1 ] ) ;
                  INC( I , 2 ) ;
               ELSE
                  WrchProc( 'X' ) ;
               END (* if *) ;
         ELSE
               WrchProc( '*' ) ;
               WrchProc( Ch ) ;
         END (* case *) ;
      ELSE
         WrchProc( Ch ) ;
      END (* if *) ;
   END (* while *) ;
   FlushTR1Fifo ;
END WriteText ;

(* Acorn: 02E8C *)
PROCEDURE WriteS( CharArray : ARRAY OF CHAR ) ;
BEGIN
   WriteText( CharArray , TRUE ) ;
END WriteS ;

(* Writes a text in quotes, as it is. Nothing uses it. Acorn: 02E9D *)
PROCEDURE WriteQuoted( CharArray : ARRAY OF CHAR ) ;
BEGIN
   WrchProc( '"' ) ;
   WriteText( CharArray , FALSE ) ;
   WrchProc( '"' ) ;
END WriteQuoted ;

(* Acorn: 02EBC *)
PROCEDURE FlushTR1Fifo ;
(* Do an OSBYTE to flush the Wrch Fifo *)
VAR
   Junk            : INTEGER ;
BEGIN
   Junk := TKCALL( TKbyte , 0 , 1 ) ;
END FlushTR1Fifo ;

(* Acorn: 02ED5 *)
PROCEDURE WriteChar( Ch : WORD ) ;
VAR
   Char                    : CHAR ;
BEGIN
   Char := CHAR( Ch ) ;
   IF ( Char >= ' ' ) AND ( Char <= '~' ) THEN
      WrchProc( "'" ) ;
      WrchProc( Ch ) ;
      WrchProc( "'" ) ;
   ELSE
      WrchProc( '[' ) ;
      WriteHex( Ch , 2 ) ;
      WrchProc( ']' ) ;
   END (* if *) ;
END WriteChar ;

(* Acorn: 02F17 *)
PROCEDURE WritePointer( P : ADDRESS ) ;
BEGIN
   IF P = NIL THEN
      WriteS( "NIL" ) ;
   ELSE
      WriteHex( P , 8 ) ;
   END (* if *) ;
END WritePointer ;

(* Acorn: 02F37 *)
PROCEDURE WriteSTRING( S : ADDRESS ) ;
(* Writes S as unquoted "NIL" or S^ as quoted "string" *)
VAR
   ArrayOfCharP            : POINTER TO ARRAY [ 0..10000000 ] OF CHAR ;
   I                       : CARDINAL ;
   ch                      : CHAR;
BEGIN
   IF S = NIL THEN
      WriteS( "NIL" ) ;
   ELSE
      WrchProc( '"' ) ;
      ArrayOfCharP := S ;
      I := 0 ;
      LOOP
         ch := ArrayOfCharP^[ I ];
         IF ch = 0C THEN EXIT
         ELSIF (' ' <= ch) AND (ch <= '~') THEN WrchProc (ch)
         ELSE
            WrchProc ('[');
            WriteHex (ch, 2);
            WrchProc (']');
         END (* if *);
         INC (I)
      END (* loop *);
      WrchProc( '"' ) ;
   END (* if *) ;
END WriteSTRING ;

(* Acorn: 02F99 *)
PROCEDURE WriteBase( Number : WORD ;
                     Base : CARDINAL ;
                     Width : INTEGER ;
                     LeadChar : CHAR ) ;
(* If LeadChar is '-' there is one before the number, and spaces before that *)
VAR
   N              : CARDINAL ;
   Pad            : CHAR ;
BEGIN
   N := CARDINAL( Number ) ;
   IF N >= Base THEN
      WriteBase( N DIV Base , Base , Width - 1 , LeadChar ) ;
   ELSE
      IF LeadChar = '-' THEN
         DEC( Width ) ;
         Pad := ' ' ;
      ELSE
         Pad := LeadChar ;
      END (* if *) ;
      WHILE Width > 1 DO
         WrchProc( Pad ) ;
         DEC( Width ) ;
      END (* while *) ;
      IF LeadChar = '-' THEN
         WrchProc( '-' ) ;
      END (* if *) ;
   END (* if *) ;
   N := N MOD Base ;
   IF N < 10 THEN
      WrchProc( ORD( '0' ) + N ) ;
   ELSE
      WrchProc( ORD( 'A' ) + N - 10 ) ;
   END (* if *) ;
END WriteBase ;

(* Acorn: 03025 *)
PROCEDURE WriteHex( Number : WORD ; Width : INTEGER ) ;
BEGIN
   WriteBase( Number , 16 , Width , '0' ) ;
END WriteHex ;

(* Acorn: 0303C *)
PROCEDURE WriteDec( Number : WORD ; Width : INTEGER ) ;
VAR
   Int            : INTEGER ;
   LeadChar       : CHAR ;
BEGIN
   Int := INTEGER( Number ) ;
   IF Int < 0 THEN
      Int := - Int ;
      LeadChar := '-' ;
   ELSE
      LeadChar := ' ' ;
   END (* if *) ;
   WriteBase( Int , 10 , Width , LeadChar ) ;
END WriteDec ;

(* Acorn: 03065 *)
PROCEDURE WriteH( W : WORD ) ;
BEGIN
   WriteBase( W , 16 , 0 , ' ' ) ;
END WriteH ;

(* Acorn: 0307B *)
PROCEDURE WriteI( W : WORD ) ;
BEGIN
   WriteDec( W , 0 ) ;
END WriteI ;

(* Acorn: 03089 *)
PROCEDURE WriteC( W : WORD ) ;
BEGIN
   WriteBase( W , 10 , 0 , ' ' ) ;
END WriteC ;

(* Acorn: 0309F *)
PROCEDURE WriteB( W : WORD ) ;
BEGIN
   IF CARDINAL( W ) = ORD( TRUE ) THEN
      WriteS( "True " ) ;
   ELSIF CARDINAL( W ) = ORD( FALSE ) THEN
      WriteS( "False" ) ;
   ELSE
      WriteS( "?????" ) ;
   END (* if *) ;
END WriteB ;

(* Acorn: 030D0 *)
PROCEDURE UseWrch( Proc : PROCWORD ) ;
(* Specifies that the given procedure is to be used for subsequent output *)
BEGIN
   WrchProc := Proc ;
END UseWrch ;

BEGIN
   WrchProc := RawWrch ;
END Debug.
