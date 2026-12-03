type target = { keeper : string; workspace : string }

type receipt = {
  seq : int;
  at : string;
  item : Keeper_portrait_item.t;
  amount_milli : int;
}

type receipt_page = { rows : receipt list; next_before_seq : int option }

type scene_request = {
  target : target;
  scene : Keeper_portrait_scene.t;
  generation : int;
  moment : int option;
}

type scene_edition = {
  revision : string;
  source_revision : string;
  moment_ms : int;
  refresh_after_ms : int;
}

type scene_status = Scene_empty | Scene_missing of scene_edition | Scene_ready of scene_edition
  | Scene_working of scene_edition | Scene_unknown of scene_edition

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

let scene_query request =
  let workspace = "expected_workspace=" ^ percent_encode request.target.workspace in
  match request.moment with
  | None -> workspace
  | Some ms -> workspace ^ "&moment=" ^ string_of_int ms

let scene_path request =
  scene_base request ^ "?" ^ scene_query request

let scene_image_path request revision =
  scene_base request ^ "/" ^ percent_encode revision ^ "/image?format=png&max_px=320&" ^ scene_query request

let decode_scene json =
  let* state = required_string_field json "state" in
  let digest field =
    let* value = required_string_field json field in
    if String.length value = 64 && String.for_all (function '0'..'9' | 'a'..'f' -> true | _ -> false) value
    then Ok value else Error ("invalid scene " ^ field)
  in
  let edition constructor =
    let* revision = digest "revision" in
    let* source_revision = digest "source_revision" in
    let* moment_ms = required_int_field json "moment" in
    let* refresh_after_ms = required_int_field json "refresh_after_ms" in
    if moment_ms < 0 || refresh_after_ms < 0 || refresh_after_ms > 15 * 60 * 1000
    then Error "invalid scene moment"
    else Ok (constructor { revision; source_revision; moment_ms; refresh_after_ms })
  in
  match state with
  | "empty" -> Ok Scene_empty
  | "missing" -> edition (fun r -> Scene_missing r)
  | "ready" -> edition (fun r -> Scene_ready r)
  | "in_progress" -> edition (fun r -> Scene_working r)
  | "outcome_unknown" -> edition (fun r -> Scene_unknown r)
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

let receipts_path ?before_seq target =
  let path = "/api/v1/keepers/" ^ percent_encode target.keeper ^ "/shop-receipts" in
  match before_seq with
  | None -> path
  | Some seq -> path ^ "?before_seq=" ^ string_of_int seq

let decode_receipts ?before_seq target json =
  let* buyer = required_nonblank_string json "keeper" in
  if not (String.equal buyer target.keeper) then Error "receipt book belongs to another Keeper"
  else
    let receipt json =
      let* seq = required_int_field json "seq" in
      let* at = required_string_field json "at" in
      let* _ = parse_rfc3339_unix at in
      let* id = required_string_field json "item" in
      let* item = item id in
      let* amount_milli = milli json "amount_milli" in
      if seq <= 0 then Error "invalid purchase sequence"
      else Ok { seq; at; item; amount_milli }
    in
    let* rows = required_list_field json "receipts" in
    let* rows = decode_list "receipts" receipt rows in
    let rec ordered = function
      | [] | [_] -> true
      | a :: (b :: _ as rest) -> a.seq > b.seq && ordered rest
    in
    let* next_before_seq = required_nullable_int_field json "next_before_seq" in
    let* () =
      match next_before_seq with
      | None -> Ok ()
      | Some seq ->
        (match List.rev rows with
         | last :: _ when last.seq = seq -> Ok ()
         | _ -> Error "purchase cursor must match the final purchase")
    in
    let within_cursor =
      match before_seq, rows with
      | Some seq, first :: _ -> first.seq < seq
      | Some _, [] | None, _ -> true
    in
    if ordered rows && within_cursor then Ok { rows; next_before_seq }
    else Error "purchase sequences must descend uniquely before the requested cursor"

let receipts_rebuilding body =
  match Yojson.Safe.from_string body with
  | `Assoc fields -> List.assoc_opt "error" fields = Some (`String "candle_receipts_rebuilding")
  | _ -> false
  | exception Yojson.Json_error _ -> false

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
