(** See [tool_unified.mli]. *)

module By_name = Set_util.StringMap

type named = { name : string; public_names : string list }
type measured = { stats : Tool_metrics.tool_stats; public_names : string list }
type observation = Called of measured | Never_called of named

type t =
  { tools_called : int
  ; total_calls : int
  ; registered_count : int
  ; index : observation Set_util.StringMap.t
  }

let lookup report name = By_name.find_opt name report.index

let read
      ?(inventory = Tool_dispatch.Snapshot.current ())
      ?(public_names = fun _ -> [])
      ()
  =
  let called, total_calls =
    List.fold_left
      (fun (index, total) (stats : Tool_metrics.tool_stats) ->
        let row = { stats; public_names = public_names stats.tool_name } in
        By_name.add stats.tool_name (Called row) index, total + stats.call_count)
      (By_name.empty, 0)
      (Tool_metrics.all_stats ())
  in
  let index =
    List.fold_left
      (fun index name ->
        if By_name.mem name index || not (Tool_catalog.visible_at inventory name)
        then index
        else
          By_name.add name
            (Never_called { name; public_names = public_names name })
            index)
      called
      (Config.all_tool_names ())
  in
  { tools_called = By_name.cardinal called
  ; total_calls
  ; registered_count = Tool_dispatch.Snapshot.handler_count inventory
  ; index
  }
;;

let measurement = function
  | Called row -> row
  | Never_called {name; public_names} ->
    let stats : Tool_metrics.tool_stats =
      { tool_name = name; call_count = 0
      ; deferred_count = 0; failure_count = 0; latency = None }
    in
    { stats; public_names }
;;
