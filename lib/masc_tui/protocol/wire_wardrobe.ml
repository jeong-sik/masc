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

open Wire_common
open Json_decode_fields
let ( let* ) = Result.bind

let path target =
  "/api/v1/keepers/" ^ percent_encode target.keeper ^ "/items?expected_workspace="
  ^ percent_encode target.workspace

let scene_base request =
  "/api/v1/keepers/" ^ percent_encode request.target.keeper ^ "/memory-scenes/"
  ^ Keeper_portrait_scene.to_string request.scene

let scene_path request =
  scene_base request ^ "?expected_workspace=" ^ percent_encode request.target.workspace

let scene_image_path request revision =
  scene_base request ^ "/" ^ percent_encode revision
  ^ "/image?format=png&max_px=320&expected_workspace=" ^ percent_encode request.target.workspace

let decode_scene json =
  let* state = required_string_field json "state" in
  let revision constructor =
    let* value = required_string_field json "revision" in
    if String.length value = 64 && String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) value
    then Ok (constructor value)
    else Error "invalid memory scene revision"
  in
  match state with
  | "empty" -> Ok Scene_empty
  | "missing" -> revision (fun r -> Scene_missing r)
  | "ready" -> revision (fun r -> Scene_ready r)
  | "in_progress" -> revision (fun r -> Scene_working r)
  | "outcome_unknown" -> revision (fun r -> Scene_unknown r)
  | _ -> Error "unknown memory scene state"

let gift_windows_dashboard_path ~keeper =
  "/dashboard#/keepers/" ^ percent_encode keeper ^ "/portrait-candle?gift-windows=1"

let item id =
  Option.to_result ~none:("unknown portrait item: " ^ id) (Keeper_portrait_item.of_id id)

let milli json field =
  let* raw = required_string_field json field in
  match int_of_string_opt raw with
  | Some n when n >= 0 && String.equal (string_of_int n) raw -> Ok n
  | Some _ | None -> Error (field ^ " must be nonnegative decimal milli-Candles")

let catalog_entry json =
  let* id = required_string_field json "id" in
  let* item = item id in
  let* slot = required_string_field json "slot" in
  if not (String.equal slot (Keeper_portrait_item.slot_id (Keeper_portrait_item.slot item)))
  then Error ("incorrect slot for " ^ id)
  else
    let* status = required_string_field json "price_status" in
    match status with
    | "priced" ->
        let* price = milli json "price_milli" in
        Ok { item; price_milli = Some price }
    | "unpriced" when not (has_field json "price_milli") -> Ok { item; price_milli = None }
    | _ -> Error ("invalid price status for " ^ id)

let decode target json =
  let* keeper = required_nonblank_string json "keeper" in
  if not (String.equal target.keeper keeper) then Error "item account belongs to another Keeper"
  else
    let* status = required_string_field json "status" in
    match status with
    | "off" ->
        let* portrait = Keeper_portrait_equipment.reading_of_json (member "portrait" json) in
        Ok (Off portrait)
    | "disabled" ->
        let* reason = required_nonblank_string json "reason" in
        let* portrait = Keeper_portrait_equipment.reading_of_json (member "portrait" json) in
        Ok (Disabled (reason, portrait))
    | "ready" ->
        let* balance_milli = milli json "balance_milli" in
        let* owned_ids = required_string_list json "owned_items" in
        let* owned = decode_list "owned_items" item owned_ids in
        let* equipment = Keeper_portrait_equipment.of_json (member "equipment" json) in
        let* rows = required_list_field json "catalog" in
        let* catalog = decode_list "catalog" catalog_entry rows in
        Ok (Ready { balance_milli; owned; equipment; catalog })
    | _ -> Error ("unknown item account status: " ^ status)
