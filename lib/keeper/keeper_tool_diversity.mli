(** Keeper_tool_diversity — the allowed tools a Keeper barely calls.

    Their count is published as a gauge. Nothing branches on it.

    @since 2.258.0 *)

type tool_stat = {
  name : string;
  count : int;
}

val record_underused_tool_metrics :
  keeper_name:string -> available_tools:string list -> tool_stat list -> unit
(** Emit how many available tools were never called, or called for under 1% of
    the calls. Per-tool heartbeat gauges are intentionally avoided to keep OTel
    series cardinality bounded by keeper. *)

val stats_of_registry_entries : (string * Keeper_types.tool_call_entry) list -> tool_stat list
