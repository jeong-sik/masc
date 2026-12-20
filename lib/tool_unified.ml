(** See [tool_unified.mli]. *)

module By_name = Set_util.StringMap

type named = { name : string; public_names : string list }
type measured = { stats : Tool_metrics.tool_stats; public_names : string list }
type observation = Called of measured | Never_called of named

type distribution = { total : int; public : int; visible : int }
type coverage = { visible_called : int; hidden_called : int; outside_catalog_called : int }

type t =
  { by_tool : measured list
  ; never_called : named list
  ; total_calls : int
  ; registered_count : int
  ; distribution : distribution
  ; coverage : coverage
  ; index : observation Set_util.StringMap.t
  }

let lookup report name = By_name.find_opt name report.index

let read
      ?(inventory = Tool_dispatch.Snapshot.current ())
      ?(public_names = fun _ -> [])
      ()
  =
  let by_tool =
    Tool_metrics.all_stats ()
    |> List.map (fun (stats : Tool_metrics.tool_stats) ->
         { stats; public_names = public_names stats.tool_name })
  in
  let called, total_calls =
    List.fold_left
      (fun (index, total) row ->
        By_name.add row.stats.tool_name (Called row) index,
        total + row.stats.call_count)
      (By_name.empty, 0) by_tool
  in
  let all_names = Config.all_tool_names () in
  let hidden_called, visible_called, never_called, index =
    List.fold_left
      (fun (hidden, visible, never, index) name ->
        match Tool_catalog.visible_at inventory name, By_name.mem name called with
        | false, false -> hidden, visible, never, index
        | false, true -> hidden + 1, visible, never, index
        | true, true -> hidden, visible + 1, never, index
        | true, false ->
          let row = { name; public_names = public_names name } in
          hidden, visible, row :: never, By_name.add name (Never_called row) index)
      (0, 0, [], called)
      all_names
  in
  let distribution =
    { total = List.length all_names
    ; public = List.length Tool_catalog_surfaces.public_mcp_surface_tools
    ; visible = visible_called + List.length never_called }
  in
  let coverage =
    { visible_called; hidden_called
    ; outside_catalog_called = List.length by_tool - visible_called - hidden_called }
  in
  { by_tool; never_called = List.rev never_called; total_calls
  ; registered_count = Tool_dispatch.Snapshot.handler_count inventory
  ; distribution; coverage; index }
;;

let identify name public_names fields =
  `Assoc
    (("name", `String name)
     :: ("public_names", `List (List.map (fun value -> `String value) public_names))
     :: fields)
;;

let to_json report =
  let { total; public; visible } = report.distribution in
  let { visible_called; hidden_called; outside_catalog_called } = report.coverage in
  let by_tool =
    List.map
      (fun row -> identify row.stats.tool_name row.public_names (Tool_metrics.fields row.stats))
      report.by_tool
  in
  let never_called = List.map (fun row -> identify row.name row.public_names []) report.never_called in
  let never_count = List.length never_called in
  `Assoc
    [ "metrics_source", `Assoc
        [ "kind", `String "tool_metrics"
        ; "scope", `String "retained_snapshot_and_current_process"
        ; "persistence", `String "sqlite" ]
    ; "catalog_usage", `Assoc
        [ "visible_total", `Int visible
        ; "visible_called", `Int visible_called
        ; "visible_without_observed_call", `Int never_count
        ; "hidden_called", `Int hidden_called
        ; "outside_catalog_called", `Int outside_catalog_called ]
    ; "total_calls", `Int report.total_calls
    ; "distinct_tools_called", `Int (List.length by_tool)
    ; "top_20", `List (List.take 20 by_tool)
    ; "by_tool", `List by_tool
    ; "never_called_count", `Int never_count
    ; "never_called", `List never_called
    ; "tool_distribution", `Assoc
        [ "total", `Int total
        ; "public", `Int public
        ; "visible", `Int visible
        ; "hidden", `Int (total - visible) ]
    ; "registered_count", `Int report.registered_count ]
;;

let summary_report ?inventory ?public_names () =
  to_json (read ?inventory ?public_names ())
;;
