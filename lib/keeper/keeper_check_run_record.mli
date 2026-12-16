(** The record of group check runs (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3
    「기록과 잭」).

    One run is one registration row when it starts and one completion row
    when it ends, appended to a JSONL file under the workspace's [.masc]
    directory ({!Run_registry_core}). Every run is kept: a later layer reads
    a chain's earlier verdicts from here.

    A run still running when the server stopped is read back as
    {!Interrupted} with its folder {!Awaiting_sweep}: the SSH connection that
    ran it did not survive the restart. *)

type registration =
  { keeper : string  (** The Keeper that called the check. *)
  ; group : string
  ; check : string  (** The definition's name in the group. *)
  ; definition_sha256 : string
      (** The digest of the definition's five fields; two names for the same
          five fields share it. *)
  ; runner : string
  ; timeout_sec : int
  ; task : string
  ; artifacts : string list  (** The submitted paths, sorted, each once. *)
  ; deliverable_sha256 : string  (** The content address of [deliverable.tar]. *)
  }

(** Who cut a run short. *)
type canceller =
  | By_keeper
  | By_operator

type outcome =
  | Judged of
      { verdict : Keeper_check_verdict.t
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
  | Interrupted  (** The server stopped while the run was running. *)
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

type completion =
  { ended_at : float
  ; outcome : outcome
  ; cleanup : cleanup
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

type t

val storage_filename : string
(** The file's name in the workspace's [.masc] directory. *)

val replay : string -> t
(** Read the record at this path. An absent file is an empty record; rows
    are appended to it from then on. The caller holds the workspace, as the
    server does with its base-path lease. *)

val replay_status : t -> Run_registry_core.replay_status

val register :
  t ->
  run_id:Keeper_check_box_run.run_id ->
  started_at:float ->
  registration ->
  (unit, string) result
(** Append the row that starts a run. On [Error] nothing is in the record,
    and the run must not start. *)

val complete :
  t -> run_id:string -> (completion option -> completion) -> (unit, string) result
(** Append the run's completion, made from the one it has, [None] while it
    runs. A later completion replaces an earlier one when read back. On
    [Error] the record keeps what it had. *)

val find : t -> run_id:string -> run option
val runs : t -> run list
