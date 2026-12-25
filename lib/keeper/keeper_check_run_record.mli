(** The record of group check runs (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3
    「기록과 잭」).

    One run is one registration row when it starts and one completion row
    when it ends, appended to a JSONL file under the workspace's [.masc]
    directory ({!Run_registry_core}). Every run is kept: a later layer reads
    a chain's earlier verdicts from here.

    A run with no completion row is read back as {!Interrupted} with its
    folder {!Awaiting_sweep}: the SSH connection that ran it did not survive
    the restart. *)

type registration =
  { keeper : string  (** The Keeper that called the check. *)
  ; group : Patchbay_first_class.slug
  ; check : Patchbay_first_class.slug  (** The definition's name in the group. *)
  ; definition_sha256 : Agent_core_sha256.t
      (** The digest of the definition's five fields; two names for the same
          five fields share it. *)
  ; runner : string
  ; place : Keeper_check_box_run.place
      (** The account and path of the run's folder, as [runner] named them
          when the run started. *)
  ; timeout_sec : int
  ; task : string
  ; artifacts : string list  (** The submitted paths, sorted, each once. *)
  ; deliverable_sha256 : Agent_core_sha256.t
      (** The content address of [deliverable.tar]. *)
  ; channel : Keeper_continuation_channel.t
      (** Where the turn that called the check was; the wake at the run's end
          goes back there. *)
  }

(** Who cut a run short. *)
type canceller =
  | By_keeper
  | By_operator

type outcome =
  | Judged of
      { verdict : Keeper_check_ending.verdict
      ; status : Unix.process_status
      }  (** The command ended and its last line was a verdict. *)
  | Not_judged of
      { reason : string
      ; status : Unix.process_status
      }  (** The command ended without a verdict; [reason] says what was wrong. *)
  | Timed_out  (** The command ran past [timeout_sec] and the box stopped it. *)
  | Box_failed of
      { step : Keeper_check_box_run.step
      ; reason : string
      }
  | Command_unreached of string
  | Cancelled of canceller
  | Interrupted
      (** The record has no completion for the run. The server stopped while
          it ran, its completion could not be written, or {!cut_replay_log}
          dropped a completion that did not read; the record does not know
          which. *)
  | Run_raised of string
      (** masc raised while it ran the check, so the command's result is
          unknown. *)

(** What became of the run's folder on the box. *)
type cleanup =
  | Removed
  | Nothing_made
  | Left of string
  | Awaiting_sweep
      (** The run was interrupted and its folder has not been removed yet. *)

(** Whether the calling Keeper has been told that the run ended. *)
type notice =
  | Owed
  | Queued  (** The wake reached the Keeper's event queue. *)

(** Whether the event of the run's end ({!ending}) was routed through the
    patches. An end that rings no jack has no event, and this says nothing of
    it. *)
type signal =
  | Unrouted
  | Routed

type completion =
  { ended_at : float
      (** For {!Interrupted}, when the next server read the record. *)
  ; outcome : outcome
  ; cleanup : cleanup
  ; notice : notice
  ; signal : signal
  }

type status =
  | Running
  | Ended of completion

type run =
  { run_id : string
  ; started_at : float
  ; registration : registration
  ; status : status
  }

val outcome_to_yojson : outcome -> Yojson.Safe.t
(** The outcome as the record writes it. *)

val cleanup_to_yojson : cleanup -> Yojson.Safe.t
(** What became of the folder, as the record writes it. *)

val ending : registration -> outcome -> Keeper_check_ending.t option
(** The end a patchbay event is made from. The event itself leaves out the
    reason ({!Keeper_check_ending.event}); {!Keeper_check_ending.words} gives
    that to the Keepers it reaches. [None] for an end that rings no jack: the
    box or masc failed, the run was cancelled, or the server stopped. *)

val ending_digest : run_id:string -> registration -> completion -> string
(** The SHA-256 of the run and of how and when it ended, as the event's
    pointers name it. Telling the Keeper, routing the event or removing the
    folder does not change it. *)

type t

val storage_filename : string
(** The file's name in the workspace's [.masc] directory. *)

val replay : string -> t
(** Read the record at this path. An absent file is an empty record; rows
    are appended to it from then on. A row that does not read is left out and
    counted ({!unreadable_rows}), and a file that does not read at all is an
    empty record; both are logged. The caller holds the workspace, as the
    server does with its base-path lease. *)

val replay_reached_end : t -> bool
(** False when startup could not verify the end of the file, including a
    final line without a newline. Such a line is absent from the row count. *)

val unreadable_rows : t -> int
(** How many rows {!replay} could not read. When it is not 0, a run read back
    as {!Interrupted} may have a completion among them. *)

val cut_replay_log : execute:bool -> string -> Run_registry_core.cut_report
(** Drop the rows no decoder reads, with the server stopped
    ({!Run_registry_core.Make.cut_replay_log}). A run whose completion is
    dropped is written as {!Interrupted}, {!Awaiting_sweep}, {!Owed},
    {!Unrouted}. *)

val register :
  t ->
  run_id:Keeper_check_box_run.run_id ->
  started_at:float ->
  registration ->
  (unit, string) result
(** Append the row that starts a run. On [Error] this record does not hold
    the run, and the run must not start. The file may still hold the row when
    the failure came after the write; the next replay then reads a run that
    never started as {!Interrupted}. *)

val complete :
  t -> run_id:string -> (completion option -> completion) -> (unit, string) result
(** Append the run's completion, made from the one it has, [None] while it
    runs. A later completion replaces an earlier one when read back. On
    [Error] this record keeps what it had. The file may still hold the row
    when the failure came after the write, and the next replay reads it. *)

val find : t -> run_id:string -> run option

val runs : t -> run list
(** Newest first, by the clock when each run started. *)

val runs_in_start_order : t -> run list
(** Oldest first, in the order {!register} took them, which a clock set back
    does not change. A run that {!replay} read back as {!Interrupted} may come
    after runs that started later. *)
