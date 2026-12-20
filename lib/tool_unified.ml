(** Tool_unified — Unified query interface across catalog, registry, and dispatch.

    Combines:
    - Tool_catalog: visibility, lifecycle, metadata
    - Tool_registry: call statistics (count, success, failure, duration)
    - Tool_dispatch: registration status
    - Tool_capability: read_only
*)

type tool_info = {
  name : string;
  visibility : Tool_catalog.visibility;
  is_registered : bool;
  is_read_only : bool;
  call_stats : Tool_registry.call_stats option;
}

let call_stats_of_metrics (m : Tool_metrics.tool_stats) : Tool_registry.call_stats =
  {
    Tool_registry.call_count = m.call_count;
    success_count = m.success_count;
    deferred_count = m.deferred_count;
    failure_count = m.failure_count;
    last_called_at = 0.0;
    total_duration_ms =
      Float.to_int (Float.round (m.mean_ms *. Float.of_int m.call_count));
    external_mcp_count = 0;
    agent_internal_count = 0;
    last_assignment_id = None;
  }

let resolve_call_stats name =
  match Tool_registry.find_stats name, Tool_metrics.stats_for name with
  | Some reg, Some m when m.call_count > reg.call_count ->
    Some
      { reg with
        call_count = m.call_count
      ; success_count = m.success_count
      ; deferred_count = m.deferred_count
      ; failure_count = m.failure_count
      ; total_duration_ms =
          max reg.total_duration_ms
            (Float.to_int (Float.round (m.mean_ms *. Float.of_int m.call_count)))
      }
  | Some reg, _ -> Some reg
  | None, Some m -> Some (call_stats_of_metrics m)
  | None, None -> None

let tool_info name : tool_info =
  let inventory = Tool_dispatch.Snapshot.current () in
  let meta = Tool_catalog.metadata_at inventory name in
  let stats = resolve_call_stats name in
  {
    name;
    visibility = meta.visibility;
    is_registered = Tool_dispatch.Snapshot.has_handler inventory name;
    is_read_only = Tool_capability.allows meta Read_only;
    call_stats = stats;
  }

let tool_info_to_json (info : tool_info) : Yojson.Safe.t =
  let stats_json = match info.call_stats with
    | None -> `Null
    | Some s ->
      `Assoc [
        ("call_count", `Int (s.call_count));
        ("success_count", `Int (s.success_count));
        ("deferred_count", `Int (s.deferred_count));
        ("failure_count", `Int (s.failure_count));
        ("last_called_at", `Float (s.last_called_at));
        ("total_duration_ms", `Int (s.total_duration_ms));
      ]
  in
  `Assoc [
    ("name", `String info.name);
    ("visibility", `String (Tool_catalog.visibility_to_string info.visibility));
    ("lifecycle", `String "active");
    ("is_registered", `Bool info.is_registered);
    ("is_read_only", `Bool info.is_read_only);
    ("call_stats", stats_json);
  ]

(** Summary report for dashboard. *)
(* Every counter here is keyed by the tool's internal name, which is the one
   name that never appears in a request: the model and the request's tool
   schemas carry the public name instead ("Execute", not "tool_execute"). A
   count reported only under the internal name cannot be lined up against what
   a turn actually carried, so each row states its public names too.

   A list rather than one name, because a descriptor set can project one
   internal tool under several public names, and picking the first would put
   an arbitrary one of them in a column an operator is about to join on. An
   empty list is the honest answer for a tool no model can call. *)
(* Which public names a tool is offered under is a fact the Keeper domain
   owns, and this module is a tool surface: the dependency points the other
   way, from the Keeper domain to the tool surface. It arrives as an
   argument -- the caller is the server, which is above both domains and
   may name either.

   [None] is the honest answer where a caller has no descriptor set to ask,
   and it is what the empty default gives: a tool no model can call has no
   public names, and so does a report built without the lookup. *)
let public_names_json ~public_names internal_name =
  `List (List.map (fun name -> `String name) (public_names internal_name))

let named_tool_to_json ~public_names name =
  `Assoc
    [ "name", `String name
    ; "public_names", public_names_json ~public_names name
    ]

let tool_stats_to_json ~public_names (stats : Tool_metrics.tool_stats) =
  `Assoc
    [ "name", `String stats.tool_name
    ; "public_names", public_names_json ~public_names stats.tool_name
    ; "call_count", `Int stats.call_count
    ; "p50_ms", `Float stats.p50_ms
    ; "p95_ms", `Float stats.p95_ms
    ; "p99_ms", `Float stats.p99_ms
    ; "mean_ms", `Float stats.mean_ms
    ; "success_count", `Int stats.success_count
    ; "deferred_count", `Int stats.deferred_count
    ; "failure_count", `Int stats.failure_count
    ]

let summary_report
      ?(inventory = Tool_dispatch.Snapshot.current ())
      ?(public_names = fun _ -> [])
      ()
  : Yojson.Safe.t
  =
  let metrics = Tool_metrics.all_stats () in
  let total =
    List.fold_left
      (fun count (stats : Tool_metrics.tool_stats) -> count + stats.call_count)
      0
      metrics
  in
  let distinct = List.length metrics in
  let top_20 = List.take 20 metrics in
  let all_names = Config.all_tool_names () in
  let allowed_names =
    List.filter (Tool_catalog.visible_at inventory) all_names
  in
  let called_names =
    List.fold_left
      (fun names (stats : Tool_metrics.tool_stats) ->
         Set_util.StringSet.add stats.tool_name names)
      Set_util.StringSet.empty
      metrics
  in
  let never_called =
    List.filter
      (fun name -> not (Set_util.StringSet.mem name called_names))
      allowed_names
  in
  let total_count = List.length all_names in
  let visible_count = List.length allowed_names in
  let hidden_count = total_count - visible_count in
  let all_name_set = Set_util.StringSet.of_list all_names in
  let visible_name_set = Set_util.StringSet.of_list allowed_names in
  let visible_called = Set_util.StringSet.cardinal
      (Set_util.StringSet.inter called_names visible_name_set) in
  let hidden_called = Set_util.StringSet.cardinal
      (Set_util.StringSet.inter called_names
         (Set_util.StringSet.diff all_name_set visible_name_set)) in
  let outside_catalog_called = Set_util.StringSet.cardinal
      (Set_util.StringSet.diff called_names all_name_set) in
  let public_count =
    List.length Tool_catalog_surfaces.public_mcp_surface_tools
  in
  let tool_dist =
    `Assoc [
      ("total", `Int total_count);
      ("public", `Int public_count);
      ("visible", `Int visible_count);
      ("hidden", `Int hidden_count);
    ]
  in
  `Assoc [
    ("metrics_source", `Assoc [
      "kind", `String "tool_metrics";
      "scope", `String "retained_snapshot_and_current_process";
      "persistence", `String "sqlite";
    ]);
    ("catalog_usage", `Assoc [
      "visible_total", `Int visible_count;
      "visible_called", `Int visible_called;
      "visible_without_observed_call", `Int (List.length never_called);
      "hidden_called", `Int hidden_called;
      "outside_catalog_called", `Int outside_catalog_called;
    ]);
    ("total_calls", `Int total);
    ("distinct_tools_called", `Int distinct);
    ("top_20", `List (List.map (tool_stats_to_json ~public_names) top_20));
    ("by_tool", `List (List.map (tool_stats_to_json ~public_names) metrics));
    ("never_called_count", `Int (List.length never_called));
    ("never_called", `List (List.map (named_tool_to_json ~public_names) never_called));
    ("tool_distribution", tool_dist);
    ("registered_count", `Int (Tool_dispatch.Snapshot.handler_count inventory));
  ]
