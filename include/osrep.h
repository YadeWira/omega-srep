/* libosrep: OSREP as a library, for archivers and other programs.

   OSREP is an LZ77 preprocessor: the .osr stream holds matches and
   literals, not entropy-coded data, and a backend (zpaq-std, an archiver)
   does the final compression. osrep_compress*() write the v6 format
   (spec/format-v6.md), v7 (spec/format-v7.md) with method 6, the command
   line's default, or v8 (spec/format-v8.md) with method 7;
   osrep_decompress*() read the three. The library does not add a container of its own.

   Two functions are enough for the common case:

     osrep_compress()    a buffer -> a .osr stream, in memory
     osrep_decompress()  a .osr stream -> the original, checked against the
                         block CRCs and the per-block digest

   Every buffer the library returns is freed with osrep_free(). The error
   text of the last failed call is thread-local and returned by
   osrep_last_error(); no exception crosses this interface.

   osrep_options_default() fills the options with the same defaults as the
   `osrep -m3` command: 8 MiB blocks, minimum match 4, chain depth 16,
   stride 1, VHASH-128 digest and the deterministic seed 0. Call it before
   changing a field; a zeroed struct is accepted, but digest = 0 then means
   "no digest", not "the default". */
#ifndef OSREP_H
#define OSREP_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32) && !defined(_WIN64)
#define OSREP_CALL __cdecl
#else
#define OSREP_CALL
#endif

#define OSREP_API_VERSION 5   /* 2: osrep_run(); 3: method 6, align, backend,
                                 osrep_api_version(); 4: method 7;
                                 5: max_distance_mb */

enum {
  OSREP_OK = 0,
  OSREP_E_DATA = 1,        /* damaged, truncated or not an .osr stream */
  OSREP_E_MEMORY = 2,      /* out of memory, or over max_output */
  OSREP_E_IO = 3,          /* a read or write failed */
  OSREP_E_ARG = 4,         /* a null pointer or a bad option */
  OSREP_E_VERSION = 5,     /* written by a newer OSREP (this library reads
                              v6, v7 and v8) */
  OSREP_E_NOT_TAKEN = 6,   /* reserved: OSREP takes any bytes, so it is not
                              returned by this release */
  OSREP_E_UNSUPPORTED = 7  /* an option, a method or an archive's digest type
                              not implemented yet */
};

/* Error codes may be added. A caller treats one it does not know as an
   error, as it treats OSREP_E_DATA. */

/* osrep_options.backend. With one, min_match is the shortest match it takes
   (under 32, and so the default 4 too: the backend's own). XZ is for xz -9,
   ZSTD for --long=27, ZPAQ for zpaq -m1. */
enum {
  OSREP_BACKEND_NONE = 0,
  OSREP_BACKEND_XZ = 1,
  OSREP_BACKEND_ZSTD = 2,
  OSREP_BACKEND_ZPAQ = 3
};

typedef struct osrep_options {
  uint32_t struct_size;   /* sizeof(osrep_options), or 0 */
  int32_t  method;        /* 0 = default (3), 1..7 = -m1..-m7. 7 since API 4 */
  int32_t  format;        /* 0 = the method's own: v7 for method 6, v8 for
                             method 7, v6 for the others */
  int32_t  dedup;         /* 0 = off, 1 = -dup (CDC + DUPR meta); ignored
                             when decoding (the flag in the archive decides) */
  int32_t  threads;       /* 0 = auto, 1 = one; the stream is the same
                             with any number */
  uint64_t seed;          /* 0 = the CLI's deterministic default;
                             otherwise SeedFromNumber(seed) */
  uint64_t block_size;    /* 0 = 8 MiB, or 32 MiB with method 7: set it to 0
                             there, osrep_options_default() gives 8 MiB */
  uint64_t max_output;    /* decompress: 0 = no extra cap; checked before
                             the output is allocated and while a -dup
                             archive is restored */
  int32_t  min_match;     /* 0 = 4. Method 6: 32 or more; less, and so the
                             default 4 too, means 512. Method 7: the same,
                             128 */
  int32_t  chain_depth;   /* 0 = 16 */
  int32_t  stride;        /* 0 = 1 */
  int32_t  digest;        /* -1 = default (VHASH-128), 0 = none (-hash-) */
  int32_t  align;         /* methods 6 and 7 (--align): 0 = 16, up to 4096; 1 in
                             front of zpaq -m1. API 3; it was reserved[0] */
  int32_t  backend;       /* method 6 (--for): OSREP_BACKEND_*, the program
                             that compresses the archive afterwards */
  uint32_t window_mb;     /* its dictionary in MiB (--window), with xz and
                             zstd: 0 = 64 and 128 */
  uint32_t max_distance_mb; /* methods 6 and 7 (--max-distance): no repeat
                             from further back, in MiB; 0 = no limit. API 5;
                             it was reserved[0] */
  uint32_t reserved[4];   /* must be zero */
} osrep_options;

void OSREP_CALL osrep_options_default(osrep_options *o);

/* "OSREP 1.3.1" */
const char *OSREP_CALL osrep_version(void);

/* The OSREP_API_VERSION the library was built with (since API 3). */
int OSREP_CALL osrep_api_version(void);

/* The last error on this thread; "" after a successful call. */
const char *OSREP_CALL osrep_last_error(void);

/* in[0..in_size) -> a .osr stream in *out, *out_size bytes, to free with
   osrep_free(). o may be NULL for the defaults. On failure *out is NULL and
   *out_size is 0. */
int OSREP_CALL osrep_compress(const void *in, size_t in_size,
                              void **out, size_t *out_size,
                              const osrep_options *o);

/* A .osr stream -> the original in *out, *out_size bytes, to free with
   osrep_free(). o may be NULL for the defaults; o->max_output caps the
   original's size (0 = no extra cap). */
int OSREP_CALL osrep_decompress(const void *in, size_t in_size,
                                void **out, size_t *out_size,
                                const osrep_options *o);

/* A file -> a .osr file, and back. Paths are UTF-8 on every platform. An
   existing output is replaced only when the new one is complete; a call that
   fails leaves it as it was, and leaves no partial file. */
int OSREP_CALL osrep_compress_file(const char *in_path, const char *out_path,
                                   const osrep_options *o);
int OSREP_CALL osrep_decompress_file(const char *in_path, const char *out_path,
                                     const osrep_options *o);

void OSREP_CALL osrep_free(void *p);

/* The osrep command line as a function, in the form of libsrep's
   srep_run(): argv[0] is the program name ("osrep") and the rest are the
   CLI's arguments, in UTF-8; the output bytes are the CLI's with the same
   arguments.  "-" as the input or the output is in_handle / out_handle, and
   every message goes to err_handle (POSIX file descriptors; Windows
   HANDLEs).  A handle of -1 means the process's own standard one, which is
   left open; the others are closed before the call returns, each once.

   Returns the CLI's exit code: 0 success, 2 command line, 3 I/O or memory,
   4 damaged data.  It never ends the process.  When it fails, the output
   file it created (not "-") is deleted.  Each call frees what it
   allocated and stops the threads it started (-m6 -tN), and calls may run
   at the same time on different threads.  A host that writes to pipes
   ignores SIGPIPE: a reader that goes away is then a write error (3). */
int OSREP_CALL osrep_run(int argc, char **argv, intptr_t in_handle,
                         intptr_t out_handle, intptr_t err_handle);

#ifdef __cplusplus
}
#endif
#endif
