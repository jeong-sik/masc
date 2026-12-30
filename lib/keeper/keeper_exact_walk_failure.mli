(** Pure host evidence collected from every failed visit of an exact walk.
    Historical range sizing and admission partitioning remain independent. *)

type t = private
  { historical_range_size : bool
  ; named_input_capacity : bool
  ; invalid_output : bool
  ; unsettled_native_execution : bool
      (** A native visit may have produced output/effects, or its failure
          carries no proof that execution settled without them. This veto is
          retained across the whole walk; another slot's size refusal cannot
          authorize a smaller new original after it. *)
  ; size_independent_execution_failure : bool
  ; non_capacity_execution_failure : bool
      (** An API or CLI walk failure that did not establish input capacity,
          including completion errors before generation dispatch and historical
          range-fitting causes such as timeouts and output limits. Local
          candidate rejections remain neutral. This observation does not prove
          generation dispatch and is independent of both sizing policies. *)
  ; measured_cli_capacity : Keeper_lane_cli_oneshot.input_capacity option
  ; provider_input_refusals : Keeper_exact_input_refusal.t list
      (** Distinct, canonically ordered named causes across the walk. These are
          observations, not permission to consume any part of an unread range.
          In particular, invalid output and uncertain execution remain separate. *)
  }

val empty : t
val invalid_output : t
val input_capacity_refusal : t
val held : t
(** A slot not called because its provider stated a time it is not to be
    called before: the evidence of its account's rest refusal without the
    call. It is size-independent and says nothing about capacity, so another
    slot's size refusal does not prove the input must be split; with no native
    run, nothing is unsettled. *)

val with_invalid_output : t -> t

val refuses_input_capacity : t -> bool
(** A named input-capacity observation after the invalid-output veto, not
    permission to recursively partition the input. A quota or other independent
    execution failure does not erase the capacity observation. Admission
    partitioning must additionally reject [size_independent_execution_failure],
    as the original Parts proof checker does. Neither derived observation
    erases the independent failures or measured CLI limits retained in [t]. *)

val input_capacity_only : t -> bool
(** Named input-capacity evidence with no invalid output or observed
    non-capacity execution failure anywhere in the failed walk. A later
    capacity refusal cannot hide an earlier timeout, incomplete output,
    output limit or other failure. This is a diagnostic classification;
    it grants no partition, consumption or unread-message authority. *)

val of_cause : Agent_core.Exact_output.execution_error_cause -> t

(** Closed immutable source observations. Projected from real typed host
    causes, never from diagnostic text or worker decisions. *)
type api_observation
val api_observation : Agent_core.Exact_output.execution_error_cause -> api_observation
val api_observation_to_yojson : api_observation -> Yojson.Safe.t
val api_observation_of_yojson : Yojson.Safe.t -> (api_observation,string) result
val api_refusal_status : api_observation -> int option
(** The HTTP status on a captured provider refusal. Other failures, including
    a missing answer or failure before dispatch, supply no status. *)
val api_observation_is_body_deadline : api_observation -> bool
(** True only for the body deadline that followed successful HTTP headers. *)
val api_observation_is_output_limit : api_observation -> bool
(** A generated response terminated at the output limit, even if no visible
    text was left. Neither a full context window nor an input refusal. *)
val of_api_observation : api_observation -> t
val dispatched_valid_output_failure : api_observation -> bool

(** Whether a slot refused the input itself. [May_have_refused]: it failed, and
    its observation does not keep whether for the input. *)
type input_answer = Input_refused | May_have_refused | Not_refused
val api_input_answer : api_observation -> input_answer
(** An HTTP 400 or 422 refusal, or one that names the size. An answer that
    cannot be used, a stop at the output limit or at the window, and a status
    that no refusal has are not one. *)

(** Context refusals retain their actual native flags (and original message),
    so decoding rederives safe named-capacity evidence rather than accepting a
    precomputed authority boolean. Measured input limits remain separate. *)
type cli_observation
val cli_observation : Keeper_lane_cli_oneshot.failure -> cli_observation
val cli_invalid_domain_answer : runtime_id:string -> cli_observation
(** The client answered one JSON value and the lane rejected it: the same
    observation {!cli_observation} gives an [Invalid_domain_output]. *)
val cli_observation_to_yojson : cli_observation -> Yojson.Safe.t
val cli_observation_of_yojson : Yojson.Safe.t -> (cli_observation,string) result
val of_cli_observation : cli_observation -> t
val cli_input_answer : cli_observation -> input_answer
val cli_observation_slot : cli_observation -> string
type cli_failure_kind = Held_until_reset | Client_unavailable | Domain_rejected | Client_failed
val cli_failure_kind : cli_observation -> cli_failure_kind
(** A provider-stated hold and a missing client both precede invocation.
    Only a parsed answer declined by the lane is a [Domain_rejected]. *)
val cli_was_dispatched : cli_observation -> bool
(** The original per-slot runner observes dispatch before native execution or
    output validation, but never for an unresolved/non-official runtime or a
    slot held until a provider-stated time. *)
val combine : t -> t -> t

type local_rejection = Runtime_unavailable | Runtime_contract | Input_contract
  | Output_requirement | Local_input_capacity | Preparation_failed
  | Seats_full
    (** Every seat of the slot was held and a later slot gave one: the walk
        passed it. Not a provider verdict. *)
[@@deriving yojson]
val local_rejection : Agent_core.Exact_output.candidate_rejection_disposition -> local_rejection
val of_local_rejection : local_rejection -> t
val local_input_answer : local_rejection -> input_answer

val api_generation_dispatched : api_observation -> bool
