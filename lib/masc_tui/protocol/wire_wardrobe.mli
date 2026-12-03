type target = { keeper : string; workspace : string }

type receipt = {
  seq : int;
  at : string;
  item : Keeper_portrait_item.t;
  amount_milli : int;
}

type receipt_page = { rows : receipt list; next_before_seq : int option }

type scene_request = { target : target; scene : Keeper_portrait_scene.t; generation : int }
type scene_status = Scene_empty | Scene_missing of string | Scene_ready of string
  | Scene_working of string | Scene_unknown of string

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

val scene_path : scene_request -> string
val scene_image_path : scene_request -> string -> string
val decode_scene : Yojson.Safe.t -> (scene_status, string) result

val path : target -> string
val gift_windows_dashboard_path : keeper:string -> string
val decode : target -> Yojson.Safe.t -> (t, string) result
