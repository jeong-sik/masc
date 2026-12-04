type target = { keeper : string; workspace : string }

type receipt = {
  seq : int;
  at : string;
  item : Keeper_portrait_item.t;
  amount_milli : int;
}

type receipt_page = { rows : receipt list; next_before_seq : int option }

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

val receipts_path : ?before_seq:int -> target -> string
val decode_receipts : ?before_seq:int -> target -> Yojson.Safe.t -> (receipt_page, string) result

val receipts_rebuilding : string -> bool

val path : target -> string
val gift_windows_dashboard_path : keeper:string -> string
val decode : target -> Yojson.Safe.t -> (t, string) result
