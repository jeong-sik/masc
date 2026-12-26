(** Keeper_status_bridge_blocker — Blocker class classification and
    runtime blocker surface construction.

    Extracted from [keeper_status_bridge.ml] during godfile decomposition.

    @since God file decomposition *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

(** What blocks a keeper's runtime, one per [Keeper_registry.failure_reason]
    arm ([Provider_runtime_error] splits on whether it carries a typed
    exhaustion reason), and [Blocked_by_sandbox_lane], which no registry arm
    records: it is read from the lane's own observation
    ({!Keeper_sandbox_remote.lane_standing}). *)
type runtime_blocker_class =
  | Blocked_by_heartbeat_failures
  | Blocked_by_turn_failures
  | Blocked_by_runtime_exhaustion
  | Blocked_by_provider_runtime_error
  | Blocked_by_effect_review
  | Blocked_by_turn_configuration_error
  | Blocked_by_unresolved_fiber
  | Blocked_by_exception
  | Blocked_by_operator_interrupt
  | Blocked_by_sandbox_lane

val runtime_blocker_class_to_string : runtime_blocker_class -> string
(** The [runtime_blocker_class] label the status JSON carries. Readers in
    this process take the variant from {!Keeper_status_bridge.runtime_blocker_surface_opt}
    instead of parsing this label back. *)

val all_of_runtime_blocker_class : runtime_blocker_class list
(** Every class, in declaration order. *)

type diagnostic =
  | Provider_signature of string
  | Effect_review of
      { reason : Keeper_terminal_reason.effect_review_reason
      ; code : string
      ; detail : string option
      }

(** One fault, said to two readers. [summary] is for who may read the Keeper
    ([Keeper_access_scope.Private_read]): it quotes the newest failed turn, a
    tool, a provider, an endpoint or an exception. [headline] is for everyone
    else and holds closed labels and counts alone. Only forcing [summary] can
    read the durable receipt store. *)
type runtime_blocker_surface = {
  blocker_class : runtime_blocker_class;
  headline : string;
  summary : string Lazy.t;
  diagnostic : diagnostic option;
}

val runtime_blocker_signature : runtime_blocker_surface -> string option
(** The original log signature when a sentence replaced the diagnostic. *)

val runtime_blocker_without_words : runtime_blocker_surface -> runtime_blocker_surface
(** The fault for a reader who may not read the Keeper: its summary is the
    headline, and it has no signature. *)

val effect_review_blocker :
  reason:Keeper_terminal_reason.effect_review_reason ->
  code:string -> detail:string option -> runtime_id:string option -> runtime_blocker_surface
(** The current review keeps the typed cause and the original diagnostic code. *)

(** [latest_receipt] is read only for [Turn_consecutive_failures], whose
    count carries no cause; the summary then names the newest receipt's
    terminal reason when that receipt is a failed turn. *)
val runtime_blocker_surface_of_failure_reason :
  latest_receipt:(unit -> Keeper_execution_receipt.latest_receipt_reading) ->
  Keeper_registry.failure_reason -> runtime_blocker_surface option

(** The blocker a failing workspace heartbeat shows. *)
val runtime_blocker_surface_of_heartbeat_failure :
  Keeper_registry.heartbeat_failure -> runtime_blocker_surface


(** What every Keeper surface says about a Keeper's fault, decided once here
    so no surface decides it again from the fields beside it.

    [Attention_retrying]: the fault ends one attempt and the Keeper's next
    wake tries again on its own. Its cause belongs to the provider path the
    attempt ran on, which is shown where that path is shown, so a Keeper
    surface says only that the Keeper is retrying.

    [Attention_blocked]: the fault stays until a person acts, so a Keeper
    surface says it with its sentence: the summary, or the headline for a
    reader who may not read the Keeper. *)
type attention =
  | Attention_clear
  | Attention_retrying
  | Attention_blocked of { headline : string; summary : string Lazy.t }

val attention_without_words : attention -> attention
(** What {!runtime_blocker_without_words} is to the blocker. *)

(** Who ends a blocker of this class: nobody, for a turn a person stopped
    on purpose; the Keeper's next attempt; or a person. *)
type fault_owner =
  | Owner_nobody
  | Owner_next_attempt
  | Owner_person

val owner_of_class : runtime_blocker_class -> fault_owner

(** [true] when the receipt disposition reason means every runtime attempt on
    the turn was spent ([Reason_runtime_exhausted]). *)
val reason_spends_the_runtime :
  Keeper_execution_receipt.operator_disposition_reason -> bool

val receipt_waits_on_person : Keeper_execution_receipt.operator_disposition option -> bool
(** A verified decision requires operator intervention or has exhausted its runtime. *)

(** [disposition] is the newest receipt's disposition kind and reason, when
    the receipt names them. A kind only a person resolves, or a reason that
    says the runtime is spent, turns a fault the next attempt would clear
    into [Attention_blocked]. [wakes_on_its_own] is false for a paused
    Keeper and one whose keepalive is off; such a Keeper's retryable fault
    reads [Attention_clear], since its row already says why it is still. *)
val attention_of_blocker :
  disposition:
    (Keeper_execution_receipt.operator_disposition_kind
    * Keeper_execution_receipt.operator_disposition_reason)
    option ->
  wakes_on_its_own:bool ->
  runtime_blocker_surface option ->
  attention

(** [{"state":"clear"}], [{"state":"retrying"}] or
    [{"state":"blocked","summary":…}]: the [attention] field of a Keeper
    row. Forces the summary only for [Attention_blocked]. *)
val attention_to_yojson : attention -> Yojson.Safe.t

(** The blocker a Keeper shows while its execution lane did not deliver the
    last probe or request. [endpoint] and [detail] are what
    {!Keeper_sandbox_remote.Lane_failed} carries. *)
val runtime_blocker_surface_of_lane_failure :
  endpoint:string -> detail:string -> runtime_blocker_surface
