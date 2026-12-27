(** Keeper_tool_diversity — the allowed tools a Keeper barely calls.

    Their count is published as a gauge. Nothing branches on it -- no turn is
    skipped, no prompt is altered, no tool is offered or withheld because of
    it.

    @since 2.258.0 *)

(** A single tool's usage statistics. *)
type tool_stat = {
  name : string;
  count : int;
}

(** The available tools never called, or called for under 1% of the calls. *)
let underused_tools ~(available_tools : string list) (stats : tool_stat list) =
  let total_calls = List.fold_left (fun sum s -> sum + s.count) 0 stats in
  let threshold = max 1 (total_calls / 100) in
  List.filter
    (fun tool ->
      match List.find_opt (fun s -> String.equal s.name tool) stats with
      | None -> true
      | Some s -> s.count < threshold)
    available_tools

let record_underused_tool_metrics ~keeper_name ~available_tools stats =
  let underused =
    List.sort_uniq String.compare (underused_tools ~available_tools stats)
  in
  Otel_metric_store.set_gauge
    Keeper_metrics.(to_string ToolUnderusedAllowedCount)
    ~labels:[ ("keeper", keeper_name) ]
    (float_of_int (List.length underused))

(** Convert in-memory tool_call_entry list (from Keeper_registry.tool_usage_of)
    into tool_stat list. This avoids file I/O and uses the live data. *)
let stats_of_registry_entries
    (entries : (string * Keeper_types.tool_call_entry) list) : tool_stat list =
  List.map (fun (name, (e : Keeper_types.tool_call_entry)) ->
    { name; count = e.count }
  ) entries
