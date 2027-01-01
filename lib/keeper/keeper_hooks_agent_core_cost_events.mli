(** Cost ledger event helpers for [Keeper_hooks_agent_core]. *)

type assembled_cost_event_payload =
  { payload : Yojson.Safe.t
  ; provider : string
  ; cost_status_label : string
  ; cost_status_reason_label : string
  ; cost_usd_source : string
  }

val cost_emit_source_metric : string

val classify_cost_usd_source
  :  usage_missing:bool
  -> cost_usd:float option
  -> string
(** Where a row's [cost_usd] came from. [cost_usd] is what the usage record
    carried. [Some 0.0] is a cost of zero. Invalid amounts and [None]
    leave the cost unreported. *)

val record_cost_emit_source : string -> unit

val cache_miss_input_tokens
  :  input_tokens:int
  -> cache_creation_input_tokens:int option
  -> cache_read_input_tokens:int option
  -> int option
(** The remainder requires two reported counts that fit together. *)

val assemble_cost_event_payload
  :  agent_name:string
  -> task_id:string option
  -> trace_id:string
  -> keeper_turn_id:int
  -> agent_core_turn_ordinal:int
  -> model:string
  -> input_tokens:int
  -> output_tokens:int
  -> cost_usd:float option
  -> usage_projection:Cost_ledger.usage_projection
  -> ?operation_id:Keeper_operation_id.t
  -> ?response_id:string
  -> ?request_capture:Keeper_request_prefix.t Lazy.t
  -> ?runtime_attempt:(string * string * int)
  -> ?conversation:(string * Keeper_usage_resolution.cumulative_position)
  -> ?spend_observation:Keeper_spend_observation.t
  -> ?vendor_total_tokens:int
  -> ?resolution_status:Keeper_usage_resolution.status
  -> ?terminal_usage_reported:bool
  -> ?cache_creation_input_tokens:int
  -> ?cache_read_input_tokens:int
  -> ?usage_missing:bool
  -> ?telemetry:Agent_core.Types.inference_telemetry
  -> unit
  -> assembled_cost_event_payload
(** [operation_id] binds a raw observation to the direct request that owns
    the execution, when its producer supplied that identity. Assemble the structured cost-ledger event without writing it.
    [response_id] is the opaque AGENT_CORE/CLI response identity, not necessarily
    a vendor request ID. [request_capture] is one native response's
    reservation and optional live prefix comparison. Its work runs only for
    a raw request, after sampling the end time. [runtime_attempt] is (routing_run_id, runtime_id,
    lane_attempt_index), captured from the materialized candidate. Both identities
    are emitted for raw observations and for an attempt's resolved reading
    ([Resolved_attempt_delta]); a turn's settlement may aggregate multiple
    responses and carries null. [resolution_status] says how a resolved
    row's delta came out. [terminal_usage_reported] records the final
    response's coverage independently of the delta. Resolved cache counts are the resolver's
    optional counts, independent of the last response's telemetry. [non_cached_input_tokens]
    includes cache creation and is null for missing/invalid input partitions.
    When a decoder rejects a raw partition, any surviving counters appear
    only under [rejected_cache_partition] and cannot supply a ratio.
    A negative or non-finite charge leaves a pricing issue on the usage
    row. An unobserved usage row has no amount or pricing annotation. *)

(** Why a cost row is not in the ledger. *)
type append_failure =
  | Append_declined  (** The ledger's append guard did not run the append. *)
  | Append_raised of string
      (** The append raised before the row was in the file; the exception. *)

type reading =
  | Sample of Keeper_usage_resolution.sample option
  | Partial of Cost_ledger.observed_usage

val agent_core_scope : reading -> Runtime_usage_scope.t
(** The scope of a raw Agent Core response, shared by recording and
    recovery. Even a partial observation comes from one provider request.
    With no reported fields there is no scope. *)

val publish : masc_root:string -> agent_name:string -> assembled_cost_event_payload ->
  (unit, append_failure) result
(** Publish an event prepared before an Owner commit. *)

val retry_publication : masc_root:string -> Keeper_spend_publication.t ->
  (unit, append_failure) result
(** Append the original payload verbatim after a restart. *)

val emit_cost_event
  :  masc_root:string
  -> agent_name:string
  -> task_id:string option
  -> trace_id:string
  -> keeper_turn_id:int
  -> agent_core_turn_ordinal:int
  -> model:string
  -> usage:reading
  -> usage_projection:Cost_ledger.usage_projection
  -> ?operation_id:Keeper_operation_id.t
  -> ?response_id:string
  -> ?request_capture:Keeper_request_prefix.t Lazy.t
  -> ?runtime_attempt:(string * string * int)
  -> ?conversation:(string * Keeper_usage_resolution.cumulative_position)
  -> ?spend_observation:Keeper_spend_observation.t
  -> ?vendor_total_tokens:int
  -> ?resolution_status:Keeper_usage_resolution.status
  -> ?terminal_usage_reported:bool
  -> ?telemetry:Agent_core.Types.inference_telemetry
  -> unit
  -> (unit, append_failure) result
(** [usage] is one raw reading or the resolver's own delta. [Sample None]
    records a gap. A [Partial] has no complete count to settle. Only a
    raw response carries the individual observations.
    Append one cost row. [Ok] means the row is in the ledger file. A failure
    is also logged and counted here, so a caller only decides what a row the
    ledger does not have means for it. *)

(** What a cost row records about the provider cache of its request, read back
    from the fields {!assemble_cost_event_payload} writes. *)
type request_cache_fields =
  { runtime_id : string option
      (** The runtime that answered; [None] on a turn's resolved row. *)
  ; request_capture : Keeper_request_prefix.t option
      (** A request identity and any comparison made at response time. *)
  ; request_latency_ms : int option
      (** [None] when the transport measured no latency. *)
  ; cache_creation_tokens : int option
  ; cache_read_tokens : int option
  ; cache_default_ttl : Agent_core.Types.cache_default_ttl option
      (** The request's frozen default, absent on old rows, aggregates
          and explicit one-hour requests. *)
  ; cache_write_lifetime : Agent_core.Types.cache_write_lifetime option
      (** [None] on a turn's resolved row, and on a row written before rows
          recorded the lifetime. *)
  }

val request_cache_fields_of_json :
  Yojson.Safe.t -> (request_cache_fields, string) result
(** Inconsistent or rejected counts are unavailable. Timing and the
    requested lifetime are independent observations.
    [Error] names a field every row of {!assemble_cost_event_payload} carries that is
    missing, or a value that function never writes. *)
