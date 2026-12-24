(** Wire codecs of what each Keeper is waiting on. *)

val keeper_waiting_inventory_path : keeper:string -> string

type keeper_waiting_row = {
  keeper_name : string option;
  source : string;
  waiting_on : string;
  what : string;
  wake_producer : string;
  since : float option;
  due_at : float option;
  next_action : string;
}

type keeper_waiting_inventory = {
  keeper_count : int;
  waiting_keeper_count : int;
  row_count : int;
  total_row_count : int;
  oldest_age_seconds : float option;
  rows : keeper_waiting_row list;
}

val decode_keeper_waiting_inventory :
  Yojson.Safe.t -> (keeper_waiting_inventory, string) result
