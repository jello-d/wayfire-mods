// workspace-wallpaper.cpp
//
// Per-output Wayfire plugin painting a per-workspace wallpaper into the
// BACKGROUND layer. With multiple outputs it spans one logical image across
// the whole output layout (each output draws its slice); with a single output
// it covers that output. The same code path serves the laptop and the
// multi-monitor desktop, so there is no "multiple monitors" config branch.
//
// Spanning correctness: the wallpaper is cover-scaled ONCE against the whole
// output-layout union, producing a single rectangle in global (union) coords.
// Every output draws that identical rectangle, shifted into its own local
// frame by -origin, and the scissor clips it to that output. Because the
// rectangle is computed from the union (not per-output), the slices tile
// exactly: a feature crossing a bezel is continuous. Per-output centering is
// never used for the wallpaper, which is what previously broke the seams.
//
// PRE-CUT SLICES (hwdp W2). The union cover is in LOGICAL pixels, so on a desk
// of mixed density the image jumps in physical size at every seam (a 1x panel
// beside a 1.5x one shows it 1.5x larger). wallpaper-slicer -M cuts each image
// per output in millimetres instead, and its manifest names a slice per output:
//
//   X Y OUTPUT /abs/slice.png   on OUTPUT, workspace (X,Y) shows this image
//                               over the whole output, exactly as cut (no fit
//                               maths; stretched only if its size differs)
//   X Y FILE                    as before: covered over the union. The
//                               FALLBACK for an output with no slice for that
//                               cell (a panel plugged after the cut, a cell
//                               the slicer could not cut, a missing slice)
//
// A line is a slice exactly when its first token after X Y holds no '/' (an
// output name never does) and the rest is an absolute or ~/ path, so a FILE
// with spaces ("night sky.png", "/a/night sky.png") cannot be misread as one.
// A slice line naming an output that is not this one is not ours to draw.
//
// AN INTEGRATOR CAN ASK THE RUNNING CODE (hwdp W3): IPC method
// `workspace-wallpaper/capabilities` answers {"result": "ok", "slices":
// true}. An older build has no such method, so the question itself tells the
// LOADED code apart from a newer one installed but not yet running: an
// integrator points this plugin at a slice manifest only on a yes, since an
// old parser turns every slice line into a black cell.
//
// A DESK CHANGE DECODES ONLY WHAT IT HAS NOT SEEN (tackup TW3). Decoding is
// the whole cost here (seconds for a map of large JPEGs, and the compositor
// draws nothing meanwhile), so:
//   - every decoded image lives in ONE cache shared by all outputs' instances
//     (wlroots gives the compositor one GL context), keyed by path and
//     checked against the file's mtime and size, so a re-cut slice at the
//     same path is decoded again and an unchanged one never is;
//   - a grid change, a wset swap and every option change only SCHEDULE one
//     apply on an idle callback, so vwidth, vheight and the manifest set in
//     one IPC call cost one pass (wayfire signals each dimension apart), and
//     the IPC reply goes out before the work;
//   - the cells swap to their new images only once every image an output
//     needs has landed, so the old wallpaper is drawn until the new one is
//     ready: no black;
//   - decoding runs on a pool of worker threads, OFF the compositor's thread
//     (hwdp W5): every output's batch goes into the one pool, so a desk
//     change costs its slowest image rather than the sum, and the desk keeps
//     drawing meanwhile. Uploads happen on the compositor's thread, woken
//     by an eventfd. The one wait left is at STARTUP, so a login shows the
//     wallpaper with its first frame rather than the background colour;
//     it gives up after 2s, so an image that never loads cannot hang one.
// Bounded: an image no output uses any more is kept, most recently used
// first, while the kept total stays within the session's peak in-use size,
// so a re-dock to the desk just left costs no decode and memory stays under
// twice the largest desk. The last instance's fini joins the workers and
// empties the cache, since the .so may be unloaded the moment fini returns.

#include <wayfire/plugin.hpp>
#include <wayfire/per-output-plugin.hpp>
#include <wayfire/output.hpp>
#include <wayfire/opengl.hpp>
#include <wayfire/render-manager.hpp>
#include <wayfire/scene.hpp>
#include <wayfire/scene-operations.hpp>
#include <wayfire/scene-render.hpp>
#include <wayfire/signal-definitions.hpp>
#include <wayfire/workspace-set.hpp>
#include <wayfire/util.hpp>
#include <wayfire/util/log.hpp>
#include <wayfire/plugins/common/shared-core-data.hpp>
#include <wayfire/plugins/ipc/ipc-method-repository.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <filesystem>
#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <sys/eventfd.h>
#include <unistd.h>
#include <wayland-server-core.h>

// Image loading (JPEG/PNG/etc). v2.30 keeps its failure reason thread-local,
// and nothing here sets its global flags, so decoding is thread-safe.
#define STB_IMAGE_IMPLEMENTATION
#include <stb/stb_image.h>

namespace fs = std::filesystem;

enum class fit_mode_t {
  FILL,     // cover
  FIT,      // contain
  STRETCH,
  CENTER,
};

// A decoded image on the GPU. Shared: every cell and every output naming the
// same file draws this one texture.
struct wall_image_t {
  GLuint tex = (GLuint)-1;
  int width = 0;
  int height = 0;

  wall_image_t() = default;
  wall_image_t(const wall_image_t&) = delete;
  wall_image_t& operator=(const wall_image_t&) = delete;

  size_t bytes() const { return (size_t)width * (size_t)height * 4; }

  ~wall_image_t() {
    if (tex == (GLuint)-1) return;
    GLuint t = tex;
    wf::gles::run_in_context([&] { glDeleteTextures(1, &t); });
  }
};
using image_ptr = std::shared_ptr<const wall_image_t>;

static GLuint create_solid_rgba_texture(uint8_t r, uint8_t g, uint8_t b,
                                        uint8_t a) {
  GLuint tex = (GLuint)-1;
  wf::gles::run_in_context([&] {
    glGenTextures(1, &tex);
    glBindTexture(GL_TEXTURE_2D, tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

    uint8_t px[4] = {r, g, b, a};
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 1, 1, 0, GL_RGBA, GL_UNSIGNED_BYTE,
                 px);
  });
  return tex;
}

static std::shared_ptr<wall_image_t> upload_rgba_to_gl(const uint8_t *rgba,
                                                       int w, int h) {
  if (!rgba || (w <= 0) || (h <= 0)) return nullptr;

  auto out = std::make_shared<wall_image_t>();
  out->width = w;
  out->height = h;

  wf::gles::run_in_context([&] {
    glGenTextures(1, &out->tex);
    glBindTexture(GL_TEXTURE_2D, out->tex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE,
                 rgba);
  });

  return out;
}

// The images every instance draws, by path, decoded by a pool of worker
// threads and uploaded on the compositor's thread. See the header.
class image_cache_t {
 public:
  enum class state_t { READY, FAILED, PENDING };

  // Told, on the compositor's thread, each time decoded images land.
  struct listener_t {
    virtual void images_landed() = 0;
    virtual ~listener_t() = default;
  };

 private:
  struct stamp_t {
    fs::file_time_type mtime;
    uintmax_t size = 0;
    bool operator==(const stamp_t& o) const {
      return (mtime == o.mtime) && (size == o.size);
    }
  };

  struct entry_t {
    stamp_t stamp;
    std::shared_ptr<wall_image_t> image;  // null: this file failed to load
    uint64_t used = 0;                    // when it was last wanted
  };

  struct job_t {
    std::string path;
    stamp_t stamp;
  };

  struct result_t {
    std::string path;
    stamp_t stamp;
    stbi_uc *px = nullptr;
    int w = 0, h = 0;
    std::string error;
  };

  // The compositor's thread only.
  std::map<std::string, entry_t> entries;
  std::map<std::string, stamp_t> inflight;
  std::set<listener_t*> listeners;
  uint64_t clock = 0;
  size_t peak_in_use = 0;
  std::vector<std::thread> workers;
  int wake_fd = -1;
  wl_event_source *wake_src = nullptr;

  // Shared with the workers, under `mu`.
  std::mutex mu;
  std::condition_variable work_cv;  // a job arrived, or stop
  std::condition_variable done_cv;  // a result arrived
  std::deque<job_t> jobs;
  std::vector<result_t> results;
  bool stopping = false;

  void work() {
    for (;;) {
      job_t job;
      {
        std::unique_lock<std::mutex> lk(mu);
        work_cv.wait(lk, [&] { return stopping || !jobs.empty(); });
        if (stopping) return;
        job = std::move(jobs.front());
        jobs.pop_front();
      }
      result_t r;
      r.path = job.path;
      r.stamp = job.stamp;
      int comp = 0;
      r.px = stbi_load(job.path.c_str(), &r.w, &r.h, &comp, 4);
      if (!r.px) r.error = stbi_failure_reason();
      {
        std::lock_guard<std::mutex> lk(mu);
        results.push_back(std::move(r));
      }
      done_cv.notify_all();
      uint64_t one = 1;
      if (write(wake_fd, &one, sizeof(one)) < 0) {
        // EAGAIN: the counter is already non-zero, so a wake is pending
      }
    }
  }

  static int on_wake(int fd, uint32_t, void *data) {
    uint64_t n;
    if (read(fd, &n, sizeof(n)) < 0) {
      // EAGAIN: a drain() landed these already
    }
    static_cast<image_cache_t*>(data)->land();
    return 0;
  }

  void start() {
    if (!workers.empty()) return;
    wake_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    wake_src = wl_event_loop_add_fd(wf::get_core().ev_loop, wake_fd,
                                    WL_EVENT_READABLE, on_wake, this);
    unsigned cores = std::thread::hardware_concurrency();
    unsigned n = std::max(1u, std::min(8u, cores));
    stopping = false;
    for (unsigned i = 0; i < n; i++)
      workers.emplace_back([this] { work(); });
  }

  // Upload what the workers finished, then tell every instance.
  void land() {
    std::vector<result_t> done;
    {
      std::lock_guard<std::mutex> lk(mu);
      done.swap(results);
    }
    if (done.empty()) return;

    for (auto& r : done) {
      auto it = inflight.find(r.path);
      if ((it == inflight.end()) || !(it->second == r.stamp)) {
        // The file changed again meanwhile; a newer decode is running.
        if (r.px) stbi_image_free(r.px);
        continue;
      }
      inflight.erase(it);

      std::shared_ptr<wall_image_t> image;
      if (r.px) {
        image = upload_rgba_to_gl(r.px, r.w, r.h);
        stbi_image_free(r.px);
        if (!image) LOGE("workspace-wallpaper: upload failed ", r.path);
      } else {
        LOGE("workspace-wallpaper: failed to load ", r.path, ": ", r.error);
      }
      entries[r.path] = {r.stamp, image, ++clock};
    }

    auto copy = listeners;
    for (auto l : copy)
      if (listeners.count(l)) l->images_landed();
  }

 public:
  void listen(listener_t *l) { listeners.insert(l); }
  void unlisten(listener_t *l) { listeners.erase(l); }

  // Where `path` stands now. READY fills `out`; PENDING means a decode is
  // running, started by this call (counted in `started`) or joined; FAILED
  // means it is missing or cannot be decoded, until the file changes.
  state_t want(const std::string& path, image_ptr& out, int& started) {
    out = nullptr;
    std::error_code ec;
    stamp_t st;
    st.mtime = fs::last_write_time(path, ec);
    if (!ec) st.size = fs::file_size(path, ec);
    if (ec) return state_t::FAILED;

    auto it = entries.find(path);
    if ((it != entries.end()) && (it->second.stamp == st)) {
      it->second.used = ++clock;
      out = it->second.image;
      return out ? state_t::READY : state_t::FAILED;
    }
    auto f = inflight.find(path);
    if ((f != inflight.end()) && (f->second == st)) return state_t::PENDING;

    start();
    inflight[path] = st;
    {
      std::lock_guard<std::mutex> lk(mu);
      jobs.push_back({path, st});
    }
    work_cv.notify_one();
    started++;
    return state_t::PENDING;
  }

  // Wait HERE until nothing is in flight, landing each batch as it comes
  // (and any decode a listener starts on landing), for at most `limit`:
  // an image that never finishes (a FIFO, a hung mount) must not hang the
  // caller, and what is still decoding then lands the usual way.
  void drain(std::chrono::milliseconds limit) {
    auto until = std::chrono::steady_clock::now() + limit;
    while (!inflight.empty()) {
      {
        std::unique_lock<std::mutex> lk(mu);
        if (!done_cv.wait_until(lk, until, [&] { return !results.empty(); }))
          return;
      }
      land();
    }
  }

  // A pass that finished asks for a trim, which runs once the event loop
  // is idle: after every output has taken its pass for the same change. Run
  // at once, the first output to finish (one whose images were all cached)
  // trimmed while the others had not asked yet, so the desk they were about
  // to show looked idle and lost to the one just left (a redock re-decoded
  // 7 of its 8 external slices).
  void request_trim() {
    if (!idle_trim_set) {
      idle_trim.set_callback([this] { trim(); });
      idle_trim_set = true;
    }
    idle_trim.run_once();
  }

 private:
  wf::wl_idle_call idle_trim;
  bool idle_trim_set = false;

  // Forget what no instance draws, past the bound in the header. An
  // instance holds what it is gathering, so nothing it waits on goes. A
  // failure is kept (it is a path, not a texture), so a broken file is not
  // decoded again on every landing. A pass that drops anything says so in
  // one line, with the numbers that decided it (KiB) and what went: a drop
  // is a decode the next desk change pays for.
  void trim() {
    size_t in_use = 0;
    std::vector<std::map<std::string, entry_t>::iterator> idle;
    for (auto it = entries.begin(); it != entries.end(); ++it) {
      if (!it->second.image) continue;
      if (it->second.image.use_count() > 1)
        in_use += it->second.image->bytes();
      else
        idle.push_back(it);
    }
    peak_in_use = std::max(peak_in_use, in_use);

    std::sort(idle.begin(), idle.end(), [] (auto& a, auto& b) {
      return a->second.used > b->second.used;
    });
    size_t kept = 0, dropped = 0;
    std::string names;
    for (auto it : idle) {
      size_t b = it->second.image->bytes();
      if (kept + b <= peak_in_use) {
        kept += b;
        continue;
      }
      dropped += b;
      names += " " + it->first;
      entries.erase(it);
    }
    if (!names.empty())
      LOGI("workspace-wallpaper: cache dropped ", dropped >> 10,
           " KiB; in use ", in_use >> 10, ", peak ", peak_in_use >> 10,
           ", idle kept ", kept >> 10, ":", names);
  }

 public:
  // Join the workers (a decode in progress finishes first) and drop
  // everything: the last instance's fini, before the .so can go.
  void shutdown() {
    idle_trim.disconnect();
    {
      std::lock_guard<std::mutex> lk(mu);
      stopping = true;
      jobs.clear();
    }
    work_cv.notify_all();
    for (auto& t : workers) t.join();
    workers.clear();
    for (auto& r : results)
      if (r.px) stbi_image_free(r.px);
    results.clear();
    stopping = false;

    if (wake_src) wl_event_source_remove(wake_src);
    wake_src = nullptr;
    if (wake_fd >= 0) close(wake_fd);
    wake_fd = -1;

    inflight.clear();
    entries.clear();
    listeners.clear();
    peak_in_use = 0;
  }
};

static std::optional<fs::path> find_image_for_cell(const fs::path& dir,
                                                   const std::string& base) {
  static const char *exts[] = {".jpg", ".jpeg", ".png"};
  for (auto ext : exts) {
    fs::path p = dir / (base + ext);
    if (fs::exists(p)) return p;
  }
  return std::nullopt;
}

static fit_mode_t parse_mode(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(), ::tolower);
  if ((s == "cover") || (s == "fill")) return fit_mode_t::FILL;
  if ((s == "contain") || (s == "fit")) return fit_mode_t::FIT;
  if (s == "stretch") return fit_mode_t::STRETCH;
  if (s == "center") return fit_mode_t::CENTER;
  return fit_mode_t::FILL;  // default: most wallpaper-y
}

// Cover/contain/stretch/center the image over a target rect of size
// (span_w x span_h), returning the image's destination rect in the SAME
// coordinate space as (span_x, span_y). This is the single source of fit math;
// it is called once per workspace cell against the GLOBAL union rect, so every
// output that shares a cell gets a byte-identical rectangle.
static inline wlr_box fit_image(fit_mode_t mode, int span_x, int span_y,
                                int span_w, int span_h, int img_w, int img_h) {
  if ((img_w <= 0) || (img_h <= 0)) return {span_x, span_y, span_w, span_h};
  if (mode == fit_mode_t::STRETCH) return {span_x, span_y, span_w, span_h};

  if (mode == fit_mode_t::CENTER) {
    int dx = span_x + (span_w - img_w) / 2;
    int dy = span_y + (span_h - img_h) / 2;
    return {dx, dy, img_w, img_h};
  }

  double sx = (double)span_w / (double)img_w;
  double sy = (double)span_h / (double)img_h;
  double s = (mode == fit_mode_t::FILL) ? std::max(sx, sy) : std::min(sx, sy);

  int dw = (int)std::round(img_w * s);
  int dh = (int)std::round(img_h * s);
  int dx = span_x + (span_w - dw) / 2;
  int dy = span_y + (span_h - dh) / 2;
  return {dx, dy, dw, dh};
}

namespace wf::scene::workspace_wallpaper {

class wallpaper_node_t;

class wallpaper_render_instance_t : public render_instance_t {
  wf::signal::connection_t<node_damage_signal> on_node_damaged =
      [=](node_damage_signal *ev) { push_to_parent(ev->region); };

  node_t *self;
  damage_callback push_to_parent;

  // Node geometry, in parent coords.
  int *x, *y, *w, *h;

  // Backpointer to the owning node (texture + mode + cover-rect access).
  wallpaper_node_t *owner;

 public:
  wallpaper_render_instance_t(node_t *self, damage_callback push_dmg, int *x,
                              int *y, int *w, int *h, wallpaper_node_t *owner) {
    this->x = x; this->y = y; this->w = w; this->h = h;
    this->self = self;
    this->owner = owner;
    this->push_to_parent = push_dmg;
    self->connect(&on_node_damaged);
  }

  void schedule_instructions(std::vector<render_instruction_t>& instructions,
                             const wf::render_target_t& target,
                             wf::regionf_t& damage) override {
    instructions.push_back(render_instruction_t{
        .instance = this,
        .target = target,
        .damage = damage & self->get_bounding_box(),
    });
  }

  void render(const wf::scene::render_instruction_t& data) override;
};

class wallpaper_node_t : public node_t {
  int x = 0, y = 0, w = 0, h = 0;

 public:
  // Set by the plugin after creation. The node holds its image, so an image
  // lives exactly as long as some cell draws it (and the cache's bound).
  image_ptr image;
  bool slice = false;  // a pre-cut slice: drawn over this output's own rect
  GLuint black_tex = (GLuint)-1;

  // Global cover rectangle for this cell: where the (cover-scaled) image sits,
  // in GLOBAL union coordinates, computed once against the whole layout. Every
  // output that paints this workspace cell stores the SAME cover_* values, so
  // the slices tile exactly. The render shifts this into the output's local
  // frame using out_origin_* (this output's global top-left). Defaults make a
  // single output behave like a plain per-output cover.
  int cover_x = 0, cover_y = 0, cover_w = 0, cover_h = 0;
  int out_origin_x = 0, out_origin_y = 0;

  wallpaper_node_t(int x, int y, int w, int h)
      : node_t(false), x(x), y(y), w(w), h(h),
        cover_x(0), cover_y(0), cover_w(w), cover_h(h),
        out_origin_x(0), out_origin_y(0) {}

  void gen_render_instances(std::vector<render_instance_uptr>& instances,
                            damage_callback push_damage,
                            wf::output_t *shown_on) override {
    instances.push_back(std::make_unique<wallpaper_render_instance_t>(
        this, push_damage, &x, &y, &w, &h, this));
  }

  wf::geometry_t get_bounding_box() override { return {x, y, w, h}; }

  void set_position(int nx, int ny) {
    x = nx; y = ny;
    emit_damage_whole();
  }

  void set_size(int nw, int nh) {
    w = nw; h = nh;
    emit_damage_whole();
  }

  // Cover rect (global union coords) + this output's global origin. The render
  // draws cover shifted by (node pos - out_origin); the scissor slices.
  void set_cover(int cx, int cy, int cw, int ch, int ox, int oy) {
    cover_x = cx; cover_y = cy; cover_w = cw; cover_h = ch;
    out_origin_x = ox; out_origin_y = oy;
    emit_damage_whole();
  }

  void emit_damage_whole() {
    node_damage_signal ev;
    // 0.11: node_damage_signal.region is regionf_t; build it from the node's
    // global box directly (regionf_t takes a geometry_t, not a wlr_box).
    ev.region = wf::regionf_t{wf::geometry_t{x, y, w, h}};
    this->emit(&ev);
  }

  friend class wallpaper_render_instance_t;
};

void wallpaper_render_instance_t::render(
    const wf::scene::render_instruction_t& data) {
  // 0.11: OpenGL::render_texture takes wf::geometry_t (float), not wlr_box.
  wf::geometry_t node_box = {*x, *y, *w, *h};

  data.pass->custom_gles_subpass([&] {
    wf::gles::bind_render_buffer(data.target);

    for (auto& box : data.damage) {
      // 0.11: damage boxes are pixman_box64f_t; the scissor takes one directly.
      wf::gles::render_target_logic_scissor(data.target, box);

      // 1) Black background everywhere (FIT letterboxing).
      if (owner->black_tex != (GLuint)-1) {
        OpenGL::render_texture(wf::gles_texture_t{owner->black_tex},
                               data.target, node_box, glm::vec4(1.0),
                               OpenGL::TEXTURE_TRANSFORM_INVERT_Y);
      }

      // 2) Wallpaper on top. cover_* is the image's rect in GLOBAL union
      //    coords (identical on every output for this cell). Translate it into
      //    this output's local render frame: subtract the output's global
      //    origin to land at the output's top-left, then add the node's own
      //    position so the image slides with the workspace. The scissor clips
      //    to the damaged box, so each output shows only its slice, and
      //    because every output draws the same global rect, the slices tile
      //    seamlessly.
      if (owner->image) {
        wf::geometry_t dst = {
            node_box.x + (owner->cover_x - owner->out_origin_x),
            node_box.y + (owner->cover_y - owner->out_origin_y),
            (double)owner->cover_w,
            (double)owner->cover_h,
        };

        OpenGL::render_texture(wf::gles_texture_t{owner->image->tex},
                               data.target, dst, glm::vec4(1.0),
                               OpenGL::TEXTURE_TRANSFORM_INVERT_Y);
      }
    }
  });
}

}  // namespace wf::scene::workspace_wallpaper

using wallpaper_node_ptr =
    std::shared_ptr<wf::scene::workspace_wallpaper::wallpaper_node_t>;

class wayfire_workspace_wallpaper : public wf::per_output_plugin_instance_t,
                                    public image_cache_t::listener_t {
  wf::option_wrapper_t<std::string> directory{"workspace-wallpaper/directory"};
  wf::option_wrapper_t<std::string> pattern{"workspace-wallpaper/pattern"};
  wf::option_wrapper_t<std::string> mode_opt{"workspace-wallpaper/mode"};
  wf::option_wrapper_t<std::string> manifest{"workspace-wallpaper/manifest"};

  GLuint black_tex = (GLuint)-1;

  // State shared by every output's instance: the first to start registers
  // the IPC method, the last to stop removes it and shuts the cache (any
  // one unregistering removes it for all, so the count is the point). The
  // capability is about the code, not an output, so which instance's
  // handler is installed does not matter.
  static inline int users = 0;
  static inline image_cache_t cache;
  bool counted = false;
  wf::shared_data::ref_ptr_t<wf::ipc::method_repository_t> ipc;
  wf::ipc::method_callback capabilities = [] (const wf::json_t&) {
    auto r = wf::ipc::json_ok();
    r["slices"] = true;
    return r;
  };

  // The grid of `nodes`, which may lag the wset's grid until the next apply.
  wf::dimensions_t grid_size{0, 0};
  std::vector<std::vector<wallpaper_node_ptr>> nodes;
  // Every cell's node hangs under ONE container, swapped in and out of the
  // scene whole. Each node added to or removed from a live scene makes core
  // regenerate the output's render instances, and while vswitch slides (a
  // workspace wall in the scene) each regeneration rebuilds every
  // workspace's stream: ~6 ms apiece on a dock, so a cell-by-cell regrid of
  // three outputs held the compositor ~250 ms (hwdp W5). Filled while
  // detached, a new grid costs one removal and one addition.
  std::shared_ptr<wf::scene::floating_inner_node_t> root;

  fit_mode_t current_mode = fit_mode_t::FILL;
  std::map<std::pair<int, int>, std::string> manifest_map;
  // This output's pre-cut slices, from `X Y OUTPUT /abs` lines naming it.
  std::map<std::pair<int, int>, std::string> slice_map;

  wf::wl_idle_call idle_apply;

  static std::string expand_home(const std::string& in) {
    if (!in.empty() && (in[0] == '~') && (in.size() == 1 || in[1] == '/')) {
      const char *home = getenv("HOME");
      if (home) return std::string(home) + in.substr(1);
    }
    return in;
  }

  // Union of every output's layout geometry, in global coords. Built only from
  // outputs that are actually enabled with a non-empty rect, so a half-attached
  // layout during startup can't produce a partial/offset union. For a single
  // output this is just that output's own rect.
  wf::geometry_t layout_union() {
    bool have = false;
    // 0.11: geometry fields are double; keep the accumulators double so the
    // std::min/std::max against g.x/g.y type-match.
    double x1 = 0, y1 = 0, x2 = 0, y2 = 0;
    for (auto wo : wf::get_core().output_layout->get_outputs()) {
      wf::geometry_t g = wo->get_layout_geometry();
      if ((g.width <= 0) || (g.height <= 0)) continue;
      if (!have) {
        x1 = g.x; y1 = g.y; x2 = g.x + g.width; y2 = g.y + g.height;
        have = true;
      } else {
        x1 = std::min(x1, g.x);
        y1 = std::min(y1, g.y);
        x2 = std::max(x2, g.x + g.width);
        y2 = std::max(y2, g.y + g.height);
      }
    }
    if (!have) return output->get_layout_geometry();  // fallback: just us
    return {x1, y1, x2 - x1, y2 - y1};
  }

  // Take every node OUT OF THE SCENE, not just out of our vector: the scene
  // holds its own reference to each node, and with it the node's image.
  void remove_nodes() {
    if (root) wf::scene::remove_child(root);
    root.reset();
    nodes.clear();
    grid_size = {0, 0};
  }

  std::string format_base_name(int x, int y) {
    std::string p = pattern;
    auto replace_all = [&](const std::string& what, const std::string& with) {
      size_t pos = 0;
      while ((pos = p.find(what, pos)) != std::string::npos) {
        p.replace(pos, what.size(), with);
        pos += with.size();
      }
    };
    replace_all("{x}", std::to_string(x));
    replace_all("{y}", std::to_string(y));
    return p;
  }

  void load_manifest() {
    manifest_map.clear();
    slice_map.clear();
    std::string path = expand_home((std::string)manifest);
    if (path.empty()) return;

    std::ifstream in(path);
    if (!in) {
      LOGW("workspace-wallpaper: manifest not found: ", path);
      return;
    }

    std::string line;
    while (std::getline(in, line)) {
      size_t a = line.find_first_not_of(" \t");
      if ((a == std::string::npos) || (line[a] == '#')) continue;

      std::istringstream ss(line.substr(a));
      int x, y;
      if (!(ss >> x >> y)) continue;

      std::string file;
      std::getline(ss, file);
      size_t b = file.find_first_not_of(" \t");
      size_t c = file.find_last_not_of(" \t\r\n");
      if (b == std::string::npos) continue;
      std::string rest = file.substr(b, c - b + 1);

      // `X Y OUTPUT /abs/slice.png`? (the rule is in the header)
      size_t sp = rest.find_first_of(" \t");
      if (sp != std::string::npos) {
        std::string first = rest.substr(0, sp);
        size_t d = rest.find_first_not_of(" \t", sp);
        std::string path = (d == std::string::npos) ? "" : rest.substr(d);
        bool absolute = !path.empty() &&
                        ((path[0] == '/') || (path.rfind("~/", 0) == 0));
        if (absolute && (first.find('/') == std::string::npos)) {
          if (first == output->handle->name) slice_map[{x, y}] = path;
          continue;
        }
      }

      manifest_map[{x, y}] = rest;
    }
  }

  // The file a cell shows when it has no usable slice: the manifest's line,
  // else the pattern in the directory. Empty when there is none.
  std::string plain_path(int x, int y) {
    fs::path dir = fs::path(expand_home((std::string)directory));
    auto it = manifest_map.find({x, y});
    if (it != manifest_map.end()) {
      const std::string& f = it->second;
      if (!f.empty() && ((f[0] == '/') || (f[0] == '~')))
        return expand_home(f);
      return (dir / f).string();
    }
    auto found = find_image_for_cell(dir, format_base_name(x, y));
    return found ? found->string() : std::string();
  }

  // A wallpaper being prepared: what this output's cells will show once
  // every image they name has landed. Holding the images gathered so far
  // keeps the cache from trimming them while the rest decode.
  struct pending_t {
    wf::dimensions_t grid;
    bool plain_phase = false;  // slices settled; now the plain fallbacks
    int started = 0;           // decodes this output started
    std::set<std::string> asked;
    std::map<std::string, image_ptr> got;
    std::map<std::pair<int, int>, std::string> plain;
    std::chrono::steady_clock::time_point t0;
  };
  std::optional<pending_t> pending;

  // Ask for every path; true once none of them is still decoding. A path
  // that fails stays out of `got`, and finish() says what it meant to draw.
  bool gather(const std::vector<std::string>& paths) {
    bool waiting = false;
    for (auto& p : paths) {
      if (p.empty() || pending->got.count(p)) continue;
      pending->asked.insert(p);
      image_ptr img;
      auto st = cache.want(p, img, pending->started);
      if (st == image_cache_t::state_t::READY)
        pending->got[p] = img;
      else if (st == image_cache_t::state_t::PENDING)
        waiting = true;
    }
    return !waiting;
  }

  // Each cell's slice where it loads, else its plain file: the slices are
  // settled first, so a plain file is decoded only for a cell that needs it.
  void progress() {
    if (!pending) return;
    auto g = pending->grid;

    std::vector<std::string> paths;
    for (int x = 0; x < g.width; x++)
      for (int y = 0; y < g.height; y++) {
        auto sl = slice_map.find({x, y});
        if (sl != slice_map.end()) paths.push_back(expand_home(sl->second));
      }
    if (!gather(paths)) return;

    if (!pending->plain_phase) {
      pending->plain_phase = true;
      for (int x = 0; x < g.width; x++)
        for (int y = 0; y < g.height; y++) {
          auto sl = slice_map.find({x, y});
          if ((sl == slice_map.end()) ||
              !pending->got.count(expand_home(sl->second)))
            pending->plain[{x, y}] = plain_path(x, y);
        }
    }
    paths.clear();
    for (auto& [xy, path] : pending->plain) paths.push_back(path);
    if (!gather(paths)) return;

    finish();
  }

  // Every image has landed (or failed): swap them all in at once.
  void finish() {
    auto& p = *pending;
    const std::string who = output->handle->name;
    if ((p.grid.width != grid_size.width) ||
        (p.grid.height != grid_size.height))
      rebuild_nodes(p.grid);

    for (int x = 0; x < grid_size.width; x++) {
      for (int y = 0; y < grid_size.height; y++) {
        auto& n = nodes[x][y];
        auto sl = slice_map.find({x, y});
        if (sl != slice_map.end()) {
          auto it = p.got.find(expand_home(sl->second));
          if (it != p.got.end()) {
            n->image = it->second;
            n->slice = true;
            continue;
          }
          LOGW("workspace-wallpaper: slice for ws ", x, ",", y, " on ", who,
               " unusable, falling back: ", sl->second);
        }
        const std::string& path = p.plain[{x, y}];
        auto it = p.got.find(path);
        n->image = (it != p.got.end()) ? it->second : nullptr;
        n->slice = false;
        if (!n->image)
          LOGW("workspace-wallpaper: missing wallpaper for ws ", x, ",", y,
               " -> ", path.empty() ? std::string("(none)") : path);
      }
    }

    if (p.started > 0) {
      auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
          std::chrono::steady_clock::now() - p.t0).count();
      LOGI("workspace-wallpaper: ", who, ": decoded ", p.started, " of ",
           p.asked.size(), " images in ", ms, " ms");
    }
    pending.reset();
    recompute_all();
    cache.request_trim();
  }

  // Nodes for grid `g`, each starting with what the same cell showed
  // before (nothing for a new cell): the cells change once, at finish().
  void rebuild_nodes(wf::dimensions_t g) {
    LOGI("workspace-wallpaper: ", output->handle->name, ": grid ",
         grid_size.width, "x", grid_size.height, " -> ", g.width, "x",
         g.height);
    auto og = output->get_relative_geometry();
    auto layer_root = output->node_for_layer(wf::scene::layer::BACKGROUND);
    std::vector<std::vector<wallpaper_node_ptr>> fresh(g.width);
    for (int x = 0; x < g.width; x++) {
      fresh[x].resize(g.height);
      for (int y = 0; y < g.height; y++) {
        auto n = std::make_shared<
            wf::scene::workspace_wallpaper::wallpaper_node_t>(
            x * og.width, y * og.height, og.width, og.height);
        n->black_tex = black_tex;
        if ((x < grid_size.width) && (y < grid_size.height)) {
          n->image = nodes[x][y]->image;
          n->slice = nodes[x][y]->slice;
        }
        fresh[x][y] = n;
      }
    }
    auto box = std::make_shared<wf::scene::floating_inner_node_t>(false);
    for (auto& col : fresh)
      for (auto& n : col) wf::scene::add_front(box, n);
    remove_nodes();
    nodes = std::move(fresh);
    grid_size = g;
    root = box;
    wf::scene::add_front(layer_root, root);
  }

  // Bring this output to the wset's grid and the current options. The
  // grid follows at once (a cell just revealed must have a node); the
  // images follow when every one this output needs has landed.
  void apply() {
    current_mode = parse_mode((std::string)mode_opt);
    load_manifest();

    auto g = output->wset()->get_workspace_grid_size();
    if ((g.width != grid_size.width) || (g.height != grid_size.height)) {
      rebuild_nodes(g);
      recompute_all();
    }

    pending.emplace();
    pending->grid = g;
    pending->t0 = std::chrono::steady_clock::now();
    progress();
  }

  void images_landed() override { progress(); }

  // Pending already? Then this is the same pass (run_once is a no-op).
  void schedule_apply() { idle_apply.run_once(); }

  // Recompute node geometry AND the global cover rectangle for every cell.
  // The cover rect is fit once against the union, in global coords, so all
  // outputs sharing a cell get identical cover_* values -> seamless tiling.
  void apply_viewport(wf::point_t vp) {
    auto og = output->get_relative_geometry();

    wf::geometry_t lg = output->get_layout_geometry();  // this output, global
    wf::geometry_t total = layout_union();              // whole layout, global

    for (int x = 0; x < grid_size.width; x++) {
      for (int y = 0; y < grid_size.height; y++) {
        auto& n = nodes[x][y];

        n->set_size(og.width, og.height);
        n->set_position((x - vp.x) * og.width, (y - vp.y) * og.height);

        // A pre-cut slice IS this output's rect: no fit, no union.
        if (n->image && n->slice) {
          n->set_cover(lg.x, lg.y, lg.width, lg.height, lg.x, lg.y);
          continue;
        }

        // Image dimensions for this cell (0,0 if not loaded -> fit_image
        // falls back to filling the span, which is fine).
        int iw = n->image ? n->image->width : 0;
        int ih = n->image ? n->image->height : 0;

        // Cover the image over the WHOLE union, in global coords. Identical on
        // every output for this cell.
        wlr_box cover = fit_image(current_mode, total.x, total.y, total.width,
                                  total.height, iw, ih);

        n->set_cover(cover.x, cover.y, cover.width, cover.height, lg.x, lg.y);
      }
    }
  }

  void recompute_all() {
    apply_viewport(output->wset()->get_current_workspace());
    output->render->damage_whole();
  }

  // THE GRID CAN CHANGE UNDER A RUNNING SESSION: the integrator sets it per
  // desk (2x2 docked, 3x3 on the laptop alone), live, over IPC, and wayfire
  // signals each dimension apart. The apply that follows rebuilds the nodes
  // for the new grid; until it runs, the old nodes keep drawing.
  wf::signal::connection_t<wf::workspace_grid_changed_signal> grid_changed =
      [=](wf::workspace_grid_changed_signal *) { schedule_apply(); };

  // A redock hands this output another wset (preserve-output), whose grid
  // and grid signal are its own: follow it.
  wf::signal::connection_t<wf::workspace_set_changed_signal> wset_changed =
      [=](wf::workspace_set_changed_signal *) {
        grid_changed.disconnect();
        output->wset()->connect(&grid_changed);
        schedule_apply();
      };

  wf::signal::connection_t<wf::workspace_changed_signal> viewport_changed =
      [=](wf::workspace_changed_signal *ev) {
        apply_viewport(ev->new_viewport);
        output->render->damage_whole();
      };

  // This output's own geometry/scale changed.
  wf::signal::connection_t<wf::output_configuration_changed_signal>
      output_config_changed =
          [=](wf::output_configuration_changed_signal *ev) {
            if (!ev->changed_fields) return;
            if (ev->changed_fields & wf::OUTPUT_SOURCE_CHANGE) return;
            recompute_all();
          };

  // ANY output in the layout was added/removed/moved/resized. Each per-output
  // plugin instance connects this, so when the layout settles (e.g. kanshi
  // rotating the array at startup, or a hotplug), every instance recomputes
  // its cover rect against the now-complete union. This is what makes the
  // span robust to event ordering: no instance is left holding a partial-union
  // cover rect from mid-bringup.
  wf::signal::connection_t<wf::output_layout_configuration_changed_signal>
      layout_changed =
          [=](wf::output_layout_configuration_changed_signal *) {
            recompute_all();
          };

  wf::config::option_base_t::updated_callback_t cfg_changed = [=]() {
    schedule_apply();
  };

 public:
  void init() override {
    if (!wf::get_core().is_gles2()) {
      LOGE("workspace-wallpaper plugin requires GLES2 renderer!");
      return;
    }

    black_tex = create_solid_rgba_texture(0, 0, 0, 255);

    if (users++ == 0)
      ipc->register_method("workspace-wallpaper/capabilities", capabilities);
    counted = true;

    output->connect(&viewport_changed);
    output->connect(&output_config_changed);
    output->connect(&wset_changed);
    output->wset()->connect(&grid_changed);
    wf::get_core().output_layout->connect(&layout_changed);

    directory.set_callback(cfg_changed);
    pattern.set_callback(cfg_changed);
    mode_opt.set_callback(cfg_changed);
    manifest.set_callback(cfg_changed);

    cache.listen(this);
    idle_apply.set_callback([this] { apply(); });
    apply();
    // At startup, wait for the first wallpaper here (bounded), so the first
    // frame has it; afterwards (a hotplug, a plugin reload) it lands when
    // ready.
    if (wf::get_core().get_current_state() != wf::compositor_state_t::RUNNING)
      cache.drain(std::chrono::seconds(2));
  }

  void fini() override {
    cache.unlisten(this);
    pending.reset();
    idle_apply.disconnect();
    grid_changed.disconnect();
    wset_changed.disconnect();
    remove_nodes();   // and with them, this output's hold on its images

    if (counted && (--users == 0)) {
      ipc->unregister_method("workspace-wallpaper/capabilities");
      cache.shutdown();
    }
    counted = false;

    if (black_tex != (GLuint)-1) {
      GLuint t = black_tex;
      wf::gles::run_in_context([&] { glDeleteTextures(1, &t); });
      black_tex = (GLuint)-1;
    }

    output->render->damage_whole();
  }
};

DECLARE_WAYFIRE_PLUGIN(wf::per_output_plugin_t<wayfire_workspace_wallpaper>);
