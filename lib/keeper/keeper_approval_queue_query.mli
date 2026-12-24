(** The reads of the pending entries in [Keeper_approval_queue].

    [pending_entries_in_sequence_order] lists the pending entries of every
    workspace by sequence. [pending_entries_snapshot_unlocked] keeps those of
    one workspace with the revision of its store and the entry read errors,
    and returns the storage error of an unavailable store that has no entry
    read errors. [pending_entries_snapshot_for_workspace] takes the store lock
    for it. [list_pending_entries_with_read_errors_for_workspace] and
    [list_pending_entries_for_workspace] return parts of that snapshot,
    [list_pending_dashboard_json_for_workspace] renders its entries as JSON
    with their masked input, [list_pending_decider_json_for_workspace] adds
    the original, and [pending_count_for_keeper_in_workspace] counts the
    entries of one keeper.
    [get_pending_entry_for_workspace] returns one pending entry of a
    workspace, or [None] when the id is unknown or belongs to another
    workspace. [observe_waiting_request] returns the entry that a waiting
    request names, with its decision once the entry is resolved.
    [Keeper_approval_queue] includes this module. *)
open Keeper_approval_queue_rules
open Keeper_approval_queue_result

type pending_entries_snapshot =
  { revision : int
  ; entries : pending_approval list
  ; read_errors : storage_error list
  }

val pending_entries_snapshot_for_workspace :
  base_path:string -> (pending_entries_snapshot, storage_error) result

val list_pending_entries_with_read_errors_for_workspace :
  base_path:string ->
  (pending_approval list * storage_error list, storage_error) result

val list_pending_entries_for_workspace :
  base_path:string -> (pending_approval list, storage_error) result

val get_pending_entry_for_workspace :
  base_path:string
  -> id:string
  -> (pending_approval option, storage_error) result

val list_pending_dashboard_json_for_workspace :
  base_path:string -> (Yojson.Safe.t list, storage_error) result
(** The rows hold the input as the server masks it, for any reader of the
    Keeper: a Keeper status, a config page. *)

val list_pending_decider_json_for_workspace :
  decides:(string -> bool) ->
  base_path:string ->
  (Yojson.Safe.t list, storage_error) result
(** The same rows with the original input beside a masked one, for the Keepers
    whose requests the caller may decide. *)

val pending_count_for_keeper_in_workspace :
  base_path:string -> keeper_name:string -> (int, storage_error) result

type waiting_observation =
  { waiting_request : pending_approval; waiting_decision : decision option }

val observe_waiting_request : base_path:string -> id:string ->
  (waiting_observation option, storage_error) result

val observe_exact_request :
  ?approval_id:string ->
  Keeper_approval_request_fingerprint.exact_request ->
  (exact_request_lookup, storage_error) result
(** Observe pending and every resolved state under one store lock. Only an
    installed, healthy store can establish [Exact_absent]. Unreadable pending
    entries or replay evidence remain errors. A known ID is checked against
    the same exact request; missing/mismatched IDs retain the IDs of other
    matches instead of selecting a replacement. Multiple exact rows are
    ambiguous, including when the supplied ID names one of them.
    This read neither submits, decides, consumes a grant nor authorizes replay. *)
