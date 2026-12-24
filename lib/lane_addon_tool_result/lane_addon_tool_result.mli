(** Producer failure semantics on the private worker protocol. Unrecognized or
    malformed metadata cannot establish an effect boundary. *)

val effect_told : Machine_pad_laws.ending -> Tool_result.failure_effect_disposition
(** What the caller of a failed machine call is told of its effect, from how
    the call ended ({!Machine_pad_laws.ending_of}). A Keeper's turn goes on
    after [Proven_pre_effect] and ends over [Effect_outcome_unknown]. *)

val metadata : Tool_result.result -> Yojson.Safe.t option
(** Preserve existing object metadata and encode the producer's failure class
    and effect disposition. Successful results cannot carry a stale failure. *)
val of_failure : Tool_result.tool_failure_class -> Tool_result.failure_effect_disposition -> Yojson.Safe.t
(** The metadata of a worker's own error result, as {!failure} reads it. *)
val failure : Mcp_protocol.Mcp_types.tool_result ->
  Tool_result.tool_failure_class * Tool_result.failure_effect_disposition
(** Decode only an error result with one complete, recognized failure record.
    Otherwise return [Runtime_failure, Effect_outcome_unknown]. *)
