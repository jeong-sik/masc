(** Keeper-layer name for {!Runtime_attempt_dispatch}.

    The sum itself lives in [masc_types] so the task-side reviewer hook
    ([Anti_rationalization.run_llm_reviewer_fn]) can name it without a
    dependency on the keeper library. The manifest equation below makes
    [Keeper_attempt_dispatch.Dispatched] and
    [Runtime_attempt_dispatch.Dispatched] the same constructor, so keeper
    callers and the task-side hook exchange values without conversion. *)

type t = Runtime_attempt_dispatch.t =
  | Dispatched
      (** The provider or client was invoked. This alone cannot establish
          completion, acceptance or even a generation request. *)
  | Rejected_before_dispatch
      (** The walk refused the candidate without invoking it. The attempt
          error names the refusal; no provider saw the request. *)

(** Log rendering: ["dispatched"] or ["rejected_before_dispatch"]. *)
val to_string : t -> string

(** The contact on this path. The two projections have different readers:
    provider attribution includes preflight calls, while turn replay and
    generation evidence must distinguish them. *)
type contact = Local | Scope_probe | Input_count | Turn_request

val of_turn : t -> contact
val provider : contact -> t
val turn : contact -> t

module Native : sig
  type t
  val create : unit -> t
  val count_dispatch : t -> Llm_provider.Count_tokens_sync.dispatch
  val note_transport : t -> unit
  val contact : t -> contact
  (** One candidate across retries. Entering the generation transport
      takes precedence over all earlier or later count calls. *)
end
