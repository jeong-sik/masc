type target = { keeper : string; workspace : string }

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

val scene_path : scene_request -> string
val scene_image_path : scene_request -> string -> string
val decode_scene : Yojson.Safe.t -> (scene_status, string) result

val path : target -> string
val gift_windows_dashboard_path : keeper:string -> string
val decode : target -> Yojson.Safe.t -> (t, string) result
