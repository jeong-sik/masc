(** MASC Logging System - Structured logging with levels *)

(** Log levels *)
type level =
  | Debug
  | Info
  | Warn
  | Error

(** Structured event classes carried in log [details]. *)
type event_class = Routine

val event_class_to_string : event_class -> string
(** Convert a structured event class to its stable JSON label. *)

(** Log categories for dashboard filtering. *)
type category =
  | Fsm
  | Lifecycle
  | Directive
  | Heartbeat
  | Tool
  | Routine
  | Boundary
  | Turn
  | Broadcast

(** One choice in a log category filter: a category, or the entries that
    carry none. *)
type category_selector =
  | Category of category
  | Uncategorized

val category_selector_to_string : category_selector -> string
(** The wire name: the category's own name, or ["uncategorized"]. *)

val category_selector_of_string_opt : string -> category_selector option
(** Read a wire name, ignoring case and surrounding spaces. [None] for a name
    that is neither a category nor ["uncategorized"]. *)

(** Closed set of external termination signals recorded in log diagnostics. *)
type external_signal =
  | Sigterm
  | Sigint

val external_signal_to_string : external_signal -> string
(** Canonical wire name: ["SIGTERM"] or ["SIGINT"]. *)

val external_signal_of_string_opt : string -> external_signal option
(** Parse a canonical wire signal name (["SIGTERM"] or ["SIGINT"]) without a
    fallback. Returns [None] for any other input. *)

(** A closed diagnostic classification for entries a dashboard projection
    re-reads by typed meaning instead of by log wording. Always persisted on
    the JSONL wire under ["diagnostic_kind"]:
    - [None] encodes as [null]
    - [Some (External_signal signal)] encodes as
      [{"kind":"external_signal","signal":<wire name>}]
    - [Some Agent_decode_failure] encodes as
      [{"kind":"agent_decode_failure"}] *)
type diagnostic_kind =
  | External_signal of external_signal  (* set by the server signal handler *)
  | Agent_decode_failure                (* an agent record failed to decode (workspace paths) *)

val level_to_string : level -> string
(** Convert level to string representation. *)

val level_to_int : level -> int
(** Convert level to integer for comparison. *)

val level_of_string_opt : string -> level option
(** Parse level from string without a fallback.  Returns [None] for
    unrecognised input. *)

val should_log : level -> bool
(** Check if a message at the given level should be logged. *)

val set_level : level -> unit
(** Set the global log level. *)

val set_level_from_string : string -> unit
(** Set the global log level from a string (e.g., from env var). *)

val level_env_key : string
(** [MASC_LOG_LEVEL], read by {!init_from_env}. *)

val routine_level_env_key : string
(** [MASC_LOG_ROUTINE_LEVEL]: the level routine telemetry logs at, or [off]. *)

val init_from_env : unit -> unit
(** Initialize log level from {!level_env_key}. *)

val timestamp : unit -> string
(** Get current timestamp as formatted string. *)

val format_utc_date_of : float -> string
(** #10392: format the [YYYY-MM-DD] UTC date for a Unix timestamp.
    Used internally for [system_log_<date>.jsonl] filename construction
    so the filename matches the entry [ts] field (also UTC).  Exposed
    for unit tests; production code calls [Ring.date_string] which
    delegates here. *)

(** {1 [key=value] message text}

    Fields whose value is [None] are left out of the rendered line. A field the
    producer did not measure is not written as [-] or [n/a]: its absence is the
    fact. [false] and [0] are values and are rendered. *)
module Kv : sig
  type field = string * string option

  val str : string -> string -> field
  val int : string -> int -> field
  val bool : string -> bool -> field
  val opt : string -> string option -> field
  val opt_map : string -> ('a -> string) -> 'a option -> field

  val render : field list -> string
  (** [key=value] pairs joined by one space, in the given order, with every
      [None] value omitted. An all-absent list renders as the empty string. *)
end

val emit : level -> ?module_name:string -> ?details:Yojson.Safe.t -> ?category:category -> string -> unit
(** Log a preformatted structured message with optional JSON details. *)

val info : ?ctx:string -> ?category:category -> ('a, unit, string, unit) format4 -> 'a
val warn : ?ctx:string -> ?category:category -> ('a, unit, string, unit) format4 -> 'a

(** Mirror source kinds carried on every [Ring.entry]. *)
type source =
  | Structured
  | Legacy_stderr
  | Legacy_traceln
  | Client_tool_host

val source_to_string : source -> string
(** Canonical lowercase wire label for a {!source}.  [Ring.entry_of_json]
    reads it back.  The dashboard log tab shows it as it arrives
    ([parseLogEntriesFromPayload] in
    [dashboard/src/workspaces/infra/logs-tab.ts]). *)

val legacy_stderr : level:level -> ?module_name:string -> string -> unit
(** Mirror a stderr line into the dashboard log ring.  [~level] is
    required. *)

val legacy_traceln : level:level -> ?module_name:string -> string -> unit
(** Mirror an [Eio.traceln]-style line into the dashboard log ring.
    [~level] required (see [legacy_stderr]). *)

(** In-memory ring buffer exposed for dashboard log viewer routes. *)
module Ring : sig
  (** Typed entry.  Wire format keeps [level] and [source] as
      their canonical strings (see {!level_to_string} / {!source_to_string});
      the dashboard log tab reads that wire format
      ([parseLogEntriesFromPayload] in
      [dashboard/src/workspaces/infra/logs-tab.ts]). *)
  type entry = {
    seq : int;
    ts : string;
    level : level;
    source : source;
    module_name : string;
    keeper_name : string option;
    turn_id : int option;
    message : string;
    details : Yojson.Safe.t;
    category : category option;
    diagnostic_kind : diagnostic_kind option;
    diagnostic_recorded : bool;
    (** [true] for live entries pushed by [Ring.push] and for restored JSONL
        rows that carried an explicit ["diagnostic_kind"] key ([null] or
        typed object); [false] for retained pre-upgrade JSONL rows written
        before ["diagnostic_kind"] existed on the wire. *)
  }

  exception Entry_decode_error of string
  (** Raised by {!entry_of_json} on missing or ill-typed fields.  The
      file-fold boundary ([load_from_file]) catches this on historical
      JSONL files that were written before the typed encoder.  Every
      other call site lets it propagate. *)

  val capacity : int
  (** Maximum number of entries retained in the in-memory dashboard ring. *)

  type bounds = {
    start_seq : int;
    total : int;
    dropped_before : bool;
  }
  (** Live-window bounds: sequences in [[start_seq, total)] are
      answerable from the ring; anything below [start_seq] has been
      evicted ([dropped_before]) and lives only in the daily JSONL
      sink. Rides on the dashboard logs response so "no results"
      cannot be mistaken for "it never happened" when the cause
      merely predates the window. *)

  val bounds : unit -> bounds

  type entry_change = { entry : entry; overwritten : entry option }

  val subscribe_published : (entry_change -> unit) -> (unit -> unit)
  (** Observe a completed in-memory ring slot publication, including the
      prior retained slot it overwrote. This is the ring's source boundary,
      not a durable file-sink receipt. Synchronous callbacks must not yield
      or do I/O. Listener failure cannot replace the original log operation. *)

  val failed_publication_notifications : unit -> int

  val await_newer_than : int -> unit
  (** [await_newer_than seq] returns once the ring holds an entry of a sequence
      above [seq], at once if it already has. It suspends the calling Eio
      fiber; an entry pushed from any domain or systhread wakes it. *)

  val recent :
    ?limit:int ->
    ?min_level:int ->
    ?module_filter:string ->
    ?since_seq:int ->
    ?before_seq:int ->
    ?order:[< `Newest_first | `Oldest_first > `Newest_first ] ->
    ?categories:category_selector list ->
    ?exclude_categories:category_selector list ->
    unit ->
    entry list
  (** Read a slice of the in-memory ring, newest-first by default.
      [since_seq] returns only entries strictly newer than the cursor (forward
      delta polling); [before_seq] returns only entries strictly older than the
      cursor (backward "load older" paging). Both are inclusive-exclusive on the
      cursor and compose into a bounded window when supplied together.
      [categories] keeps the entries any selector matches and
      [exclude_categories] drops them; [limit] counts the kept entries, so a
      rare category fills the slice from the whole ring. *)

  val unrecorded_diagnostic_count : unit -> int
  (** Count of entries currently retained in the in-memory ring with
      [not entry.diagnostic_recorded] (retained pre-upgrade JSONL rows that
      predate the ["diagnostic_kind"] wire field). *)

  val entry_to_json : entry -> Yojson.Safe.t
  val entry_of_json : Yojson.Safe.t -> entry
  val to_json : entry list -> Yojson.Safe.t

  val log_file_path : string -> string -> string
  (** [log_file_path dir date] is the daily JSONL file the sink writes under
      [dir] for the UTC [date] {!format_utc_date_of} spells. *)
  val summary_json : unit -> Yojson.Safe.t
  (** Cheap operator summary for [/health].  It exposes ring counters,
      latest metadata, and file-sink state without raw log message text or
      [details] payloads. *)

  type sink_io_failure =
    | Unix_failure of { error : Unix.error; call : string; path : string }
    | Sys_failure of string
    | Eio_failure of string
  (** What a file operation of the sink raised: a [Unix] call, a [Stdlib]
      channel, or [Eio.Path] when the restore runs inside an Eio loop. *)

  type file_sink_error =
    | Restore_undecodable of { dir : string; reason : string }
        (** A row of a dated file in [dir] is JSON but not a log entry. *)
    | Restore_io of { dir : string; failure : sink_io_failure }
        (** A dated file in [dir] could not be read. *)
    | Open_io of { dir : string; failure : sink_io_failure }
        (** The entries were restored; today's file could not be opened. *)

  val file_sink_error_to_string : file_sink_error -> string
  (** One sentence naming the directory and the cause, for an operator. *)

  val init_file_sink :
    ?identity_recheck_interval_s:float -> string -> (unit, file_sink_error) result
  (** Initialize file-based log persistence. Loads previous entries from disk
      into the ring buffer, then opens the file for appending new entries.
      [dir] is the directory for dated JSONL log files.

      Opening, rotation, reconfiguration and appends share one sink lock.
      If loading [dir] fails, the previous sink stays disabled. After loading
      succeeds, [dir] remains the intended sink even if opening it fails;
      later entries retry that directory rather than the previous one.
      Both failures are returned as [Error]; neither is raised.

      A failed append or flush closes the channel; later entries still
      attempt to reopen this configured sink. The failed batch is not
      replayed because some of its bytes may already have been written.
      On opening a regular file, a nonempty tail without a newline is sealed
      with a newline before any new record. Existing bytes are preserved:
      malformed JSON rows remain visible on disk and the JSONL reader skips
      them, while complete rows still undergo strict entry decoding. This
      does not recover a failed batch or guarantee crash durability.

      [identity_recheck_interval_s] (default 5.0) throttles the per-emit
      sink-identity stat pair that detects external unlink/rename of the
      live log file. Records emitted inside the window after an external
      unlink are lost with the unlinked inode; the loss window is bounded
      by the interval. Date-roll rotation is checked on every emit and is
      not affected by the throttle. *)

  val cleanup_old_files : ?keep_days:int -> string -> unit
  (** Remove log files older than [keep_days] (default 7). *)

  val file_writer_capacity : int
  (** Lines the file-sink queue holds before a producer waits for room. *)

  val start_writer : unit -> unit
  (** Hand file-sink appends to one OS thread (RFC
      async-log-sink-durable-append-offload). After this, a record is
      serialized on the producer and queued; the thread writes and flushes
      queued lines, so a slow write() stops only that thread. A full queue
      makes the producer wait; no record is dropped. Idempotent. The first
      call registers {!stop_writer} with [at_exit]. A process that never calls
      it writes synchronously. *)

  val stop_writer : unit -> unit
  (** Send producers back to the synchronous path and wait until the thread
      has written every queued line. A process that ends without [at_exit]
      (SIGKILL, [Unix._exit], a crash) loses the lines still queued. *)
end

val client_tool_host_error :
  ?module_name:string -> ?details:Yojson.Safe.t -> string -> unit
(** Mirror a client/tool-host failure into the dashboard log ring with its own source. *)

(** Functor for creating module-specific loggers.
    [M.name] controls the env-var key MASC_LOG_{NAME}_LEVEL
    and the context prefix in log output. *)
module type LOGGER = sig
  val emit : level -> ?details:Yojson.Safe.t -> ?keeper_name:string -> ?turn_id:int -> ?category:category -> ?diagnostic_kind:diagnostic_kind -> string -> unit
  val emit_lazy :
    level -> ?keeper_name:string -> ?turn_id:int -> ?category:category ->
    (unit -> string * Yojson.Safe.t) -> unit
  (** Build both message and structured details only when the existing module
      threshold permits this level. Admission is checked once; an admitted
      event uses the same console, redaction, ring and optional file sinks as
      [emit]. The builder must only format already captured observations. *)
  val routine_lazy :
    ?details:Yojson.Safe.t ->
    ?keeper_name:string ->
    ?turn_id:int ->
    ?category:category ->
    (unit -> string) -> unit
  (** Build the message only when the existing routine level and module threshold
      permit emission. Uses the same redaction, console and ring sinks as [routine]. *)
  val routine :
    ?details:Yojson.Safe.t ->
    ?keeper_name:string ->
    ?turn_id:int ->
    ?category:category ->
    ('a, unit, string, unit) format4 ->
    'a
  val debug : ?keeper_name:string -> ?turn_id:int -> ?category:category -> ?diagnostic_kind:diagnostic_kind -> ('a, unit, string, unit) format4 -> 'a
  val info : ?keeper_name:string -> ?turn_id:int -> ?category:category -> ?diagnostic_kind:diagnostic_kind -> ('a, unit, string, unit) format4 -> 'a
  val warn : ?keeper_name:string -> ?turn_id:int -> ?category:category -> ?diagnostic_kind:diagnostic_kind -> ('a, unit, string, unit) format4 -> 'a
  val error : ?keeper_name:string -> ?turn_id:int -> ?category:category -> ?diagnostic_kind:diagnostic_kind -> ('a, unit, string, unit) format4 -> 'a
end

module Make (_ : sig val name : string end) : LOGGER

(** {1 Pre-defined module loggers} *)

module Workspace : LOGGER
module Mcp : LOGGER
module Auth : LOGGER
module Backend : LOGGER
module Session : LOGGER
module Sub : LOGGER
module Pulse : LOGGER
module BoardLog : LOGGER
module MsxLog : LOGGER
module DosLog : LOGGER
module Metrics : LOGGER
module Dashboard : LOGGER
module Telemetry : LOGGER
module Gate : LOGGER
module Transport : LOGGER
module Keeper : LOGGER
module Runtime : LOGGER
(** runtime-domain namespace for catalog,
    routing, and partial-parse events. Separated from {!Keeper} so
    alerting/dashboard filters can target runtime subsystem without
    keeper-domain false positives. *)
module Mention : LOGGER
module Misc : LOGGER
module Identity : LOGGER
module Pages : LOGGER
module Config : LOGGER
module Task : LOGGER
module Http : LOGGER
module Server : LOGGER
module TaskState : LOGGER
module KeeperExec : LOGGER
module Harness : LOGGER
module Candle : LOGGER
module LaneAddon : LOGGER
(** Lane Add-on workers and their lifecycle. A worker's own stderr lines
    carry [installation_id] and [instance_id] in their details. *)

(** {2 Logging-consistency migration modules}

    Added by [refactor/logging-consistency-harness]. The first group replaces
    former [Log.info ~ctx:"<name>"] call sites; each [name] preserves the exact
    component string operators see ([ts] [LEVEL] [<name>]). The second group
    replaces former raw-stderr / [Logs.*] sites that carried no context and are
    named after their domain. See [docs/LOGGING.md]. *)
module Otel : LOGGER
module Runtime_verify : LOGGER
module Mcp_transport : LOGGER
module Startup : LOGGER
module Model_inference_metrics : LOGGER
module Runtime_agent : LOGGER
module Agent_core_event : LOGGER
module H2_gateway : LOGGER
module Voice : LOGGER
module Exec_tap : LOGGER
module Tool_validation : LOGGER
module Discord : LOGGER
module Slack : LOGGER
module Ide : LOGGER
