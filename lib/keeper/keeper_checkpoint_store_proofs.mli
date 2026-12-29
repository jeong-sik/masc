(** The proof ({!Agent_core.Checkpoint_objects.proof}) of the canonical head
    a Keeper's turn last loaded for its saves or saved, by canonical file.
    The turn's next save is planned onto the stored head from it
    ({!Agent_core.Checkpoint_objects.plan_onto}), so that save encodes only
    the messages after the proven ones.

    A proof holds its messages weakly: a word per message, and no message
    kept alive. A Keeper has at most one proof here: keeping one drops the
    Keeper's others, and unregistering the Keeper drops it.

    A proof is a claim about one head, not about the file. The save checks
    it against the head it reads under the session lock, so a proof another
    writer made stale costs that save a full plan and nothing else.
    [Keeper_checkpoint_store] includes this module. *)

val find_turn_proof : canonical_path:string -> Agent_core.Checkpoint_objects.proof option

(** A read's proof of the canonical at [canonical_path], confirmed as this
    build's encoding when the kept proof already was for the same content
    ({!Agent_core.Checkpoint_objects.with_encoding_of}). Nothing is kept. *)
val with_kept_encoding :
  canonical_path:string ->
  Agent_core.Checkpoint_objects.proof ->
  Agent_core.Checkpoint_objects.proof

(** Every kept proof, the ones whose head holds the most messages first. A value's
    content digest depends on its messages, not on a file, so a value that
    begins with all of any proof's messages can be digested from it
    ({!Agent_core.Checkpoint_objects.content_digest_onto}). *)
val kept_proofs : unit -> Agent_core.Checkpoint_objects.proof list

(** Replace [was], wherever it is kept, with [confirmed]: the same proof
    confirmed to be over this build's encoding
    ({!Agent_core.Checkpoint_objects.confirm_proof}). A file whose proof has
    changed since keeps the newer one. *)
val confirm_kept_proof :
  was:Agent_core.Checkpoint_objects.proof -> Agent_core.Checkpoint_objects.proof -> unit

(** Keep [proof] for [canonical_path], for [keeper_name]'s next save. *)
val keep_turn_proof :
  canonical_path:string -> keeper_name:string -> Agent_core.Checkpoint_objects.proof -> unit

(** Drop the proofs of [keeper_name]'s files under [session_root]. *)
val forget_turn_proofs : session_root:string -> keeper_name:string -> unit
