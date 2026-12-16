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

(** The box work before the definition's command runs. *)
type step =
  | Prepare  (** making the run's folder *)
  | Upload_harness
  | Upload_deliverable

type outcome =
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

type report =
  { runner : string
  ; run_root : string  (** The run's folder on the box. *)
  ; outcome : outcome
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
  (report, refusal) result
(** Run one check on the box [runner] names, after
    {!Keeper_sandbox_ssh.resolve_check_box} admits it. [harness] and
    [deliverable] are the bytes of the two tar files. The payload of each
    request to the box (making the folder, each upload, the command) is
    bounded by [timeout_sec]; only the command's own overrun is {!Timed_out}.
    A request waits for one of the endpoint's session slots for as long as
    it takes, and a cancellation ends that wait.

    The folder is removed after the command or a failed box step, and also
    when the calling fiber is cancelled: the removal then runs protected from
    the cancellation, and the cancellation is raised after it. The removal is
    bounded by [timeout_sec] and the box's dispatch overhead in all,
    including its wait for a slot. [run_id] must be one no other run uses:
    a folder already there stops the run and is not removed. *)
