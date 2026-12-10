(** The checkpoints one Keeper's current trace holds: the canonical head and
    the history archive beside it, each summarized from the head and as few
    objects as it takes ({!Keeper_checkpoint_store.summarize_canonical}). The
    dashboard route and the GraphQL field read this one value, so both list the
    same snapshots and refuse the same files. *)

(** Size and modification time of the file behind a snapshot. *)
type file_stat =
  { size_bytes : int
  ; mtime : float
  }

val file_stat_of_path : string -> file_stat option
(** [None] when the file cannot be stat-ed. *)

type source_kind =
  | Agent_core_current
  | Agent_core_history
[@@deriving enumerate]

type summary =
  { snapshot_id : string
  ; source_kind : source_kind
  ; path : string
  ; file_stat : file_stat option
  ; created_at : float
  ; message_count : int
  ; system_prompt_present : bool
  ; latest_preview : string option
  }

(** A history entry whose summary could not be read. *)
type unreadable =
  { snapshot_id : string
  ; path : string
  ; file_stat : file_stat option
  ; error : Keeper_checkpoint_store.checkpoint_load_error
  }

(** The canonical head: its summary, or why there is none. [Not_found] is a
    Keeper that has not saved one yet. *)
type current =
  | Current_available of summary
  | Current_unavailable of Keeper_checkpoint_store.checkpoint_load_error

type t =
  { keeper_name : string  (** The name the Keeper's own record carries. *)
  ; trace_id : Keeper_id.Trace_id.t
  ; session_dir : string
  ; current : current
  ; history : summary list
        (** In the store's listing order, without the entry that is the
            archived copy of the current head. *)
  ; history_errors : unreadable list
  }

type lookup_error =
  | Meta_unreadable of string
  | Keeper_not_found

val read : Workspace.config -> string -> (t, lookup_error) result
(** [read config name] resolves the Keeper's record, then lists its checkpoints.
    A checkpoint that cannot be read is a row of [history_errors] or the
    {!current} case, not an error of the read. *)

val preview_of_message : Agent_core.Types.message -> string option
(** The text a checkpoint row shows for its last message: at most 180 bytes,
    [None] for a system message or text that is not part of the conversation. *)

(** What a load failure means for the row it belongs to. *)
type status =
  | Available
  | Missing
  | Unavailable
[@@deriving enumerate]

val status_of_error : Keeper_checkpoint_store.checkpoint_load_error -> status
val current_status : current -> status
val status_to_string : status -> string

(** The failure classes a checkpoint row can name. A checkpoint a later build
    wrote is a [Kind_parse_error] here: an older binary has no word for it. *)
type error_kind =
  | Kind_not_found
  | Kind_superseded_version
  | Kind_store_error
  | Kind_parse_error
  | Kind_io_error
  | Kind_agent_core_error
  | Kind_objects_invalid
[@@deriving enumerate]

val error_kind : Keeper_checkpoint_store.checkpoint_load_error -> error_kind
val error_kind_to_string : error_kind -> string

val error_detail : Keeper_checkpoint_store.checkpoint_load_error -> string option
(** The text that explains the failure; [None] when the checkpoint is simply
    absent. *)

val newer_version_detail : expected:int -> got:int -> string
val source_kind_to_string : source_kind -> string
