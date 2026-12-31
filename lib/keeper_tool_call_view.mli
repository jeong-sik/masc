(** One Keeper's tool-call log, as a typed value.

    The log stores one JSON row per call. This module reads the keys a client
    needs for one call and refuses a row whose keys it cannot read, so GraphQL
    answers typed fields and no JSON of the log's own shape.

    The row's result is {!Tool_result.recorded_call_outcome}: the record's
    execution disposition when it has one, its wire outcome otherwise. A
    client never classifies a disposition string itself. The three enums below
    carry no payload so GraphQL can list their values; each is converted from
    its source type by a match with no catch-all. *)

type outcome =
  | Succeeded
  | Deferred
  | Failed
  | Unsettled
  | Malformed
[@@deriving enumerate]
(** [Unsettled] is a record with no outcome yet; [Malformed] is a record whose
    outcome fields the strict decoders refuse. *)

type failure_class =
  | Dependency_unavailable
  | Policy_rejection
  | Runtime_failure
  | Workflow_rejection
  | Operator_cancelled
[@@deriving enumerate]

type execution_mode =
  | Concurrent
  | Serial
[@@deriving enumerate]

type line_range = Keeper_file_change_evidence.line_range

type file_target =
  { path : string
  ; lines : line_range option
  }
(** The file a filesystem tool resolved when it ran. *)

type row =
  { ts : float  (** Unix seconds the row was written. *)
  ; tool : string
  ; execution_id : string option
  ; tool_use_id : string option
  ; turn_kind : string option
  ; duration_ms : float option
  ; outcome : outcome
  ; failure_class : failure_class option
  ; execution_mode : execution_mode option
  ; batch_index : int option
  ; batch_size : int option
  ; definition_source : string option
  ; input_json : string
        (** The tool's arguments as JSON text; ["null"] when the row has none.
            Tool arguments have no schema of their own, so this is text. *)
  ; output : string
        (** A string output as is; any other JSON as its text; [""] when absent. *)
  ; result_bytes : int option
  ; truncated_to : int option
  ; file_target : file_target option
  ; record_kind : Keeper_tool_call_row.record_kind
        (** What the row records. Only [Tool_call] is a call; a
            [Lifecycle_event] is a step inside one. A row with no
            [record_kind] is a [Tool_call], as {!Keeper_tool_call_log.log_call}
            writes by default. *)
  ; turn_ref : Ids.Turn_ref.t option
        (** The Keeper turn that made the call: the row's [trace_id] and
            [keeper_turn_id], read by
            {!Keeper_tool_call_log_context.turn_ref_of_ids}, the pair the turn
            log names a turn by. *)
  ; input_fingerprint : string option
        (** The ledger's digest of the call's input. Two calls with the same
            tool and digest sent the same input. *)
  ; task_id : string option  (** The Task the turn held when it made the call. *)
  ; model : string option
  ; stored_output : Tool_output.artifact_ref option
        (** The stored result [output] stands for, when the row holds a
            reference in place of the text. [output] is then the reference as
            JSON text. A result whose own text looks like a reference has
            [None]. *)
  ; has_mcp_view : bool
        (** The tool's own view of this result can be read from its execution. *)
  ; surface_post : Keeper_surface_post_record.t option
        (** What the row says of the message a [keeper_surface_post] sent. *)
  }

val row_of_json : Yojson.Safe.t -> (row, string) result
(** Read one indexed row. An unreadable outcome is [Malformed]. Other
    decoding errors, including invalid file ranges and unknown [failure_class]
    or [execution_mode] values, name the key. Absent and null optional keys
    are [None]. *)

type source_status =
  { latest_ts : float option  (** The newest row's [ts]. *)
  ; latest_age_s : float option
  ; coverage_gaps : Yojson.Safe.t list
        (** The recorded gaps for this Keeper's tool-call source, as the store
            answers them. *)
  ; gap_summary : Yojson.Safe.t
  ; health : string
  ; stale_reason : string
        (** [""] when the source is not stale. *)
  }

val source_status :
  ?period:float * float
  -> masc_root:string
  -> keeper_name:string
  -> now:float
  -> unreadable:string list
  -> row list
  -> source_status
(** How current the tool-call source is for [keeper_name], from the rows just
    read. [unreadable] says why each row left out of them could not be read: with
    any, [health] is ["coverage_gap"] and [stale_reason] names the first. With [period] [(from, until)] the rows are that period's, and only
    coverage gaps logged in [[from, until)] (or with no timestamp) count. *)

type error =
  | Store_unavailable of string
      (** The read index could not be built or read. Not answered as an empty
          list: a Keeper that made no calls is a different fact. *)
  | Row_unreadable of string
      (** A row that cannot be read, in an answer that needs every row. The error
          identifies the row and the field that failed decoding. *)
  | Invalid_request of string

val error_message : error -> string

val rows_of_entries : Yojson.Safe.t list -> (row list, error) result
(** Read the rows an index answered, with each tool's definition file looked
    up. One unreadable row is [Row_unreadable]. *)

val readable_rows : Yojson.Safe.t list -> row list * string list
(** As {!rows_of_entries}, but the rows that can be read stay, and the second
    list says why each other one could not. The caller states it, by
    {!source_status}. *)

type page =
  { keeper : string
  ; count : int  (** The rows the ledger answered, readable or not. *)
  ; status : source_status
  ; rows : row list  (** Those that can be read, oldest first. *)
  }

val read_page :
  config:Workspace.config -> keeper_name:string -> limit:int -> (page, error) result
(** The [limit] most recent rows of one Keeper. [limit] is not clamped here. A
    row that cannot be read does not cost the others theirs: [status] says it. *)

type window =
  { entries : row list  (** Oldest first, every record kind. *)
  ; truncated : bool  (** The window held more than [limit] rows; the oldest were left out. *)
  ; ledger_from : float option
        (** The oldest row the ledger still holds for any Keeper. *)
  }

val entries_between :
  config:Workspace.config
  -> keeper_name:string
  -> from:float
  -> until:float
  -> limit:int
  -> (Keeper_tool_call_index.window, error) result
(** One Keeper's rows with [ts] in [[from, until)], not yet decoded. A window
    that ends before it starts is [Invalid_request]. *)

val read_between :
  config:Workspace.config
  -> keeper_name:string
  -> from:float
  -> until:float
  -> limit:int
  -> (window, error) result
(** {!entries_between} for a reader that counts: an unreadable row fails the
    read with [Row_unreadable]. *)

val fold_spans :
  start:(ledger_from:float option -> Keeper_tool_call_index.span list * 'a)
  -> wants:(keeper_name:string -> tool:string -> bool)
  -> f:('a -> keeper_name:string -> (row, error) result -> 'a)
  -> ('a, error) result
(** Fold the rows of several Keepers' windows in one read of the ledger, every
    record kind, by {!Keeper_tool_call_index.fold_spans}: the fold may run again
    from [start], so [start] and [f] only compute. A row of a tool [wants] refuses does not
    reach [f]. Of the others, one that does not decode reaches [f] as
    [Row_unreadable], so one Keeper's bad row does not cost the others theirs.
    [definition_source] is [None]: only the reads that answer rows look the
    file up. *)

val default_limit : int
(** The rows [read_page] is asked for when the caller names no limit. *)

val max_limit : int
(** The most rows one page takes; a caller clamps its [limit] to it. *)

val max_execution_ids : int
(** The most identities one lookup takes. *)

val read_by_execution_ids :
  config:Workspace.config
  -> keeper_name:string
  -> execution_ids:string list
  -> (row list, error) result
(** The rows whose execution identity is in [execution_ids], across the whole
    ledger. An identity with no row gives no row. More than {!max_execution_ids}
    identities, a blank one, or a repeated one is an [Error]. *)
