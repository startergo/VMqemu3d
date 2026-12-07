/*
 * pt-agent ABI: the guest agent's calls into QEMU (clipboard and file transfer), ported from Ptolemy's Tools agent
 * (ptolemy include/pt_agent.h, src/agent_guest.c: protocol 2 transfers).  Shared with the guest: a copy of this file
 * is guest/agent/pt-agent-abi.h in VMqemu3d and must stay identical.
 *
 * Transport: CPUID with EAX = PTA_MAGIC, executed in 64-bit user mode (CPL 3).  TCG runs it in helper_cpuid, which
 * hands it to the pt-agent object when one exists; without one the leaf is an ordinary CPUID (HELLO then does not
 * return PTA_MAGIC in EBX, so the guest agent knows there is no host side).
 *   in:  EAX magic, ECX op, RDI token, RSI id, RDX guest pointer, R8 arg1, R9 arg2
 *   out: EAX status (PTA_OK ...), EBX r0, ECX r1, EDX r2
 * Guest buffers are user virtual addresses.  Every page of a buffer is probed before any state moves; a page that
 * is not mapped raises the guest's own page fault, and the CPUID runs again after the guest's handler (no partial
 * effect).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef PT_AGENT_ABI_H
#define PT_AGENT_ABI_H

#define PTA_MAGIC 0x50544147u           /* 'PTAG' */
#define PTA_VERSION 2u                  /* 2: PTA_XEXPORT (guest file -> host); a version-1 agent only receives */
#define PTA_CHUNK 65536u                /* XCHUNK: the guest's buffer is this large */
#define PTA_NAME_MAX 255u
#define PTA_XHEAD (8u + 32u + 4u + 4u + PTA_NAME_MAX)  /* size BE64, sha256, kind BE32, name length BE32, name */
#define PTA_CLIP_MAX (1024u * 1024u)    /* clipboard text, either direction (UTF-8) */
#define PTA_XLIMIT 0xffff0000u          /* file size limit: offsets are 32-bit */
#define PTA_PATH_MAX 1024u              /* XDONE: the published path, NUL-terminated in a buffer this large */
#define PTA_LOG_MAX 1024u               /* PTA_LOG: bytes per call, tag included */
#define PTA_TAG_MAX 16u                 /* PTA_LOG: tag bytes */
#define PTA_POLL_GUESTLOG 1u            /* POLL ECX bit: the host wants the guest's system log lines (QOM guest-log) */

enum {                                  /* XBEGIN kind */
    PTA_XFILE,                          /* published into the guest's Desktop folder */
    PTA_XCLIPBOARD,                     /* set the guest pasteboard (UTF-8 text) */
    PTA_XEXPORT                         /* the host asks for a guest file: size and sha256 0, name its base name;
                                         * EXSOURCE gives the full path, EXBEGIN / EXCHUNK / EXCOMMIT upload it,
                                         * XDONE ends it as for the other kinds */
};

enum {                                  /* status in EAX */
    PTA_OK,
    PTA_AGAIN,                          /* nothing pending */
    PTA_BUSY,
    PTA_INVALID,
    PTA_FAULT,
    PTA_DENIED,                         /* not 64-bit user mode, or a bad token */
    PTA_CANCELLED,
    PTA_HOSTIO                          /* EXBEGIN / EXCHUNK / EXCOMMIT: the host file could not be written */
};

enum {                                  /* op in ECX */
    PTA_HELLO,      /* R8 guest version -> EBX PTA_MAGIC, ECX token, EDX host version */
    PTA_POLL,       /* -> PTA_OK with EBX 1 when a transfer is ready to begin, PTA_AGAIN otherwise; ECX PTA_POLL_* with either */
    PTA_XBEGIN,     /* RDX head[PTA_XHEAD] -> EBX transfer id */
    PTA_XCHUNK,     /* RSI id, R8 offset, RDX buf[PTA_CHUNK] -> EBX bytes; chunks in order from 0 (a chunk at the
                     * served end advances; one inside the served part is re-read; a gap is refused) */
    PTA_XCOMMIT,    /* RSI id, RDX sha256[32] of what the guest received: size and hash checked by the host */
    PTA_XDONE,      /* RSI id, R8 guest status (0 published), RDX path[PTA_PATH_MAX] */
    PTA_CLIPPUT,    /* RDX text, R8 length (<= PTA_CLIP_MAX): the guest pasteboard's text to the host clipboard */
    PTA_BYE,
    PTA_EXSOURCE,   /* RSI id, RDX path[PTA_PATH_MAX]: the guest path the host asks for, NUL-terminated */
    PTA_EXBEGIN,    /* RSI id, R8 size (<= PTA_XLIMIT): the host opens its partial file */
    PTA_EXCHUNK,    /* RSI id, R8 offset, R9 length (1..PTA_CHUNK), RDX data: in order from 0, no gaps or re-sends */
    PTA_EXCOMMIT,   /* RSI id, RDX sha256[32] of what the guest read: the host checks size and hash, then publishes
                     * into the chosen folder without replacing a file ("name 2.ext") */
    PTA_LOG         /* RDX buffer, R8 its length (1..PTA_LOG_MAX), R9 how many of its first bytes are the tag
                     * (0..PTA_TAG_MAX; 0 = "log"); the rest is text, one or more lines, for the host's log as
                     * "guest[tag]: line".  No token: guest test programs call it (guest/agent/ptlog.h).
                     * -> PTA_OK with EBX PTA_MAGIC (without a host the CPUID leaf answers something else) */
};

/* XDONE guest status (Ptolemy's receive() codes, plus export): 2 bad header, 3 cancelled, 4 chunk, 5 no space,
 * 6 I/O, 7 hash, 8 publish, 9 pasteboard, 10 not a readable regular file, 11 larger than PTA_XLIMIT, 12 the host
 * refused the upload */

#endif
