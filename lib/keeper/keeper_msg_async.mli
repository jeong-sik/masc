(** Keeper_msg_async — the requests of a Keeper that run in the background.

    A background fiber runs a command that its turn does not wait for
    ({!Keeper_execute_background}). Process memory owns only active
    [Queued]/[Running] workers. Terminal state is removed from memory after its
    durable record moves into the terminal partition and remains queryable by
    exact request id; no hidden age-based cleanup can erase an unobserved
    result, and startup recovery does not scan historical terminal records. *)

(** {1 Types} *)

type persistence_target = Keeper_msg_async_types.persistence_target =
  | Acceptance_callback
  | State_transition of string
(** The state label is diagnostic only. Admission recovery branches on the
    constructor, never on a status or reason string. *)

type request_status = Keeper_msg_async_types.request_status =
  | Queued
  | Running
  | Lost of { reason : string }
  | Cancelled of
      { reason : string
      ; cancelled_by : string
      }
  | Persistence_failed of
      { attempted_status : persistence_target
      ; reason : string
      }
  | Done of
      { ok : bool
      ; body : string
      ; data : Yojson.Safe.t option
      }

type entry =
  { request_id : string
  ; keeper_name : string
  ; base_path : string
  ; submitted_by : string
  ; request_context : (string * Yojson.Safe.t) list option
      (** Immutable producer context accepted with the request and retained
          across every terminal status, including cancellation and loss. *)
  ; status : request_status
  ; submitted_at : float
  ; completed_at : float option
  }

(** [same_entry_record a b] is whole-record equality, used by the terminal
    partition check to tell a duplicate publish from an integrity conflict.
    Distinct from identity: two records can share a [request_id] and still
    differ. Deliberately not defined as equality of [entry_record_to_json]'s
    output — the conflict predicate belongs to the record, not its rendering. *)
val same_entry_record : entry -> entry -> bool

(** A request exists, but the supplied access identity does not own it (or
    cannot be constructed). [Caller_mismatch] intentionally does not expose
    the persisted owner value. A different base path is a different store and
    therefore yields [Absent], not an ownership oracle. *)
type access_rejection = Keeper_msg_async_types.access_rejection =
  | Invalid_base_path of { reason : string }
  | Invalid_caller
  | Invalid_request_id
  | Caller_mismatch

(** Outcome of looking up a request record.

    - [Found entry] — the request is known (in memory or recovered from disk).
    - [Absent] — no canonical record is observable. Pollers can stop polling,
      but absence does not prove that an earlier side effect never occurred and
      therefore does not authorize blind resubmission.
    - [Unreadable reason] — a record file exists but cannot be decoded
      (corrupt JSON, missing required fields, or unknown status). The request
      WAS accepted, but its result cannot be recovered. *)
type load_result =
  | Found of entry
  | Absent
  | Unreadable of string
  | Rejected of access_rejection

type active_inventory_store_error =
  | Inventory_access_rejected of access_rejection
  | Inventory_directory_rejected of Fs_compat.owned_directory_chain_rejection
  | Inventory_directory_read_failed of
      { path : string
      ; reason : string
      }

type active_inventory_record_error_kind =
  | Invalid_record_name
  | Record_missing
  | Record_not_regular of Unix.file_kind
  | Record_unreadable of string
  | Record_inspection_failed of { reason : string }
  | Record_terminal_status of request_status

type active_inventory_record_error =
  { path : string
  ; request_id : string option
  ; kind : active_inventory_record_error_kind
  }

type durable_active_inventory =
  { entries : entry list
  ; record_errors : active_inventory_record_error list
  }

(** Recovery observations for canonical v5 storage only. [finalized] counts
    terminal states moved from the active partition after a crash; [cleaned]
    counts duplicate active sources removed after terminal durability was
    established. Staging counters cover only the current dedicated atomic
    staging directory. *)
type recovery_report =
  { lost : int
  ; finalized : int
  ; cleaned : int
  ; staging_files_inspected : int
  ; staging_files_deleted : int
  ; staging_files_preserved : int
  ; unreadable : int
  ; failed : int
  ; store_errors : recovery_store_error list
  ; record_errors : recovery_record_error list
  }

and recovery_store =
  | Active_store
  | Atomic_staging_store

and recovery_store_error =
  { store : recovery_store
  ; path : string
  ; reason : string
  }

and recovery_record_error =
  { store : recovery_store
  ; path : string
  ; request_id : string
  ; keeper_name : string option
  ; kind : recovery_record_error_kind
  }

and recovery_record_error_kind =
  | Recovery_record_unreadable of string
  | Recovery_record_missing
  | Recovery_record_not_file
  | Recovery_record_rejected of access_rejection
  | Recovery_terminal_integrity of string
  | Recovery_persistence_failed of string
  | Recovery_source_cleanup_failed
  | Recovery_entry_exception of string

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
  | Acceptance_persistence_failed of
      { request_id : string
      ; reason : string
      }
  | Background_switch_unavailable of { reason : string }
  | Background_fork_failed of
      { request_id : string
      ; reason : string
      }

type submission_acceptance =
  | Durably_accepted
  | Reconciliation_required of { reason : string }

type submit_outcome =
  { request_id : string
  ; acceptance : submission_acceptance
  }

(** Reason [f] was cut off before it could reach its own completion. [f] is
    the sole owner of any terminal signal it emits on its own side channels
    (e.g. an SSE event stream) while it runs — those channels see nothing if
    [f] never returns. [worker_abort_reason] is what [on_worker_aborted]
    receives so such callers can push their own terminal signal instead of
    waiting forever on a channel [f] never got to finish. *)
type worker_abort_reason = Worker_cancelled of { reason : string }

(** {1 Submit and read} *)

val server_background_switch : unit -> (Eio.Switch.t, submit_error) result
(** Resolve the server-lifetime root switch without consulting the current
    turn-local switch. Failure is typed and suitable for the same error envelope
    as [submit]. *)

(** [submit ?on_accepted ?on_worker_aborted ~background_sw ~f
    ~keeper_name ~base_path ~caller] forks a background daemon fiber on the
    explicitly supplied server-lifetime [background_sw]. The per-request
    worker switch passed to [f] is distinct from it, and [f] also receives the
    canonical request id, so that what it stores can carry the same identity.
    Returns the fresh [request_id] synchronously after the owner-bearing
    request record is durably accepted. If an atomic rename publishes the
    record but its directory fsync and the compensating rollback both fail,
    [Reconciliation_required] preserves the request id instead of creating an
    unreachable orphan. The worker has no wall-clock deadline of its own: the
    command that [f] runs owns that. [Lost] is reserved for persisted
    non-terminal requests recovered without a live worker.

    [on_accepted] runs after the request record is durable and before a worker
    can start. It owns any producer-specific durable acceptance side effect;
    failure returns [Acceptance_persistence_failed] and no worker is forked.

    [on_worker_aborted], when supplied, is invoked exactly once whenever [f]
    is cut off by cancellation before it completes on its own —
    never when [f] returns or raises normally. It runs from a fiber
    that is not itself under cancellation at the moment of the call (wrapped
    internally in {!Eio.Cancel.protect}), so it may safely perform blocking
    Eio operations. Callback errors and exceptions are converted to
    [Persistence_failed]; the requested cancellation status cannot become the
    stored status until this delivery callback succeeds. Callback failures
    never escape to the server root switch. *)
val submit
  :  ?request_context:(string * Yojson.Safe.t) list
  -> ?on_accepted:(string -> (unit, string) result)
  -> ?on_worker_aborted:(worker_abort_reason -> (unit, string) result)
  -> background_sw:Eio.Switch.t
  -> base_path:string
  -> caller:string
  -> f:(request_id:string -> Eio.Switch.t -> Keeper_types_profile.tool_result)
  -> keeper_name:string
  -> unit
  -> (submit_outcome, submit_error) result

val load_canonical_request : base_path:string -> caller:string -> string -> load_result
(** Read the accepted source without reconciling workers or changing records.
    A live local owner serializes this read with its status publication before
    the request's store-transition lock is acquired. Atomic replacement by that
    owner cannot race the strict canonical file snapshot read.
    A terminal status here does not prove that the record has reached the
    terminal directory. *)

(** Read the canonical durable active partition without consulting process
    memory. Every regular [*.json] record uses the strict request-record
    decoder of {!load_canonical_request}. The read performs no cleanup, status
    rewrite, worker-ownership inference, or secondary-index lookup.

    A missing active directory is an empty inventory. Directory-boundary
    failures reject the whole read. Malformed, missing, symbolic-link, and
    non-regular children and terminal-status residue remain explicit in
    [record_errors] alongside exact non-terminal entries. *)
val read_durable_active_inventory
  :  base_path:string
  -> (durable_active_inventory, active_inventory_store_error) result

(** Settle persisted non-terminal request records that have no live in-memory
    worker: [Queued]/[Running] become [Lost]. This is intended for server
    startup/recovery sweeps. Only the canonical active partition and its
    dedicated atomic staging directory are scanned; the terminal partition is
    excluded. Current-process workers remain protected by the in-memory active
    table, while disk-only [Queued]/[Running] records from a previous process
    stop looking indefinitely active. *)
val recover_lost_disk_records :
  base_path:string -> unit -> recovery_report


type worker_ownership = Keeper_msg_async_query.worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown

(** [worker_ownership_resolver ~base_path entries] reads the pending entries
    of this process once, and answers for each of [entries] whether its worker
    runs here. *)
val worker_ownership_resolver
  :  base_path:string
  -> entry list
  -> entry
  -> worker_ownership

(** {1 JSON output} *)

val status_to_string : request_status -> string
val access_rejection_to_json : access_rejection -> Yojson.Safe.t
val submit_error_to_json : submit_error -> Yojson.Safe.t
(** Fork failure names the retained exact request without asserting its
    canonical status: uncertain persistence can differ from Lost, so callers
    read that request's canonical record for status authority. *)
val submit_outcome_to_json : submit_outcome -> Yojson.Safe.t

module For_testing : sig
  type request_ops

  val make_request_ops
    :  ?before_durable_write:(Keeper_fs.durable_write_stage -> unit)
    -> ?before_durable_remove:(Keeper_fs.durable_remove_stage -> unit)
    -> ?generate_request_id:(unit -> string)
    -> ?before_integrity_projection:(unit -> unit)
    -> unit
    -> request_ops
  (** Build immutable dependencies for one test request family. They are
      supplied explicitly to [submit]; production entry points always use the
      closed production dependencies. *)

  val submit
    :  request_ops
    -> ?request_context:(string * Yojson.Safe.t) list
    -> ?on_accepted:(string -> (unit, string) result)
    -> ?on_worker_aborted:(worker_abort_reason -> (unit, string) result)
    -> background_sw:Eio.Switch.t
    -> base_path:string
    -> caller:string
    -> f:(request_id:string -> Eio.Switch.t -> Keeper_types_profile.tool_result)
    -> keeper_name:string
    -> unit
    -> (submit_outcome, submit_error) result

  val record_schema_version : int
  val is_safe_request_id : string -> bool
  val forget : base_path:string -> caller:string -> request_id:string -> unit
  val clear : unit -> unit
  val active_record_path : base_path:string -> request_id:string -> string option
  val terminal_record_path : base_path:string -> request_id:string -> string option
  val atomic_staging_dir : base_path:string -> string
  val load_record : base_path:string -> request_id:string -> load_result
  val recover_lost_disk_records :
    base_path:string -> unit -> recovery_report
  val reserved_request_id_count : unit -> int
  val persistence_lane_samples : unit -> Otel_metrics.sample list
end
