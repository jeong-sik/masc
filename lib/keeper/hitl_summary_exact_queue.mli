(** The durable side of an exact attempt: the identity that names it, the
    queue operations that bind, release and complete it, the bind and release
    the walk runs around each visit, and how a queue error says the approval
    was already resolved. [Hitl_summary_worker]
    includes this module. *)

open Keeper_approval_queue_result
open Keeper_approval_queue_rules_types

type exact_identity =
  { slot_id : string
  ; call_id : string
  ; plan_fingerprint : string
  ; request_body_sha256 : string
  }

type exact_transition =
  id:string
  -> input_hash:string
  -> sequence:int
  -> slot_id:string
  -> call_id:string
  -> plan_fingerprint:string
  -> request_body_sha256:string
  -> (exact_attempt_transition, exact_attempt_error) result

type exact_completion_transition =
  id:string
  -> input_hash:string
  -> sequence:int
  -> slot_id:string
  -> call_id:string
  -> plan_fingerprint:string
  -> request_body_sha256:string
  -> summary:hitl_context_summary
  -> (exact_attempt_transition, exact_attempt_error) result

type exact_quarantine_transition =
  id:string
  -> input_hash:string
  -> sequence:int
  -> slot_id:string
  -> call_id:string
  -> plan_fingerprint:string
  -> request_body_sha256:string
  -> cause:exact_attempt_quarantine_cause
  -> (exact_attempt_transition, exact_attempt_error) result

type exact_queue_ops =
  { bind : exact_transition
  ; release_before_dispatch : exact_transition
  ; complete : exact_completion_transition
  ; quarantine : exact_quarantine_transition
  ; after_bind : unit -> unit
  }

val create_exact_queue_ops :
  bind:exact_transition ->
  release_before_dispatch:exact_transition ->
  complete:exact_completion_transition ->
  quarantine:exact_quarantine_transition ->
  after_bind:(unit -> unit) -> exact_queue_ops

val production_exact_queue_ops : exact_queue_ops

val exact_identity_of_candidate :
  Agent_core.Exact_output.flow_attempt_receipt -> exact_identity

val exact_identity_of_binding :
  exact_attempt_binding -> exact_identity

val exact_identity_of_cli_visit :
  runtime_id:string -> call_id:string -> prompt_sha256:string -> exact_identity
(** The identity of one CLI visit. A one-shot has no request body, so the
    prompt's sha256 fills both exactness fingerprints. *)

(** What the queue holds for the entry while one walk runs. *)
type walk_binding =
  | Nothing_bound  (** No visit of this walk has bound an identity. *)
  | Bound of exact_identity
      (** The identity of the slot being visited, or of the slot whose visit
          ended the walk. *)
  | Released of exact_identity
      (** The last identity bound. Its visit failed and slots remained, so no
          call is in flight. *)

val with_exact_identity :
  pending_approval ->
  exact_identity ->
  (id:string ->
   input_hash:string ->
   sequence:int ->
   slot_id:string ->
   call_id:string ->
   plan_fingerprint:string -> request_body_sha256:string -> 'a) ->
  'a

val bind_exact_attempt :
  exact_queue_ops ->
  pending_approval ->
  exact_identity ->
  (exact_attempt_transition,
   exact_attempt_error)
  result

val release_exact_attempt :
  exact_queue_ops ->
  pending_approval ->
  exact_identity ->
  (exact_attempt_transition,
   exact_attempt_error)
  result

val complete_exact_attempt :
  exact_queue_ops ->
  pending_approval ->
  exact_identity ->
  hitl_context_summary ->
  (exact_attempt_transition,
   exact_attempt_error)
  result

type flow_callback_error =
  | Exact_bind_failed of exact_attempt_error
  | Exact_bind_sync_unconfirmed of string
  | Exact_release_failed of exact_attempt_error
  | Exact_release_sync_unconfirmed of string

val flow_callback_error_to_string : flow_callback_error -> string

val flow_callback_rejection :
  flow_callback_error ->
  exact_attempt_rejection option

val bind_visit :
  queue_ops:exact_queue_ops ->
  pending_approval ->
  exact_identity -> (unit, flow_callback_error) result
(** Bind the identity of the slot about to be called. Only an fsynced bind
    is [Ok]. *)

val release_visit :
  queue_ops:exact_queue_ops ->
  pending_approval ->
  exact_identity -> (unit, flow_callback_error) result
(** Release the identity of a slot whose visit failed. Only an fsynced
    release is [Ok]. *)

val log_exact_error :
  pending_approval ->
  string -> string -> unit

val exact_attempt_source_resolved :
  pending_approval ->
  exact_attempt_error -> bool

val flow_callback_source_resolved :
  pending_approval ->
  flow_callback_error -> bool
(** The approval was resolved while the walk ran: a bind or a release found
    no such approval. That ends the run as a resolved source, not as a
    rejection. *)
