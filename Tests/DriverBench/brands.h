// A Nikon Z 6, a Sony A7 IV and a Fujifilm X-T3, as far as the driver and the basic functions of the app need them. Included by fakeusb.c.
// What a real one does may differ. These follow what libgphoto2 expects of each brand.
typedef struct {
    uint16_t code, type; // PTP data types: 1 INT8, 2 UINT8, 3 INT16, 4 UINT16, 5 INT32, 6 UINT32
    int writable;
    uint32_t now;
    int n;
    uint32_t list[12];
} Prop;

static Prop nikonProps[] = {
    {0x500e, 4, 0, 1, 4, {1, 2, 3, 4}},
    {0x500f, 4, 1, 400, 4, {100, 200, 400, 800}},
    {0x5007, 4, 1, 560, 4, {280, 400, 560, 800}},
    {0xd100, 6, 1, 0x0001007d, 7, {0x00010fa0, 0x0001007d, 0x0001003c, 0x000a000d, 0x000d000a, 0x001e0001, 0xffffffff}},
    {0x500d, 6, 1, 80, 2, {80, 13000}},
    {0x5010, 3, 1, 0, 3, {(uint32_t)-333, 0, 333}},
    {0x5005, 4, 1, 2, 2, {2, 4}},
};
static Prop sonyProps[] = {
    {0x500e, 6, 1, 1, 4, {1, 2, 3, 4}},
    {0xd21e, 6, 1, 400, 4, {0x00ffffff, 100, 400, 800}},
    {0x5007, 4, 1, 400, 3, {280, 400, 800}},
    {0xd20d, 6, 1, 0x0001007d, 5, {0x000103e8, 0x0001007d, 0x0004000a, 0x012c000a, 0}},
    {0x500a, 4, 1, 1, 2, {1, 2}},
    {0xd222, 4, 1, 1, 3, {1, 0x11, 0x10}},
    {0xd213, 2, 0, 1, 0, {0}},
    {0xd215, 4, 0, 0, 0, {0}},
};
static Prop fujiProps[] = {
    {0x500e, 4, 0, 1, 4, {1, 2, 3, 4}},
    {0x500f, 5, 1, 400, 3, {160, 400, 800}},
    {0x5007, 4, 1, 400, 3, {280, 400, 800}},
    {0x500d, 6, 1, 7812, 5, {244, 7812, 500000, 1587401, 32000000}},
    {0xd208, 4, 1, 0, 0, {0}},
    {0xd209, 4, 0, 2, 0, {0}},
    {0xd207, 4, 1, 1, 0, {0}},
    {0xd38c, 4, 1, 0, 0, {0}},
};
static int brand(void) { return has("nikon") ? 1 : has("sony") ? 2 : has("fuji") ? 3 : 0; }
static Prop *props(int *n) {
    if (brand() == 1) return *n = sizeof nikonProps / sizeof(Prop), nikonProps;
    if (brand() == 2) return *n = sizeof sonyProps / sizeof(Prop), sonyProps;
    return *n = sizeof fujiProps / sizeof(Prop), fujiProps;
}
static Prop *prop(uint16_t code) {
    int n;
    Prop *p = props(&n);
    for (int i = 0; i < n; i++)
        if (p[i].code == code) return p + i;
    return NULL;
}
static void val(Buf *b, uint16_t type, uint32_t v) {
    if (type < 3) u8(b, v);
    else if (type < 5) u16(b, v);
    else u32(b, v);
}

// Photos since the camera was opened. A Sony forgets each one when it was fetched.
static int fetched;
static int ready(void) {
    int n = 0;
    while (n < files && now() >= announceAt[n]) n++;
    return n;
}
static void take(const char *raw) {
    static int number;
    if (!files) number = 0;
    char n[32];
    photos++;
    double at = now() + num("FAKE_EXPOSURE", 0.05);
    exposingUntil = at;
    sprintf(n, "%s%04d.%s", brand() == 1 ? "DSC_" : brand() == 2 ? "DSC0" : "DSCF", ++number, raw);
    named(at, n);
    if (has("pair")) {
        strcpy(strchr(n, '.'), ".JPG");
        named(at, n);
    }
    say("PHOTO %d", photos);
}

static void info(Buf *d, const char *n, uint32_t storage, uint32_t parent) {
    int folder = !strchr(n, '.');
    u32(d, storage);
    u16(d, folder ? 0x3001 : strstr(n, ".JPG") ? 0x3801 : brand() == 2 ? 0xb101 : 0x3000);
    u16(d, 0);
    u32(d, folder ? 0 : (uint32_t)num("FAKE_SIZE", 1000));
    u16(d, 0x3808);
    for (int i = 0; i < 6; i++) u32(d, 0);
    u32(d, parent);
    u16(d, folder);
    u32(d, 0);
    u32(d, 0);
    str(d, has("nameless") && !folder ? "" : n);
    str(d, "20261230T120000");
    str(d, "20261230T120000");
    str(d, "");
}

// The first byte says which photo it is, so that a test can tell them apart.
static void content(Buf *d, int which, uint32_t from, uint32_t n) {
    for (uint32_t i = from; i < from + n; i++) u8(d, i ? i * 31 >> 8 : which + 1);
}

// Live view: some bytes of the maker, then the picture. The number in it goes up with every frame.
static void frame(Buf *d) {
    static uint8_t number;
    int header = brand() == 1 ? 128 : brand() == 2 ? 8 : 0;
    if (brand() == 2) u32(d, header);
    while (d->n < header) u8(d, 0);
    u16(d, 0xd8ff);
    u8(d, ++number);
    for (int i = 0; i < 100; i++) u8(d, 7);
    u16(d, 0xd9ff);
}
static int looking;

static int brandAnswer(uint16_t code, const uint32_t *p, const Buf *sent, Buf *d, Buf *r, uint16_t *rc) {
    uint32_t size = num("FAKE_SIZE", 1000), storage = brand() == 3 ? 0x10000001 : 0x00010001;
    int n;
    Prop *all = props(&n), *one;
    switch (code) {
    case 0x1001: {
        static const uint16_t ops[4][24] = {{0},
            {0x1001, 0x1002, 0x1003, 0x1004, 0x1005, 0x1007, 0x1008, 0x1009, 0x1014, 0x1015, 0x1016, 0x101b, 0x90c7, 0x90c8, 0x9201, 0x9202, 0x9203, 0x9207},
            {0x1001, 0x1002, 0x1003, 0x1004, 0x1005, 0x1007, 0x1008, 0x1009, 0x9201, 0x9202, 0x9205, 0x9207, 0x9209},
            {0x1001, 0x1002, 0x1003, 0x1004, 0x1005, 0x1007, 0x1008, 0x1009, 0x100e, 0x1014, 0x1015, 0x1016, 0x101b}};
        int k = 0;
        while (ops[brand()][k]) k++;
        u16(d, 100);
        u32(d, brand() == 1 ? 0xa : brand() == 2 ? 0x11 : 0xe);
        u16(d, 100);
        str(d, "");
        u16(d, 0);
        u32(d, k);
        for (int i = 0; i < k; i++) u16(d, ops[brand()][i]);
        u32(d, 0);
        u32(d, brand() == 2 ? 0 : n);
        for (int i = 0; brand() != 2 && i < n; i++) u16(d, all[i].code);
        u32(d, 0);
        u32(d, 1);
        u16(d, 0x3801);
        str(d, brand() == 1 ? "Nikon Corporation" : brand() == 2 ? "Sony Corporation" : "FUJIFILM");
        str(d, brand() == 1 ? "Z 6" : brand() == 2 ? "ILCE-7M4" : "X-T3");
        str(d, "1.0");
        str(d, "4711");
        return 1;
    }
    case 0x1004:
        u32(d, 1);
        u32(d, storage);
        return 1;
    case 0x1005: return 0;
    case 0x1007: { // Storage, format, parent.
        uint32_t folder = brand() == 1 ? 0x900 : 0;
        int k = brand() == 2 ? 0 : ready();
        if (folder && (p[2] == 0xffffffff)) {
            u32(d, 1);
            u32(d, folder);
        } else if (folder && p[2] == 0) {
            u32(d, k + 1);
            u32(d, folder);
            for (int i = 0; i < k; i++) u32(d, 0x1001 + i);
        } else {
            u32(d, k);
            for (int i = 0; i < k; i++) u32(d, 0x1001 + i);
        }
        return 1;
    }
    case 0x1008:
        if (p[0] == 0x900) info(d, "100NCZ_6", storage, 0);
        else if (p[0] == 0xffffc002 || p[0] == 0x80000001) info(d, "LIVE.JPG", 0, 0);
        else if (p[0] == 0xffffc001) {
            if (fetched >= ready()) return *rc = 0x2009, 1;
            info(d, names[fetched], 0, 0);
        } else info(d, names[p[0] - 0x1001], storage, brand() == 1 ? 0x900 : 0);
        return 1;
    case 0x1009:
        if (p[0] == 0xffffc002 || p[0] == 0x80000001) frame(d);
        else if (p[0] == 0xffffc001) {
            say("hands over %s", names[fetched]);
            content(d, fetched++, 0, size);
        } else content(d, p[0] - 0x1001, 0, size);
        return 1;
    case 0x101b: {
        uint32_t k = p[1] >= num("FAKE_STOP", 4e9) ? 0 : p[2];
        if (p[1] + k > size) k = size - p[1];
        content(d, p[0] - 0x1001, p[1], k);
        u32(r, k);
        return 1;
    }
    case 0x100b:
        // The driver takes the last frame of a Fujifilm away. Anything else would be a photo.
        if (p[0] != 0x80000001) say("DELETE");
        return 0;
    case 0x1014: // Description of a property.
        if (!(one = prop(p[0]))) return *rc = 0x200a, 1;
        u16(d, one->code);
        u16(d, one->type);
        u8(d, one->writable);
        val(d, one->type, one->now);
        val(d, one->type, one->now);
        u8(d, one->n ? 2 : 0);
        if (one->n) u16(d, one->n);
        for (int i = 0; i < one->n; i++) val(d, one->type, one->list[i]);
        return 1;
    case 0x1015:
        if (p[0] == 0xd212) return u16(d, 0), 1; // Fujifilm: no news.
        if (brand() == 1 && p[0] == 0xd1a2) return u8(d, looking), 1; // Nikon: whether live view is on.
        if (!(one = prop(p[0]))) return *rc = 0x200a, 1;
        val(d, one->type, one->now);
        return 1;
    case 0x1016:
    case 0x9205:
        if (!(one = prop(p[0]))) return *rc = brand() == 1 ? 0x200a : 0x2001, 0;
        memcpy(&one->now, sent->b, sent->n > 4 ? 4 : sent->n);
        say("set %04x to %x", one->code, one->now);
        return 0;
    // Nikon
    case 0x90c7: {
        static int told;
        if (!files) told = 0;
        int k = ready(), news = k - told;
        u16(d, news ? news + 1 : 0);
        for (; told < k; told++) {
            u16(d, 0x4002);
            u32(d, 0x1001 + told);
        }
        if (news) {
            u16(d, 0x400d);
            u32(d, 0);
        }
        return 1;
    }
    case 0x90c8:
        if (now() < exposingUntil) *rc = 0x2019;
        return 0;
    case 0x9201: // Of a Nikon. A Sony is asked the same number when it is connected.
        looking = 1;
        return 0;
    case 0x9203:
        if (!looking) return *rc = 0xa00b, 1;
        frame(d);
        return 1;
    // One number for two things: the release of a Nikon, and the buttons of a Sony.
    case 0x9207:
        if (brand() == 1) {
            if (has("blur")) return *rc = 0xa002, 0;
            say("to %s, %s", p[1] ? "memory" : "card", p[0] == 0xfffffffe ? "focuses" : "keeps focus");
            take("NEF");
        } else if (p[0] == 0xd2c2 && sent && sent->b[0] == 2) {
            if (!has("blur")) take("ARW");
            else say("no focus, no photo");
        }
        return 0;
    // Sony
    case 0x9202: {
        uint16_t codes[] = {0x500e, 0x5007, 0x500a, 0xd21e, 0xd20d, 0xd222, 0xd213, 0xd215};
        u16(d, 300);
        u32(d, sizeof codes / 2);
        for (int i = 0; i < sizeof codes / 2; i++) u16(d, codes[i]);
        u32(d, 0);
        return 1;
    }
    case 0x9209: {
        int left = ready() - fetched;
        prop(0xd215)->now = left > 0 ? 0x8000 + left : 0;
        u32(d, n);
        u32(d, 0);
        for (int i = 0; i < n; i++) {
            u16(d, all[i].code);
            u16(d, all[i].type);
            u8(d, all[i].writable);
            u8(d, 1);
            val(d, all[i].type, all[i].now);
            val(d, all[i].type, all[i].now);
            u8(d, all[i].n ? 2 : 0);
            for (int twice = 0; all[i].n && twice < 2; twice++) {
                u16(d, all[i].n);
                for (int k = 0; k < all[i].n; k++) val(d, all[i].type, all[i].list[k]);
            }
        }
        return 1;
    }
    // Fujifilm: the action was set before, 0x0200 focuses and 0x0304 takes the photo.
    case 0x100e:
        prop(0xd209)->now = has("blur") ? 3 : 2;
        if (prop(0xd208)->now == 0x0304) take("RAF");
        return 0;
    default: return 0;
    }
}
static void brandReset(void) {
    fetched = 0;
    looking = 0;
    prop(0x500e)->now = 1;
    if (brand() == 2) prop(0xd222)->now = 1;
}
static int brandUSB(int v, int d) { return brand() == 1 ? v == 0x04b0 && d == 0x0443 : brand() == 2 ? v == 0x054c && d == 0x0da7 : v == 0x04cb && d == 0x02dd; }
