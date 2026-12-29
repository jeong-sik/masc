(** Consistency auditor: proves the stage-1 journal
    ({!Keeper_chat_event_log}) and {!Keeper_chat_store} record the same turns,
    before any read path switches to the journal. Pure comparison core + IO
    shell; the sweep is driven from the server maintenance fiber.

    The comparison encodes the known dual-write skews explicitly rather than
    discovering them: anonymous in-window assistant rows are an exclusion
    class. A surface post joined by its original turn is checked against the
    typed terminal surface-post effect, whose model reply is not a second posted
    body. A crashed turn leaves a truncated journal (no terminal event), which
    is its own verdict, and so are the last results of a turn that a server
    stop ended. *)

type mismatch_kind =
  | Terminal_outcome
      (** The journal ended [Run_finished] but the joined terminal row's
          [stream_lifecycle] ends [Run_error] (or its kind is
          [Transport_failure]), or vice versa. *)
  | Assistant_text
      (** The terminal assistant row's content differs from the journal's
          [Reply_details.reply] (both sides are the post-redaction view), or
          the journal carries a non-empty reply that no store row persists.
          A settled outcome with a matching typed surface-post effect event
          instead requires its assistant post row
          on the exact original turn and surface, without terminal delivery
          provenance; its body is independent of the suppressed model reply.
          A turn that ends without an answer row may still have posted a
          question to Slack; that post is not compared. *)
  | Tool_rows
      (** A [Tool_result_ready] [execution_id] has no joined tool row, or a
          joined tool row has no [Tool_result_ready] and
          {!Results_cut_by_stop} does not explain it. *)
  | Seq_gap
      (** The numbers of a run have a gap, the next run does not go on with the
          number after the last one, or the first one starts neither at 0 nor
          with a [Run_started]: a swallowed hook exception consumed a seq
          without writing a line. A run may start at a higher number right after
          one that the end of a process cut. The journals of a batch can have
          different lengths then, and the run starts after the longest. *)
  | Missing_terminal_row
      (** Terminal events are present in the journal but no store rows join
          the operation at all. *)
[@@deriving show, eq]

type verdict =
  | Match
  | Results_cut_by_stop of string list
      (** The only difference is that the tool rows of these executions have no
          [Tool_result_ready], and a stop or a restart of the server cut the run
          that wrote each of them. The turn accepts a result and then queues its
          event; a stop writes the row of every accepted result and drops the
          events that are still queued. The transcript has every result. The
          key of a row says which run wrote it ({!Keeper_chat_runs.owns_key}).
          A run was cut when the journal starts the next one before it ended,
          and the registry knows it of the last one. *)
  | Mismatch of mismatch_kind list
  | Journal_missing
      (** Fail-open append may never have created the file. *)
  | Journal_unreadable of string
      (** The file is there but could not be opened or read (EACCES, EIO):
          {!Keeper_chat_event_log.read_journal_path_result}'s
          [Journal_unreadable], reported rather than dropped. *)
  | Journal_truncated
      (** No terminal event: the turn crashed or was interrupted. *)
  | Journal_unsupported_version of Keeper_chat_event_log.version_mismatch
      (** An explicit persisted codec epoch this build does not support. *)
  | Journal_corrupt of string
      (** {!Keeper_chat_event_log.read_journal_path_result} found a row that
          does not decode, or the sweep hit an unexpected per-file failure. *)
  | Store_unreadable of string
      (** A read failed or the transcript ends with an incomplete row. *)
  | Store_corrupt of { location : string; fingerprint : string }
      (** A rejected complete row may be the evidence missing from this operation. *)
  | Liveness_unknown of string
      (** Sweep only: the registry could not say whether the operation is
          still running ({!Registry_unanswered}), so the journal was not read
          and stays in the sweep for a later pass. *)
[@@deriving show, eq]

(** Bounded constructor name of a verdict, for metric labels:
    ["match" | "results_cut_by_stop" | "mismatch" | "journal_missing" | "journal_unreadable" |
    "journal_truncated" | "journal_corrupt" | "journal_unsupported_version" | "store_unreadable" | "store_corrupt" |
    "liveness_unknown"]. {!show_verdict} embeds exception strings (paths,
    [Unix_error]s) and must stay out of metric labels — it belongs in the log
    line. *)
val verdict_label : verdict -> string

val needs_retry : verdict -> bool
(** True when the audit could not compare the two sources. *)

(** Whether a journal may still be appended, as the chat operation registry
    answers it for the sweep. The registry is the authority on a turn being
    in flight; a file's age is not. *)
type operation_liveness =
  | Turn_running
      (** The registry holds the operation as queued or running: the turn may
          still append, so the journal is not read this pass. *)
  | Turn_settled
      (** Terminal row, or no registry row (and so no turn) for this id:
          nothing can append, the journal is audited. *)
  | Turn_interrupted
      (** Terminal row that says a stop or a restart of the server ended the
          turn: the journal is audited, and the last run counts as cut
          ({!Results_cut_by_stop}). *)
  | Cancelled_in_queue
      (** Terminal row that says a person cancelled the operation while it
          waited to run or to go on. No run ended it, so the journal has no end
          for the transcript to agree with: the last run in it stored a wait,
          or a restart cut it. The operation is outside the audit. *)
  | Registry_unanswered of string
      (** The registry could not answer (owner fenced, inventory stopping,
          store unavailable): reported as {!Liveness_unknown} and retried on
          a later pass. *)

(** Operations the sweep has already reported, keyed [(keeper, operation_id)].
    Held by the caller across passes so each settled operation is audited
    once per process life. *)
module Audited : Set.S with type elt = string * string

module Retry : Map.S with type key = string * string
type retry_when = Next_pass | After_edit of string

(** The anonymous exclusion class: assistant rows with neither [turn_ref] nor
    delivery provenance inside the turn's [first_ts..last_ts] journal window.
    Current Dashboard posts retain their turn and are checked by {!compare}'s
    typed terminal-effect contract instead of this anonymous exclusion. *)
val is_surface_post_row :
  first_ts:float -> last_ts:float -> Keeper_chat_store.chat_message -> bool

(** Pure: compare one operation's journaled events against the store rows
    already joined to that operation (delivery-key / [turn_ref] join performed
    by the caller via {!Keeper_chat_store.transcript_of_messages} and the
    operation delivery key). Rows without join keys are dropped from
    consideration when {!is_surface_post_row} accepts them; every other row
    passed in is treated as joined. [interrupted] (default [false]) says that
    a stop or a restart of the server cut the last run. Of the runs before it
    the journal says that itself. *)
val compare :
  ?interrupted:bool ->
  Keeper_chat_event_log.journaled_event list ->
  Keeper_chat_store.chat_message list ->
  verdict

(** IO shell: audit one operation. Reads the journal ([Journal_missing] /
    [Journal_unreadable] / [Journal_corrupt] come from here) via
    {!Keeper_chat_event_log.journal_path} +
    {!Keeper_chat_event_log.read_journal_path_result} — never
    {!Keeper_chat_event_log.open_journal}, whose mkdir would mint junk
    directories for a non-canonical [operation_id] whose sanitized path does
    not exist. Terminal journals use {!Keeper_chat_store.load_for_audit}.
    A missing or empty transcript is distinct from a failed or partial read. *)
val audit_operation :
  base_dir:string -> keeper_name:string -> operation_id:string -> verdict

(** A journal folder path that could not be listed. *)
type unlisted_folder =
  { folder : string
  ; reason : string
  }

type pass =
  { verdicts : (string * string * verdict) list
        (** [(keeper, operation_id, verdict)] *)
  ; unlisted : unlisted_folder list
        (** Folders this pass knows nothing about. The other Keepers were
            still audited. *)
  ; audited : Audited.t
  ; retry : retry_when Retry.t  (** Unresolved operations to carry to the next pass. *)
  }

(** Sweep every journal file under {!Keeper_chat_event_log.events_dir} and
    audit each settled operation once. The answer carries the enlarged
    {!Audited} set.
    One {!Keeper_chat_store.load_for_audit} per keeper per pass, shared across that
    keeper's journal files.

    A file is read only when [liveness] answers {!Turn_settled} or
    {!Turn_interrupted} for it; {!Turn_running} and {!Cancelled_in_queue} leave
    it without a verdict, and {!Registry_unanswered} is reported as
    {!Liveness_unknown}. Verdicts satisfying {!needs_retry} are retained in
    [retry] until resolved or the journal disappears. Pass this set back even
    when an operation has aged beyond the discovery window. [After_edit]
    skips the journal while its transcript fingerprint is unchanged. A final verdict
    adds the operation to [audited] and it is not read again.
    [lookback_sec] bounds new file selection by mtime age. It
    keeps the first pass after a restart (when [audited] is empty) from
    re-reading every journal under retention. Journals whose filename stem is
    not canonical ({!Workspace_utils_backend_setup.sanitize_namespace_segment}
    is not idempotent for e.g. uppercase stems, so the stem cannot round-trip
    through {!Keeper_chat_event_log.journal_path}) are outside the audit and
    skipped, as are journals that vanish between readdir and read.

    The directory walk with its per-file stat, and then the journal and store
    reads, each run as a CPU job of the shared pool
    ({!Domain_pool_ref.submit_cpu_or_inline}). [liveness] is called between
    the two on the caller's domain, once per selected file. Without a pool,
    outside Eio, or inside a pool job, both run in place.

    Never raises except [Eio.Cancel.Cancelled]: a failure of one file becomes
    its [Journal_corrupt] verdict, and a folder that cannot be listed is in
    [unlisted]. A missing events root is empty. A file at the root path
    is reported in [unlisted], while files beside Keeper folders are skipped. *)
val sweep :
  ?retry:retry_when Retry.t ->
  base_dir:string ->
  lookback_sec:float ->
  liveness:(keeper_name:string -> operation_id:string -> operation_liveness) ->
  audited:Audited.t ->
  unit ->
  pass
