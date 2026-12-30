(** Current cost-ledger row and store contract.

    This module owns the single current wire decoder used by the manual CLI
    and inference metrics. It does not read or translate alternate stores or
    field names. *)

(** Runtime-owned identity for one inference. [agent_core_turn_ordinal] is the exact
    zero-based ordinal carried by AGENT_CORE [AfterTurn], not a value reconstructed
    from a completed-turn count. *)
type inference_identity =
  { trace_id : string
  ; keeper_turn_id : int
  ; agent_core_turn_ordinal : int
  }

type source =
  | Manual_cli
  | Auto_trajectory of inference_identity

(** What a row's counts are.

    [Raw_observation scope] is a count exactly as a runtime reported it, and
    [scope] says what that count covers: one provider request, one
    official-client turn, or the conversation so far. Raw rows of different
    scopes do not add up to a spend; a conversation-cumulative row repeats
    every earlier turn. A raw row without a scope does not decode. The one
    figure a raw row carries that does add up is the gateway-reported spend
    of a [Per_request] row ({!Gateway_spend_fields}): that row is the only
    one that holds it, so the sum counts each request once. It is kept apart
    from [Resolved_*] spend and from [cost_usd].

    [Resolved_delta] is one Keeper turn's spend, resolved from those
    observations: the spend its decision record describes.

    [Resolved_attempt_delta reading] is the spend of one reading that no
    decision record describes: a reading of the turn's last attempt before
    the one the turn reports, every reading of an attempt a later attempt
    replaced, every reading of a failed turn, and a reading whose server
    stopped before the turn committed. It is a spend like [Resolved_delta]
    and adds to it. *)
type attempt_reading =
  { routing_run_id : string
        (** The run that made the attempt. A server that restarts during a
            turn runs that turn's attempts again from index 0, so the lane
            index alone does not name an attempt. *)
  ; lane_attempt_index : int
  ; runtime_id : string
        (** The runtime the attempt ran on. It is a fact about the attempt,
            not part of the reading's identity: [compare_attempt_reading]
            does not read it. *)
  ; reading_index : int
        (** The reading's position in its attempt. An official client can
            number two client turns of one attempt alike, so the ordinal
            alone does not name a reading. *)
  }

type usage_projection =
  | Raw_observation of Runtime_usage_scope.t
  | Resolved_delta
  | Resolved_attempt_delta of attempt_reading

type observed_usage = {
  input : int option;
  output : int option;
  price : float option;
}

type usage =
  | Usage_missing
  | Usage_partial of observed_usage
      (** Only a raw provider reading may carry an incomplete pair. Its
          independently observed counts and charge stay available for audit.
          A resolved row cannot settle it as a pair with a made-up zero. *)
  | Usage_reported of
      { input_tokens : int
      ; output_tokens : int
      ; cost_usd : float
      }

type t =
  { agent : string
  ; task_id : string option
  ; model : string
  ; usage : usage
  ; usage_projection : usage_projection
  ; timestamp : string
  ; ts_unix : float
  ; source : source
  }

type decode_error

val decode_error_to_string : decode_error -> string
(** What a row counts, for pairing it with a decision record and refusing
    two rows that claim the same thing. A turn's resolved spend pairs with
    its decision by the turn and its ordinal; an attempt reading has no
    decision and is named by its attempt and position as well. *)
type inference_key =
  | Turn_inference of inference_identity
  | Attempt_inference of
      { turn : inference_identity
      ; attempt : attempt_reading
      }

val compare_inference_key : inference_key -> inference_key -> int
val inference_key : t -> inference_key option

val to_json :
  ?extra_fields:(string * Yojson.Safe.t) list -> t -> Yojson.Safe.t
(** Serialize the current row. Required contract fields always win over
    caller-supplied [extra_fields]. *)

val of_json : Yojson.Safe.t -> (t, decode_error) result
(** Decode only the current row contract. *)

(** Whether the amount of a row is known. Older automatic rows may store
    zero beside a missing-charge verdict. Older manual rows give no way to
    tell whether a zero was supplied. New manual rows record the presence
    of each argument. *)
type cost_reporting =
  | Cost_complete
  | Cost_incomplete

val cost_reporting_of_json : Yojson.Safe.t -> cost_reporting
(** A reported amount is independent of token validity. A charge requires
    one finite nonnegative amount with consistent cost fields. A no-token
    verdict cannot certify zero after an estimation failure. *)

val observed_usage : t -> Yojson.Safe.t -> observed_usage
(** Supply a decoded row and the JSON it came from. A token gap and a
    charge gap are independent. Older manual zeros are ambiguous.
    A row marked untrusted may still report a charge, but supplies no
    counters. With no such marker, validate each counter separately. *)

val observed_cache_tokens : Yojson.Safe.t -> int option * int option
(** Raw cache counters from a usable observation. A malformed or duplicate
    component invalidates the split. Before computing a ratio, validate
    the partition against the corresponding input with {!Prompt_cache_counts}. *)

val manual_json :
  agent:string -> task_id:string option -> model:string -> ts_unix:float ->
  observed_usage -> (Yojson.Safe.t, string) result
(** Serialize a manual reading for the existing ledger with an explicit
    presence flag per amount. Require one or more valid amounts. *)

val store_of_masc_root : string -> Dated_jsonl.t
val store_of_base_path : base_path:string -> Dated_jsonl.t
