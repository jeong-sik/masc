(** Group check runs in the background, with their record (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    {!start} refuses a definition that cannot run, admits its box, writes the
    run's first row and returns while the run goes on. The run's end, a
    {!cancel} and a failure of the box each write the run's completion. A
    server that stops before the run has its result writes none: the next one
    reads the run back as interrupted, and {!sweep} removes the folder it left
    on its box.

    One run of a chain ({!Keeper_check_chain}) goes at a time. A failed run's
    steps are compared with the chain's earlier failures when it ends, and a
    failure that did not shrink is recorded as stopped.

    Once a run's completion is written, the Keeper that called it is woken
    ({!Keeper_check_run_wake}) and the record says it was told. An end that
    rings a jack ({!Keeper_check_run_record.ending}) is then handed to the
    patches, and the record says it was routed. A completion
    that cannot be written stays in this server, and {!settle_owed} writes it
    again; until then the record says the run is running, the Keeper is not
    woken and no jack rings. A server that stops first loses it, and the next
    one reads the run back as interrupted, or with its completion when the
    write failed only after the row was in the file. *)

(** A definition field the run needs but the group file leaves out, as a
    template ships it. *)
type unset =
  | Runner_unset
  | Harness_unset
  | Timeout_unset

val unset_to_string : unset -> string

type runnable = private
  { definition : Keeper_group_check.t
  ; runner : string
  ; harness_sha256 : Agent_core_sha256.t
  ; timeout_sec : int
  ; definition_sha256 : Agent_core_sha256.t
      (** The digest of the five fields; the definition's name is not one of
          them. *)
  }

val runnable : Keeper_group_check.t -> (runnable, unset) result

type t

type publish_end =
  happened_at:float -> Patchbay_producer.check_finish -> (unit, string) result
(** Routes the event of a run's end through the patches. An end it answers
    [Error] for stays owed and is handed over again: by the next
    {!settle_owed}, or by a later server, which reads from the record what is
    owed. *)

val create :
  ?ssh_bin:string ->
  base_path:string ->
  record:Keeper_check_run_record.t ->
  on_change:(unit -> unit) ->
  publish_end:publish_end ->
  unit ->
  t
(** A definition's harness bundle is read by its digest from
    {!Keeper_check_harness_store}, in the config root of [base_path].

    [on_change] is called after a run's first row is written, after the
    first stop request for a running run, after a completion is written, and
    the first time writing a completion fails: each time {!group_runs} or
    {!stop_requested} may answer otherwise. It is called outside the
    service's lock and must not raise. *)

val record : t -> Keeper_check_run_record.t

type request =
  { keeper : string  (** The calling Keeper. *)
  ; group : Patchbay_first_class.slug
  ; definition : Keeper_group_check.t
  ; task : string
      (** The id of a Task that exists: the event of the run's end points at
          it. *)
  ; artifacts : string list  (** The submitted paths. *)
  ; deliverable : string  (** The bytes of [deliverable.tar]. *)
  ; channel : Keeper_continuation_channel.t
      (** Where the calling turn is; the wake at the run's end goes back
          there. *)
  }

type start_refusal =
  | Definition_unset of unset
  | Harness_missing of Agent_core_sha256.t
      (** No harness bundle has this digest in {!Keeper_check_harness_store}. *)
  | Harness_unreadable of string
  | Box_refused of Keeper_check_box_run.refusal
  | Check_running of
      { run_id : string
      ; keeper : string  (** The Keeper that started it. *)
      }
      (** A run of the same chain has no end in the record: it still runs, also
          after a {!cancel} that has not reached its box, or its completion
          could not be written. *)
  | Record_unwritten of string

val start_refusal_to_string : start_refusal -> string

val start :
  t -> sw:Eio.Switch.t -> request -> (Keeper_check_box_run.run_id, start_refusal) result
(** Start a run on [sw], which must outlive the calling turn, belong to the
    calling domain and not be finished. A refusal sends nothing to the box and
    writes nothing, except that a row whose write failed late may be in the
    file ({!Keeper_check_run_record.register}). *)

type cancel_request =
  | Keeper_cancel of string  (** The named Keeper asks; it must be the caller. *)
  | Operator_cancel

type cancel_result =
  | Stop_requested
      (** The run is told to stop; its completion says [Cancelled] unless its
          own result came first. *)
  | Already_ended
      (** The run has ended, also when its completion could not be written. *)
  | Not_callers_run  (** The asking Keeper did not call this run. *)
  | Unknown_run

val cancel : t -> run_id:string -> cancel_request -> cancel_result

val stop_requested : t -> run_id:string -> Keeper_check_run_record.canceller option
(** Who asked a run this server is running to stop, before the run's
    completion is written. [None] when no one has, and for a run this server
    is not running. *)

val group_runs :
  t ->
  group:Patchbay_first_class.slug ->
  checks:Patchbay_first_class.slug list ->
  Keeper_check_run_record.run list
(** What an operator reads about a group's checks: every running run of the
    group, and for each name in [checks] the run that started last among the
    group's ended runs of that check. Newest first, in the order the runs were
    started: a clock set back does not change it.

    A run is read as this server knows it. A run whose completion this server
    holds but could not write reads as ended with that completion, though the
    record still holds it as running. A running run is listed whatever its
    check is called now: it runs until it ends or is stopped. *)

val sweep : t -> unit
(** For each run read back as interrupted whose folder is still awaiting
    removal, remove that folder from its box, write the result and wake the
    Keeper that called the run. A box the
    server can no longer admit, or a runner that now names another account or
    root, leaves the folder, and the record says why. So does a box that does
    not answer: the sweep asks each box once. Each removal is bounded
    by the run's [timeout_sec] and the box's dispatch overhead. A cancelled
    sweep leaves the runs it did not settle for the next server.
    Calls that overlap an active sweep return immediately.

    A sweep removes no folders and writes no rows when startup could not
    verify the end of the record or a row did not read
    ({!Keeper_check_run_record.replay_reached_end},
    {!Keeper_check_run_record.unreadable_rows}). *)

val settle_owed : t -> unit
(** Write each completion this server could not write, then wake the Keeper of
    each ended run whose wake has not reached its queue, then route the event
    of each end that has not been routed. A run awaiting its sweep is left to
    {!sweep}. What fails again stays owed for the next call. Calls that overlap
    an active one return immediately. *)

val boot :
  base_path:string ->
  on_change:(unit -> unit) ->
  publish_end:publish_end ->
  (t, [ `Already_installed ]) result
(** Read the workspace's record, make the server's service and install it
    for {!global}. [on_change] and [publish_end] are {!create}'s. *)

val global : unit -> t option
(** The service {!boot} installed, if any. *)

val not_installed : string
(** What a reader says when {!global} has no service. *)
