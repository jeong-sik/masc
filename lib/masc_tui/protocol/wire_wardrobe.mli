type target = { keeper : string; workspace : string }

type receipt = {
  seq : int;
  at : string;
  item : Keeper_portrait_item.t;
  amount_milli : int;
}

type entry = { item : Keeper_portrait_item.t; price_milli : int option }
type account = {
  balance_milli : int;
  owned : Keeper_portrait_item.t list;
  equipment : Keeper_portrait_look.equipment;
  catalog : entry list;
}
type t =
  | Off of Keeper_portrait_equipment.reading
  | Disabled of string * Keeper_portrait_equipment.reading
  | Ready of account

val receipts_path : target -> string
val decode_receipts : target -> Yojson.Safe.t -> (receipt list, string) result

val path : target -> string
val gift_windows_dashboard_path : keeper:string -> string
val decode : target -> Yojson.Safe.t -> (t, string) result
