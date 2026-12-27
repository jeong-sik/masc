(** The session directory a save writes to, the lock around it, and the
    outcomes and errors of a save.

    [canonical_session_location] resolves the parent of a session directory
    and refuses a leaf that is not a real path segment or is a symbolic link.
    [with_session_lock_typed] runs a function under the durable lock kept
    beside that location, and [with_session_lock] does the same with the error
    as text. [save_agent_core_outcome] says whether a save installed a
    checkpoint ([Saved], with its [save_relation] to the turn count already on
    disk and the [plan_route] it was planned by) or found a later turn there
    and wrote nothing ([Stale_noop]).
    [save_agent_core_error] names why a save failed;
    [save_agent_core_error_to_string] and [checkpoint_load_error_to_string]
    render the errors. [archive_agent_core_history_best_effort] saves a
    history snapshot and turns a failure into a log line and a counter.
    [Keeper_checkpoint_store] includes this module. *)

open Keeper_checkpoint_store_history_files
open Keeper_checkpoint_store_decode

type save_agent_core_relation = [ `Cold | `Forward | `Equal ]

(** Why a Keeper save planned from every message instead of onto the stored
    head. [No_stored_head]: the session has no head this binary reads, as
    for a trace's first save or the replacement of a superseded version.
    [No_proof]: there is a head, but no proof of it is kept for this save. *)
type full_plan_reason =
  | No_stored_head
  | No_proof
  | Onto_refused of Agent_core.Checkpoint_objects.onto_refusal
  | Onto_unencodable
  | Onto_unreadable

(** How a save was planned: onto the stored head from a kept proof, so only
    the messages after the proven ones were encoded, or from every message. *)
type plan_route =
  | Planned_onto_head
  | Planned_in_full of full_plan_reason
  | Planned_after_base of full_plan_reason

(** [no_stored_head], [no_proof], [not_proven], [not_at_base],
    [objects_absent], [rewrites_closed_turns], [unencodable] or
    [unreadable]. *)
val full_plan_reason_label : full_plan_reason -> string

(** [onto_head], or [full:] or [after_base:] followed by
    {!full_plan_reason_label}. *)
val plan_route_label : plan_route -> string

type save_agent_core_outcome =
  | Saved of
      { relation : save_agent_core_relation
      ; turn_count : int
      ; canonical_bytes : int
      ; plan_route : plan_route
      ; checkpoint : Agent_core.Checkpoint.t
      ; content_digest : Agent_core_sha256.t
      ; head_digest : Agent_core.Checkpoint_objects.digest
      ; written : Agent_core.Checkpoint_objects.proof
      }
  | Stale_noop of { incoming_turn_count : int; known_turn_count : int }

(** The [canonical_bytes=], [plan=] and [outcome=] fields of a
    [checkpoint_save] log line, in that order and space-separated. A save
    that wrote nothing names [unknown] bytes and [plan=none]. *)
val save_result_log_fields : (save_agent_core_outcome, 'e) result -> string

val save_relation :
  known:'a option -> incoming:'a -> [> `Cold | `Equal | `Forward ]

type unix_failure =
  { error : Unix.error
  ; operation : string
  ; argument : string
  }

type directory_failure =
  | Directory_unix_failure of unix_failure
  | Directory_other_failure of string
  | Directory_leaf_invalid of
      { session_dir : string
      ; leaf : string
      }

(** Why a tail's save has no place in the store.
    [Tail_without_stored_head]: the store holds no head this binary reads,
    and the tail starts past message 0.
    [Tail_base_refused]: the stored head no longer ends a closed turn at
    the tail's base with its chain, or it cannot keep what comes before the
    base ({!Agent_core.Checkpoint_objects.plan_after_base}). *)
type tail_refusal =
  | Tail_without_stored_head
  | Tail_base_refused of Agent_core.Checkpoint_objects.after_base_refusal

type save_agent_core_error =
  | Invalid_session_id of string
  | Session_directory_unavailable of directory_failure
  | Existing_checkpoint_unreadable of checkpoint_load_error
  | Checkpoint_unencodable of Agent_core.Error.t
      (** The checkpoint codec refused the messages or the fields around them,
          and dropping unencodable json did not give a copy it accepts. *)
  | Objects_write_failed of Keeper_checkpoint_object_store.write_error
  | Canonical_write_failed of Keeper_fs.durable_write_error
  | Transaction_lock_failed of File_lock_eio.durable_lock_error
  | Structurally_invalid of Keeper_transcript_unit.structural_error
      (** The messages do not satisfy the tool-protocol contract a reload has
          to replay. One of the three writers ran this check before calling
          here; the mid-run sink and finalize assembled their checkpoint
          directly and did not, so a broken history was admitted by the two
          hottest paths (#25561). The check belongs at the write boundary
          every writer passes through. *)
  | Tail_not_placed of tail_refusal
      (** A tail's save found no place after its base in the store, so
          writing it would drop the messages before the base. *)

val checkpoint_load_error_to_string :
  checkpoint_load_error -> string

val save_agent_core_error_to_string : save_agent_core_error -> string

val canonical_session_location :
  string -> (string, save_agent_core_error) result

val with_session_lock_typed :
  session_dir:string ->
  (string -> ('a, save_agent_core_error) result) ->
  ('a, save_agent_core_error) result

val with_session_lock :
  session_dir:string -> (string -> 'a) -> ('a, string) result

type purge_history = private
  { snapshot_ids : string list
  ; archive_digest : Agent_core_sha256.t
  }

(** Sorted snapshot names and the digest of those names and their head bytes.
    An unreadable archive cannot be presented as an empty one. *)
val read_purge_history : session_dir:string -> (purge_history, string) result

(** Recheck under the same session lock used by saves. If any head was added,
    removed or replaced, keep the whole archive. *)
val delete_purge_history :
  session_dir:string -> purge_history -> (history_cleared, string) result

val archive_agent_core_history_best_effort :
  payload_writer:Checkpoint_payload_writer.t ->
  session_dir:string ->
  retained:int -> head_bytes:string -> Agent_core.Checkpoint.t -> unit
