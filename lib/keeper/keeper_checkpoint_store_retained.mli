(** Retained checkpoints: the heads kept in the session directory for as long
    as a semantic execution names them.

    [retain_exact_snapshot] writes the head of an exact snapshot, and the
    objects it names, under the checkpoint lock; [retain_exact_snapshot_with]
    takes the head writer as an argument. [load_retained_exact_snapshot]
    and [load_retained_snapshot] read a retained head under the session lock;
    the second also returns a head written under an earlier
    [checkpoint_version] as [Retained_superseded]. [release_retained] removes
    a retained head once a journal commit no longer names it.
    [Keeper_checkpoint_store] includes this module. *)

open Keeper_checkpoint_store_installation
open Keeper_checkpoint_store_exact_snapshot

val retained_dirname : string

val load_retained_exact_snapshot :
  session_dir:string ->
  reference:Keeper_checkpoint_ref.t ->
  (exact_checkpoint_snapshot,
   checkpoint_cas_error)
  result

(** {!load_retained_exact_snapshot} for the end of the retained history: the
    messages from the latest closed-turn boundary at or before [from] on. The
    reference is checked as for the whole, since the head names the chain over
    every message. The messages before the boundary are not read, so nothing
    is said about whether they are stored. The turn's kept proof is not
    touched. *)
val load_retained_tail :
  session_dir:string -> reference:Keeper_checkpoint_ref.t -> from:int ->
  (Keeper_checkpoint_store_load.tail, checkpoint_cas_error) result

type 'current retained =
  | Retained_current of 'current
  | Retained_superseded of
      { reference : Keeper_checkpoint_ref.t
      ; expected_version : int
      ; got_version : int
      ; pending_input : Agent_core.Agent_input_request.pending option
      }

type retained_snapshot = exact_checkpoint_snapshot retained

(** A retained head as the head alone names it: its reference, the number of
    messages it holds, the chain over them
    ({!Agent_core.Checkpoint_objects.head_chain}), its pending input and its
    context. *)
type retained_head =
  { retained_reference : Keeper_checkpoint_ref.t
  ; retained_messages : int
  ; retained_chain : Agent_core.Checkpoint_objects.chain
  ; retained_pending_input : Agent_core.Agent_input_request.pending option
  ; retained_context : Agent_core.Context.t
  }

val load_retained_snapshot :
  session_dir:string ->
  reference:Keeper_checkpoint_ref.t ->
  (retained_snapshot,
   checkpoint_cas_error)
  result

(** {!load_retained_snapshot} without reading the objects the head names: the
    reference, message count, chain, pending input and context come from the
    head.
    It does not prove the objects are stored or decode; a reader that needs
    the messages loads the snapshot. *)
val load_retained_head :
  session_dir:string -> reference:Keeper_checkpoint_ref.t ->
  (retained_head retained, checkpoint_cas_error) result

(** {!load_retained_head} for a reader that needs a head of this version: a
    superseded one is an error, as for {!load_retained_exact_snapshot}. *)
val load_retained_exact_head :
  session_dir:string -> reference:Keeper_checkpoint_ref.t ->
  (retained_head, checkpoint_cas_error) result

(** Whether [current], a read of the canonical in [session_dir], begins with
    every message of the head retained in [retained_session_dir]. The stored
    chains answer when they are equal, with no retained message read;
    otherwise the retained messages are loaded and compared as values. *)
val continues_retained :
  session_dir:string ->
  exact_checkpoint_snapshot ->
  retained_session_dir:string ->
  retained_head ->
  (bool, checkpoint_cas_error) result

val retain_exact_snapshot_with :
  write_checkpoint_bytes:(on_durable_commit:(unit -> unit) ->
                          ownership_root:string ->
                          path:string ->
                          bytes:string ->
                          (Keeper_fs.durable_commit_outcome,
                           Keeper_fs.durable_write_error)
                          result) ->
  session_dir:string ->
  exact_checkpoint_snapshot ->
  checkpoint_installation

val retain_exact_snapshot :
  session_dir:string ->
  exact_checkpoint_snapshot ->
  checkpoint_installation

(** {!retain_exact_snapshot} for a tail: the retained head is planned over
    the canonical as the session holds it, which keeps the messages before
    the tail's base, so it names the whole history. [Candidate_not_after_base] when the canonical no
    longer holds the base; [Candidate_content_mismatch] when the plan is not
    the history the tail's reference names. *)
val retain_exact_tail_snapshot :
  session_dir:string ->
  exact_tail_snapshot ->
  checkpoint_installation

type release_failure =
  | Lock_held_elsewhere
  | Release_failed of string

val release_retained :
  session_root:string ->
  Keeper_chat_operation_store.released_checkpoint ->
  (unit, release_failure) result
