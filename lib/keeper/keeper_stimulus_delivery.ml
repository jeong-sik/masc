type admission =
  | Any
  | Never_delivered_since of float
  | Board_event of string
  | External_decision
  | Verdict

type answer =
  | Queued
  | Already_present
  | Already_retired
  | Shutdown_reserved of Keeper_shutdown_types.Operation_id.t
  | Receipt_unavailable of string
  | Identity_conflict of string
  | Storage_error of string

type t = admission -> Keeper_event_queue.stimulus -> answer option

module Keys = Map.Make (String)

let held : t Keys.t Atomic.t = Atomic.make Keys.empty
let key ~base_path ~keeper_name = Keeper_registry_types.registry_key ~base_path keeper_name
let find ~base_path ~keeper_name = Keys.find_opt (key ~base_path ~keeper_name) (Atomic.get held)

let hold ~base_path ~keeper_name deliver =
  Lockfree_atomic.update held (Keys.add (key ~base_path ~keeper_name) deliver)
;;

let release ~base_path ~keeper_name =
  Lockfree_atomic.update held (Keys.remove (key ~base_path ~keeper_name))
;;
