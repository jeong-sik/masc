(** Tool quality wire codecs: success rates by tool, runtime and Keeper. *)

val tool_quality_path : window_hours:int -> string

type tool_quality_tool_row = {
  name : string;
  calls : int;
  success_pct : float;
  avg_ms : float;
  output_truncated_count : int;
  avg_output_chars : float;
}

type tool_quality_rate_row = {
  name : string;
  calls : int;
  success_pct : float;
}

type tool_quality_failure_cat = {
  category : string;
  count : int;
}

type tool_quality_snapshot = {
  generated_at : string;
  sampling_mode : string;
  total : int;
  success : int;
  failure : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  success_rate : float;
  by_tool : tool_quality_tool_row list;
  by_keeper : tool_quality_rate_row list;
  by_runtime : tool_quality_rate_row list;
  failure_categories : tool_quality_failure_cat list;
}

val decode_tool_quality : Yojson.Safe.t -> (tool_quality_snapshot, string) result
