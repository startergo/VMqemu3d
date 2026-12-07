/*
 * pt-agent (guest): clipboard and file transfer with QEMU's pt-agent object, for Mac OS X 10.6 x86_64.  Ported from
 * Ptolemy's Tools agent (ptolemy guest/agent/worker.c: hello, poll, receive() with SHA-256 check and link()
 * publication); the calls are CPUID (pt-agent-abi.h) instead of Ptolemy's private PowerPC instruction.
 *
 * Runs as the logged-in user (LaunchAgent, Aqua session), no window.  Every 200 ms: a transfer the host offers is
 * received (a file into the Desktop folder, never replacing one: "name 2.ext"; clipboard text onto the pasteboard)
 * or, when the host asks for a guest file (its Get File menu), that file is uploaded; and a pasteboard change made
 * in the guest sends its text to the host; and while the host's guest-log property is on, new graphics-related lines
 * of /var/log/system.log and kernel.log go to the host's log (guest_log()).  Without the host side (no pt-agent object) HELLO
 * does not answer PTA_MAGIC and the agent exits with status 0.
 *
 * Build (guest): gcc -std=c99 -O2 -arch x86_64 -o pt-agent pt-agent.m -framework AppKit -framework Foundation
 * Install: install.sh (beside this file).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#import <AppKit/AppKit.h>
#include <CommonCrypto/CommonDigest.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <dirent.h>
#include <sys/stat.h>
#include <time.h>
#include "pt-agent-abi.h"
#include "ptlog.h"

static uint32_t token;

static int pta(uint32_t op, uint32_t id, const void *ptr, uint64_t a1, uint64_t a2, uint32_t r[3])
{
    uint32_t eax = PTA_MAGIC, ebx, ecx = op;
    uint64_t rdx = (uint64_t)(uintptr_t)ptr;
    register uint64_t r8 __asm__("r8") = a1;
    register uint64_t r9 __asm__("r9") = a2;
    __asm__ volatile("cpuid"
                     : "+a"(eax), "=b"(ebx), "+c"(ecx), "+d"(rdx)
                     : "D"((uint64_t)token), "S"((uint64_t)id), "r"(r8), "r"(r9)
                     : "memory");
    r[0] = ebx;
    r[1] = ecx;
    r[2] = (uint32_t)rdx;
    return (int)eax;
}

static uint32_t u32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static char incoming[1024], desktop[1024], pending[1100];    /* pending: clipboard text a restart is to write */
static time_t started;
static int restart;
static NSInteger pb_seen;      /* the pasteboard change count already sent or set by this agent */

/* The host asks for a guest file (Ptolemy's export): EXSOURCE gives its path, EXBEGIN / EXCHUNK upload it in order,
 * EXCOMMIT sends the SHA-256 of what was read, which the host compares with what it received before it publishes.
 * Returns the XDONE status; `src` is the path asked for. */
static unsigned export_file(uint32_t id, char src[PTA_PATH_MAX])
{
    static uint8_t buf[PTA_CHUNK];
    uint32_t r[3];
    struct stat st;
    CC_SHA256_CTX h;
    uint8_t sha[32];
    uint64_t off = 0, size;
    unsigned status = 0;
    int rc, fd;

    memset(src, 0, PTA_PATH_MAX);
    rc = pta(PTA_EXSOURCE, id, src, 0, 0, r);
    if (rc) {
        return rc == PTA_CANCELLED ? 3 : 2;
    }
    src[PTA_PATH_MAX - 1] = 0;
    fd = open(src, O_RDONLY);
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        if (fd >= 0) {
            close(fd);
        }
        return 10;
    }
    size = (uint64_t)st.st_size;
    if (size > PTA_XLIMIT) {
        close(fd);
        return 11;
    }
    rc = pta(PTA_EXBEGIN, id, NULL, size, 0, r);
    if (rc) {
        close(fd);
        return rc == PTA_CANCELLED ? 3 : 12;
    }
    CC_SHA256_Init(&h);
    while (off < size) {
        size_t want = size - off < PTA_CHUNK ? (size_t)(size - off) : PTA_CHUNK;
        ssize_t n = pread(fd, buf, want, (off_t)off);
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n <= 0) {               /* an error, or the file shrank while it was read */
            status = 6;
            break;
        }
        rc = pta(PTA_EXCHUNK, id, buf, off, (uint64_t)n, r);
        if (rc) {
            status = rc == PTA_CANCELLED ? 3 : 12;
            break;
        }
        CC_SHA256_Update(&h, buf, (CC_LONG)n);
        off += (uint64_t)n;
    }
    close(fd);
    if (status) {
        return status;
    }
    CC_SHA256_Final(sha, &h);
    rc = pta(PTA_EXCOMMIT, id, sha, 0, 0, r);
    return !rc ? 0 : rc == PTA_CANCELLED ? 3 : rc == PTA_INVALID ? 7 : 12;
}

/* Receives the offered transfer chunk by chunk into a .part file, checks its SHA-256, then publishes it: link()
 * into the Desktop folder (never replacing a file), or the pasteboard for clipboard text.  Status as Ptolemy's receive():
 * 2 bad header, 3 cancelled, 4 chunk, 5 no space, 6 I/O, 7 hash, 8 publish, 9 pasteboard. */
static void receive(void)
{
    static uint8_t head[PTA_XHEAD], buf[PTA_CHUNK];
    static char path[PTA_PATH_MAX];
    uint32_t r[3], id, kind, nn;
    uint64_t size, off = 0;
    unsigned status = 0, i;
    uint8_t want[32], got[32];
    char name[PTA_NAME_MAX + 1], tmp[1200];
    CC_SHA256_CTX h;
    int rc, fd = -1;

    if (pta(PTA_XBEGIN, 0, head, 0, 0, r)) {
        return;
    }
    id = r[0];
    size = (uint64_t)u32(head) << 32 | u32(head + 4);
    memcpy(want, head + 8, 32);
    kind = u32(head + 40);
    nn = u32(head + 44);
    memset(path, 0, sizeof(path));
    if (kind == PTA_XEXPORT) {
        status = export_file(id, path);
        (void)pta(PTA_XDONE, id, path, status, 0, r);
        if (status) {
            fprintf(stderr, "pt-agent: export %u (%s) not sent (status %u)\n", id, path, status);
        } else {
            fprintf(stderr, "pt-agent: export %u, %s -> host\n", id, path);
        }
        return;
    }
    if (kind > PTA_XCLIPBOARD || !nn || nn > PTA_NAME_MAX || memchr(head + 48, '/', nn) || memchr(head + 48, 0, nn) ||
        head[48] == '.' || size > PTA_XLIMIT || (kind == PTA_XCLIPBOARD && size > PTA_CLIP_MAX)) {
        status = 2;
    } else {
        memcpy(name, head + 48, nn);
        name[nn] = 0;
    }
    snprintf(tmp, sizeof(tmp), "%s/%u-%d.part", incoming, id, (int)getpid());
    if (!status) {
        fd = open(tmp, O_CREAT | O_EXCL | O_RDWR, 0600);
        if (fd < 0) {
            status = errno == ENOSPC ? 5 : 6;
        }
    }
    CC_SHA256_Init(&h);
    while (!status && off < size) {
        rc = pta(PTA_XCHUNK, id, buf, off, 0, r);
        if (rc) {
            status = rc == PTA_CANCELLED ? 3 : 4;
            break;
        }
        uint32_t n = r[0], done = 0;
        if (!n || n > PTA_CHUNK || n > size - off) {
            status = 4;
            break;
        }
        while (done < n) {
            ssize_t k = write(fd, buf + done, n - done);
            if (k < 0 && errno == EINTR) {
                continue;
            }
            if (k <= 0) {
                status = errno == ENOSPC ? 5 : 6;
                break;
            }
            done += (uint32_t)k;
        }
        CC_SHA256_Update(&h, buf, n);
        off += n;
    }
    CC_SHA256_Final(got, &h);
    if (!status && fsync(fd)) {
        status = errno == ENOSPC ? 5 : 6;
    }
    if (!status && memcmp(got, want, 32)) {
        status = 7;
    }
    if (!status) {
        rc = pta(PTA_XCOMMIT, id, got, 0, 0, r);
        if (rc) {
            status = rc == PTA_CANCELLED ? 3 : 7;
        }
    }
    if (!status && kind == PTA_XCLIPBOARD) {
        NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
        NSData *d = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:tmp]];
        NSString *s = d ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] autorelease] : nil;
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        int tries = 0, ok = 0;
        /* Status 9 was seen once for the clipboard sent at registration, early in a login (RESULTS
         * 2026-11-13 12:49; cause not established): retry for up to 5 s, and say which way it failed. */
        while (s && !ok && tries < 25) {
            if (tries++) {
                usleep(200000);
            }
            [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
            ok = [pb setString:s forType:NSStringPboardType];
        }
        if (ok) {
            pb_seen = [pb changeCount];
            strcpy(path, "clipboard");
            if (tries > 1) {
                fprintf(stderr, "pt-agent: pasteboard took the text on try %d\n", tries);
            }
        } else {
            fprintf(stderr, "pt-agent: pasteboard: %s\n", s ? "refused 25 writes over 5 s" : "text is not UTF-8");
            status = 9;
            if (s && time(NULL) - started < 60) {
                /* 2026-11-13: pboard was running and still refused every write of an agent started in the same
                 * second; inference (being tested): this process holds a dead connection.  A new process (launchd
                 * restarts an agent that exits with an error) writes the saved text at its start. */
                if ([s writeToFile:[NSString stringWithUTF8String:pending] atomically:YES
                          encoding:NSUTF8StringEncoding error:NULL]) {
                    fprintf(stderr, "pt-agent: text saved; restarting\n");
                    restart = 1;
                }
            }
        }
        [pool release];
    } else if (!status) {
        /* private (0600) while partial and unchecked; published with the mode the umask gives a new file */
        mode_t um = umask(0);
        umask(um);
        fchmod(fd, 0666 & ~um);
        const char *dot = strrchr(name, '.');
        size_t stem = dot && dot != name ? (size_t)(dot - name) : strlen(name);
        for (i = 1; i < 10000; i++) {
            if (i == 1) {
                snprintf(path, sizeof(path), "%s/%s", desktop, name);
            } else {
                snprintf(path, sizeof(path), "%s/%.*s %u%s", desktop, (int)stem, name, i, name + stem);
            }
            if (!link(tmp, path)) {
                break;
            }
            if (errno != EEXIST) {
                status = 8;
                break;
            }
        }
        if (i >= 10000) {
            status = 8;
        }
        if (status) {
            path[0] = 0;
        }
    }
    if (fd >= 0) {
        close(fd);
        unlink(tmp);
    }
    (void)pta(PTA_XDONE, id, path, status, 0, r);
    if (status) {
        fprintf(stderr, "pt-agent: transfer %u not published (status %u)\n", id, status);
    } else {
        fprintf(stderr, "pt-agent: transfer %u, %llu bytes -> %s\n", id, (unsigned long long)size, path);
    }
}

/* the guest pasteboard's text to the host, once per change made in the guest */
static void clipboard_out(void)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSInteger c = [pb changeCount];
    uint32_t r[3];

    if (c != pb_seen) {
        pb_seen = c;
        NSString *s = [pb stringForType:NSStringPboardType];
        const char *u = s ? [s UTF8String] : NULL;
        size_t n = u ? strlen(u) : 0;
        if (n && n <= PTA_CLIP_MAX) {
            int rc = pta(PTA_CLIPPUT, 0, u, n, 0, r);
            if (rc) {
                fprintf(stderr, "pt-agent: clipboard to host failed (%d)\n", rc);
            }
        }
    }
    [pool release];
}

/* The guest's system and kernel logs to the host's log, while the host asks for them (POLL ECX bit
 * PTA_POLL_GUESTLOG, QOM guest-log on the pt-agent object).  Only lines written after forwarding starts, only lines
 * holding one of the words below (case-sensitive), at most GLOG_LINES per file per poll.  A file that was rotated
 * (other inode, or shorter than what was read) is read again from its start. */
static const char *const gl_words[] = {
    "WindowServer", "ATI", "Radeon", "AMD", "OpenGL", "GLD", "IOAccel", "IOGraphics", "GPU", "CGL",
    "crashed", "glmark", NULL
};
#define GLOG_LINES 32
static struct gl_file {
    const char *path, *tag;
    int fd;
    ino_t ino;
    off_t off;
} gl_files[] = { { "/var/log/system.log", "syslog", -1, 0, 0 }, { "/var/log/kernel.log", "kernel", -1, 0, 0 } };

static void gl_close(struct gl_file *f)
{
    if (f->fd >= 0) {
        close(f->fd);
        f->fd = -1;
    }
}

static int gl_match(const char *line)
{
    for (const char *const *w = gl_words; *w; w++) {
        if (strstr(line, *w)) {
            return 1;
        }
    }
    return 0;
}

static void guest_log(int on)
{
    for (size_t i = 0; i < sizeof(gl_files) / sizeof(gl_files[0]); i++) {
        struct gl_file *f = &gl_files[i];
        struct stat st;
        char buf[16384];
        int lines = 0;

        if (!on) {
            gl_close(f);
            continue;
        }
        if (stat(f->path, &st) < 0) {
            gl_close(f);
            continue;
        }
        if (f->fd < 0) {                        /* start: from the end, history is not sent */
            f->fd = open(f->path, O_RDONLY);
            if (f->fd < 0) {
                continue;
            }
            f->ino = st.st_ino;
            f->off = st.st_size;
            continue;
        }
        if (st.st_ino != f->ino || st.st_size < f->off) {   /* rotated: the new file from its start */
            gl_close(f);
            f->fd = open(f->path, O_RDONLY);
            if (f->fd < 0) {
                continue;
            }
            f->ino = st.st_ino;
            f->off = 0;
        }
        while (lines < GLOG_LINES && f->off < st.st_size) {
            ssize_t n = pread(f->fd, buf, sizeof(buf) - 1, f->off);
            char *p = buf, *nl;
            if (n <= 0) {
                break;
            }
            buf[n] = 0;
            while (lines < GLOG_LINES && (nl = memchr(p, '\n', buf + n - p))) {
                *nl = 0;
                if (gl_match(p)) {
                    (void)ptlog_send(f->tag, p);
                    lines++;
                }
                p = nl + 1;
            }
            if (p == buf) {
                if ((size_t)n < sizeof(buf) - 1) {
                    break;                      /* a line still being written: next poll */
                }
                p = buf + n;                    /* one line longer than the buffer: skipped */
            }
            f->off += p - buf;
        }
    }
}

static volatile sig_atomic_t stopping;
static void stop(int s)
{
    (void)s;
    stopping = 1;
}

int main(void)
{
    uint32_t r[3];
    const char *home = getenv("HOME");
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    if (!home) {
        return 1;
    }
    signal(SIGTERM, stop);
    signal(SIGINT, stop);
    snprintf(desktop, sizeof(desktop), "%s/Desktop", home);
    snprintf(incoming, sizeof(incoming), "%s/Library/Caches/pt-agent", home);
    snprintf(pending, sizeof(pending), "%s/clipboard.pending", incoming);
    started = time(NULL);
    mkdir(incoming, 0700);
    {   /* .part files a stopped agent left behind */
        DIR *d = opendir(incoming);
        struct dirent *e;
        char p[2048];
        while (d && (e = readdir(d))) {
            size_t n = strlen(e->d_name);
            if (n > 5 && !strcmp(e->d_name + n - 5, ".part")) {
                snprintf(p, sizeof(p), "%s/%s", incoming, e->d_name);
                unlink(p);
            }
        }
        if (d) {
            closedir(d);
        }
    }
    int rc = pta(PTA_HELLO, 0, NULL, PTA_VERSION, 0, r);
    if (rc != PTA_OK || r[0] != PTA_MAGIC) {
        fprintf(stderr, "pt-agent: no host side (QEMU without -object pt-agent): exiting\n");
        return 0;
    }
    token = r[1];
    fprintf(stderr, "pt-agent: registered, host version %u\n", r[2]);
    pb_seen = [[NSPasteboard generalPasteboard] changeCount];   /* the current guest clipboard is not sent */
    {   /* clipboard text the previous agent process could not write (receive(): restart) */
        NSString *s = [NSString stringWithContentsOfFile:[NSString stringWithUTF8String:pending]
                                                encoding:NSUTF8StringEncoding error:NULL];
        if (s) {
            NSPasteboard *pb = [NSPasteboard generalPasteboard];
            [pb declareTypes:[NSArray arrayWithObject:NSStringPboardType] owner:nil];
            if ([pb setString:s forType:NSStringPboardType]) {
                pb_seen = [pb changeCount];
                fprintf(stderr, "pt-agent: saved text -> clipboard after restart (%lu bytes)\n",
                        (unsigned long)[s lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
            } else {
                fprintf(stderr, "pt-agent: pasteboard refused the saved text after restart too; dropped\n");
            }
            unlink(pending);                /* one attempt: no restart loop */
        }
    }
    [pool release];
    while (!stopping) {
        pool = [[NSAutoreleasePool alloc] init];
        rc = pta(PTA_POLL, 0, NULL, 0, 0, r);
        if (rc == PTA_DENIED) {             /* the host forgot us (agent object restarted): register again */
            if (pta(PTA_HELLO, 0, NULL, PTA_VERSION, 0, r) == PTA_OK && r[0] == PTA_MAGIC) {
                token = r[1];
            }
        } else if (rc == PTA_OK || rc == PTA_AGAIN) {   /* AGAIN: nothing offered; ECX is set either way */
            guest_log(r[1] & PTA_POLL_GUESTLOG);
            if (rc == PTA_OK && r[0]) {
                receive();
            }
        }
        if (restart) {
            [pool release];
            break;
        }
        clipboard_out();
        [pool release];
        usleep(200000);
    }
    (void)pta(PTA_BYE, 0, NULL, 0, 0, r);
    return restart;                         /* 1: launchd starts a new agent (KeepAlive SuccessfulExit false) */
}
