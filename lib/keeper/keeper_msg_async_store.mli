(** The two files of a background run.

    The open record is [active/<request_id>.json]. It is there from the
    submission until the receipt of the run is written. The end record is
    [terminal/<request_id>.json]. It is saved before the open record is
    removed, and it stays. {!Keeper_msg_async_settlement} says in which order
    the two change.

    Each write and each removal runs inside the persistence lane of the run's
    Keeper, and announces a change of the open runs. *)
open Keeper_msg_async_types
open Keeper_msg_async_locks

val requests_dirname : string
(** The asynchronous Keeper request directory below [<base>/.masc]. *)

val request_dir : base_path:string -> string
val active_request_dir : base_path:string -> string
val atomic_staging_dir : base_path:string -> string

val canonical_base_path : string -> (string, access_rejection) result

val resolve_access_identity
  :  base_path:string
  -> caller:string
  -> (string * string, access_rejection) result

val is_safe_request_id : string -> bool
(** At most 128 characters made of letters, digits, [_], [-] and [.]. *)

val active_record_path : base_path:string -> request_id:string -> string option
val terminal_record_path : base_path:string -> request_id:string -> string option

(** {1 Reading}

    [Ok None] is a record that is not there. [base_path] is canonical. *)

val load_opened
  :  base_path:string
  -> request_id:string
  -> (opened record option, string) result

val load_ended
  :  base_path:string
  -> request_id:string
  -> (ended record option, string) result

val load_request
  :  base_path:string
  -> request_id:string
  -> (request option, string) result
(** The open record, and the end record when the open one is gone. *)

val load_record : base_path:string -> request_id:string -> load_result
(** {!load_request} from a base path as the caller has it. *)

val request_id_of_record_filename : string -> string option

val read_durable_active_inventory
  :  base_path:string
  -> (durable_active_inventory, active_inventory_store_error) result

(** {1 Writing}

    An error of a save may be of a write that can already be read. A caller
    goes on only after [Ok ()]. *)

val save_opened
  :  ops:request_ops
  -> ?wait_budget:float
  -> opened record
  -> (unit, string) result
(** Raises [Lane_admission_timeout] when [wait_budget] runs out. Nothing was
    written then. *)

val save_ended : ops:request_ops -> ended record -> (unit, string) result

val remove_opened
  :  ops:request_ops
  -> ?wait_budget:float
  -> opened record
  -> (unit, string) result
(** [Ok ()] when the name is gone, although a power loss could bring it back.
    Raises [Lane_admission_timeout] when [wait_budget] runs out. The record
    stays then. *)
