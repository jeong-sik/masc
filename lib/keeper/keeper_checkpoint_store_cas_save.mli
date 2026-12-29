(** Installing a checkpoint only if the canonical file still holds the source
    the candidate advances.

    [save_agent_core_if_source] installs a candidate over an expected source
    reference, [save_agent_core_over_snapshot] and
    [save_agent_core_tail_over_snapshot] over the snapshot it goes on from,
    [save_exact_snapshot_if_source] a snapshot under the reference it already
    has, and [save_agent_core_if_absent] installs one only when no canonical
    exists; each returns a [checkpoint_installation]. With
    [keeper_name] an installed candidate's proof is kept for that Keeper's
    turn, which goes on from it.
    [save_agent_core_if_source_with] is the first with the lock and the head
    writer passed in. [plan_snapshot_for_session] and
    [plan_tail_snapshot_for_session] plan a head for a snapshot from its
    proof, following the canonical on disk and writing again the objects the
    session does not hold.
    [with_checkpoint_cas_lock] runs a function under the durable lock beside
    the session directory; a location failure comes back as an installation
    that was not installed, and [installation_of_lock_observation] does the
    same for a lock that was not acquired and adds a failed release to the
    function's result as an auxiliary failure. [write_checkpoint_bytes]
    writes a head durably and atomically. [close_open_turn_if_source]
    installs a head whose open turn was closed from its message objects.
    [Keeper_checkpoint_store] includes this module. *)

open Keeper_checkpoint_store_installation

val installation_of_lock_observation :
  checkpoint_installation
  File_lock_eio.durable_lock_observation ->
  checkpoint_installation

val with_checkpoint_cas_lock :
  session_dir:string ->
  (string ->
   checkpoint_installation) ->
  checkpoint_installation

(** A snapshot's head, planned onto the canonical from the snapshot's proof
    ({!Agent_core.Checkpoint_objects.plan_onto}), so only the messages after
    the proven ones are encoded. Without a proof, or when the canonical is not
    the head it names, every message is; the route names why. *)
val plan_snapshot_for_session :
  session_dir:string ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Keeper_checkpoint_store_exact_snapshot.exact_checkpoint_snapshot ->
  Keeper_checkpoint_store_session.plan_route
  * (Agent_core.Checkpoint_objects.plan, Agent_core_base.Error.t) result

type tail_plan_error =
  | Tail_canonical_unavailable of Keeper_checkpoint_store_ref_errors.checkpoint_ref_load_error
  | Tail_not_after_base of Agent_core.Checkpoint_objects.after_base_error

val cas_error_of_tail_plan_error :
  tail_plan_error -> checkpoint_cas_error

(** {!plan_snapshot_for_session} for a tail: the canonical's messages before
    the base, then the tail's checkpoint. What its proof does not carry is
    planned after its base in the canonical as the session holds it now
    ({!Agent_core.Checkpoint_objects.plan_after_base}), which encodes the
    tail's messages. A session with no canonical gives no plan. *)
val plan_tail_snapshot_for_session :
  session_dir:string ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Keeper_checkpoint_store_exact_snapshot.exact_tail_snapshot ->
  Keeper_checkpoint_store_session.plan_route
  * (Agent_core.Checkpoint_objects.plan, tail_plan_error) result

val save_agent_core_if_source_with :
  ?keeper_name:string ->
  with_checkpoint_cas_lock:(session_dir:string ->
                            (string ->
                             checkpoint_installation) ->
                            checkpoint_installation) ->
  write_checkpoint_bytes:(on_durable_commit:(unit -> unit) ->
                          ownership_root:string ->
                          path:string ->
                          bytes:string ->
                          (Keeper_fs.durable_commit_outcome,
                           Keeper_fs.durable_write_error)
                          result) ->
  on_checkpoint_commit_observer:(Keeper_checkpoint_ref.t -> unit) ->
  session_dir:string ->
  expected_source_ref:Keeper_checkpoint_ref.t ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

val write_checkpoint_bytes :
  on_durable_commit:(unit -> unit) ->
  ownership_root:string ->
  path:string ->
  bytes:string ->
  (Keeper_fs.durable_commit_outcome, Keeper_fs.durable_write_error) result

val save_agent_core_if_source :
  ?keeper_name:string ->
  session_dir:string ->
  expected_source_ref:Keeper_checkpoint_ref.t ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** {!save_agent_core_if_source} over the canonical [source] names, for a
    candidate that goes on from [source]'s checkpoint. The messages it still
    holds from [source]'s proof are not encoded again
    ({!Agent_core.Checkpoint_objects.plan_onto}); one that changes them is
    planned in full. *)
val save_agent_core_over_snapshot :
  ?keeper_name:string ->
  session_dir:string ->
  source:Keeper_checkpoint_store_exact_snapshot.exact_checkpoint_snapshot ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** {!save_agent_core_over_snapshot} for a tail: the candidate holds the
    messages from the tail's base on, and the canonical keeps those before
    it. *)
val save_agent_core_tail_over_snapshot :
  ?keeper_name:string ->
  session_dir:string ->
  source:Keeper_checkpoint_store_exact_snapshot.exact_tail_snapshot ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** {!save_agent_core_if_source} for a snapshot, installed under its own
    reference or not at all: a plan with another content comes back
    [Not_installed] with [Candidate_content_mismatch] before anything is
    written. *)
val save_exact_snapshot_if_source :
  ?keeper_name:string ->
  session_dir:string ->
  expected_source_ref:Keeper_checkpoint_ref.t ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Keeper_checkpoint_store_exact_snapshot.exact_checkpoint_snapshot ->
  checkpoint_installation

val save_agent_core_if_absent :
  ?keeper_name:string ->
  session_dir:string ->
  boundary:Agent_core.Checkpoint_objects.boundary ->
  Agent_core.Checkpoint.t ->
  checkpoint_installation

(** [close_open_turn_if_source ~session_dir ~session_id known closing]
    installs [closing] ({!Agent_core.Checkpoint_objects.close_open_turn} of
    [known]'s head) over the canonical of [session_id] while that file still
    holds [known]'s head content, under the same lock and source check as
    [save_agent_core_if_source]. Closing keeps the turn count and content
    digest, so the installed ref is the source's. The published summary keeps
    [known]'s knowledge of the head's objects, since only the open messages
    were read. A [known] head naming another session comes back
    [Not_installed] with [Source_unavailable (Ref_session_mismatch _)], a
    closing head naming another session with [Candidate_session_mismatch]. *)
val close_open_turn_if_source :
  session_dir:string ->
  session_id:string ->
  Keeper_checkpoint_store_canonical.known_canonical ->
  Agent_core.Checkpoint_objects.closing ->
  checkpoint_installation
