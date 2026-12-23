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

let measurement = function
  | Called row -> row
  | Never_called {name; public_names} ->
    let stats : Tool_metrics.tool_stats =
      { tool_name = name; call_count = 0; success_count = 0
      ; deferred_count = 0; failure_count = 0; latency = None }
    in
    { stats; public_names }
;;
