(** Loading the canonical checkpoint as an exact snapshot: the checkpoint
    paired with the reference that names its content.

    [exact_checkpoint_snapshot] holds a checkpoint and the
    [Keeper_checkpoint_ref.t] whose digest is the content digest of the head
    the checkpoint was read from. [load_agent_core_exact_snapshot] reads it
    under the session lock, and [with_agent_core_exact_snapshot] runs a
    function on it before the lock is released.
    [load_agent_core_exact_snapshot_with_boundary] also counts the closed and
    open messages of the head. [load_agent_core_content_digest] verifies
    a changed head before returning its digest. [exact_snapshot_of_value] and
    [exact_snapshot_of_head_bytes] build a snapshot from a checkpoint value or
    from head bytes already read. [Keeper_checkpoint_store] includes this
    module. *)

open Keeper_checkpoint_store_ref_errors

type exact_checkpoint_snapshot =
  { checkpoint : Agent_core.Checkpoint.t
  ; reference : Keeper_checkpoint_ref.t
  ; proof : Agent_core.Checkpoint_objects.proof option
      (** The proof [reference] rests on: the canonical read's, or the one a
          value was digested from. [checkpoint] begins with every message it
          holds, and a plan of [checkpoint] onto the head it names has
          [reference]'s content, so what is planned from it encodes only the
          messages after them. [None] when the content was digested in full
          or read from other head bytes. The store's table of kept proofs is
          left as it was. *)
  }

val exact_snapshot_checkpoint :
  exact_checkpoint_snapshot -> Agent_core.Checkpoint.t

val exact_snapshot_reference :
  exact_checkpoint_snapshot -> Keeper_checkpoint_ref.t

val exact_snapshot_messages :
  exact_checkpoint_snapshot -> Agent_core_base.Types.message list

val checkpoint_ref_of_content :
  Agent_core_sha256.t ->
  Agent_core.Checkpoint.t ->
  (Keeper_checkpoint_ref.t,
   checkpoint_identity_error)
  result

val exact_snapshot_of_value :
  ?source:exact_checkpoint_snapshot ->
  expected_session_id:Keeper_id.Trace_id.t ->
  Agent_core.Checkpoint.t ->
  (exact_checkpoint_snapshot,
   checkpoint_ref_load_error)
  result

(** A turn's tail and the reference of the whole stored history it
    continues: the stored head's messages before the tail's base, then the
    tail's checkpoint's. [tail_proof] is to it what [proof] is to an
    {!exact_checkpoint_snapshot}: the tail's own read proof, [None] when the
    stored bytes are not this build's encoding. *)
type exact_tail_snapshot = private
  { tail : Keeper_checkpoint_store_load.tail
  ; tail_reference : Keeper_checkpoint_ref.t
  ; tail_proof : Agent_core.Checkpoint_objects.proof option
  }

val exact_tail_snapshot_tail : exact_tail_snapshot -> Keeper_checkpoint_store_load.tail

val exact_tail_snapshot_reference : exact_tail_snapshot -> Keeper_checkpoint_ref.t

type tail_reference_error =
  | Tail_not_proven
      (** The checkpoint does not begin with the messages the tail's read
          proved, so it is not a tail of that history. *)
  | Tail_reference_failed of checkpoint_ref_load_error

val tail_reference_error_to_string : tail_reference_error -> string

(** The tail's snapshot, its reference digested from the tail's own read
    proof ({!Agent_core.Checkpoint_objects.content_digest_onto}) and never
    from the proofs the store keeps. Nothing is read. *)
val exact_snapshot_of_tail :
  expected_session_id:Keeper_id.Trace_id.t ->
  Keeper_checkpoint_store_load.tail ->
  (exact_tail_snapshot, tail_reference_error) result

val exact_snapshot_of_head_bytes :
  session_dir:string ->
  expected_session_id:Keeper_id.Trace_id.t ->
  string ->
  (exact_checkpoint_snapshot,
   checkpoint_ref_load_error)
  result

(** The tail of the history the head bytes name, read from the latest
    closed-turn boundary at or before [from], and the reference of that whole
    history. *)
val tail_of_head_bytes :
  session_dir:string ->
  expected_session_id:Keeper_id.Trace_id.t ->
  from:int ->
  string ->
  (Keeper_checkpoint_store_load.tail * Keeper_checkpoint_ref.t, checkpoint_ref_load_error) result

val with_agent_core_exact_snapshot :
  session_dir:string ->
  session_id:string ->
  (exact_checkpoint_snapshot -> 'a) ->
  ('a, checkpoint_ref_load_error)
  result

val load_agent_core_exact_snapshot :
  session_dir:string ->
  session_id:string ->
  (exact_checkpoint_snapshot,
   checkpoint_ref_load_error)
  result

(** {!load_agent_core_exact_snapshot} for the end of the canonical: the
    messages from the latest closed-turn boundary at or before [from] on. The
    reference is the whole history's, since the head names the chain over
    every message. The messages before the boundary are not read, so nothing
    is said about whether they are stored. *)
val load_agent_core_exact_tail_snapshot :
  session_dir:string ->
  session_id:string ->
  from:int ->
  (exact_tail_snapshot, checkpoint_ref_load_error) result

(** The snapshot as one of a whole history: [Some] when its base is message
    0, so no message is missing from it. *)
val whole_of_exact_tail_snapshot : exact_tail_snapshot -> exact_checkpoint_snapshot option

type canonical_history_boundary =
  { closed_messages : int
  ; open_messages : int
  }

(** Read the canonical content digest under the session lock. Pass the
    [head_digest] from [Saved] as [saved_head_digest]. An unchanged head
    skips object reads, so damage to the objects alone goes unseen. If the
    head bytes changed, verify the referenced history before returning its
    content digest. Both paths check the session identity. *)
val load_agent_core_content_digest :
  session_dir:string ->
  session_id:string ->
  saved_head_digest:Agent_core.Checkpoint_objects.digest ->
  (Agent_core_sha256.t, checkpoint_ref_load_error) result

val load_agent_core_exact_snapshot_with_boundary :
  session_dir:string ->
  session_id:string ->
  (exact_checkpoint_snapshot * canonical_history_boundary,
   checkpoint_ref_load_error)
  result

(** [find_last_agent_core_message ~session_dir ~session_id find] is the first
    [Some] that [find] gives for the canonical's messages, or [None] when it
    gives none for any of them. [find] is asked each message once, from the
    last to the first ({!Agent_core.Checkpoint_objects.find_last}). It reads
    the head under the session lock and then only the objects on the way to
    the message that answered: an open message by itself, a turn's bundle
    whole, and the segments that list the turns before the head's. Each is
    checked against its digest, and nothing is said about the messages before
    the one that answered. A canonical that cannot be read whole can
    therefore answer here. A missing file is [Ref_not_found]; a head of
    another session is [Ref_session_mismatch].

    [find] runs where the objects are read and decoded, which is a pool domain
    when the caller is an Eio fiber and the pool exists. It must not perform
    Eio effects. *)
val find_last_agent_core_message :
  session_dir:string ->
  session_id:string ->
  (Agent_core.Types.message -> 'a option) ->
  ('a option, checkpoint_ref_load_error) result
