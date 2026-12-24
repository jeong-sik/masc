(** Candle consumes the optional [candle_appraise] export. The Add-on owns
    durable judgment intents and the common host Exact runner owns dispatch;
    this consumer retains full domain decoding and audit receipts. *)
val available : config:Workspace.config -> unit -> (unit, string) result
val declaration_change_probe : config:Workspace.config -> unit -> (unit -> bool)
(** Changes of a usable export's worker generation release scheduling rejection.
    Absence retains the last observed generation. *)
val scope : string
(** The tool request scope Candle retains its appraisal intents under. Candle
    reads them back by request ID only and keeps no summary of them. *)
val run : config:Workspace.config -> Candle_payout_laws.wake -> Candle_appraisal.runner
(** Every return still reads the original worker result and validates the full
    domain decision. Rereading an identical durable terminal receipt preserves
    its first observed elapsed time; retrying a failed receipt append preserves
    that first time too. A replay-only restart marker may still be replaced by
    the actual worker result.

    A judgment is lost when its attempt ended without an answer that can be
    used: the outcome is unknown, the answer does not decode, the output limit
    was reached, or the host did not allow the request. It is lost too when the
    attempt was taken by another Add-on installation than the one that provides
    the tool now: only the worker of the first can tell how it ended. A lost
    attempt is never dispatched anew. A call made for an [Event] asks the same
    question once more under the request ID of the next attempt
    ([Candle_payout_laws.judge]); a call made for a [Pulse] returns the loss. An
    attempt that may still answer is only read, whatever the call was made for.

    An input that every model slot refused is not asked again: the call returns
    [Judgment_refused] with the request ID of that attempt. When one slot took
    the input, or nothing shows that it refused it, the judgment is lost
    ([Candle_payout_laws.without_an_answer]). *)
module For_testing : sig
  val slot_endings : store:Lane_addon_store.t -> Candle_appraisal_intent.t ->
    (Candle_payout_laws.slot list, string) result
  (** How each model slot ended an attempt that came back as refused, read from
      the host's proof of its call. *)
  val run : registry:Exact_lane_run_registry.t -> base_path:string
    -> asked:(request_id_at:(int -> string) -> (int, string) result)
    -> retain:(request_id:string -> request:Yojson.Safe.t ->
      (Lane_addon_tool_request_owner.holder, Lane_addon_runtime.tool_call_error) result)
    -> call:(arguments:Yojson.Safe.t ->
      (Mcp_protocol.Mcp_types.tool_result, Lane_addon_runtime.tool_call_error) result)
    -> slot_endings:(Candle_appraisal_intent.t -> (Candle_payout_laws.slot list, string) result)
    -> Candle_payout_laws.wake
    -> Candle_appraisal.runner
  (** Inject only the exported-tool boundary, the count of retained attempts and
      how the model slots ended a refused one. Prompt rendering, original intent
      identity, wire/result validation and receipt persistence are production. *)
end
