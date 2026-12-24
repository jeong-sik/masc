(** Record an answer together with the Keeper's queue pointer to it. What the
    Keeper did with it is read by {!Keeper_ask_followup}. *)

val answer_pointer : answered_at:float -> Keeper_ask.ask -> Keeper_event_queue.stimulus
(** The queue entry that brings an answered question to its Keeper. The answer
    itself stays in {!Keeper_ask_store}. *)

type answer_failure =
  | Answer_refused of Keeper_ask_store.answer_failure
      (** The ask store refused or could not confirm the answer, as
          {!Keeper_ask_store.answer} reports it. *)
  | Keeper_intake_held of Keeper_shutdown_types.Operation_id.t
      (** This shutdown operation holds the Keeper's intake. Nothing was
          written and the ask stays open. *)
  | Keeper_queue_unavailable of string
      (** The Keeper's queue owner did not resolve or its lock raised. Nothing
          was appended to the ask log. *)

val answer_when :
  authorize:(Keeper_ask.ask -> (unit, Keeper_ask_store.admission_failure) result) ->
  base_path:string -> keeper_name:string -> ask_id:string ->
  submissions:(string * Keeper_ask.response) list ->
  responder:Keeper_ask.responder -> now:float ->
  (Keeper_ask.answer list, answer_failure) result
(** Recheck the current responder and delivery under queue ownership,
    after validating the stored ask and immediately before the durable
    pointer. A failed check admits neither the pointer nor the answer. *)

val answer :
  base_path:string -> keeper_name:string -> ask_id:string ->
  submissions:(string * Keeper_ask.response) list ->
  responder:Keeper_ask.responder -> now:float ->
  (Keeper_ask.answer list, answer_failure) result
(** Record an answer and tell the Keeper. Inside the Keeper's
    intake fence and queue owner lock, the ask is validated, its
    [keeper-ask:<ask_id>] pointer is committed with strict durability, and
    then [Answered] is appended. An answer therefore never exists without its
    pointer. An ask already answered admits no pointer, so a consumed answer
    is not delivered again. After [Ok] the live wake hint is sent; a Keeper
    that is not running reads the pointer when it starts. The pointer and the
    hint follow the wake policy of a person's direct message
    ({!Keeper_stimulus_wake_policy.stimulus_wake_policy_of}). *)
