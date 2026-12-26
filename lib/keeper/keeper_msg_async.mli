(** Commands that go on after their turn ({!Keeper_execute_background}).

    A run is submitted, carried out by a daemon fiber of the server, and
    closed. It owes its Keeper one receipt from the submission on. The open
    record on the disk is that debt. The end record says how the run ended, and
    stays.

    A run is closed in one order: the end is saved, the receipt is written, the
    open record is removed. The worker does it when the command ends. What it
    could not finish, and every run whose worker is gone, is taken up by
    {!settle_open_runs}. *)

(** {1 Records} *)

(** What both records of a run say about it. *)
type 'state record = 'state Keeper_msg_async_types.record =
  { request_id : string
  ; keeper_name : Keeper_id.Keeper_name.t
  ; base_path : string
  ; submitted_by : string
  ; request_context : (string * Yojson.Safe.t) list option
      (** What the producer gave with the run. Both records hold it. *)
  ; submitted_at : float
  ; state : 'state
  }

type opened = Keeper_msg_async_types.opened =
  | Queued  (** The command was not handed over. *)
  | Running  (** The command was, or was about to be, handed over. *)

type answer = Keeper_msg_async_types.answer =
  { disposition : (unit, unit, unit) Tool_result.disposition
  ; output : Yojson.Safe.t  (** A string is the text the command gave back. *)
  }

type ending = Keeper_msg_async_types.ending =
  | Answered of answer
  | Never_started of { reason : string }
      (** Nobody handed the command over, so it changed nothing. *)
  | Cut_off of { reason : string }
      (** The command may have had any part of its effect. *)

type ended = Keeper_msg_async_types.ended =
  { ending : ending
  ; completed_at : float
  }

(** [Open]: the receipt of the run is still to come. [Closed]: it was written,
    or the Keeper that asked for the run is gone. *)
type request = Keeper_msg_async_types.request =
  | Open of opened record
  | Closed of ended record

(** {1 Submitting} *)

(** A request exists, but the supplied access identity does not own it (or
    cannot be constructed). [Caller_mismatch] intentionally does not expose
    the persisted owner value. A different base path is a different store and
    therefore yields [Absent], not an ownership oracle. *)
type access_rejection = Keeper_msg_async_types.access_rejection =
  | Invalid_base_path of { reason : string }
  | Invalid_caller
  | Invalid_request_id
  | Caller_mismatch

type submit_error = Keeper_msg_async_types.submit_error =
  | Submit_lane_unavailable of
      { lane : string
      ; wait_budget_sec : float
      }
      (** Lane admission exceeded the per-submit wait budget
          ([Env_config_keeper.KeeperLaneGate.admission_wait_budget_sec]): a
          prior durable write on this keeper lane is still in progress or
          hung. The submit was rejected before spawning any work, so the
          caller can retry or fail over instead of hanging (#25398). *)
  | Submit_rejected of access_rejection
  | Submit_invalid_keeper_name of { reason : string }
  | Submit_invalid_request_context of { reason : string }
  | Initial_persistence_failed of { reason : string }
  | Background_switch_unavailable of { reason : string }
  | Background_fork_failed of { reason : string }

val server_background_switch : unit -> (Eio.Switch.t, submit_error) result
(** Resolve the server-lifetime root switch without consulting the current
    turn-local switch. Failure is typed and suitable for the same error envelope
    as [submit]. *)

val submit
  :  ?request_context:(string * Yojson.Safe.t) list
  -> tell:(ended record -> (unit, string) result)
  -> wake:(ended record -> unit)
  -> background_sw:Eio.Switch.t
  -> base_path:string
  -> caller:string
  -> f:(request_id:string -> Eio.Switch.t -> answer)
  -> keeper_name:string
  -> unit
  -> (string, submit_error) result
(** Saves the open record, starts a worker on [background_sw] and gives back
    the request id. After an error no command starts, and no run stays open:
    a record that could not be removed again is closed as [Never_started] by
    the next {!settle_open_runs}.

    The worker calls [f] once, after [Running] is saved for good, with a switch
    of the run's own. There is no deadline here: the command that [f] runs owns
    that. The run is [Answered] once [f] has returned, whatever the switch does
    while it closes. It is [Cut_off] when [f] raises or the server cancels it,
    and [Never_started] when [Running] cannot be saved.

    [tell] writes the receipt. It can be called more than once for a run, always
    with the same end, and a call that returns [Ok ()] closes the run. [wake]
    follows a closed run. It holds up nothing, and what it raises is logged. *)

(** {1 Closing} *)

(** The step at which settling a run stopped. The open record stays, so the
    next pass goes on from there. *)
type settle_error = Keeper_msg_async_types.settle_error =
  | Open_record_unreadable of string
  | End_record_unreadable of string
  | End_not_saved of string
  | Receipt_not_written of string
  | Open_record_not_removed of string
  | Settle_raised of string

type recovery_store = Keeper_msg_async_types.recovery_store =
  | Active_store
  | Atomic_staging_store

type recovery_store_error = Keeper_msg_async_types.recovery_store_error =
  { store : recovery_store
  ; path : string
  ; reason : string
  }

type recovery_record_error = Keeper_msg_async_types.recovery_record_error =
  { path : string
  ; request_id : string
  ; keeper_name : Keeper_id.Keeper_name.t option
      (** [None] when the open record cannot be read. *)
  ; error : settle_error
  }

(** One pass over the open records. [answered], [never_started] and [cut_off]
    count the runs it closed, by how they ended. The staging counts are of
    {!recover} alone. *)
type recovery_report = Keeper_msg_async_types.recovery_report =
  { answered : int
  ; never_started : int
  ; cut_off : int
  ; staging_files_inspected : int
  ; staging_files_deleted : int
  ; staging_files_preserved : int
  ; store_errors : recovery_store_error list
  ; record_errors : recovery_record_error list
  }

val settle_open_runs
  :  tell:(ended record -> (unit, string) result)
  -> base_path:string
  -> recovery_report
(** Closes every open run that no worker of this process carries out, of the
    Keepers that this process holds ({!Keeper_own_process.is_here}). A run
    without a saved end is [Never_started] when its record says [Queued] and
    [Cut_off] when it says [Running]. Each run that stays open is logged. *)

val recover
  :  tell:(ended record -> (unit, string) result)
  -> base_path:string
  -> recovery_report
(** The start of the server: {!settle_open_runs}, after the staging files that
    writes of an earlier process left are cleaned up. *)

val settle_error_to_string : settle_error -> string

(** {1 Reading} *)

(** Outcome of looking up a request record.

    - [Found request] — the run is known.
    - [Absent] — no canonical record is observable. Pollers can stop polling,
      but absence does not prove that an earlier side effect never occurred and
      therefore does not authorize blind resubmission.
    - [Unreadable reason] — a record file exists but cannot be decoded
      (corrupt JSON, missing required fields, or unknown status). *)
type load_result = Keeper_msg_async_types.load_result =
  | Found of request
  | Absent
  | Unreadable of string
  | Rejected of access_rejection

val load_canonical_request : base_path:string -> caller:string -> string -> load_result
(** Reads one run. It changes no record and settles nothing. *)

type active_inventory_store_error = Keeper_msg_async_types.active_inventory_store_error =
  | Inventory_access_rejected of access_rejection
  | Inventory_directory_rejected of Fs_compat.owned_directory_chain_rejection
  | Inventory_directory_read_failed of
      { path : string
      ; reason : string
      }

type active_inventory_record_error_kind =
      Keeper_msg_async_types.active_inventory_record_error_kind =
  | Invalid_record_name
  | Record_missing
  | Record_not_regular of Unix.file_kind
  | Record_unreadable of string
  | Record_inspection_failed of { reason : string }

type active_inventory_record_error =
      Keeper_msg_async_types.active_inventory_record_error =
  { path : string
  ; request_id : string option
  ; kind : active_inventory_record_error_kind
  }

type durable_active_inventory = Keeper_msg_async_types.durable_active_inventory =
  { entries : opened record list
  ; record_errors : active_inventory_record_error list
  }

(** Read the open records without consulting process memory. The read performs
    no cleanup, status rewrite or worker-ownership inference.

    A missing active directory is an empty inventory. Directory-boundary
    failures reject the whole read. Malformed, missing, symbolic-link, and
    non-regular children remain explicit in [record_errors] alongside the exact
    open records. *)
val read_durable_active_inventory
  :  base_path:string
  -> (durable_active_inventory, active_inventory_store_error) result

type worker_ownership = Keeper_msg_async_query.worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown

(** [worker_ownership_resolver ~base_path entries] reads the rows of this
    process once, and answers for each of [entries] whether it holds the run. *)
val worker_ownership_resolver
  :  base_path:string
  -> opened record list
  -> opened record
  -> worker_ownership

(** {1 JSON output} *)

val opened_to_string : opened -> string
val access_rejection_to_json : access_rejection -> Yojson.Safe.t
val submit_error_to_json : submit_error -> Yojson.Safe.t

module For_testing : sig
  type request_ops

  val make_request_ops
    :  ?before_durable_write:(Keeper_fs.durable_write_stage -> unit)
    -> ?before_durable_remove:(Keeper_fs.durable_remove_stage -> unit)
    -> ?generate_request_id:(unit -> string)
    -> unit
    -> request_ops
  (** Build immutable dependencies for one test request family. They are
      supplied explicitly; production entry points always use the closed
      production dependencies. *)

  val submit
    :  request_ops
    -> ?request_context:(string * Yojson.Safe.t) list
    -> tell:(ended record -> (unit, string) result)
    -> wake:(ended record -> unit)
    -> background_sw:Eio.Switch.t
    -> base_path:string
    -> caller:string
    -> f:(request_id:string -> Eio.Switch.t -> answer)
    -> keeper_name:string
    -> unit
    -> (string, submit_error) result

  val settle_open_runs
    :  request_ops
    -> tell:(ended record -> (unit, string) result)
    -> base_path:string
    -> recovery_report

  val record_schema_version : int
  val is_safe_request_id : string -> bool
  val active_record_path : base_path:string -> request_id:string -> string option
  val terminal_record_path : base_path:string -> request_id:string -> string option
  val atomic_staging_dir : base_path:string -> string

  val load_record : base_path:string -> request_id:string -> load_result
  (** The files alone. *)

  val clear : unit -> unit
  (** This process forgets every run it holds, as after a restart. *)

  val held_run_count : unit -> int
  val persistence_lane_samples : unit -> Otel_metrics.sample list
end
