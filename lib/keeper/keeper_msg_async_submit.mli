(** The submission of a background run, and the worker that carries it out. *)
open Keeper_msg_async_types
open Keeper_msg_async_locks

val submit
  :  ops:request_ops
  -> ?request_context:(string * Yojson.Safe.t) list
  -> tell:Keeper_msg_async_settlement.tell
  -> wake:(ended record -> unit)
  -> background_sw:Eio.Switch.t
  -> base_path:string
  -> caller:string
  -> f:(request_id:string -> Eio.Switch.t -> answer)
  -> keeper_name:string
  -> unit
  -> (string, submit_error) result
