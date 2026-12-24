(** The two records of a background run, and what a read, a submission and a
    pass over the open records can say. *)

(** What both records of a run say about it. *)
type 'state record =
  { request_id : string
  ; keeper_name : Keeper_id.Keeper_name.t
  ; base_path : string
  ; submitted_by : string
  ; request_context : (string * Yojson.Safe.t) list option
      (** What the producer gave with the run. Both records hold it. *)
  ; submitted_at : float
  ; state : 'state
  }

(** The open record says that a receipt is still owed. *)
type opened =
  | Queued  (** The command was not handed over. *)
  | Running  (** The command was, or was about to be, handed over. *)

type answer =
  { disposition : (unit, unit, unit) Tool_result.disposition
  ; output : Yojson.Safe.t  (** A string is the text the command gave back. *)
  }

type ending =
  | Answered of answer
  | Never_started of { reason : string }
      (** Nobody handed the command over, so it changed nothing. *)
  | Cut_off of { reason : string }
      (** The command may have had any part of its effect. *)

(** The end record. *)
type ended =
  { ending : ending
  ; completed_at : float
  }

(** [Open]: the receipt of the run is still to come. [Closed]: it was written,
    or the Keeper that asked for the run is gone. *)
type request =
  | Open of opened record
  | Closed of ended record

type access_rejection =
  | Invalid_base_path of { reason : string }
  | Invalid_caller
  | Invalid_request_id
  | Caller_mismatch

type load_result =
  | Found of request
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

type active_inventory_record_error =
  { path : string
  ; request_id : string option
  ; kind : active_inventory_record_error_kind
  }

type durable_active_inventory =
  { entries : opened record list
  ; record_errors : active_inventory_record_error list
  }

(** The step at which settling a run stopped. The open record stays, so the
    next pass goes on from there. *)
type settle_error =
  | Open_record_unreadable of string
  | End_record_unreadable of string
  | End_not_saved of string
  | Receipt_not_written of string
  | Open_record_not_removed of string
  | Settle_raised of string

type recovery_store =
  | Active_store
  | Atomic_staging_store

type recovery_store_error =
  { store : recovery_store
  ; path : string
  ; reason : string
  }

type recovery_record_error =
  { path : string
  ; request_id : string
  ; keeper_name : Keeper_id.Keeper_name.t option
      (** [None] when the open record cannot be read. *)
  ; error : settle_error
  }

(** One pass over the open records. [answered], [never_started] and [cut_off]
    count the runs it closed, by how they ended. The staging counts are of the
    start of the server alone. *)
type recovery_report =
  { answered : int
  ; never_started : int
  ; cut_off : int
  ; staging_files_inspected : int
  ; staging_files_deleted : int
  ; staging_files_preserved : int
  ; store_errors : recovery_store_error list
  ; record_errors : recovery_record_error list
  }

type submit_error =
  | Submit_lane_unavailable of
      { lane : string
      ; wait_budget_sec : float
      }
  | Submit_rejected of access_rejection
  | Submit_invalid_keeper_name of { reason : string }
  | Submit_invalid_request_context of { reason : string }
  | Initial_persistence_failed of { reason : string }
  | Background_switch_unavailable of { reason : string }
  | Background_fork_failed of { reason : string }
