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
extern int DeclareProc() asm;
extern int Run() asm;
extern int PhysicalDirRead() asm;
extern int CallRunOrObey() asm;
extern int Replace() asm;
extern int IsWild() asm;
extern int SReadByte() asm;
extern int DecodeInit() asm;
extern int DecodeEnd() asm;
extern int GetStringArg() asm;
extern int Substitute() asm;
extern int InitDirRead() asm;
extern int EndDirRead() asm;
extern int InterpretString() asm;
extern int GetStoreInformation() asm;
extern int SetFileOffset() asm;
extern int GetFileOffset() asm;
extern int SFlushOutput() asm;
extern int EndOfFile() asm;
extern int SelectUpdate() asm;
extern int InputStream() asm;
extern int ErrorStream() asm;
extern int ControlStream() asm;
extern int SetErrorStream() asm;
extern int SetControlStream() asm;
extern int FullDeviceType() asm;
extern int GetErrorInformation() asm;
extern int BytesOutstanding() asm;
extern int BlockRead() asm;
extern int BlockWrite() asm;
extern int SelectInput() asm;
extern int SelectOutput() asm;
extern int OutputStream() asm;
extern int RenameFile() asm;
extern int CreateFile() asm;
extern int CreateDirectory() asm;
extern int SetFileInformation() asm;
extern int XRun() asm;
extern int Name() asm;
extern int AddDevice() asm;
extern int DeclareConditionHandler() asm;
extern int Obey() asm;
extern int ObeyFile() asm;
extern int XFindInput() asm;
extern int GetDirEntry() asm;
extern int XGetGlobalStringName() asm;
extern int XInitDirRead() asm;
extern int ControlEventVariable() asm;
extern int Dump() asm;
extern int GetErrorMessage() asm;
extern int GetFileInformation() asm;
extern int IntegerToString() asm;
extern int SetErrorInformation() asm;
extern int DeclareEventHandler() asm;
extern int RemoveEventHandler() asm;
extern int EventStatus() asm;
extern int SetEventStatus() asm;
extern int ControlEventVariable() asm;
extern int OSByte() asm;
extern int OSWord() asm;
extern int Stop() asm;
extern int BinaryTimeOfStandardTime() asm;
extern int BinaryTimeOfTextualTime() asm;
extern int StandardTimeOfBinaryTime() asm;
extern int TextualTimeOfBinaryTime() asm;
extern int SetBinaryTime() asm;
extern int StandardTime() asm;
extern int Date() asm;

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

#define LOW 300                                 /* bytes at the start of memory to look at */
#define BITS 300

int whole, bits[BITS], used;
char low[LOW];

/* takes all of the heap but for n bytes, and remembers what is at the start of memory */
leave(n) int n;
{
    int i, size;
    char *start;
    size = Allocate(&whole, -16000000);
    for (used = 0; used < BITS && Allocate(&bits[used], 12) >= 0; used++) ;
    if (n != 0) DeallocateTop(whole, whole + size - n);
    start = 0;
    for (i = 0; i < LOW; i++) low[i] = start[i];
}

/* gives back the heap. Returns how many bytes at the start of memory have changed */
int restore()
{
    int i, count;
    char *start;
    start = 0;
    count = 0;
    for (i = 0; i < LOW; i++) if (low[i] != start[i]) count++;
    for (i = 0; i < used; i++) Deallocate(bits[i]);
    Deallocate(whole);
    return count;
}

/* how much of the heap is free */
int room()
{
    int information[6];
    GetStoreInformation(information);
    return information[2];
}

full_stream()                                   /* 75 */
{
    int file, null, count;
    leave(0);
    file = FindInput("adfs::0.$.t.hi-cmd", 18); /* this needs a buffer, so it can't be opened */
    null = FindOutput("null:", 5);
    if (null >= 0) null = SWriteByte(null, 'x');
    count = restore();
    printf("file %d, null %d, %d changed at the start of memory\n", file >= 0, null >= 0, count);
}

/* the next three try with more and more of the heap, so that each allocation is the one that fails */

full_arguments()                                /* 175 */
{
    int n, r, args, good, failed, wrong, count, len;
    char *keys, *text, value[80];
    keys = "a/a,b/k[some],c/c,list/l";
    text = "first -b other 12 all the rest";
    good = failed = wrong = count = 0;
    for (n = 0; n <= 2000; n += 40) {
        leave(n);
        r = DecodeInit(&args, keys, length(keys), text, length(text));
        if (r < 0) failed++;
        else {
            good++;
            r = GetStringArg(value, 80, &len, "list", 4, 1, args);
            if (r < 0 || len != 12 || value[0] != 'a' || value[11] != 't') wrong++;
            DecodeEnd(args);
        }
        count += restore();
    }
    printf("some fail %d, some work %d, %d wrong, %d changed at the start of memory\n",
           failed > 0, good > 0, wrong, count);
}

full_substitute()                               /* 275 */
{
    int n, r, args, good, failed, wrong, count, len;
    char value[80];
    good = failed = wrong = count = 0;
    DecodeInit(&args, "a/a,b", 5, "one two", 7);
    for (n = 0; n <= 400; n += 12) {
        leave(n);
        r = Substitute(value, 80, &len, "x <b> y <a>", 11, args);
        if (r < 0) failed++;
        else {
            good++;
            value[len] = 0;
            if (len != 11 || value[2] != 't' || value[10] != 'e') wrong++;
        }
        count += restore();
    }
    printf("some fail %d, some work %d, %d wrong, %d changed at the start of memory\n",
           failed > 0, good > 0, wrong, count);
}

full_directory()                                /* 28, and 128 with everything like the DFS */
{
    int n, r, handle, good, failed, files, wrong, count, before, round;
    good = failed = wrong = count = 0;
    files = InitDirRead(&handle, "adfs::0.$.t", 11, 1, 0, "", 0);
    EndDirRead(handle);
    for (round = 0; round < 2; round++) {       /* what Panos keeps the first time isn't lost */
        before = room();
        for (n = 0; n <= 1200; n += 80) {
            leave(n);
            r = InitDirRead(&handle, "adfs::0.$.t", 11, 1, 0, "", 0);
            if (r < 0) failed++;
            else {
                good++;
                if (r != files) wrong++;
                EndDirRead(handle);
            }
            count += restore();
        }
    }
    printf("files %d, some fail %d, some work %d, %d wrong, %d changed at the start of memory\n",
           files > 0, failed > 0, good > 0, wrong, count);
    n = before - room();
    if (n >= 64) printf("%d bytes lost\n", n);  /* the texts of errors change by a few */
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

/* where a stream is */
int place(s) int s;
{
    int at;
    at = -1;
    GetFileOffset(&at, s);
    return at;
}

/* reads a whole file, and writes how long it is, and how many of its first n bytes aren't as make left them */
check(name, n) char *name; int n;
{
    int s, r, done, i, wrong;
    s = FindInput(name, length(name));
    r = SBlockRead(&done, s, 20000, area);
    wrong = 0;
    for (i = 0; i < done && i < n; i++) if (area[i] != 'a' + i % 26) wrong++;
    printf("file %d bytes, %d different\n", done, wrong);
    CloseStream(s);
}

flush_update()                                  /* 32 */
{
    int s, r, c, at;
    CloseStream(make("adfs::0.$.t.flush", 3000));
    s = FindUpdate("adfs::0.$.t.flush", 17);
    c = SReadByte(s);
    r = SFlushOutput(s);
    at = place(s);
    printf("read %c, flushed %X, at %d, then %c\n", c, r, at, SReadByte(s));
    SetFileOffset(s, 700);
    SWriteByte(s, 'X');
    r = SFlushOutput(s);
    at = place(s);
    printf("written, flushed %X, at %d, then %c\n", r, at, SReadByte(s));
    SWriteByte(s, 'Y');
    r = SFlushOutput(s);
    printf("again %X, at %d\n", r, place(s));
    SetFileOffset(s, 2990);
    SBlockRead(&c, s, 10, area);
    r = SFlushOutput(s);
    at = place(s);
    printf("at the end %X, at %d, end %d\n", r, at, EndOfFile(s));
    CloseStream(s);
    check("adfs::0.$.t.flush", 3000);
    printf("%c%c%c%c\n", area[699], area[700], area[701], area[702]);
}

flush_output()                                  /* 232 */
{
    int s, r;
    s = make("adfs::0.$.t.flush", 100);
    SetFileOffset(s, 10);
    r = SFlushOutput(s);
    printf("flushed %X, at %d\n", r, place(s));
    SWriteByte(s, 'X');
    CloseStream(s);
    check("adfs::0.$.t.flush", 100);
    printf("%c%c%c\n", area[9], area[10], area[11]);
}

move_to_end()                                   /* 33 */
{
    int s, r, i, at, end;
    CloseStream(make("adfs::0.$.t.end", 3000));
    s = FindUpdate("adfs::0.$.t.end", 15);
    r = SetFileOffset(s, 3000);
    at = place(s);
    printf("moved %X, at %d, end %d\n", r, at, EndOfFile(s));
    printf("read %X\n", SReadByte(s));
    r = 0;
    for (i = 3000; i < 3600; i++) if (SWriteByte(s, 'a' + i % 26) < 0) r++;
    printf("%d not written, at %d\n", r, place(s));
    r = SetFileOffset(s, 26);
    at = place(s);
    end = EndOfFile(s);
    printf("back %X, at %d, end %d, %c\n", r, at, end, SReadByte(s));
    CloseStream(s);
    check("adfs::0.$.t.end", 3600);
}

move_past_end()                                 /* 133 */
{
    int s, r, at;
    CloseStream(make("adfs::0.$.t.end", 3000));
    s = FindUpdate("adfs::0.$.t.end", 15);
    r = SetFileOffset(s, 5000);
    at = place(s);
    printf("moved %X, at %d, end %d\n", r, at, EndOfFile(s));
    CloseStream(s);
    check("adfs::0.$.t.end", 3000);     /* ADFS makes it longer, with what was on the disc */
}

/* moves a stream, and writes how many bytes are left */
left_at(s, at) int s, at;
{
    int r, n;
    n = -1;
    SetFileOffset(s, at);
    r = BytesOutstanding(&n, s);
    printf("at %d: %X, %d left\n", at, r, n);
}

past_end()                                      /* 34 */
{
    int s;
    CloseStream(make("adfs::0.$.t.left", 300));
    s = FindInput("adfs::0.$.t.left", 16);
    left_at(s, 100);
    left_at(s, 300);
    left_at(s, 900);
    left_at(s, 299);
    CloseStream(s);
    CloseStream(make("adfs::0.$.t.left", 3000));
    s = FindInput("adfs::0.$.t.left", 16);
    left_at(s, 2900);
    left_at(s, 5000);
    CloseStream(s);
}

/* tries what an output stream and an input stream can't do, and then what they can */
refuse(name) char *name;
{
    int s, r, q, a, b;
    s = make(name, 20);
    a = b = 77;
    r = SBlockRead(&a, s, 10, area);
    q = SBlockWrite(&b, s, 10, area);
    CloseStream(s);
    printf("%s output: read %X, %d, written %X, %d\n", name, r, a, q, b);
    s = FindInput(name, length(name));
    a = b = 77;
    r = SBlockWrite(&a, s, 10, area);
    q = SBlockRead(&b, s, 100, area);
    CloseStream(s);
    printf("%s input: written %X, %d, read %X, %d\n", name, r, a, q, b);
}

refused()                                       /* 36 */
{
    int s, r, n;
    refuse("adfs::0.$.t.one");
    refuse("store:one");
    s = FindOutput("vdu:", 4);
    n = 77;
    r = SBlockRead(&n, s, 10, area);
    CloseStream(s);
    printf("vdu: read %X, %d\n", r, n);
}

none_selected()                                 /* 136 */
{
    int s, old, r, q, a, b;
    CloseStream(make("adfs::0.$.t.one", 20));
    s = FindInput("adfs::0.$.t.one", 15);
    SelectInput(s);
    a = b = 77;
    r = BlockRead(&a, 10, area);
    printf("read %X, %d\n", r, a);
    CloseStream(s);                             /* now none is selected */
    r = BlockRead(&a, 10, area);
    old = OutputStream();
    s = FindOutput("null:", 5);
    SelectOutput(s);
    CloseStream(s);
    q = BlockWrite(&b, 10, area);
    SelectOutput(old);
    printf("none: read %X, %d, written %X, %d\n", r, a, q, b);
}

/* decodes some arguments again and again. Returns how many bytes of the heap each time takes for good. A few
   that come and go, as the heap is divided in another way, don't count */
int lost_by(keys, text, times, result) char *keys, *text; int times, *result;
{
    int i, args, before;
    for (i = 0; i < times + 6; i++) {
        if (i == 6) before = room();            /* by then the texts of 5 errors are kept */
        *result = DecodeInit(&args, keys, length(keys), text, length(text));
        if (*result >= 0) DecodeEnd(args);
    }
    return (before - room()) / times;
}

try_lost(keys, text) char *keys, *text;
{
    int lost, r;
    lost = lost_by(keys, text, 40, &r);
    printf("%s: %s: %s, lost %d\n", keys, text, r < 0 ? "refused" : "taken", lost);
}

give_back()                                     /* 12, 14, 19, 21, 22 */
{
    try_lost("a/3", "x");
    try_lost("a[one]", "two");
    try_lost("a,b/l", "one -b two three");
    try_lost("a/r", "-a two three");
    try_lost("a/n", "-noa");
    CloseStream(make("store:one-c", 5));
    try_lost("a/e-c", "store:one");
}

give_back_errors()                              /* 16, and the word that there is no place for */
{
    try_lost("abc/z", "x");
    try_lost("a[one/3", "x");
    try_lost("a/e-c[store:none", "x");
    try_lost("a", "one two");
    try_lost("a", "one,two");
}

give_back_full()                                /* 15 */
{
    int n, r, failed, good, lost, count;
    CloseStream(make("store:one-c", 5));
    failed = good = lost = count = 0;
    for (n = 380; n <= 540; n += 40) {
        leave(n);
        if (lost_by("a/e-c,b/3[one],d/k", "store:one two,three -d four", 30, &r) != 0) lost++;
        if (r < 0) failed++;
        else good++;
        count += restore();
    }
    printf("some fail %d, some work %d, %d lost some, %d changed at the start of memory\n",
           failed > 0, good > 0, lost, count);
}

/* writes the number of an error in what the user typed, and the text that is kept with it */
say_error(r) int r;
{
    int n, len;
    char text[80];
    n = GetErrorInformation(text, 80, &len, r);
    if (n < 0) len = 0;
    text[len] = 0;
    printf("%s %d (%s)", r < 0 ? "error" : "result", r & 0xFF, text);
}

/* decodes some arguments, and writes the first value of a and of b */
values_of(keys, text) char *keys, *text;
{
    int r, args, len, i;
    char value[80], name[2];
    printf("%s: %s:", keys, text);
    r = DecodeInit(&args, keys, length(keys), text, length(text));
    if (r < 0) {
        printf(" ");
        say_error(r);
    } else {
        name[1] = 0;
        for (i = 0; i < 2; i++) {
            name[0] = 'a' + i;
            if (GetStringArg(value, 79, &len, name, 1, 1, args) < 0) continue;
            value[len] = 0;
            printf(" %s=%s", name, value);
        }
        DecodeEnd(args);
    }
    printf("\n");
}

whole_name()                                    /* 9 */
{
    values_of("Abc/k,Abd/k,A/k", "-a one");
    values_of("Abc/k,A/k,Abd/k", "-a one");
    values_of("Abc/k,Abd/k,B", "-a one");
}

lost_information()                              /* 10 */
{
    int r, args, len;
    char value[80];
    DecodeInit(&args, "a", 1, "one", 3);
    soil();
    r = GetStringArg(value, 80, &len, "nobody", 6, 1, args);
    say_error(r);
    r = GetStringArg(value, 80, &len, "a", 1, 9, args);
    printf(", ");
    say_error(r);
    printf("\n");
    DecodeEnd(args);
}

no_elements()                                   /* 11 */
{
    int r, args, len;
    DecodeInit(&args, "a,b", 3, "'' x", 4);
    fill(20);
    len = 77;
    r = GetStringArg(area, 0, &len, "a", 1, 1, args);
    printf("empty %X, length %d, %d changed\n", r, len, changed(0, 20));
    r = GetStringArg(area, 0, &len, "b", 1, 1, args);
    printf("other refused %d, %d changed\n", r < 0, changed(0, 20));
    r = GetStringArg(area, 5, &len, "b", 1, 1, args);
    printf("room %X, length %d, %s\n", r, len, area);
    DecodeEnd(args);
}

last_comma()                                    /* 17 */
{
    values_of("a/3", "x,");
    values_of("a/3,b/k", "x,-b y");
    values_of("a", "x y");
    values_of("a,b/k", "- x");
}

dash_inside()                                   /* 20 */
{
    values_of("a/l,by/k", "stand-by me");
    values_of("a/l,by/k", "stand -by me");
    values_of("a/l,by/k", "-a stand -other -by me");
    values_of("a/l,by/k", "'stand'  -by me");
}

apostrophe()                                    /* 1133 */
{
    values_of("a/l", "I don't know");
    values_of("a/l", "a 12\" disc");
    values_of("a/l", "the dogs'");
    values_of("a/l,b/k", "don't -b x");
    values_of("a/l", "don't \\' know");
    values_of("a/l", "I don't know what isn't");      /* these are as they were */
    values_of("a/l,b/k", "Don't -b x isn't");
    values_of("a/l,b/k", "say 'one -b two' now -b x");
    values_of("a/l", "'it isn");
    values_of("a/l", "say 'one two");
}

close_selected()                                /* 45 */
{
    int old, s, r, q, again;
    old = ErrorStream();
    s = FindOutput("null:", 5);
    SetErrorStream(s);
    CloseStream(s);
    r = ErrorStream();
    s = FindOutput("null:", 5);
    again = s == ErrorStream();
    CloseStream(s);
    SetErrorStream(old);
    printf("error: %s, the next one is it %d\n", r == s ? "the closed one" : "none", again);
    old = ControlStream();
    s = FindInput("null:", 5);
    SetControlStream(s);
    CloseStream(s);
    r = ControlStream();
    s = FindInput("null:", 5);
    again = s == ControlStream();
    CloseStream(s);
    SetControlStream(old);
    printf("control: %s, the next one is it %d\n", r == s ? "the closed one" : "none", again);
}

refuse_selection()                              /* 46 */
{
    int in, out, error, s, t, r[5], kept[5], none;
    in = InputStream();
    out = OutputStream();
    error = ErrorStream();
    s = FindOutput("null:", 5);
    t = FindInput("null:", 5);
    r[0] = SelectInput(s);
    kept[0] = InputStream() == in;
    SelectInput(in);
    r[1] = SelectOutput(t);
    kept[1] = OutputStream() == out;
    SelectOutput(out);
    r[2] = SelectUpdate(t);
    kept[2] = InputStream() == in && OutputStream() == out;
    SelectInput(in);
    SelectOutput(out);
    CloseStream(s);
    r[3] = SetErrorStream(s);
    kept[3] = ErrorStream() == error;
    SetErrorStream(error);
    SelectInput(t);
    CloseStream(t);
    none = InputStream();                       /* an error */
    t = FindInput("null:", 5);
    SelectInput(t);
    r[4] = SelectInput(none);
    kept[4] = InputStream() == none;
    CloseStream(t);
    SelectInput(in);
    printf("input %X, kept %d\n", r[0], kept[0]);
    printf("output %X, kept %d\n", r[1], kept[1]);
    printf("update %X, kept %d\n", r[2], kept[2]);
    printf("error %X, kept %d\n", r[3], kept[3]);
    printf("none %X, none again %d\n", r[4], kept[4]);
}

/* what is known about a device: whether each number was set, and is a sensible one */
about(name) char *name;
{
    int words[10], i, r, unset, odd;
    for (i = 0; i < 10; i++) words[i] = 0x55555555;
    soil();
    r = FullDeviceType(words, name, length(name));
    unset = odd = 0;
    for (i = 0; i < 10; i++)
        if (words[i] == 0x55555555) unset++;
        else if (words[i] < 0 || words[i] > 255) odd++;
    printf("%s %X, names of %d, %d not set, %d odd\n", name, r, words[3], unset, odd);
}

all_of_type()                                   /* 47 */
{
    int s, old;
    about("control:");
    about("output:");
    about("tt:");
    about("null:");
    about("adfs:");
    old = ControlStream();
    CloseStream(make("adfs::0.$.t.one", 20));
    s = FindInput("adfs::0.$.t.one", 15);
    SetControlStream(s);
    about("control:");                          /* now a file */
    SetControlStream(old);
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
    for (i = 0; i < 20000; i++) area[i] = 'm';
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
    /* hi-cmd writes "hello". For its result, see case 1 */
    soil();
    CallRunOrObey("hi", 2, "adfs::0.$.t.hi", 14, "", 0);
}

store_end()                                     /* 74 */
{
    int s, i, r, done;
    CloseStream(make("store:end", 10));
    s = FindUpdate("store:end", 9);
    SetFileOffset(s, 10);
    for (i = 0; i < 5; i++) SWriteByte(s, 'z'); /* these get an extent that has much more room */
    SetFileOffset(s, 0);
    fill(200);
    done = 77;
    r = SBlockRead(&done, s, 100, area);
    printf("all %X, %d bytes, %c%c, %d changed after\n", error(r), done, area[0], area[14], changed(15, 200));
    done = 77;
    r = SBlockRead(&done, s, 100, area);
    printf("more %X, %d bytes\n", error(r), done);
    SetFileOffset(s, 8);
    r = SBlockRead(&done, s, 4, area);
    printf("part %X, %d bytes, %c%c\n", error(r), done, area[1], area[2]);
    CloseStream(s);
    DeleteFile("store:end", 9);
}

store_name()                                    /* 72 */
{
    int r;
    CloseStream(make("store:short", 5));
    r = RenameFile("store:short", 11, "store:abcdefghijklmnop", 22);
    printf("16 letters %X\n", error(r));
    r = RenameFile("store:abcdefghijklmnop", 22, "store:short", 11);
    printf("back %X\n", error(r));
    r = RenameFile("store:short", 11, "store:abcdefghijklmnopq", 23);
    printf("17 letters %X\n", error(r));
    r = DeleteFile("store:short", 11);
    printf("still there %X\n", error(r));
}

store_long_name()                               /* 64 */
{
    int i, r, before;
    for (i = 0; i < 14; i++) {
        if (i == 6) before = room();            /* by then the texts of 5 errors are kept */
        r = FindOutput("store:abcdefghijklmnop", 22);
    }
    printf("16 letters %X, lost %d\n", error(r), (before - room()) / 8);
}

store_sixteen()                                 /* 124 */
{
    CloseStream(make("store:short", 5));
    rename("store:short", "store:abcdefghijklmnop");
    printf("write %X\n", error(FindOutput("store:abcdefghijklmnop", 22)));
    is_there("store:abcdefghijklmnop");
}

/* writes whether there is such a file, and its length */
is_there(name) char *name;
{
    int s, r, n;
    s = FindInput(name, length(name));
    if (s < 0) printf("%s: %X\n", name, error(s));
    else {
        n = -1;
        r = BytesOutstanding(&n, s);
        printf("%s: %X, %d bytes\n", name, error(r), n);
        CloseStream(s);
    }
}

store_ten_open()                                /* 65 */
{
    int i, s[10];
    char name[8];
    CloseStream(make("store:old", 5));
    for (i = 0; i < 10; i++) {
        sprintf(name, "store:%d", i);
        s[i] = make(name, 1);
    }
    printf("new %X", error(FindOutput("store:new", 9)));
    printf(", made %X", error(CreateFile("store:made", 10, 3)));
    printf(", old %X\n", error(FindOutput("store:old", 9)));
    for (i = 0; i < 10; i++) CloseStream(s[i]);
    is_there("store:new");
    is_there("store:made");
    is_there("store:old");
    is_there("store:9");
}

store_no_clock()                                /* 68 */
{
    int none[2];
    none[0] = none[1] = 0;
    OSWord(2, none);
    printf("file %d, ", CloseStream(make("store:file", 1)));
    printf("directory %X, ", error(CreateDirectory("store:dir", 9)));
    printf("again %X\n", error(CreateDirectory("store:dir", 9)));
}

store_carets()                                  /* 69 */
{
    CloseStream(make("store:one", 5));
    CreateDirectory("store:dir", 9);
    CreateDirectory("store:dir.sub", 13);
    CloseStream(make("store:dir.two", 7));
    is_there("store:dir.^.one");
    is_there("store:$.dir.^.one");
    is_there("store:$.dir.sub.^.two");
    is_there("store:$.dir.sub.^.^.one");
    is_there("store:$.^.one");
    is_there("store:&.dir.^.one");
}

rename(old, new) char *old, *new;
{
    printf("%s %s: %X\n", old, new, error(RenameFile(old, length(old), new, length(new))));
}

store_inside()                                  /* 71 */
{
    int about[4], date[2];
    about[0] = about[1] = about[2] = about[3] = 0;
    date[0] = date[1] = 0;
    CreateDirectory("store:dir", 9);
    CreateDirectory("store:dir.sub", 13);
    CloseStream(make("store:dir.two", 7));
    SetFileInformation("store:dir", 9, about, date);    /* it is locked at first */
    rename("store:dir", "store:Dir.new");
    rename("store:$.dir", "store:dir.sub.new");
    is_there("store:dir.two");
    rename("store:dir", "store:dirs");          /* begins the same, but isn't inside */
    is_there("store:dirs.two");
}

/* moves past the end of a file of 5 bytes, writes "xy" there, and reads it all */
beyond(at, block) int at, block;
{
    int s, i, r, n, done, bad;
    char *dirt;
    n = Allocate(&dirt, 60000);                 /* so that what is in the store isn't zeros */
    for (i = 0; n >= 0 && i < 60000; i++) dirt[i] = 'd';
    Deallocate(dirt);
    CloseStream(make("store:gap", 5));
    s = FindUpdate("store:gap", 9);
    left_at(s, at);
    printf("read %X, ", error(SReadByte(s)));
    if (block) r = SBlockWrite(&done, s, 2, "xy");
    else {
        SWriteByte(s, 'x');
        r = SWriteByte(s, 'y');
    }
    printf("written %X\n", error(r));
    CloseStream(s);
    is_there("store:gap");
    s = FindInput("store:gap", 9);
    fill(20000);
    bad = 0;
    for (i = 0; i < at; i++) {
        if (i % 20000 == 0) SBlockRead(&done, s, 20000, area);
        if (area[i % 20000] != (i < 5 ? 'a' + i : 0)) bad++;
    }
    CloseStream(s);
    s = FindInput("store:gap", 9);
    SetFileOffset(s, at);
    r = SReadByte(s);
    printf("%d wrong, then %c%c\n", bad, r, SReadByte(s));
    CloseStream(s);
}

store_beyond()                                  /* 73 */
{
    int s;
    beyond(100, 0);
    beyond(40000, 1);
    s = FindUpdate("store:gap", 9);
    SetFileOffset(s, 50000);                    /* nothing is written, so the file is as long as it was */
    CloseStream(s);
    is_there("store:gap");
}

run_well()                                      /* 58 */
{
    int r;
    r = XRun("adfs::0.$.t.faults-rif", 22, "0", 1);
    printf("came back %X\n", r);
}

no_network()                                    /* 24 */
{
    int r;
    r = FindOutput("lp#Spool:", 9);
    printf("first %X\n", error(r));
    r = FindOutput("lp#Spool:", 9);
    printf("again %X\n", error(r));
}

long_leaf()                                     /* 108 */
{
    int n, r, bad, other;
    char name[128];
    for (n = 0; n < 128; n++) name[n] = 'a' + n % 26;
    bad = other = 0;
    for (n = 11; n <= 120; n++) {
        r = error(FindInput(name, n));
        if (r == 0x80C0CECC) bad++; else other++;
        r = error(DeleteFile(name, n));
        if (r == 0x80C0CECC) bad++; else other++;
    }
    printf("bad name %d, other %X\n", bad, other);
}

/* calls Name as the start of a C program does, and then in two ways that are nearly the same */
name_of_c()                                     /* 109 */
{
    struct { char buffer[272]; int size, other; } x;
    int n;
    x.size = x.other = 1234;
    n = Name(x.buffer, 255, &x.size);
    printf("as C does: %d\n", x.size == n && n > 0);
    x.size = 1234;
    Name(x.buffer, 255, &x.other);
    Name(x.buffer, 254, &x.size);
    printf("others: %d %d\n", x.size, x.other);
}

#define ADC 3                                   /* events */
#define VSYNC 4
#define ESCAPE 6
#define ADFS 0x73666461                         /* its name, as a number */
#define ENTRY_POINT 2                           /* what Dump should write */
#define LOST 128
#define OTHER 255
#define ENOUGH 40                               /* events to fill the queue, which has 16 places */

int counted, called, told, missing, stopping;

os_call(a, x, y) int a, x, y;
{
    int resultx, resulty, carry;
    OSByte(&resultx, &resulty, &carry, a, x, y);
}

/* waits until Panos has counted n events, but not for ever */
wait_for(n) int n;
{
    int i;
    for (i = 0; i < 3000 && counted < n; i++) pause(100);
}

pause(n) int n;
{
    int i;
    for (i = 0; i < n; i++) ;
}

/* channels of the ADC that are used: each conversion is an event */
adc(n) int n;
{
    os_call(16, n, 0);
    if (n == 0) pause(30000);                   /* for one that has begun */
}

/* a handler that is so slow the first time that the queue fills */
hold()
{
    called++;
    if (called == 1) {
        wait_for(ENOUGH);
        if (stopping) Stop(0);
        adc(0);
    }
}

say_lost(a, x) int a, x;
{
    if (a == LOST) told++;
    missing += x;
}

overflow()
{
    counted = called = told = missing = 0;
    adc(0);                                     /* the BBC starts with all of them on */
    ControlEventVariable(ADC, 1, &counted, 0);
    DeclareEventHandler(hold, ADC, 2, 0);
    SetEventStatus(ADC, 1);
    adc(1);
    wait_for(ENOUGH);
    pause(30000);
    SetEventStatus(ADC, 0);
    ControlEventVariable(ADC, 3, &counted, 0);
    RemoveEventHandler(hold, ADC, 0);
    printf("called %d, told %d, all accounted for %d\n", called, told, called + missing == counted);
}

tell_lost()
{
    DeclareEventHandler(say_lost, LOST, 2, 0);
    SetEventStatus(LOST, 1);
}

statuses()
{
    int i;
    for (i = 0; i < 10; i++) printf("%d ", EventStatus(i));
    printf("%d %d\n", EventStatus(LOST), EventStatus(OTHER));
}

event_status()                                  /* 40 */
{
    int i, size;
    char *all;
    size = Allocate(&all, -16000000);           /* so that new store isn't 0 */
    for (i = 0; i < size; i++) all[i] = GUARD;
    Deallocate(all);
    SetEventStatus(VSYNC, 1);
    SetEventStatus(OTHER, 2);
    statuses();
    XRun("adfs::0.$.t.faults-rif", 22, "140", 3);
    statuses();
}

int late, held;

too_late()
{
    late++;
}

/* events of the ADC come while this runs, and then they have a handler */
hold_screen()
{
    if (held) return;
    held = 1;
    SetEventStatus(VSYNC, 0);
    ControlEventVariable(ADC, 1, &counted, 0);
    SetEventStatus(ADC, 1);
    adc(1);
    wait_for(10);
    adc(0);
    DeclareEventHandler(too_late, ADC, 2, 0);
}

unwanted_events()                               /* 86 */
{
    counted = late = held = 0;
    DeclareEventHandler(hold_screen, VSYNC, 2, 0);
    SetEventStatus(VSYNC, 1);
    wait_for(10);
    pause(1000);
    printf("came %d, from before the handler %d\n", counted >= 10, late);
    counted = 0;
    adc(1);
    wait_for(10);
    printf("after it %d\n", late > 0);
}

int escapes;

say_escape(a) int a;
{
    if (a == ESCAPE) escapes++;
}

/* is the printer turned off? That is a bit of what OSBYTE 3 was last given. The emulator changes another. */
int printer_off()
{
    int x, y, carry;
    OSByte(&x, &y, &carry, 236, 0, 255);
    return x >> 2 & 1;
}

/* Escape is for the program to deal with, so it goes on */
escape_line()                                   /* 5 */
{
    int s, r;
    os_call(3, 0, 0);
    printf("off %d, ", printer_off());
    SetEventStatus(ESCAPE, 0);
    os_call(153, 0, 27);                        /* as if the key was pressed */
    s = FindInput("kb:", 3);
    r = SReadByte(s);
    CloseStream(s);
    printf("read %X, off %d\n", error(r), printer_off());
}

count_files(pattern) char *pattern;
{
    int r, handle;
    r = InitDirRead(&handle, "store:", 6, 0, 0, pattern, length(pattern));
    printf("%s %d\n", pattern, r);
    if (r >= 0) EndDirRead(handle);
}

any_capitals()                                  /* 30 */
{
    CloseStream(make("store:README-TXT", 1));
    CloseStream(make("store:notes-txt", 1));
    CloseStream(make("store:Odd-Txt", 1));
    CloseStream(make("store:other-mod", 1));
    count_files("*-txt");
    count_files("*-TXT");
    count_files("*-Mod");
    count_files("*-xt");
}

/* sets a string to n letters, and writes what it is then */
set_to(n) int n;
{
    int r, i, got, wrong;
    char value[300];
    for (i = 0; i < n; i++) area[i] = n % 26 + 'a';
    r = SetGlobalString("keep", 4, area, n);
    printf("%d: %X, ", n, error(r));
    r = GetGlobalString(value, 300, &got, "keep", 4);
    if (r < 0) printf("none\n");
    else {
        for (wrong = i = 0; i < got; i++) if (value[i] != value[0]) wrong++;
        printf("%d of %c, %d wrong\n", got, value[0], wrong);
    }
}

keep_value()                                    /* 38 */
{
    int i, r;
    char name[8];
    set_to(10);
    set_to(256);
    set_to(255);
    set_to(10);
    for (i = 0; i < 26; i++) area[i] = 'x';
    for (i = r = 0; i < 1000 && r >= 0; i++) {  /* fills the store, but for a few bytes */
        sprintf(name, "f%d", i);
        r = SetGlobalString(name, length(name), area, 20);
    }
    printf("full %X\n", error(r));
    set_to(100);
    set_to(9);
    set_to(10);
}

/* an Escape first goes to a handler, and then ends the program */
press_escape()                                  /* 186 */
{
    DeclareEventHandler(say_escape, ESCAPE, 2, 0);
    SetEventStatus(ESCAPE, 1);
    os_call(153, 0, 27);                        /* as if the key was pressed */
    pause(10000);
    os_call(126, 0, 0);                         /* the BBC's Escape is dealt with */
    printf("handler %d\n", escapes);
    fflush(stdout);
    SetEventStatus(ESCAPE, 2);
    os_call(153, 0, 27);
    pause(1000000);
    printf("still here\n");
}

int screens;

/* the screen's events: x is how many there were since the last call */
hold_first(a, x) int a, x;
{
    called++;
    screens += x;
    if (called == 1) wait_for(ENOUGH);
    if (stopping) Stop(0);
}

count_screens()                                 /* 115 */
{
    counted = called = screens = 0;
    ControlEventVariable(VSYNC, 1, &counted, 0);
    DeclareEventHandler(hold_first, VSYNC, 2, 0);
    SetEventStatus(VSYNC, 1);
    wait_for(ENOUGH);
    pause(3000);
    SetEventStatus(VSYNC, 0);
    ControlEventVariable(VSYNC, 3, &counted, 0);
    RemoveEventHandler(hold_first, VSYNC, 0);
    printf("few calls %d, all counted %d\n", called > 1 && called < counted / 2, screens == counted);
}

/* events come before there is a handler */
early_screens()                                 /* 215 */
{
    counted = 0;
    ControlEventVariable(VSYNC, 1, &counted, 0);
    SetEventStatus(VSYNC, 1);
    wait_for(5);
    printf("came %d\n", counted >= 5);
    SetEventStatus(VSYNC, 0);
    ControlEventVariable(VSYNC, 3, &counted, 0);
}

/* writes a byte in the BBC's memory */
poke(address, value) int address, value;
{
    struct { int address; char value; } block;
    block.address = 0xFFFF0000 + address;
    block.value = value;
    OSWord(6, &block);
}

char event_12[] = {                             /* 6502 code, for 0A00 */
    0x08, 0x78,                                 /* PHP, SEI */
    0xA9, 12, 0xA2, 7, 0xA0, 9,                 /* A, X and Y are the event */
    0x20, 0x0D, 0x0A, 0x28, 0x60,               /* JSR 0A0D, PLP, RTS */
    0x6C, 0x20, 0x02                            /* 0A0D: JMP (EVNTV) */
};

int others, wrong;

say_other(a, x, y) int a, x, y;
{
    if (a == 12 && x == 7 && y == 9) others++;
}

say_wrong()
{
    wrong++;
}

other_event()                                   /* 85 */
{
    int i;
    for (i = 0; i < 16; i++) poke(0xA00 + i, event_12[i]);
    poke(0x200, 0);                             /* USERV */
    poke(0x201, 0x0A);
    DeclareEventHandler(say_other, OTHER, 2, 0);
    DeclareEventHandler(say_wrong, LOST, 2, 0);
    SetEventStatus(OTHER, 1);
    os_call(136, 0, 0);                         /* calls USERV */
    pause(10000);
    printf("other %d, lost %d\n", others, wrong);
    SetEventStatus(OTHER, 0);
    SetEventStatus(LOST, 1);
    os_call(136, 0, 0);
    pause(10000);
    printf("then other %d, lost %d\n", others, wrong);
}

struct stamp { unsigned low, high; };

try_time(text) char *text;                      /* a standard time has 22 characters, and the other kind 18 */
{
    int r, n, length;
    char out[24];
    struct stamp s;
    for (length = 0; text[length] != 0; length++) ;
    if (length == 22) r = BinaryTimeOfStandardTime(&s, text, length);
    else r = BinaryTimeOfTextualTime(&s, text, length);
    if (r < 0) {
        printf("%s: %X\n", text, r & 0x8FFFFFFF);
        return;
    }
    n = 0;
    r = StandardTimeOfBinaryTime(out, 23, &n, &s);
    out[n] = 0;
    printf("%s: %X %08X, %s", text, s.high, s.low, r < 0 ? "none" : out);
    r = TextualTimeOfBinaryTime(out, 23, &n, &s);
    out[n] = 0;
    printf(", %s\n", r < 0 ? "none" : out);
}

standard_times()                                /* 78 */
{
    try_time("1910-01-01 00:00:00.00");
    try_time("1986-02-17 11:23:12.14");
    try_time("1999-12-31 23:59:59.99");
    try_time("2000-01-01 00:00:00.00");
    try_time("2000-02-29 12:00:00.00");
    try_time("2026-12-23 12:34:56.78");
    try_time("2099-12-31 23:59:59.99");
}

bad_times()                                     /* 178: these are refused, as before */
{
    try_time("1909-12-31 23:59:59.99");
    try_time("1826-12-23 12:34:56.78");
    try_time("2001-02-29 12:00:00.00");
    try_time("2100-01-01 00:00:00.00");
    try_time("29 Feb 01 12:00:00");
}

char escape_later[] = {                         /* 6502 code, for 0A00. EVNTV comes here */
    0xC9, 4, 0xD0, 0x2A,                        /* CMP #4, BNE 0A2E: only the start of a screen counts */
    0xCE, 0x33, 0x0A, 0xD0, 0x24,               /* DEC count, BNE 0A2D */
    0x8A, 0x48, 0x98, 0x48,                     /* TXA, PHA, TYA, PHA */
    0xA9, 13, 0xA2, 4, 0x20, 0xF4, 0xFF,        /* no more of that event: OSBYTE 13, 4 */
    0xAD, 0x34, 0x0A, 0x8D, 0x20, 0x02,         /* EVNTV is as it was */
    0xAD, 0x35, 0x0A, 0x8D, 0x21, 0x02,
    0xA9, 153, 0xA2, 0, 0xA0, 27, 0x20, 0xF4, 0xFF, /* as if Escape was pressed: OSBYTE 153, 0, 27 */
    0x68, 0xA8, 0x68, 0xAA, 0x60,               /* PLA, TAY, PLA, TAX, RTS */
    0x6C, 0x34, 0x0A,                           /* JMP (0A34) */
    0, 0,
    100,                                        /* 0A33: how many screens, so 2 seconds */
    0, 0                                        /* 0A34: what EVNTV was */
};

/* a byte of the BBC's memory */
int peek(address) int address;
{
    struct { int address; char value; } block;
    block.address = 0xFFFF0000 + address;
    OSWord(5, &block);
    return block.value & 0xFF;
}

/* hundredths of a second */
int clock_now()
{
    int block[2];
    OSWord(1, block);
    return block[0];
}

/* presses Escape after so many screens, whatever Panos is doing then. There are 50 in a second */
escape_in(screens) int screens;
{
    int i;
    escape_later[0x33] = screens;
    escape_later[0x34] = peek(0x220);
    escape_later[0x35] = peek(0x221);
    for (i = 0; i < sizeof(escape_later); i++) poke(0xA00 + i, escape_later[i]);
    poke(0x220, 0);
    poke(0x221, 0xA);
    os_call(14, 4, 0);
}

print_long()                                    /* 57, and 56 as it is all tabs */
{
    int i, s, done;
    char now[12];
    for (i = 0; i < 20000; i++) area[i] = '\t';
    SetEventStatus(ESCAPE, 2);
    os_call(5, 0, 0);                           /* what is printed goes nowhere */
    s = FindOutput("lp:", 3);
    printf("printer %d\n", s > 0);
    fflush(stdout);
    sprintf(now, "%d", clock_now());
    SetGlobalString("began", 5, now, length(now));
    escape_in(100);
    SBlockWrite(&done, s, 20000, area);
    printf("still here\n");
}

printed()                                       /* 157, typed after 57 */
{
    int len, now;
    char began[12];
    now = clock_now();
    GetGlobalString(began, 11, &len, "began", 5);
    began[len] = 0;
    now -= atoi(began);                         /* some 7 seconds with the loading, and 26 to print it all */
    printf("soon %d\n", now < 1400);
}

textual_times()                                 /* 278 */
{
    try_time("01 Jan 80 00:00:00");
    try_time("31 Dec 99 23:59:59");
    try_time("29 Feb 00 12:00:00");
    try_time("23 Dec 26 12:34:56");
    try_time("31 Dec 79 23:59:59");
}

today()                                         /* 54, on a Master */
{
    int r, n;
    char out[24];
    r = StandardTime(out, 23, &n);
    out[10] = 0;
    printf("today %X, %s\n", r & 0x8FFFFFFF, r < 0 ? "none" : out);
}

pass_midnight()                                 /* 378 */
{
    int r, n, i;
    char out[24];
    struct stamp s;
    BinaryTimeOfStandardTime(&s, "1999-12-31 23:59:59.50", 22);
    printf("set %X\n", SetBinaryTime(&s));
    for (i = 0; i < 1000; i++) {
        r = StandardTime(out, 23, &n);
        if (r < 0 || out[0] == '2') break;
        pause(1000);
    }
    out[10] = 0;
    printf("then %X, %s\n", r & 0x8FFFFFFF, r < 0 ? "none" : out);
    r = Date(out, 23, &n);
    out[9] = 0;
    printf("date %X, %s\n", r & 0x8FFFFFFF, r < 0 ? "none" : out);
}

/* A small program in the format of the linker, for what the linker doesn't make. It has one module, with 8 links.
   Its code calls the first of them, or puts it in "box". */
#define NAMES 20                                /* words of names, at most */
#define CODE 0
#define DATA 1

int image[128], names, name_place;
int box;                                        /* where such a program leaves its answer */

/* adds a name to those of the image, and returns which word of them it is */
int add_name(name) char *name;
{
    int i, at;
    char *text;
    text = (char *) &image[name_place];
    at = names;
    text[at * 4] = length(name);
    for (i = 0; name[i] != 0; i++) text[at * 4 + 1 + i] = name[i];
    names += (length(name) + 4) / 4;
    return at;
}

/* the word that stands for a name of a module */
int symbol(module, name) char *module, *name;
{
    int at;
    at = add_name(name);
    return add_name(module) << 16 | at;
}

/* Runs the program, from store:, and writes what came of it. The first link is code or data with this name. If
   "place" isn't 0, one of its variables is a symbol too, which nobody has declared. "cut" is how many words of
   the names to leave out. */
try_image(what, module, name, place, cut) int what, place, cut; char *module, *name;
{
    int i, p, s, r, done, code, total;
    for (i = 0; i < 128; i++) image[i] = 0;
    names = 0;
    name_place = 34 + (place != 0);
    p = name_place + NAMES;                     /* where the module is until the names are known */
    image[0] = 0x22331480;
    image[1] = 1;                               /* begins at the start of the code of module 1 */
    image[2] = 1;
    image[3] = 8;
    image[12] = 16;                             /* bytes of code, */
    image[13] = 4;                              /* of constants before the links, */
    image[14] = 16;                             /* and of variables */
    image[32] = 0x0234;                         /* the module's three addresses are in those sections */
    image[33] = what == CODE ? 0x76 : 0x77;     /* links 0 and 1 are symbols */
    image[p + 9] = symbol(module, name);
    image[p + 10] = symbol("mine", "Box");
    if (place != 0) {
        image[9] = 1;                           /* one place is the symbol of a procedure */
        image[p + 20] = symbol("mine", "None");
    }
    names = cut < names ? names - cut : 0;
    image[11] = names * 4;
    for (i = 0; i < 24; i++) image[name_place + names + i] = image[p + i];
    p = name_place + names;
    image[p] = 0;                               /* the variables, */
    image[p + 1] = 4;                           /* the links after a word for the handler, */
    image[p + 2] = image[p + 3] = 0;            /* and the code */
    if (what == CODE) {
        image[p + 4] = 0x00320022;              /* CXP 0; RXP 0 */
    } else {
        image[p + 4] = 0x0000B5A7;              /* ADDR EXT(0), EXT(1): puts link 0 where link 1 is */
        image[p + 5] = 0x00320001;              /* RXP 0 */
    }
    image[p + 6] = image[p + 7] = 0;
    image[p + 8] = 0;
    if (place != 0) image[34] = (p + 20) * 4;
    total = (p + 24) * 4;
    s = FindOutput("store:small-rif", 15);
    SBlockWrite(&done, s, total, image);
    CloseStream(s);
    box = 77;
    r = Run("store:small", 11, "", 0);
    printf("%s.%s: %X, ", module, name, error(r));
    if (r < 0) {
        GetErrorInformation(area, 60, &done, r);
        area[done] = 0;
        printf("(%s), ", area);
    }
}

int same(n) int n; { return n; }              /* gives a procedure as a number */
int run_again(argument) char *argument;
{
    int r;
    SetEventStatus(ESCAPE, 0);                  /* or it would end this program too */
    r = Run("adfs::0.$.t.faults-rif", 22, argument, 3);
    os_call(126, 0, 0);                         /* the BBC's Escape is dealt with */
    return error(r);
}

int only_one() { return 0x80000000; }           /* after this error the others aren't visited */

/* Reads a directory until Escape comes. Panos has a list of its files nearly all the time. */
read_on(n) int n;                               /* 127 and 227, run by 27 */
{
    int handle;
    SetEventStatus(ESCAPE, 2);
    escape_in(25);
    for (;;) {
        if (n == 127) PhysicalDirRead("store:", 6, only_one, 0);
        else if (InitDirRead(&handle, "store:", 6, 0, 0, "-none", 5) >= 0) EndDirRead(handle);
    }
}

/* how much is lost each time that reading a directory is interrupted */
read_interrupted(argument) char *argument;
{
    int i, r, before;
    for (i = 0; i < 3; i++) {
        if (i == 1) before = room();
        r = run_again(argument);
    }
    printf("ended %X, lost the room of %d files\n", r, (before - room()) / 48);  /* the texts of errors take a little */
}

directory_event()                               /* 27 */
{
    int i;
    char name[12];
    for (i = 0; i < 100; i++) {
        sprintf(name, "store:f%d", i);
        CreateFile(name, length(name), 0);
    }
    read_interrupted("127");
    read_interrupted("227");
}

int was_called() { box = 1; return 0; }
int signals() { box = 2; return 0; }

try_call(module, name) char *module, *name;
{
    try_image(CODE, module, name, 0, 0);
    printf(box == 1 ? "itself\n" : box == 2 ? "the one that signals\n" : "not called\n");
}

begins_with_x()                                 /* 49 */
{
    DeclareProc("mine", 4, "Plain", 5, was_called, signals);
    DeclareProc("mine", 4, "Xray", 4, was_called, 0);
    DeclareProc("mine", 4, "Xtwo", 4, was_called, signals);
    DeclareProc("mine", 4, "Alone", 5, was_called, 0);
    try_call("mine", "Plain");
    try_call("mine", "XPlain");
    try_call("mine", "Xray");
    try_call("mine", "Xtwo");
    try_call("mine", "XXtwo");
    try_call("mine", "XAlone");
}

code_address()                                  /* 51 */
{
    int number, *entry;
    number = same(was_called);                  /* its module, and how far it is from the start of that's code */
    entry = (int *) (number & 0xFFFF);
    DeclareProc("mine", 4, "Plain", 5, was_called, signals);
    try_image(DATA, "mine", "Plain", 0, 0);
    printf("right %d\n", box == entry[2] + (number >> 16 & 0xFFFF));
    DeclareData("mine", 4, "Value", 5, 1234);
    try_image(DATA, "mine", "Value", 0, 0);
    printf("%d\n", box);
}

names_outside()                                 /* 52 */
{
    DeclareData("mine", 4, "Value", 5, 1234);
    try_image(DATA, "mine", "Value", 0, 0);
    printf("%d\n", box);
    try_image(DATA, "mine", "Value", 0, 1);     /* the last name goes on after the end */
    printf("%d\n", box);
    try_image(DATA, "mine", "Value", 0, 99);    /* there are no names */
    printf("%d\n", box);
}

partly_linked()                                 /* 53 */
{
    DeclareData("mine", 4, "Value", 5, 1234);
    try_image(DATA, "mine", "Value", 1, 0);
    printf("%s\n", box == 77 ? "didn't run" : "ran");
}

empty_alias()                                   /* 4 */
{
    SetGlobalString("Alias$nothing", 13, ".key a~", 7);
    printf("nothing %X\n", error(InterpretString("nothing", 7)));
    printf("with a word %X\n", error(InterpretString("nothing word", 12)));
    SetGlobalString("Alias$something", 15, ".key a~.echo <a>", 16);
    fflush(stdout);
    printf("something %X\n", error(InterpretString("something word", 14)));
}

try_number(number, base, size) int number, base, size;
{
    int r, n;
    char text[40];
    n = 0;
    r = IntegerToString(text, size, &n, number, base);
    if (r >= 0 && n < size) text[n] = 0;
    text[size] = 0;
    printf("%d in %d: %X", size, base, error(r));
    if (r >= 0) printf(", %d, %s", n, text);
    printf("\n");
}

short_number()                                  /* 7 */
{
    try_number(-1234, 10, 6);
    try_number(-1234, 10, 5);
    try_number(-255, 16, 6);
    try_number(-255, 16, 5);
    try_number(-1234, 10, 4);
}

char disc_full[] = {0, 0xC6, 'D', 'i', 's', 'c', ' ', 'f', 'u', 'l', 'l', 0}; /* 6502 code, for 0A00: BRK and an error */

/* this file is so small that all of it is written when it is closed */
dump_error()                                    /* 23 */
{
    int i;
    printf("dumped %X\n", error(Dump("adfs::0.$.t.dump", 16, ENTRY_POINT, 0)));
    for (i = 0; i < sizeof(disc_full); i++) poke(0xA00 + i, disc_full[i]);
    for (i = 0x218; i <= 0x21A; i += 2) {       /* BPUTV and GBPBV: nothing can be written */
        poke(i, 0);
        poke(i + 1, 0xA);
    }
    printf("full %X\n", error(Dump("adfs::0.$.t.dump", 16, ENTRY_POINT, 0)));
}

no_extent()                                     /* 129: writes a file when the heap has only room for 12 bytes */
{
    int s, i, done;
    s = FindOutput("store:short", 11);
    leave(0);
    for (i = 0; i < 4; i++) {                   /* four places that aren't side by side */
        Deallocate(bits[i * 2]);
        bits[i * 2] = 0;
    }
    printf("written %X, ", error(SBlockWrite(&done, s, 20000, area)));
    printf("closed %X\n", error(CloseStream(s)));
    restore();
    fflush(stdout);
    printf("deleted %X\n", error(DeleteFile("store:short", 11)));
}

say_message(r) int r;
{
    int n, len;
    char detected[20], about[20], text[80];
    GetErrorMessage(detected, 20, &n, about, 20, &n, text, 79, &len, r);
    text[len] = 0;
    printf("%s\n", text);
}

percent()                                       /* 26 */
{
    say_message(FindInput("adfs::0.$.t.50%off", 18));
    say_message(FindInput("adfs::0.$.t.%off%", 17));
    say_message(FindInput("adfs::0.$.t.plain", 17));
    say_message(SetErrorInformation(FindInput("nosuch:one", 10), "", 0));
}

wrong_action()                                  /* 41 */
{
    int count;
    count = 0;
    printf("action %X\n", error(ControlEventVariable(ESCAPE, 5, 1, 0)));
    printf("action %X\n", error(ControlEventVariable(ESCAPE, 5, &count, 0)));
    printf("address %X\n", error(ControlEventVariable(ESCAPE, 1, 1, 0)));
    printf("right %X, ", error(ControlEventVariable(ESCAPE, 1, &count, 0)));
    printf("taken %X, ", error(ControlEventVariable(ESCAPE, 4, &count, 0)));
    printf("stopped %X\n", error(ControlEventVariable(ESCAPE, 3, &count, 0)));
}

lost_handlers()                                 /* 42 */
{
    int i, r, before;
    before = room();
    for (i = 0; i < 100; i++) r = DeclareEventHandler(hold, ESCAPE, 3, 0);
    printf("%X, lost %d\n", error(r), before - room());
}

char econet[] = {                               /* 6502 code, for 0A00: as if there was an Econet */
    /* 0A00: OSBYTE. 50 (sent), 51 (did it come?) and 143, 18 (use the filing system) are ours */
    0xC9, 0x32, 0xF0, 0x0D, 0xC9, 0x33, 0xF0, 0x0C, 0xC9, 0x8F, 0xD0, 0x0C, 0xE0, 0x12, 0xD0, 8,
    0x60,
    0xA2, 0, 0x60,
    0xAE, 0xC2, 0x0A, 0x60,
    /* 0A18: the others go on */
    0x6C, 0xBA, 0x0A,
    /* 0A1B: OSWORD. 17, 19 and 20 are ours */
    0xC9, 0x11, 0x90, 0x5C, 0xC9, 0x15, 0xB0, 0x58, 0xC9, 0x12, 0xF0, 0x54, 0x86, 0xA8, 0x84, 0xA9,
    0xA0, 0, 0xC9, 0x13, 0xF0, 0x1F, 0xC9, 0x14, 0xF0, 0x32, 0xB1, 0xA8, 0xD0, 0x0B, 0xAD, 0xC3,
    0x0A, 0x91, 0xA8, 0xF0, 3, 0xCE, 0xC3, 0x0A,
    0x60,
    /* 0A44: 17: who answered? 1.200 */
    0xA0, 3, 0xA9, 0xC8, 0x91, 0xA8, 0xC8, 0xA9, 1, 0x91, 0xA8, 0x60,
    /* 0A50: 19: sets the printer server, or refuses */
    0xB1, 0xA8, 0xC9, 3, 0xD0, 0xED, 0xAD, 0xC4, 0x0A, 0xF0, 0xE8, 0, 0xA9, 0x4E, 0x6F, 0x74,
    0x20, 0x74, 0x68, 0x65, 0x72, 0x65, 0,
    /* 0A67: 20: the file server's time */
    0xA0, 3, 0x98, 0x38, 0xE9, 3, 0x91, 0xA8, 0xC8,
    0xB9, 0xC1, 0x0A, 0x91, 0xA8, 0xC8, 0xC0, 9, 0xD0, 0xF6, 0x60,
    0x6C, 0xBC, 0x0A,
    /* 0A7E: OSFILE 5: gives a file the date */
    0xC9, 5, 0xD0, 0x25, 0x8E, 0xB8, 0x0A, 0x8C, 0xB9, 0x0A, 0x20, 0xA7, 0x0A, 0x48, 0xAE, 0xB8,
    0x0A, 0xAC, 0xB9, 0x0A, 0x86, 0xA8, 0x84, 0xA9, 0xA0, 0x0F, 0xAD, 0xC5, 0x0A, 0x91, 0xA8, 0xC8,
    0xAD, 0xC6, 0x0A, 0x91, 0xA8, 0xA4, 0xA9, 0x68, 0x60,
    0x6C, 0xBE, 0x0A,
    /* 0AAA: OSARGS: the filing system is the 5th, the NFS */
    0x48, 0x98, 0xD0, 6, 0x68, 0xD0, 4, 0xA9, 5, 0x60,
    0x68,
    0x6C, 0xC0, 0x0A,
    0,
    0,
    /* 0ABA: what the vectors were */
    0, 0,
    0, 0,
    0, 0,
    0, 0,
    /* 0AC2: 51 gives this: nothing came */
    0x7F,
    /* 0AC3: 17 accepts so many */
    1,
    /* 0AC4: does 19 refuse? */
    0,
    /* 0AC5: day, month and year, hour, minute, second */
    0, 0, 0, 0, 0,
    /* 0ACA: USERV comes here. All four vectors change at once, as poke needs them */
    8, 0x78, 0xA9, 0x0A, 0x8D, 0x0B, 2, 0x8D, 0x0D, 2, 0x8D, 0x13, 2, 0x8D, 0x15, 2,
    0xA9, 0, 0x8D, 0x0A, 2, 0xA9, 0x1B, 0x8D, 0x0C, 2, 0xA9, 0x7E, 0x8D, 0x12, 2, 0xA9,
    0xAA, 0x8D, 0x14, 2, 0x28, 0x60,
};

#define REPLY 0xC2                              /* where those are */
#define OPENS 0xC3
#define REFUSE 0xC4
#define DATE 0xC5
#define INSTALL 0xCA

int vectors[] = {0x20A, 0x20C, 0x212, 0x214};    /* BYTEV, WORDV, FILEV and ARGSV */

/* ADFS answers in place of a file server. The date is the 23rd of December, and "high" is what a later server puts
   above the day */
start_econet(year, high) int year, high;
{
    int i, s, *p, *device, driver;
    static int none[2];
    econet[DATE] = high * 32 + 23;
    econet[DATE + 1] = year * 16 + 12;
    econet[DATE + 2] = 12;
    econet[DATE + 3] = 34;
    econet[DATE + 4] = 56;
    for (i = 0; i < 4; i++) {
        econet[0xBA + i * 2] = peek(vectors[i]);
        econet[0xBB + i * 2] = peek(vectors[i] + 1);
    }
    for (i = 0; i < sizeof(econet); i++) poke(0xA00 + i, econet[i]);
    poke(0x200, INSTALL);
    poke(0x201, 0xA);
    os_call(136, 0, 0);                         /* calls USERV */
    s = FindInput("adfs::0.$.t.hi-cmd", 18);    /* its stream leads to the driver of filing systems */
    driver = 0;
    for (i = 2, p = (int *) s; i < 20 && driver == 0; i++) {
        device = (int *) p[i];
        if (p[i] > 0 && p[i] < 0x100000 && p[i] % 4 == 0 && *device == ADFS) driver = device[4];
    }
    CloseStream(s);
    OSWord(2, none);                            /* the clock isn't set */
    printf("nfs %X\n", error(AddDevice("nfs", 3, driver)));
}

say_date(r, s) int r; struct stamp *s;
{
    int n;
    char out[24];
    n = 0;
    if (r >= 0) r = StandardTimeOfBinaryTime(out, 23, &n, s);
    out[n] = 0;
    printf("%X, %s\n", error(r), out);
}

server_time(year, high) int year, high;         /* 25 */
{
    int n;
    char out[24];
    start_econet(year, high);
    n = 0;
    StandardTime(out, 23, &n);
    out[n > 16 ? 16 : n] = 0;
    printf("time %s\n", out);
}

server_date()                                   /* 43 */
{
    int about[4], f;
    struct stamp s;
    f = FindOutput("adfs::0.$.sdisc", 15);      /* Panos uses this command of the NFS. Here it only returns */
    SWriteByte(f, 0x60);
    CloseStream(f);
    about[0] = about[1] = 0xFFFF0900;
    about[2] = 1;
    about[3] = 0x33;
    s.low = s.high = 0;
    SetFileInformation("adfs::0.$.sdisc", 15, about, &s);
    start_econet(13, 2);
    say_date(GetFileInformation(about, &s, "nfs:$.sdisc", 11), &s);
    poke(0xA00 + DATE, 23);                     /* from one that knows only four bits */
    say_date(GetFileInformation(about, &s, "nfs:$.sdisc", 11), &s);
}

/* fills the stack below here with negative numbers that begin with a 3, the answer of a printer that is ready */
int soil_answers()
{
    int i, x[1500];
    for (i = 0; i < 1500; i++) x[i] = 0x80000003;
    return x[7];
}

network_printer()                               /* 55 */
{
    int s;
    start_econet(13, 2);
    s = FindOutput("printer#1.200:", 14);
    printf("station %X\n", s < 0 ? error(s) : 0);
    if (s >= 0) CloseStream(s);
    poke(0xA00 + REPLY, 0);
    poke(0xA00 + OPENS, 1);
    soil_answers();
    s = FindOutput("printer#laser:", 14);
    printf("name %X\n", s < 0 ? error(s) : 0);
    if (s >= 0) CloseStream(s);
    poke(0xA00 + REFUSE, 1);
    s = FindOutput("printer#1.201:", 14);
    printf("refused %X\n", s < 0 ? error(s) : 0);
    if (s < 0) say_message(s);
}

damage()                                        /* 60 */
{
    int size, a, b, c, *header;
    size = Allocate(&a, 4000);                  /* so large that they are side by side, after all the others */
    Allocate(&b, 4000);
    Allocate(&c, 4000);
    fflush(stdout);
    header = (int *) (a + size);                /* of b, which says where the next block is */
    header[0] = header[1] = 0x12345;
    Deallocate(c);                              /* is looked for from the start, so by way of b */
    printf("still here\n");
}

no_day()                                        /* 77 */
{
    try_time("1986-02-00 11:23:12.14");
    try_time("00 Feb 86 11:23:12");
    try_time("1986-02-01 11:23:12.14");
    try_time("31 Jan 86 11:23:12");
}

/* where the stack is, to see whether a call leaves something on it */
int stack_now(n) int n;
{
    return (int) &n;
}

signals_directory(extension, n) char *extension; int n;
{
    int r, handle, before;
    before = stack_now(0);
    r = XInitDirRead(&handle, "store:", 6, 0, 0, extension, n);
    before -= stack_now(0);
    printf("%d of %s: %d files, %d bytes left on the stack\n", n, extension, r, before);
    EndDirRead(handle);
}

last_argument()                                 /* 82 */
{
    CloseStream(make("store:one-mod", 5));
    CloseStream(make("store:two-mod", 5));
    CloseStream(make("store:one-def", 5));
    signals_directory("-mod", 4);
    signals_directory("-def", 4);
    signals_directory("-models", 4);            /* only the first 4 letters are the extension */
}

name_by_number()                                /* 83 */
{
    int i, n, len, before;
    char name[40], other[40];
    for (i = 0; i < 3; i++) {
        GetGlobalStringName(other, 39, &len, i);
        other[len] = 0;
        n = 0;
        before = stack_now(0);
        XGetGlobalStringName(name, 39, &n, i);
        before -= stack_now(0);
        name[n] = 0;
        printf("%d: %s, %d bytes left on the stack\n", i, n > 0 && same_text(name, other) ? "the same" : "wrong", before);
    }
}

int same_text(a, b) char *a, *b;
{
    while (*a != 0 && *a == *b) a++, b++;
    return *a == *b;
}

list_directory(name, extension) char *name, *extension;
{
    int i, r, handle, len, info[12];
    char file[40];
    r = InitDirRead(&handle, name, length(name), 1, 0, extension, length(extension));
    printf("%s, %s: %X", name, extension, error(r));
    for (i = 1; i <= r; i++) {
        GetDirEntry(file, 39, &len, info, i, handle);
        file[len] = 0;
        printf(" %s", file);
    }
    if (r >= 0) EndDirRead(handle);
    printf("\n");
}

last_dash()                                     /* 29 */
{
    CreateDirectory("adfs::0.$.t.src", 15);
    CloseStream(make("adfs::0.$.t.src.one-mod", 5));
    CloseStream(make("adfs::0.$.t.src.two-def", 5));
    CloseStream(make("adfs::0.$.t.src.plain", 5));
    list_directory("adfs::0.$.t.src", "");
    list_directory("adfs::0.$.t.src-", "");
    list_directory("adfs::0.$.t.src-", "-mod");
    list_directory("adfs::0.$.t.none-", "");
    CreateDirectory("store:src", 9);
    CloseStream(make("store:src.one-mod", 5));
    list_directory("store:src-", "-mod");
    list_directory("store:-", "");
}

new_directory(name, new) char *name, *new;      /* 67: these are the same on both, and on Acorn's */
{
    int about[4], stamp[2];
    CreateDirectory(name, length(name));
    GetFileInformation(about, stamp, name, length(name));
    printf("%s: locked %d, ", name, (about[3] & 8) != 0);
    printf("renamed %d, ", RenameFile(name, length(name), new, length(new)) >= 0);
    printf("deleted %d\n", DeleteFile(name, length(name)) >= 0);
}

/* what a command file ended with */
obeyed(name) char *name;
{
    int r, result;
    soil();
    r = Obey(name, length(name), "", 0);
    printf("ended with %X\n", error(r));
    fflush(stdout);
    soil();
    result = 1234;
    r = ObeyFile(&result, name, length(name), "it", 2, "", 0);
    printf("%X, ended with %X\n", error(r), result);
    fflush(stdout);
}

command_result()                                /* 1 */
{
    int s;
    obeyed("adfs::0.$.t.hi-cmd");
    s = FindOutput("adfs::0.$.t.no-cmd", 18);
    SBlockWrite(&s, s, 8, "$nosuch\n");
    CloseStream(s);
    obeyed("adfs::0.$.t.no-cmd");
}

int forget;                                     /* what the handler says isn't known */

int go_on(request, reason, place, cause) int request, reason, *place, *cause;
{
    if (request != 2) return 0;                 /* 2 is an error in this program */
    cause[0] &= ~forget;
    return 1;                                   /* it is dealt with */
}

cannot_resume(n) int n;                         /* 39, and 139 for one that can */
{
    DeclareConditionHandler(go_on);
    forget = n == 39 ? 2 : 0;                   /* the stack pointer */
    fflush(stdout);
    XFindInput("adfs::0.$.t.none", 16);
    printf("went on\n");
}

main(argc, argv) int argc; char *argv[];
{
    int n, i;
    n = 0;
    DeclareData("mine", 4, "Box", 3, &box);
    for (i = 0; argv[1][i] != 0; i++) n = n * 10 + argv[1][i] - '0';
    switch (n) {
    case 62: heap_top(); break;
    case 44: streams(); break;
    case 35: block_read(); break;
    case 32: flush_update(); break;
    case 232: flush_output(); break;
    case 33: move_to_end(); break;
    case 133: move_past_end(); break;
    case 34: past_end(); break;
    case 36: refused(); break;
    case 136: none_selected(); break;
    case 12: give_back(); break;
    case 15: give_back_full(); break;
    case 16: give_back_errors(); break;
    case 9: whole_name(); break;
    case 10: lost_information(); break;
    case 11: no_elements(); break;
    case 17: last_comma(); break;
    case 20: dash_inside(); break;
    case 1133: apostrophe(); break;
    case 57: print_long(); break;
    case 157: printed(); break;
    case 45: close_selected(); break;
    case 46: refuse_selection(); break;
    case 47: all_of_type(); break;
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
    case 75: full_stream(); break;
    case 175: full_arguments(); break;
    case 275: full_substitute(); break;
    case 28: full_directory(); break;
    case 74: store_end(); break;
    case 72: store_name(); break;
    case 5: escape_line(); break;
    case 127: case 227: read_on(n); break;
    case 27: directory_event(); break;
    case 30: any_capitals(); break;
    case 38: keep_value(); break;
    case 49: begins_with_x(); break;
    case 51: code_address(); break;
    case 52: names_outside(); break;
    case 53: partly_linked(); break;
    case 4: empty_alias(); break;
    case 7: short_number(); break;
    case 23: dump_error(); break;
    case 129: no_extent(); break;
    case 25: server_time(13, 2); break;
    case 225: server_time(5, 0); break;         /* one that knows only four bits */
    case 26: percent(); break;
    case 41: wrong_action(); break;
    case 42: lost_handlers(); break;
    case 43: server_date(); break;
    case 55: network_printer(); break;
    case 60: damage(); break;
    case 77: no_day(); break;
    case 1: command_result(); break;
    case 39: case 139: cannot_resume(n); break;
    case 29: last_dash(); break;
    case 67: new_directory("store:dir", "store:new"); new_directory("adfs::0.$.t.dir", "adfs::0.$.t.new"); break;
    case 82: last_argument(); break;
    case 83: name_by_number(); break;
    case 64: store_long_name(); break;
    case 124: store_sixteen(); break;
    case 65: store_ten_open(); break;
    case 68: store_no_clock(); break;
    case 69: store_carets(); break;
    case 71: store_inside(); break;
    case 73: store_beyond(); break;
    case 58: run_well(); break;
    case 109: name_of_c(); break;
    case 108: long_leaf(); break;
    case 24: no_network(); break;
    case 40: event_status(); break;
    case 140: statuses(); break;
    case 85: other_event(); break;
    case 86: unwanted_events(); break;
    case 186: press_escape(); break;
    case 87: overflow(); break;
    case 115: count_screens(); count_screens(); break;
    case 215: early_screens(); count_screens(); break;
    case 315: XRun("adfs::0.$.t.faults-rif", 22, "415", 3); count_screens(); break;
    case 415: stopping = 1; count_screens(); break;         /* ends with one in the queue */
    case 187: tell_lost(); overflow(); overflow(); break;
    case 287: overflow(); tell_lost(); overflow(); break;   /* lost before anything asks to be told */
    case 387: XRun("adfs::0.$.t.faults-rif", 22, "487", 3); tell_lost(); overflow(); break;
    case 487: stopping = 1; tell_lost(); overflow(); break; /* ends with a full queue */
    case 54: case 154: case 254: today(); break;
    case 78: standard_times(); break;
    case 178: bad_times(); break;
    case 278: textual_times(); break;
    case 378: pass_midnight(); break;
    case 128: InterpretString(".compatible", 11); full_directory(); break;
    }
    printf("done %d\n", n);
}
