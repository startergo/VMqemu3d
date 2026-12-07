/*
 * ptlog.h (guest, Mac OS X 10.6 x86_64): one call sends a line to the host's log through QEMU's pt-agent object
 * (PTA_LOG in pt-agent-abi.h).  It needs no agent and no token, and it works while the guest's display shows
 * nothing — the line lands in the boot log (vm/boot/<time>.log) as "guest[tag]: text".
 *
 *   #include "ptlog.h"
 *   ptlog("cubetest", "cube %s", ok ? "ok" : "BAD");      // returns 0 sent, -1 no host side
 *
 * Without the host side (no -object pt-agent) the CPUID is an ordinary one and the call returns -1; nothing else
 * happens.  64-bit user mode only (the host refuses other modes).  Text over PTA_LOG_MAX bytes is cut.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef PTLOG_H
#define PTLOG_H

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "pt-agent-abi.h"

static inline int ptlog_send(const char *tag, const char *text)
{
    char buf[PTA_LOG_MAX];
    size_t tn = tag ? strlen(tag) : 0, n;
    uint32_t eax = PTA_MAGIC, ebx, ecx = PTA_LOG;
    uint64_t rdx = (uint64_t)(uintptr_t)buf;

    if (tn > PTA_TAG_MAX) {
        tn = PTA_TAG_MAX;
    }
    memcpy(buf, tag, tn);
    n = strlen(text);
    if (n > sizeof(buf) - tn) {
        n = sizeof(buf) - tn;
    }
    memcpy(buf + tn, text, n);
    if (tn + n == 0) {
        return 0;
    }
    {
        register uint64_t r8 __asm__("r8") = tn + n;
        register uint64_t r9 __asm__("r9") = tn;
        __asm__ volatile("cpuid"
                         : "+a"(eax), "=b"(ebx), "+c"(ecx), "+d"(rdx)
                         : "D"((uint64_t)0), "S"((uint64_t)0), "r"(r8), "r"(r9)
                         : "memory");
    }
    return eax == PTA_OK && ebx == PTA_MAGIC ? 0 : -1;
}

static inline int ptlog(const char *tag, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
static inline int ptlog(const char *tag, const char *fmt, ...)
{
    char text[PTA_LOG_MAX];
    va_list ap;

    va_start(ap, fmt);
    vsnprintf(text, sizeof(text), fmt, ap);
    va_end(ap);
    return ptlog_send(tag, text);
}

#endif
