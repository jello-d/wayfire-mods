/*
 * live-slowopen: an LD_PRELOAD shim for test/live.t's wallpaper-first-frame
 * session. It holds every fopen() of one file for a fixed time, which is
 * what an image that decodes slowly (or sits on a slow mount) looks like
 * to whoever opens it, without depending on how fast this box decodes:
 *
 *   WFM_SLOWOPEN=<path>      the file to hold (an exact path)
 *   WFM_SLOWOPEN_MS=<n>      for how long, in milliseconds
 *
 * Only the caller that opens that file waits; nothing else is touched.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef FILE *(*fopen_fn)(const char *, const char *);

static void hold(const char *path)
{
  const char *slow = getenv("WFM_SLOWOPEN");
  const char *ms = getenv("WFM_SLOWOPEN_MS");
  if (slow && ms && path && (strcmp(path, slow) == 0)) {
    long n = atol(ms);
    struct timespec ts = {n / 1000, (n % 1000) * 1000000L};
    nanosleep(&ts, NULL);
  }
}

/* Both names: a caller built with _FILE_OFFSET_BITS=64 (meson's default)
 * may reach fopen64 rather than fopen. */
FILE *fopen(const char *path, const char *mode)
{
  static fopen_fn real;
  if (!real)
    real = (fopen_fn)dlsym(RTLD_NEXT, "fopen");
  hold(path);
  return real(path, mode);
}

FILE *fopen64(const char *path, const char *mode)
{
  static fopen_fn real;
  if (!real)
    real = (fopen_fn)dlsym(RTLD_NEXT, "fopen64");
  hold(path);
  return real(path, mode);
}
