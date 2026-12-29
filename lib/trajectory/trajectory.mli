(** A record of each tool call a Keeper makes, one JSONL file for each trace, and
    of the reasoning blocks between them. *)

(** {1 Types} *)

type tool_call_entry = {
  ts : float;
  ts_iso : string;
  turn : int;
  tool_name : string;
  args : Yojson.Safe.t;
  result : string option;
  duration_ms : int;
  error : string option;
  disposition : Tool_measurement.disposition option;
      (** The execution outcome. A trace without this observation is unknown,
          even if its response carried no error. *)
  execution_id : string option;
      (** Minted at the dispatch boundary. The tool_calls row for the same
          execution carries the same value. *)
}

type trajectory_outcome =
  | Completed
  | Failed of string
  | Timeout
  | Gated of string

type summary = {
  keeper_name : string;
  trace_id : string;
  started_at : float;
  ended_at : float;
  total_turns : int;
  total_tool_calls : int;
  outcome : trajectory_outcome;
  task_id : string option;
}
(** The last row of one run. *)

(** {1 Withheld reasoning entries} *)

type withheld_reasoning_kind =
  | Thinking_block
  | Reasoning_details
  | Redacted_thinking

type withheld_thinking_entry = {
  ts : float;
  ts_iso : string;
  turn : int;
  block_index : int;
  reasoning_kind : withheld_reasoning_kind;
  byte_count : int;
  codepoint_count : int option;
}
(** Metadata for one newly observed reasoning block. The type cannot carry
    hidden content or provider replay signatures. Earlier [char_count] rows
    counted bytes. Their code point count remains unknown, as does that
    of malformed UTF-8. Redacted payloads expose no size (0 bytes of
    observed text, no code point count). *)

(** Tagged union for reading tool calls and metadata-only reasoning evidence.
    Content-bearing historical thinking rows are rejected by the decoder. *)
type trajectory_line =
  | Tool_call of tool_call_entry
  | Withheld_thinking of withheld_thinking_entry

(** {1 JSON serialization} *)

val outcome_to_string : trajectory_outcome -> string
val entry_to_json :
  ?runtime_contract:Yojson.Safe.t ->
  ?action_radius:Yojson.Safe.t ->
  tool_call_entry ->
  Yojson.Safe.t

val observed_disposition : tool_call_entry -> Tool_measurement.disposition option
(** An explicit execution outcome has priority. Otherwise an observed error
    reports failure. No other outcome follows from absence of an error. *)

val tool_call_entry_of_json : Yojson.Safe.t -> tool_call_entry option
(** [None] when a member that [entry_to_json] writes is missing or has another
    JSON type. *)

type trajectory_line_decode_result =
  | Parsed_line of trajectory_line
  | Skipped_line
  | Malformed_line

val trajectory_line_of_json : Yojson.Safe.t -> trajectory_line_decode_result
(** Decode one JSON row. Only a summary is intentionally skipped. *)

(** {1 Persistence} *)

val trajectories_dir : string -> string -> string
val trajectory_path : string -> string -> string -> string

val append_entry :
  ?runtime_contract:Yojson.Safe.t ->
  ?action_radius:Yojson.Safe.t ->
  masc_root:string -> keeper_name:string -> trace_id:string ->
  tool_call_entry -> unit

val append_withheld_thinking :
  masc_root:string -> keeper_name:string -> trace_id:string ->
  withheld_thinking_entry -> unit
(** Persist one metadata-only reasoning observation. [content] is always JSON
    null at this writer boundary. *)

val read_recent_lines :
  masc_root:string -> keeper_name:string -> trace_id:string ->
  trajectory_line list
(** The tool calls and reasoning entries among the last rows of a trace, oldest
    first. Rows that do not decode are left out and counted in the log. *)

(** {1 Accumulator}

    Mutable session-scoped state for tracking tool calls in progress. *)

type accumulator_phase =
  | Recording
  | Closing of { summary : summary; receipt : Trajectory_buffer.receipt }
  | Closed of summary

type record_result = Recorded | Recorder_closed

type finalization_result =
  | Finalized of summary
  | Finalization_pending of Trajectory_buffer.outcome

type accumulator = {
  mutable entries : tool_call_entry list;
  mutable turn : int;
  keeper_name : string;
  trace_id : string;
  started_at : float;
  masc_root : string;
  task_id : string option;
  writer : Trajectory_buffer.t;
  mu : Mutex.t;
  mutable phase : accumulator_phase;
  mutable on_flush_error : (exn -> unit) option;
}

val create_accumulator :
  ?on_flush_error:(exn -> unit) -> ?task_id:string ->
  masc_root:string -> keeper_name:string -> trace_id:string ->
  unit -> accumulator

val set_turn : accumulator -> int -> unit
(** Adopt the turn number the runtime already assigns, so tool-call entries
    carry the same turn as the reasoning entries they belong to. Monotonic:
    a lower value is ignored. *)
val record_entry :
  ?runtime_contract:Yojson.Safe.t ->
  ?action_radius:Yojson.Safe.t ->
  ?on_persist_error:(exn -> unit) ->
  accumulator ->
  tool_call_entry ->
  record_result
val finalize : accumulator -> trajectory_outcome -> finalization_result
(** The first call seals the accumulator and appends one summary after its
    accepted tool rows. [Finalized] requires that summary's durable receipt;
    pending finalization stays owned by the background writer. Repeating the
    call never creates another summary or changes the sealed outcome. *)

val flush_pending : accumulator -> Trajectory_buffer.outcome
(** Flush one shared trace writer. Recoverable pending rows leave memory only
    after fsync acknowledgement. Later turns of the same trace share its FIFO;
    an indeterminate append remains blocked and is never blindly retried. *)

val flush_all_pending : unit -> unit
(** [flush_all_pending ()] flushes pending entries for all active
    accumulators. Called by the background flush fiber in
    server_runtime_bootstrap. *)

module For_testing : sig
  val create_accumulator_with_append :
    append:(path:string -> Yojson.Safe.t list -> Trajectory_persistence.outcome) ->
    ?on_flush_error:(exn -> unit) ->
    masc_root:string -> keeper_name:string -> trace_id:string -> unit -> accumulator
  val pending_depth : accumulator -> int
  val finalized : accumulator -> bool
end
