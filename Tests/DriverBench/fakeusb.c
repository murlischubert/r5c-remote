// A port library for libgphoto2 that is not connected to anything: it answers like a Canon EOS in PTP. For tests of the app's helper only.
#include <gphoto2/gphoto2-port-info-list.h>
#include <gphoto2/gphoto2-port-library.h>
#include <gphoto2/gphoto2-port-result.h>
#include <gphoto2/gphoto2-port.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>

#define OLCEVENT 0xc1a5
#define OLCVERSION 0xd199
static double now(void) {
    struct timeval t;
    gettimeofday(&t, 0);
    return t.tv_sec + t.tv_usec / 1e6;
}
static int has(const char *w) {
    const char *s = getenv("FAKE");
    return s && strstr(s, w) != NULL;
}
static double num(const char *n, double d) {
    const char *s = getenv(n);
    return s ? atof(s) : d;
}
static double t0;
static void say(const char *f, ...) {
    const char *p = getenv("FAKE_LOG");
    if (!p) return;
    FILE *o = fopen(p, "a");
    if (!o) return;
    if (!t0) t0 = now();
    fprintf(o, "%8.3f ", now() - t0);
    va_list a;
    va_start(a, f);
    vfprintf(o, f, a);
    va_end(a);
    fputc('\n', o);
    fclose(o);
}

typedef struct {
    uint8_t *b;
    size_t n;
} Buf;
static void put(Buf *b, const void *d, size_t n) {
    b->b = realloc(b->b, b->n + n);
    memcpy(b->b + b->n, d, n);
    b->n += n;
}
static void u8(Buf *b, uint8_t v) { put(b, &v, 1); }
static void u16(Buf *b, uint16_t v) { put(b, &v, 2); }
static void u32(Buf *b, uint32_t v) { put(b, &v, 4); }
static void str(Buf *b, const char *s) {
    if (!*s) {
        u8(b, 0);
        return;
    }
    u8(b, strlen(s) + 1);
    for (; *s; s++) u16(b, *s);
    u16(b, 0);
}

// What waits to be read: up to two transfers, data and response.
static Buf out[4];
static int outs;
static size_t taken;
static Buf in;
static int pressedHalf, pressedFull, photos, offRefused, begun;
static double exposingUntil, announceAt[4096];
static int announced[4096], files, writing, focusEvents;
static char names[4096][32];

static void queue(uint16_t type, uint16_t code, uint32_t trans, const Buf *d) {
    Buf *b = &out[outs++];
    b->b = NULL;
    b->n = 0;
    u32(b, 12 + (d ? d->n : 0));
    u16(b, type);
    u16(b, code);
    u32(b, trans);
    if (d && d->n) put(b, d->b, d->n);
}

static void named(double at, const char *n) {
    strcpy(names[files], n);
    announceAt[files] = at;
    announced[files] = 0;
    files++;
}
static void file(double at) {
    static int number;
    if (!files) number = 0;
    char n[32];
    sprintf(n, "IMG_%04d.CR3", ++number);
    named(at, n);
    if (has("pair")) {
        sprintf(n, "IMG_%04d.JPG", number);
        named(at + num("FAKE_LATE", 0.2), n);
    }
}
static void fileName(int h, char *o) { strcpy(o, names[h - 1]); }

static void events(Buf *b) {
    if (!begun) {
        begun = 1;
        u32(b, 16);
        u32(b, 0xc189);
        u32(b, 0xd102);
        u32(b, 0x70);
        u32(b, 16);
        u32(b, 0xc189);
        u32(b, 0xd1b0);
        u32(b, 0);
        u32(b, 16);
        u32(b, 0xc189);
        u32(b, OLCVERSION);
        u32(b, 0x13);
    }
    if (focusEvents) {
        focusEvents = 0; // Focus info, seven zeros: no focus.
        u32(b, 28);
        u32(b, OLCEVENT);
        u32(b, 20);
        u16(b, 0x0100);
        u16(b, 0);
        for (int i = 0; i < 12; i++) u8(b, 0);
    }
    if (has("writing") && !writing) {
        writing = 1;
        int n = num("FAKE_FILES", 0);
        for (int i = 0; i < n; i++) {
            char t[32];
            sprintf(t, "BST_%04d.CR3", i + 1);
            named(now() + 0.3 + i * num("FAKE_EVERY", 0.047), t);
        }
    }
    for (int i = 0; i < files; i++)
        if (!announced[i] && now() >= announceAt[i]) {
            char n[32];
            fileName(i + 1, n);
            announced[i] = 1;
            say("announces %s", n);
            uint32_t size = 0x28 + strlen(n) + 1;
            size = (size + 3) & ~3;
            size_t s = b->n;
            u32(b, size);
            u32(b, 0xc181);
            u32(b, 0x1000 + i + 1);
            u32(b, 0x00010001);
            u32(b, 0x3801);
            u32(b, 0);
            u32(b, 0);
            u32(b, (uint32_t)num("FAKE_SIZE", 1000));
            u32(b, 0);
            u32(b, 0);
            put(b, n, strlen(n) + 1);
            while (b->n - s < size) u8(b, 0);
        }
    u32(b, 8);
    u32(b, 0);
}

#include "brands.h"

static void answer(uint16_t code, uint32_t trans, const uint32_t *p, int np, const Buf *sent) {
    Buf d = {0}, r = {0};
    int hasData = 0;
    uint16_t rc = 0x2001;
    int old = has("old");
    if (brand()) hasData = brandAnswer(code, p, sent, &d, &r, &rc);
    else switch (code) {
    case 0x1001: {
        hasData = 1;
        u16(&d, 100);
        u32(&d, 0xb);
        u16(&d, 100);
        str(&d, "");
        u16(&d, 0);
        uint16_t ops[] = {0x1001, 0x1002, 0x1003, 0x1004, 0x1005, 0x1007, 0x1008, 0x1009, 0x9101, 0x9102, 0x910f,
                          0x9110, 0x9114, 0x9115, 0x9116, 0x911a, 0x101b, 0x911d, 0x9153, 0x915b, 0x9128, 0x9129};
        int n = sizeof ops / 2 - (old ? 2 : 0);
        u32(&d, n);
        for (int i = 0; i < n; i++) u16(&d, ops[i]);
        u32(&d, 0);
        u32(&d, 0);
        u32(&d, 0);
        u32(&d, 1);
        u16(&d, 0x3801);
        str(&d, "Canon Inc.");
        str(&d, old ? "Canon EOS 1000D" : "Canon EOS R5 C");
        str(&d, "1.0");
        str(&d, "1");
        break;
    }
    case 0x1004:
    case 0x9101:
        hasData = 1;
        u32(&d, 1);
        u32(&d, 0x00010001);
        break;
    case 0x1005:
    case 0x9102:
        hasData = 1;
        u16(&d, 4);
        u16(&d, 3);
        u16(&d, 0);
        for (int i = 0; i < 4; i++) u32(&d, 100000000);
        u32(&d, 1000);
        str(&d, "CARD");
        str(&d, "CARD");
        break;
    case 0x1007:
        hasData = 1;
        u32(&d, 0);
        break;
    case 0x1008: {
        hasData = 1;
        char n[32];
        fileName(p[0] - 0x1000, n);
        u32(&d, 0x00010001);
        u16(&d, 0x3801);
        u16(&d, 0);
        u32(&d, (uint32_t)num("FAKE_SIZE", 1000));
        u16(&d, 0x3801);
        for (int i = 0; i < 6; i++) u32(&d, 0);
        u32(&d, 0);
        u16(&d, 0);
        u32(&d, 0);
        u32(&d, 0);
        str(&d, n);
        str(&d, "20261230T120000");
        str(&d, "20261230T120000");
        str(&d, "");
        break;
    }
    // A whole file, for small ones.
    case 0x1009: {
        hasData = 1;
        uint32_t total = num("FAKE_SIZE", 1000);
        for (uint32_t i = 0; i < total; i++) u8(&d, i * 31 >> 8);
        say("object of %u bytes", total);
        break;
    }
    // A piece of a file. From FAKE_STOP on, the camera sends nothing more.
    case 0x101b: {
        hasData = 1;
        uint32_t total = num("FAKE_SIZE", 1000), n = p[1] >= num("FAKE_STOP", 4e9) ? 0 : p[2];
        if (p[1] + n > total) n = total - p[1];
        for (uint32_t i = 0; i < n; i++) u8(&d, (p[1] + i) * 31 >> 8);
        u32(&r, n);
        say("partial %u +%u -> %u", p[1], p[2], n);
        break;
    }
    case 0x9116:
        hasData = 1;
        events(&d);
        break;
    case 0x911d:
        rc = has("keepbusy") && now() < exposingUntil ? 0x2019 : 0x2001;
        say("KeepDeviceOn -> %04x", rc);
        break;
    case 0x910f:
        if (has("nofocus")) {
            u32(&r, 1);
            say("RemoteRelease -> result 1, no focus");
        } else if (now() < num("FAKE_BUSY_UNTIL", 0)) {
            rc = 0x2019;
            say("RemoteRelease -> busy");
        } else {
            photos++;
            file(now() + num("FAKE_EXPOSURE", 0.05));
            u32(&r, 0);
            say("PHOTO %d", photos);
        }
        break;
    case 0x9128: {
        int busy = now() < exposingUntil || now() < num("FAKE_BUSY_UNTIL", 0);
        if (busy) {
            rc = 0x2019;
            break;
        }
        if (p[0] & 1) pressedHalf = 1;
        if (p[0] == 1 && ((has("blur") && !p[1]) || has("alwaysreports"))) {
            focusEvents = 1;
            say("half press %s, reports no focus", p[1] ? "MF" : "AF");
        }
        if (p[0] & 2) {
            pressedFull = 1;
            photos++;
            double e = num("FAKE_EXPOSURE", 0.05);
            exposingUntil = now() + e;
            if (!has("unannounced")) file(exposingUntil + 0.05);
            say("PHOTO %d (press %u, %s)", photos, p[0], p[1] ? "MF" : "AF");
        }
        break;
    }
    case 0x9129:
        if (has("offbusy") && (p[0] & 2) && pressedFull && offRefused < num("FAKE_OFF", 1)) {
            offRefused++;
            rc = 0x2019;
        } else if (has("strict") && !((p[0] & 1 && pressedHalf) || (p[0] & 2 && pressedFull)))
            rc = 0x2002;
        else {
            if (p[0] & 1) pressedHalf = 0;
            if (p[0] & 2) pressedFull = 0;
        }
        say("Release off %u -> %04x (half %d, full %d)", p[0], rc, pressedHalf, pressedFull);
        break;
    default:
        break;
    }
    if (hasData) queue(2, code, trans, &d);
    Buf resp = {0};
    if (r.n) put(&resp, r.b, r.n);
    queue(3, rc, trans, &resp);
    free(d.b);
    free(r.b);
    free(resp.b);
}

static int op_ok(GPPort *p) { return GP_OK; }
static int op_open(GPPort *p) {
    for (int i = 0; i < outs; i++) free(out[i].b);
    outs = 0;
    taken = 0;
    in.n = 0;
    begun = pressedHalf = pressedFull = photos = offRefused = files = writing = focusEvents = 0;
    exposingUntil = 0;
    t0 = 0;
    if (brand()) brandReset();
    return GP_OK;
}
static int op_read(GPPort *p, char *b, int n) {
    if (!outs) return GP_ERROR_TIMEOUT;
    size_t left = out[0].n - taken;
    if ((size_t)n > left) n = left;
    memcpy(b, out[0].b + taken, n);
    taken += n;
    if (taken == out[0].n) {
        free(out[0].b);
        outs--;
        memmove(out, out + 1, outs * sizeof(Buf));
        taken = 0;
    }
    return n;
}
static uint16_t pendingCode;
static uint32_t pendingTrans, pendingP[5];
static int pendingN;
static int op_write(GPPort *p, const char *b, int n) {
    put(&in, b, n);
    while (in.n >= 12) {
        uint32_t len = *(uint32_t *)in.b;
        if (in.n < len) break;
        uint16_t type = *(uint16_t *)(in.b + 4), code = *(uint16_t *)(in.b + 6);
        uint32_t trans = *(uint32_t *)(in.b + 8);
        if (type == 1) {
            pendingCode = code;
            pendingTrans = trans;
            pendingN = (len - 12) / 4;
            memset(pendingP, 0, sizeof pendingP);
            memcpy(pendingP, in.b + 12, len - 12);
            // The others bring data of their own, which comes in the next transfer.
            if (code != 0x9110 && code != 0x1016 && !(brand() == 2 && (code == 0x9205 || code == 0x9207))) answer(code, trans, pendingP, pendingN, NULL);
        } else if (type == 2) {
            Buf s = {in.b + 12, len - 12};
            answer(code, trans, pendingP, pendingN, &s);
        }
        memmove(in.b, in.b + len, in.n - len);
        in.n -= len;
    }
    return n;
}
static int op_int(GPPort *p, char *b, int n, int t) { return GP_ERROR_TIMEOUT; }
static int op_find(GPPort *p, int v, int d) {
    int want = has("old") ? 0x317b : 0x3303;
    if (brand() ? !brandUSB(v, d) : v != 0x04a9 || d != want) return GP_ERROR_IO_USB_FIND;
    p->settings.usb.config = 1;
    p->settings.usb.interface = 0;
    p->settings.usb.altsetting = 0;
    p->settings.usb.inep = 0x81;
    p->settings.usb.outep = 2;
    p->settings.usb.intep = 0x83;
    p->settings.usb.maxpacketsize = 512;
    return GP_OK;
}
static int op_class(GPPort *p, int a, int b, int c) { return GP_ERROR_IO_USB_FIND; }
static int op_halt(GPPort *p, int e) { return GP_OK; }
static int op_msg(GPPort *p, int a, int b, int c, char *d, int e) { return e; }

GPPortType gp_port_library_type(void) { return GP_PORT_USB; }
int gp_port_library_list(GPPortInfoList *list) {
    GPPortInfo i;
    gp_port_info_new(&i);
    gp_port_info_set_type(i, GP_PORT_USB);
    gp_port_info_set_name(i, "Fake");
    gp_port_info_set_path(i, "usb:001,001");
    return gp_port_info_list_append(list, i) < 0 ? GP_ERROR : GP_OK;
}
GPPortOperations *gp_port_library_operations(void) {
    GPPortOperations *o = calloc(1, sizeof *o);
    o->init = o->exit = o->close = o->update = op_ok;
    o->open = op_open;
    o->read = op_read;
    o->write = op_write;
    o->check_int = op_int;
    o->find_device = op_find;
    o->find_device_by_class = op_class;
    o->clear_halt = op_halt;
    o->msg_write = o->msg_read = o->msg_interface_write = o->msg_interface_read = o->msg_class_write = o->msg_class_read = op_msg;
    o->reset = op_ok;
    return o;
}
