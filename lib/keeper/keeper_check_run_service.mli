(** Group check runs in the background, with their record (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    {!start} refuses a definition that cannot run, admits its box, writes the
    run's first row and returns while the run goes on. The run's end, a
    {!cancel} and a failure of the box each write the run's completion. A
    server that stops before the run has its result writes none: the next one
    reads the run back as interrupted, and {!sweep} removes the folder it left
    on its box.

    A completion that cannot be written is logged and not kept. The record
    then says the run is running until the next server reads the file: as
    interrupted, or with its completion when the write failed only after the
    row was in the file. *)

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
  ; harness_sha256 : string
  ; timeout_sec : int
  ; definition_sha256 : string
      (** The digest of the five fields; the definition's name is not one of
          them. *)
  }

val runnable : Keeper_group_check.t -> (runnable, unset) result

type t

val create :
  ?ssh_bin:string ->
  base_path:string ->
  record:Keeper_check_run_record.t ->
  blobs:Tool_blob_store.t ->
  unit ->
  t
(** [blobs] holds the harness bundles a definition names by digest. *)

val record : t -> Keeper_check_run_record.t

type request =
  { keeper : string  (** The calling Keeper. *)
  ; group : string
  ; definition : Keeper_group_check.t
  ; task : string
  ; artifacts : string list  (** The submitted paths. *)
  ; deliverable : string  (** The bytes of [deliverable.tar]. *)
  }

type start_refusal =
  | Definition_unset of unset
  | Harness_missing of string
      (** No harness bundle has this digest in the blob store. *)
  | Harness_unreadable of string
  | Box_refused of Keeper_check_box_run.refusal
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

val sweep : t -> unit
(** For each run read back as interrupted whose folder is still awaiting
    removal, remove that folder from its box and write the result. A box the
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

val boot : base_path:string -> (t, [ `Already_installed ]) result
(** Read the workspace's record, make the server's service and install it
    for {!global}. *)

val global : unit -> t option
(** The service {!boot} installed, if any. *)
