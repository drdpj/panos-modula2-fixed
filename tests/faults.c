/* Tries faults of Panos 1.40, by calling its procedures. "faults N" does the case with the number of its
   issue, and writes what happened. run.py runs it on two versions of Panos, and says what should come. */

#include <stdio.h>

extern int Allocate() asm;
extern int Deallocate() asm;
extern int DeallocateTop() asm;
extern int FindInput() asm;
extern int FindOutput() asm;
extern int FindUpdate() asm;
extern int CloseStream() asm;
extern int SWriteByte() asm;
extern int SBlockRead() asm;
extern int SBlockWrite() asm;
extern int DeleteFile() asm;
extern int LoadFile() asm;
extern int SetGlobalString() asm;
extern int GetGlobalString() asm;
extern int GetGlobalStringName() asm;
extern int DeclareData() asm;
extern int CallRunOrObey() asm;
extern int Replace() asm;
extern int IsWild() asm;

#define GUARD 0x55

char area[20000];

int length(s) char *s;
{
    int n;
    n = 0;
    while (s[n] != 0) n++;
    return n;
}

fill(n) int n;
{
    int i;
    for (i = 0; i < n; i++) area[i] = GUARD;
}

/* how many bytes from "first" on aren't as fill left them */
int changed(first, n) int first, n;
{
    int i, count;
    count = 0;
    for (i = first; i < n; i++) if (area[i] != GUARD) count++;
    return count;
}

/* an error without bits 28 to 30, which only say where Panos keeps its text */
int error(r) int r;
{
    return r < 0 ? r & 0x8FFFFFFF : r;
}

/* fills the stack below here with a negative number */
int soil()
{
    int i, x[1500];
    for (i = 0; i < 1500; i++) x[i] = 0x80000000;
    return x[7];
}

int make(name, n) char *name; int n;
{
    int s, done, i;
    for (i = 0; i < n; i++) area[i] = 'a' + i % 26;
    s = FindOutput(name, length(name));
    if (s < 0) return s;
    SBlockWrite(&done, s, n, area);
    return s;
}

heap_top()                                      /* 62 */
{
    int a, b, c, d, r;
    Allocate(&a, 40);
    Allocate(&b, 40);
    Allocate(&c, 40);
    Allocate(&d, 40);
    Deallocate(d);
    Deallocate(a);
    r = DeallocateTop(c, c + 32);
    printf("top %X\n", r);
    r = Allocate(&d, 80);
    printf("apart %d\n", r >= 0 && (d >= c + 32 || d + 80 <= b));
    r = Deallocate(b);
    printf("second %X\n", r);
    r = Deallocate(c);
    printf("third %X\n", r);
}

streams()                                       /* 44 */
{
    int all, size, i, s, last, same;
    size = Allocate(&all, -16000000);
    printf("all %d\n", size > 0);
    DeallocateTop(all, all + size - 400);
    last = 0;
    same = 0;
    for (i = 0; i < 20 && same == 0; i++) {
        s = FindInput("null:", 5);
        if (s < 0) break;
        if (s == last) same = 1;
        last = s;
    }
    Deallocate(all);
    printf("same stream twice %d, then %X\n", same, s);
}

block_read()                                    /* 35 */
{
    int s, done, i, r;
    CloseStream(make("adfs::0.$.t.small", 5));
    s = FindUpdate("adfs::0.$.t.small", 17);
    for (i = 0; i < 9; i++) SWriteByte(s, 'x');
    fill(200);
    done = 77;
    r = SBlockRead(&done, s, 10, area);
    printf("read %X, %d bytes, %d changed\n", r, done, changed(0, 200));
    CloseStream(s);
    s = FindInput("adfs::0.$.t.small", 17);
    r = SBlockRead(&done, s, 100, area);
    printf("again %d bytes, %c%c\n", done, area[0], area[8]);
    CloseStream(s);
}

delete_open()                                   /* 66 */
{
    int s, r;
    s = make("store:held", 10);
    r = DeleteFile("store:held", 10);
    printf("open %X\n", error(r));
    CloseStream(s);
    r = DeleteFile("store:held", 10);
    printf("closed %X\n", error(r));
}

load_open()                                     /* 70 */
{
    int s, r;
    s = make("store:part", 100);
    fill(20000);
    r = LoadFile("store:part", 10, 8, area);
    printf("open %X, %d changed after the buffer\n", error(r), changed(8, 20000));
    CloseStream(s);
    fill(20000);
    r = LoadFile("store:part", 10, 8, area);
    printf("no room %X\n", error(r));
    r = LoadFile("store:part", 10, 100, area);
    printf("closed %d, %c%c, %d changed after\n", r >= 0, area[0], area[99], changed(100, 20000));
    DeleteFile("store:part", 10);
}

/* two extents, as store: gives 16 KB at a time */
load_long()                                     /* 170 */
{
    int s, r, i, done, bad;
    s = FindOutput("store:long", 10);
    for (i = 0; i < 18000; i++) area[i] = i % 251;
    SBlockWrite(&done, s, 18000, area);
    CloseStream(s);
    fill(20000);
    r = LoadFile("store:long", 10, 18000, area);
    bad = 0;
    for (i = 0; i < 18000; i++) if ((area[i] & 255) != i % 251) bad++;
    printf("long %d, %d wrong, %d changed after\n", r >= 0, bad, changed(18000, 20000));
    DeleteFile("store:long", 10);
}

try_wild(size, old, name, new) int size; char *old, *name, *new;
{
    int n, r, i;
    fill(100);
    n = -1;
    r = Replace(area, size, &n, old, length(old), name, length(name), new, length(new));
    printf("%s %s %s: %X, %d, ", old, name, new, r, n);
    for (i = 0; i < size && area[i] != 0 && area[i] != GUARD; i++) printf("%c", area[i]);
    printf(", %d changed after\n", changed(size, 100));
}

long_name()                                     /* 48 */
{
    int i, r;
    for (i = 0; i < 600; i++) area[i] = 'm';
    r = DeclareData(area, 255, "thing", 5, 1);
    printf("255 %X\n", r);
    r = DeclareData(area, 600, "thing", 5, 1);
    printf("600 %X\n", r);
}

global_name()                                   /* 37 */
{
    int i, j, n, r, found;
    char name[80];
    name[0] = 200;
    name[1] = 'z';
    name[2] = 'q';
    printf("set %d\n", SetGlobalString(name, 3, "v", 1) >= 0);
    found = 0;
    for (i = 0; i < 100; i++) {
        for (j = 0; j < 80; j++) name[j] = 0;
        r = GetGlobalStringName(name, 80, &n, i);
        if (r >= 0 && n == 3 && (name[0] & 255) == 200 && name[1] == 'z' && name[2] == 'q') found++;
    }
    printf("same name %d\n", found);
}

no_count()                                      /* 31 */
{
    printf("none %d\n", IsWild("abc*", 0) & 255);
    printf("three %d, four %d\n", IsWild("abc*", 3) & 255, IsWild("abc*", 4) & 255);
}

try_obey()                                          /* 59 */
{
    /* hi-cmd writes "hello". The result isn't shown, as issue 1 leaves it unset after a command file */
    soil();
    CallRunOrObey("hi", 2, "adfs::0.$.t.hi", 14, "", 0);
}

main(argc, argv) int argc; char *argv[];
{
    int n, i;
    n = 0;
    for (i = 0; argv[1][i] != 0; i++) n = n * 10 + argv[1][i] - '0';
    switch (n) {
    case 62: heap_top(); break;
    case 44: streams(); break;
    case 35: block_read(); break;
    case 66: delete_open(); break;
    case 70: load_open(); break;
    case 170: load_long(); break;
    case 79: try_wild(5, "*-a", "xyz-a", "*-b"); try_wild(9, "*-a", "xyz-a", "*-b"); break;
    case 80: try_wild(40, "abc*", "abc", "xy*"); try_wild(40, "abc*", "abcd", "xy*"); break;
    case 81: try_wild(40, "*-?", "ab-c", "*+?"); break;
    case 48: long_name(); break;
    case 37: global_name(); break;
    case 31: no_count(); break;
    case 59: try_obey(); break;
    }
    printf("done %d\n", n);
}
