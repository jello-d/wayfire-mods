// stacking.cpp
//
// READ AND WRITE THE STACKING ORDER of toplevels over IPC, so a client that
// moves windows (usher, across a dock change or a login) can put their order
// back. Stock wayfire can raise one view (wm-actions/bring-to-front) but has
// no read of the order at all.
//
//   stacking/get {}  ->  { "wsets": [ { "index", "output-id", "output",
//                                       "views": [ids BOTTOM to top] } ] }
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
#include <algorithm>
#include <map>
#include <set>
#include <utility>
#include <vector>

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
}

class stacking_t : public wf::plugin_interface_t
{
  wf::shared_data::ref_ptr_t<wf::ipc::method_repository_t> ipc;

  wf::ipc::method_callback get = [] (wf::json_t)
  {
    wf::json_t sets = wf::json_t::array();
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
      sets.append(s);
    }

    wf::json_t r = wf::ipc::json_ok();
    r["wsets"] = sets;
    return r;
  };

  wf::ipc::method_callback set = [] (wf::json_t data)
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

    wf::json_t r = wf::ipc::json_ok();
    r["set"]     = placed;
    r["skipped"] = skipped;
    r["layers"]  = layers;
    return r;
  };

 public:
  void init() override
  {
    ipc->register_method("stacking/get", get);
    ipc->register_method("stacking/set", set);
  }

  void fini() override
  {
    ipc->unregister_method("stacking/get");
    ipc->unregister_method("stacking/set");
  }
};

DECLARE_WAYFIRE_PLUGIN(stacking_t);
