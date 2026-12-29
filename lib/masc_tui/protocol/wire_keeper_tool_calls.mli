(** A Keeper's tool wire codecs: calls, one result, and the use counts. *)

open Masc_tui_core

val keeper_tool_stats_path : keeper:string -> ?window_hours:int -> unit -> string

val keeper_tool_calls_path :
  keeper:string ->
  ?limit:int ->
  ?execution_ids:string list ->
  unit ->
  string

val keeper_tool_result_path :
  keeper:string ->
  execution_id:string ->
  ?offset:int ->
  ?max_bytes:int ->
  ?source_id:string ->
  unit ->
  string

(** {1 Per-Keeper Tool Stats, Tool Calls & Tool Result} *)

type keeper_tool_stat_row = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  deferred_count : int;
  unknown_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type keeper_tool_hourly_bucket = {
  hour : string;
  call_count : int;
  error_count : int;
  deferred_count : int;
  unknown_count : int;
}

type keeper_tool_stats = {
  keeper : string;
  window_hours : int;
  total_entries : int;
  health : string option;
  stale_reason : string option;
  tools : keeper_tool_stat_row list;
  timeline : keeper_tool_hourly_bucket list;
}

type tool_file_target = {
  path : string;  (** Relative to the Keeper's workspace root. *)
  lines : (int * int) option;  (** Touched lines, 1-based inclusive. *)
}

(** How a recorded call ended: its execution disposition when the record has
    one, its wire outcome otherwise. The server decides; the TUI does not
    classify a string. [Unsettled] is a record with no outcome yet and
    [Malformed] one whose outcome the server could not read. *)
type tool_call_outcome =
  | Succeeded
  | Deferred
  | Failed
  | Unsettled
  | Malformed

type tool_failure_class =
  | Dependency_unavailable
  | Policy_rejection
  | Runtime_failure
  | Workflow_rejection
  | Operator_cancelled

type tool_execution_mode =
  | Concurrent
  | Serial

val tool_call_outcome_label : tool_call_outcome -> string
(** [completed], [deferred], [failed], [unsettled] or [malformed]. *)

val tool_failure_class_label : tool_failure_class -> string
val tool_execution_mode_label : tool_execution_mode -> string

type tool_call_entry = {
  ts_unix : float;
  tool : string;
  execution_id : string option;
  tool_use_id : string option;
  turn_kind : string option;
  duration_ms : float option;
  outcome : tool_call_outcome;
  failure_class : tool_failure_class option;
  execution_mode : tool_execution_mode option;
  batch_index : int option;
  batch_size : int option;
  definition_source : string option;
  input : Yojson.Safe.t;
  output : string;
  original_bytes : int option;
  truncated_to : int option;
  file_target : tool_file_target option;
      (** The file a filesystem tool resolved when it ran; [None] for other
          tools. *)
}

type keeper_tool_calls_page = {
  keeper : string;
  count : int;
  health : string option;
  stale_reason : string option;
  entries : tool_call_entry list;
}
(** [health] and [stale_reason] are [None] on a lookup by execution id, which
    answers calls and nothing about the Keeper's source. *)

(** Why a finished call has no original to read. Each reason is final: asking
    again gives the same answer. *)
type tool_result_unavailable =
  | Turn_untraced  (** The call's turn ended without a raw trace. *)
  | Original_not_retained  (** The store no longer holds the original. *)

val tool_result_unavailable_say : tool_result_unavailable -> Say.t

type tool_result_response =
  | Tool_result_pending
  | Tool_result_unavailable of tool_result_unavailable
  | Tool_result_page of {
      keeper : string;
      execution_id : string;
      source_id : string;
      body_sha256 : string;
      recorded_bytes : int;
      is_error : bool;
      offset : int;
      next_offset : int;
      total_bytes : int;
      eof : bool;
      content : string;
      encoding : string;
    }

val decode_keeper_tool_stats : Yojson.Safe.t -> (keeper_tool_stats, string) result
val decode_keeper_tool_calls : Yojson.Safe.t -> (keeper_tool_calls_page, string) result

val decode_keeper_tool_call_lookup :
  keeper:string -> Yojson.Safe.t -> (keeper_tool_calls_page, string) result
(** The calls of the execution ids {!tool_call_lookup_ids} asked for. *)

val tool_call_lookup_ids : string list option -> string list option
(** The ids a lookup reads: trimmed, non-blank, distinct. [None] when none are
    left, which reads the Keeper's recent calls instead. The path and the
    decoder both follow this one answer. *)

val decode_tool_result : Yojson.Safe.t -> (tool_result_response, string) result

val unfold_json_strings : Yojson.Safe.t -> Yojson.Safe.t
(** Recursively unfold JSON-in-string fields ([{...}] or [[...]]) so nested
    tool call payloads render cleanly in {!Masc_tui_ui.Json_tree}. *)
