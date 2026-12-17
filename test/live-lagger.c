/*
 * live-lagger: a window that falls behind its configures, as a Chromium
 * window on a hidden workspace does, for test/live.t's stale-commit check.
 * Maps a 400x300 window with app_id <app_id> on the compositor named by
 * WAYLAND_DISPLAY, prints "mapped", then takes stdin lines:
 *
 *   lag      stop answering configures: they are kept, not acked. "lagging"
 *   frame    commit a new frame at the CURRENT size, acking nothing: the
 *            stale frame a lagging window draws before it reads its queue.
 *            "framed WxH"
 *   catchup  ack the newest configure and draw at its size (its own size
 *            when the configure left that open). "caught-up WxH"
 *   grow     resize itself by 100x50 with nothing left to ack: a resize
 *            of its own, which the compositor must still adopt. "grown WxH"
 *
 * Exits on stdin EOF or when killed; 1 on a setup error.
 */
#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"

static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct xdg_wm_base *wm_base;
static struct wl_surface *surface;
static struct xdg_surface *xsurf;
static int width = 400, height = 300;
static int lagging, configured;
/* The newest configure: its serial and size (0 = the client's choice). */
static uint32_t want_serial;
static int want_w, want_h, have_want;

static void global_add(void *d, struct wl_registry *reg, uint32_t name,
                       const char *iface, uint32_t version)
{
  (void)d; (void)version;
  if (!strcmp(iface, wl_compositor_interface.name))
    compositor = wl_registry_bind(reg, name, &wl_compositor_interface, 4);
  else if (!strcmp(iface, wl_shm_interface.name))
    shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
  else if (!strcmp(iface, xdg_wm_base_interface.name))
    wm_base = wl_registry_bind(reg, name, &xdg_wm_base_interface, 1);
}

static void global_remove(void *d, struct wl_registry *r, uint32_t n)
{ (void)d; (void)r; (void)n; }

static const struct wl_registry_listener registry_listener = {
  global_add, global_remove,
};

static void ping(void *d, struct xdg_wm_base *b, uint32_t serial)
{ (void)d; xdg_wm_base_pong(b, serial); }

static const struct xdg_wm_base_listener wm_base_listener = { ping };

static void release(void *d, struct wl_buffer *b)
{ (void)d; wl_buffer_destroy(b); }

static const struct wl_buffer_listener buffer_listener = { release };

/* Commit a fresh opaque frame of width x height. */
static void draw(void)
{
  int stride = width * 4, size = stride * height;
  int fd = memfd_create("live-lagger", MFD_CLOEXEC);
  if (fd < 0 || ftruncate(fd, size) < 0) {
    fprintf(stderr, "live-lagger: no shm\n");
    exit(1);
  }
  uint32_t *px = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  for (int i = 0; i < width * height; i++)
    px[i] = 0xff4060a0;
  munmap(px, size);
  struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, size);
  struct wl_buffer *b = wl_shm_pool_create_buffer(pool, 0, width, height,
                                                  stride,
                                                  WL_SHM_FORMAT_XRGB8888);
  wl_buffer_add_listener(b, &buffer_listener, NULL);
  wl_shm_pool_destroy(pool);
  close(fd);
  wl_surface_attach(surface, b, 0, 0);
  wl_surface_damage(surface, 0, 0, width, height);
  xdg_surface_set_window_geometry(xsurf, 0, 0, width, height);
  wl_surface_commit(surface);
}

/* Ack the newest configure and take its size. */
static void apply_want(void)
{
  if (!have_want)
    return;
  xdg_surface_ack_configure(xsurf, want_serial);
  if (want_w > 0 && want_h > 0) {
    width = want_w;
    height = want_h;
  }
  have_want = 0;
  draw();
}

static void tl_configure(void *d, struct xdg_toplevel *t, int32_t w,
                         int32_t h, struct wl_array *states)
{
  (void)d; (void)t; (void)states;
  want_w = w;
  want_h = h;
}

static void tl_close(void *d, struct xdg_toplevel *t)
{ (void)d; (void)t; }

static const struct xdg_toplevel_listener toplevel_listener = {
  tl_configure, tl_close, NULL, NULL,
};

static void xs_configure(void *d, struct xdg_surface *xs, uint32_t serial)
{
  (void)d; (void)xs;
  want_serial = serial;
  have_want = 1;
  configured = 1;
  if (!lagging)
    apply_want();
}

static const struct xdg_surface_listener xdg_surface_listener = {
  xs_configure,
};

static void say(const char *what)
{
  printf("%s %dx%d\n", what, width, height);
  fflush(stdout);
}

int main(int argc, char **argv)
{
  if (argc < 2) {
    fprintf(stderr, "usage: live-lagger <app_id>\n");
    return 1;
  }
  struct wl_display *display = wl_display_connect(NULL);
  if (!display) {
    fprintf(stderr, "live-lagger: cannot connect\n");
    return 1;
  }
  struct wl_registry *reg = wl_display_get_registry(display);
  wl_registry_add_listener(reg, &registry_listener, NULL);
  wl_display_roundtrip(display);
  if (!compositor || !shm || !wm_base) {
    fprintf(stderr, "live-lagger: missing a global\n");
    return 1;
  }
  xdg_wm_base_add_listener(wm_base, &wm_base_listener, NULL);
  surface = wl_compositor_create_surface(compositor);
  xsurf = xdg_wm_base_get_xdg_surface(wm_base, surface);
  xdg_surface_add_listener(xsurf, &xdg_surface_listener, NULL);
  struct xdg_toplevel *tl = xdg_surface_get_toplevel(xsurf);
  xdg_toplevel_add_listener(tl, &toplevel_listener, NULL);
  xdg_toplevel_set_app_id(tl, argv[1]);
  wl_surface_commit(surface);
  while (!configured && wl_display_dispatch(display) >= 0)
    ;
  wl_display_roundtrip(display);
  say("mapped");

  char line[64];
  while (fgets(line, sizeof line, stdin)) {
    wl_display_roundtrip(display);   /* read what is queued first */
    if (!strncmp(line, "lag", 3)) {
      lagging = 1;
      say("lagging");
    } else if (!strncmp(line, "frame", 5)) {
      draw();
      wl_display_roundtrip(display);
      say("framed");
    } else if (!strncmp(line, "catchup", 7)) {
      lagging = 0;
      apply_want();
      wl_display_roundtrip(display);
      say("caught-up");
    } else if (!strncmp(line, "grow", 4)) {
      width += 100;
      height += 50;
      draw();
      wl_display_roundtrip(display);
      say("grown");
    }
  }
  wl_display_disconnect(display);
  return 0;
}
