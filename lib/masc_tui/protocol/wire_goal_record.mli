type request = private {
  goal_id : string;
  criterion_revision : string;
  observed_value : string;
  evidence : string;
  expected_workspace : Wire_common.expected_workspace;
}

val make :
  goal_id:string -> criterion_revision:string -> observed_value:string ->
  evidence:string -> expected_workspace:Wire_common.expected_workspace ->
  (request, string) result

val tool_name : string
val body : request -> Yojson.Safe.t

(** A successful tool call must identify the same observation and criterion.
    A missing receipt leaves the outcome unknown. *)
val decode :
  request -> Yojson.Safe.t -> (Wire_goals.mcp_tool_ack, string) result
