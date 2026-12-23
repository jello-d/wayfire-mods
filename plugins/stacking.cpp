// stacking.cpp
//
// READ AND WRITE THE STACKING ORDER of toplevels over IPC, so a client that
// moves windows (usher, across a dock change or a login) can put their order
// back. Stock wayfire can raise one view (wm-actions/bring-to-front) but has
// no read of the order at all.
//
//   stacking/get {}  ->  { "wsets": [ { "index", "output-id", "output",
//                                       "views": [ids BOTTOM to top] } ],
//                          "events": ["stacking-changed#"] }
//
// EVERY workspace set, including one parked with no output: preserve-output
// holds an unplugged output's windows in a set whose node is out of the
// scene, where WSET_SORT_STACKING drops them. So the order is read from the
// nodes themselves: each view's path of child indices from the root of its
// tree, front first at every level. Toplevel roots only (a dialog rides with
// its parent), mapped, minimized included. Always-on-top and -bottom views
// sit in wm-actions' own nodes and are listed in place.
//
//   stacking/set {"views": [ids bottom to top]}
//     ->  { "set": n, "skipped": [ids], "layers": k }
//
// THE COST IS THE REWRITE, not the precision: every change to a layer's child
// list regenerates each output's render instances (~6ms docked with a
// workspace wall up), so raising view by view costs one per view. A set
// rewrites each touched layer ONCE (`layers` counts the rewrites). The listed
// views take the slots the listed views held, in the given order; unlisted
// views keep theirs, so a partial list orders only what it names, in every
// set it touches, parked or not. Gone, unmapped, child and repeated ids are
// skipped and named. FOCUS IS NEVER TOUCHED: follow-focus acts on pointer
// motion only, so nothing refocuses until the pointer moves. Refusals carry a
// code (bad-request), as the activation methods do.
//
// EVENTS, through ipc-rules (window-rules/events/watch, "stacking-changed#"
// listed or no list at all): one per set whose get entry changed, the entry
// itself plus "event", coalesced to one pass per loop iteration. A set that
// is gone is sent once with no views and no output. Wayfire has no restack
// signal, but every raise, map, move or park rewrites a child list and
// every such update in the scene reaches the root, which is heard; most
// are not a restack (a popup, an overlay) and the diff drops them. A parked
// set's updates stop at its detached root, so map, unmap and our own set
// are heard directly too. get lists it under "events" (never a top-level
// "event": pywayfire would take the reply for an event), so a reader knows
// to expect it; without ipc-rules none is sent.
#include <wayfire/plugin.hpp>
#include <wayfire/core.hpp>
#include <wayfire/output.hpp>
#include <wayfire/scene.hpp>
#include <wayfire/scene-operations.hpp>
#include <wayfire/scene-render.hpp>
#include <wayfire/toplevel-view.hpp>
#include <wayfire/workspace-set.hpp>
#include <wayfire/plugins/common/shared-core-data.hpp>
#include <wayfire/plugins/ipc/ipc-helpers.hpp>
#include <wayfire/plugins/ipc/ipc-method-repository.hpp>
#include <wayfire/signal-definitions.hpp>
#include <wayfire/util.hpp>
#include <algorithm>
#include <map>
#include <set>
#include <utility>
#include <vector>

// ipc-rules' custom-event signal, as its ipc-rules-common.hpp declares it.
// That header includes wayfire's build-tree config.h, so a plugin built
// out of tree cannot include it; live.t's stacking-event check fails if
// this copy stops matching (no event arrives).
namespace wf::ipc_rules::detail
{
struct custom_event_signal_t
{
  wf::json_t data;
};
}

namespace
{
// Where a node stands: the root of its tree, then its index among its
// parent's children at each level down (0 = front). Lower sorts higher.
std::pair<wf::scene::node_t*, std::vector<size_t>> path_of(
  wf::scene::node_t *n)
{
  std::vector<size_t> idx;
  while (auto *p = n->parent())
  {
    auto& ch = p->get_children();
    size_t i = 0;
    while ((i < ch.size()) && (ch[i].get() != n))
    {
      i++;
    }

    idx.push_back(i);
    n = p;
  }

  std::reverse(idx.begin(), idx.end());
  return {n, idx};
}

wayfire_toplevel_view stackable(wayfire_view v)
{
  auto t = wf::toplevel_cast(v);
  if (!t || !t->is_mapped() || t->parent)
  {
    return nullptr;
  }

  return t;
}

wf::json_t refuse(const std::string& msg)
{
  auto r = wf::ipc::json_error(msg);
  r["code"] = "bad-request";
  return r;
}

const char *EVENT = "stacking-changed#";

// Every set, in get_all() order, each as one get entry.
std::vector<wf::json_t> read_all()
{
  std::vector<wf::json_t> out;
  for (auto wset : wf::workspace_set_t::get_all())
  {
    std::vector<std::pair<decltype(path_of(nullptr)), uint32_t>> vs;
    for (auto& v : wset->get_views(wf::WSET_MAPPED_ONLY))
    {
      if (stackable(v))
      {
        vs.push_back({path_of(v->get_root_node().get()), v->get_id()});
      }
    }

    // Bottom first: the highest path (furthest back) leads.
    std::sort(vs.begin(), vs.end(), [] (auto& a, auto& b)
    {
      return a.first > b.first;
    });
    wf::json_t ids = wf::json_t::array();
    for (auto& [p, id] : vs)
    {
      ids.append((int64_t)id);
    }

    wf::json_t s;
    s["index"] = (int64_t)wset->get_index();
    auto *o = wset->get_attached_output();
    if (o)
    {
      s["output-id"] = (int64_t)o->get_id();
      s["output"]    = std::string(o->handle->name);
    } else
    {
      s["output-id"] = wf::json_t::null();
      s["output"]    = wf::json_t::null();
    }

    s["views"] = ids;
    out.push_back(s);
  }

  return out;
}
}

class stacking_t : public wf::plugin_interface_t
{
  wf::shared_data::ref_ptr_t<wf::ipc::method_repository_t> ipc;

  wf::ipc::method_callback get = [] (wf::json_t)
  {
    wf::json_t sets = wf::json_t::array();
    for (auto& s : read_all())
    {
      sets.append(s);
    }

    wf::json_t r = wf::ipc::json_ok();
    r["wsets"] = sets;
    // Never a top-level "event": pywayfire takes any message carrying one
    // for an event and keeps waiting for the reply.
    wf::json_t evs = wf::json_t::array();
    evs.append(std::string(EVENT));
    r["events"] = evs;
    return r;
  };

  wf::ipc::method_callback set = [=] (wf::json_t data)
  {
    if (!data.has_member("views") || !data["views"].is_array())
    {
      return refuse("views: want an array of view ids, bottom to top");
    }

    // Listed nodes per parent layer, in the given order (bottom first).
    std::map<wf::scene::floating_inner_node_t*,
      std::vector<wf::scene::node_ptr>> groups;
    std::vector<wf::scene::floating_inner_node_t*> order;
    std::set<uint32_t> seen;
    wf::json_t skipped = wf::json_t::array();
    int64_t placed = 0;
    for (size_t i = 0; i < data["views"].size(); i++)
    {
      const auto& e = data["views"][i];
      if (!e.is_int64() && !e.is_uint64())
      {
        return refuse("views: every entry must be a view id");
      }

      uint32_t id = e.is_uint64() ? (uint32_t)e.as_uint64() :
        (uint32_t)e.as_int64();
      auto v = stackable(wf::ipc::find_view_by_id(id));
      auto node = v ? v->get_root_node() : nullptr;
      auto *p   = node ? dynamic_cast<wf::scene::floating_inner_node_t*>(
        node->parent()) : nullptr;
      if (!p || !seen.insert(id).second)
      {
        skipped.append((int64_t)id);
        continue;
      }

      if (!groups.count(p))
      {
        order.push_back(p);
      }

      groups[p].push_back(node);
      placed++;
    }

    int64_t layers = 0;
    for (auto *p : order)
    {
      auto& g = groups[p];
      auto children = p->get_children();
      std::vector<size_t> slots;
      for (auto& n : g)
      {
        slots.push_back(std::find(children.begin(), children.end(), n) -
          children.begin());
      }

      // Front-most slot gets the top of the list.
      std::sort(slots.begin(), slots.end());
      auto next = children;
      for (size_t i = 0; i < g.size(); i++)
      {
        next[slots[i]] = g[g.size() - 1 - i];
      }

      if (next == children)
      {
        continue;
      }

      p->set_children_list(next);
      wf::scene::update(p->shared_from_this(),
        wf::scene::update_flag::CHILDREN_LIST);
      wf::scene::damage_node(p->shared_from_this(), p->get_bounding_box());
      layers++;
    }

    // A parked layer's update stops at its detached root: say so here.
    if (layers)
    {
      changed();
    }

    wf::json_t r = wf::ipc::json_ok();
    r["set"]     = placed;
    r["skipped"] = skipped;
    r["layers"]  = layers;
    return r;
  };

 public:
  // Every raise, map, move and park rewrites some child list, and every
  // child-list update in the scene reaches the root. Most are not a
  // restack (a popup, an overlay): the diff in publish() drops those.
  wf::signal::connection_t<wf::scene::root_node_update_signal> on_root =
    [=] (wf::scene::root_node_update_signal *ev)
  {
    if (ev->flags & wf::scene::update_flag::CHILDREN_LIST)
    {
      changed();
    }
  };

  // Inside a parked set nothing reaches the root.
  wf::signal::connection_t<wf::view_mapped_signal> on_mapped =
    [=] (wf::view_mapped_signal*) { changed(); };
  wf::signal::connection_t<wf::view_unmapped_signal> on_unmapped =
    [=] (wf::view_unmapped_signal*) { changed(); };

  wf::wl_idle_call idle;
  std::map<uint64_t, std::string> last;

  void changed()
  {
    idle.run_once();
  }

  // Sent by ipc-rules to window-rules/events/watch clients that list the
  // event or list none. Without ipc-rules loaded it goes nowhere.
  void send_event(wf::json_t data)
  {
    data["event"] = std::string(EVENT);
    wf::ipc_rules::detail::custom_event_signal_t ev;
    ev.data = std::move(data);
    ipc->emit(&ev);
  }

  // One event per set whose entry differs from the last one sent; a set
  // that is gone is sent once with no views and no output.
  void publish()
  {
    std::map<uint64_t, wf::json_t> now;
    for (auto& s : read_all())
    {
      now[(uint64_t)s["index"].as_int64()] = s;
    }

    for (auto& [i, s] : last)
    {
      if (!now.count(i))
      {
        wf::json_t g;
        g["index"]     = (int64_t)i;
        g["output-id"] = wf::json_t::null();
        g["output"]    = wf::json_t::null();
        g["views"]     = wf::json_t::array();
        send_event(g);
      }
    }

    std::map<uint64_t, std::string> next;
    for (auto& [i, s] : now)
    {
      next[i] = s.serialize();
      if (!last.count(i) || (last[i] != next[i]))
      {
        send_event(s);
      }
    }

    last = std::move(next);
  }

 public:
  void init() override
  {
    idle.set_callback([=] { publish(); });
    for (auto& s : read_all())
    {
      last[(uint64_t)s["index"].as_int64()] = s.serialize();
    }

    wf::get_core().scene()->connect(&on_root);
    wf::get_core().connect(&on_mapped);
    wf::get_core().connect(&on_unmapped);
    ipc->register_method("stacking/get", get);
    ipc->register_method("stacking/set", set);
  }

  void fini() override
  {
    idle.disconnect();
    on_root.disconnect();
    on_mapped.disconnect();
    on_unmapped.disconnect();
    ipc->unregister_method("stacking/get");
    ipc->unregister_method("stacking/set");
  }
};

DECLARE_WAYFIRE_PLUGIN(stacking_t);
