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

let measurement = function
  | Called row -> row
  | Never_called {name; public_names} ->
    let stats : Tool_metrics.tool_stats =
      { tool_name = name; call_count = 0; success_count = 0
      ; deferred_count = 0; failure_count = 0; latency = None }
    in
    { stats; public_names }
;;

let ranks_agree ~count p50 p95 p99 mean =
  let open Tool_measurement in
  let agree left right a b = Float.equal a b || rank left ~count <> rank right ~count in
  agree P50 P95 p50 p95 && agree P95 P99 p95 p99
  && (count <> 1 || Float.equal p50 mean)
  && (rank P99 ~count <> Some (count - 1) || mean <= p99)
;;

(* Only [by_tool] and [never_called] can provide observations. The
   [top_20] preview and descriptive metadata are deliberately unread. *)
let of_json json =
  let open Result.Syntax in
  let open Json_decode_fields in
  let count = required_nonnegative_int_field in
  let keys surface allowed = function
    | `Assoc fields -> Json_util.reject_unknown_fields ~surface ~allowed fields
    | _ -> Error (surface ^ " must be an object")
  in
  let identity_fields = ["name"; "public_names"] in
  let measured_fields =
    "call_count" :: "success_count" :: "deferred_count" :: "failure_count"
    :: "duration_observed_count" :: "p50_ms" :: "p95_ms" :: "p99_ms" :: "mean_ms"
    :: identity_fields
  in
  let identity raw =
    let* name = required_string_field raw "name" in
    let* public_names = require_string_list raw "public_names" in
    Ok {name; public_names}
  in
  let unused raw =
    let* () = keys "never_called" identity_fields raw in
    identity raw
  in
  let measured raw =
    let* () = keys "by_tool" measured_fields raw in
    let* {name = tool_name; public_names} = identity raw in
    let* call_count = count raw "call_count" in
    let* success_count = count raw "success_count" in
    let* deferred_count = count raw "deferred_count" in
    let* failure_count = count raw "failure_count" in
    let* observed_count = count raw "duration_observed_count" in
    let* p50 = required_nullable_float_field raw "p50_ms" in
    let* p95 = required_nullable_float_field raw "p95_ms" in
    let* p99 = required_nullable_float_field raw "p99_ms" in
    let* mean = required_nullable_float_field raw "mean_ms" in
    let* latency =
      match p50, p95, p99, mean with
      | None, None, None, None when observed_count = 0 -> Ok None
      | Some p50_ms, Some p95_ms, Some p99_ms, Some mean_ms
        when observed_count > 0 && observed_count <= call_count
             && Tool_measurement.valid_duration mean_ms
             && Tool_measurement.valid_duration p50_ms
             && p50_ms <= p95_ms && p95_ms <= p99_ms && Float.is_finite p99_ms
             && ranks_agree ~count:observed_count p50_ms p95_ms p99_ms mean_ms ->
        Ok (Some {Tool_metrics.observed_count; p50_ms; p95_ms; p99_ms; mean_ms})
      | _ -> Error "invalid tool latency population"
    in
    if call_count = 0 || success_count > call_count
       || deferred_count > call_count - success_count
       || failure_count <> call_count - success_count - deferred_count
    then Error "invalid tool outcome counts"
    else
      let stats : Tool_metrics.tool_stats =
        { tool_name; call_count; success_count; deferred_count; failure_count; latency }
      in
      Ok {stats; public_names}
  in
  let rows key decode =
    let* values = required_list_field json key in
    decode_list key decode values
  in
  let* () = keys "tool_usage"
      ["non_public_call_log"; "metrics_source"; "catalog_usage"; "total_calls"; "distinct_tools_called"; "top_20";
       "by_tool"; "never_called_count"; "never_called"; "tool_distribution"; "registered_count"]
      json in
  let* by_tool = rows "by_tool" measured in
  let* never_called = rows "never_called" unused in
  let* registered_count = count json "registered_count" in
  let* total_calls = count json "total_calls" in
  let* distinct = count json "distinct_tools_called" in
  let* never_count = count json "never_called_count" in
  let* dist = required_object_field json "tool_distribution" in
  let* () = keys "tool_distribution" ["total"; "public"; "visible"; "hidden"] dist in
  let* total = count dist "total" in
  let* public = count dist "public" in
  let* visible = count dist "visible" in
  let* hidden = count dist "hidden" in
  let* usage = required_object_field json "catalog_usage" in
  let* () = keys "catalog_usage"
      ["visible_total"; "visible_called"; "visible_without_observed_call"; "hidden_called";
       "outside_catalog_called"] usage in
  let* visible_total = count usage "visible_total" in
  let* without_calls = count usage "visible_without_observed_call" in
  let* visible_called = count usage "visible_called" in
  let* hidden_called = count usage "hidden_called" in
  let* outside_catalog_called = count usage "outside_catalog_called" in
  let rec called index remaining = function
    | [] when remaining = 0 -> Ok index
    | [] -> Error "missing tool calls"
    | row :: rest ->
      let name = row.stats.tool_name in
      if row.stats.call_count > remaining || By_name.mem name index
      then Error "inconsistent tool usage rows"
      else called (By_name.add name (Called row) index) (remaining - row.stats.call_count) rest
  in
  let* called = called By_name.empty total_calls by_tool in
  let index = List.fold_left (fun acc row ->
    By_name.add row.name (Never_called row) acc) called never_called
  in
  let called_count = List.length by_tool and unused = List.length never_called in
  if distinct <> called_count || never_count <> unused
     || visible_total <> visible || without_calls <> unused || hidden <> total - visible
     || By_name.cardinal index <> called_count + unused
     || visible > total || visible_called <> visible - unused
     || hidden_called > total - visible || visible_called > called_count
     || outside_catalog_called <> called_count - visible_called - hidden_called
  then Error "inconsistent tool catalog coverage"
  else Ok
    { by_tool; never_called; total_calls; registered_count; index
    ; distribution = {total; public; visible}
    ; coverage = {visible_called; hidden_called; outside_catalog_called} }
;;

let summary_report ?inventory ?public_names () =
  to_json (read ?inventory ?public_names ())
;;
