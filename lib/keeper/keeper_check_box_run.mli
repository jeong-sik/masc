(** One group check run on a checker box (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    The box is the SSH endpoint a check definition names as its [runner]. A
    run makes its own folder under the endpoint's [remote_root], puts
    [harness.tar] and [deliverable.tar] there, runs the definition's [argv]
    in that folder, and removes the folder. No Keeper owns the requests
    ({!Keeper_sandbox_remote.check_box}). *)

type run_id

val run_id_of_string : string -> (run_id, string) result
(** A run's folder name: 1 to 64 characters of [a-z], [0-9] and [-], not
    starting with [-]. The caller mints it, one per run. *)

val run_id_to_string : run_id -> string

val fresh_run_id : unit -> run_id
(** A new run id, a UUIDv7: unique in practice, so no other run's folder
    has its name. *)

(** The box work before the definition's command runs. *)
type step =
  | Prepare  (** making the run's folder *)
  | Upload_harness
  | Upload_deliverable

type 'stop outcome =
  | Exited of
      { status : Unix.process_status
      ; stdout : string
      ; stderr : string
      }  (** The command ran to its own end, with any status. *)
  | Timed_out of
      { stdout : string
      ; stderr : string
      }
      (** The command ran past the definition's [timeout_sec] and the box
          stopped it. *)
  | Box_failed of
      { step : step
      ; reason : string
      }  (** The box work before the command failed; the command did not run. *)
  | Command_unreached of string
      (** The lane never delivered the command's own result. *)
  | Stopped of 'stop
      (** The caller's [stop] came, with this value, before the command's
          result: the box work was cancelled and its remote commands ended. *)
  | Raised of string
      (** masc raised while it ran the check, so the command's result is
          unknown. *)

(** What became of the run's folder. *)
type cleanup =
  | Removed
  | Nothing_made
      (** Preparation did not start or the folder creation failed with a
          normal nonzero exit. A folder already there is left as it is.
          An interrupted preparation may have made its folder, so it still
          requires a cleanup attempt. *)
  | Left of string
      (** The removal failed or did not start in time. The folder holds only
          this run's files, and the next run makes its own. *)

type 'stop report =
  { runner : string
  ; run_root : string  (** The run's folder on the box. *)
  ; outcome : 'stop outcome
  ; cleanup : cleanup
  }

type refusal =
  | Box_refused of Keeper_sandbox_ssh.check_box_refusal
  | Destination_invalid of string
      (** The endpoint's host or user cannot be an ssh destination. *)
  | Timeout_invalid of int  (** [timeout_sec] is not at least 1. *)

val refusal_to_string : refusal -> string

val checks_dir : string
(** The folder under the endpoint's [remote_root] that holds run folders. *)

type box
(** A box {!admit} accepted for one run: the endpoint, the run's folder and
    the run's [timeout_sec]. *)

(** Where a run's folder is: the account, as
    {!Exec_ssh_endpoint.same_account} compares it, and the folder's path
    there. A runner's name can be given another account or root later, so the
    name alone does not say where a run's folder was made. *)
type place =
  { host : string  (** In lower case. *)
  ; user : string
  ; port : int
  ; run_root : string
  }

val admit :
  ?ssh_bin:string ->
  base_path:string ->
  runner:string ->
  run_id:run_id ->
  timeout_sec:int ->
  unit ->
  (box, refusal) result
(** Accept the box [runner] names for the run [run_id], after
    {!Keeper_sandbox_ssh.resolve_check_box} admits it. Nothing is sent to
    the box. *)

val place : box -> place
(** The account and the path of the run's folder. *)

val run_on :
  ?stop:'stop Eio.Promise.t ->
  box ->
  argv:string list ->
  harness:string ->
  deliverable:string ->
  'stop report
(** Run one check on an admitted box. [harness] and [deliverable] are the
    bytes of the two tar files. The payload of each request to the box
    (making the folder, each upload, the command) is bounded by
    [timeout_sec]; only the command's own overrun is {!Timed_out}. A request
    waits for one of the endpoint's session slots for as long as it takes,
    and a cancellation or a [stop] ends that wait.

    Resolving [stop] ends the box work and makes the outcome {!Stopped} with
    the value it was resolved with, unless the work's own result came first.
    Only a cancellation raises; anything else masc raises becomes {!Raised}.
    The folder is removed after the command, a failed box step or a stop, and
    also when the calling fiber is cancelled: the removal then runs protected from the cancellation, and
    the cancellation is raised after it. The removal is bounded by
    [timeout_sec] and the box's dispatch overhead in all, including its wait
    for a slot. The [run_id] must be one no other run uses: a folder already
    there stops the run and is not removed. *)

val remove_folder : box -> cleanup
(** Remove the run's folder, as {!run_on} does after its command, within the
    same bound. A folder that is not there is [Removed]. Never
    [Nothing_made]: this does not know who made the folder, so it is for a
    run whose id named it, such as one a server restart interrupted. A
    cancellation that ends the removal is raised, not reported as [Left]. *)

val run :
  ?ssh_bin:string ->
  base_path:string ->
  runner:string ->
  run_id:run_id ->
  timeout_sec:int ->
  argv:string list ->
  harness:string ->
  deliverable:string ->
  unit ->
  ('stop report, refusal) result
(** {!admit}, then {!run_on} without a [stop]. *)
