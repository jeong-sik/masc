open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Wire_models

type act = Models_store.t -> Models_store.t * Models_request.t list

type key =
  | Enter
  | Escape
  | Tab
  | Back_tab
  | Left
  | Right
  | Up
  | Down
  | Delete
  | Letter of string

type t = { hint : (string * Say.t) option; keys : (key * act) list }

let pair shown ~ko ~en keys = { hint = Some (shown, Say.make ~ko ~en); keys }

let on ?key shown ~ko ~en act =
  pair shown ~ko ~en [ (Option.value key ~default:(Letter shown), act) ]

let read (event : Keymap.Input.key_event) =
  if event.mods.ctrl || event.mods.alt then
    if event.key = Char "d" && not event.mods.alt then Some Delete else None
  else
    match event.key with
    | Char letter -> Some (Letter letter)
    | Delete -> Some Delete
    | Enter -> Some Enter
    | Escape -> Some Escape
    | Tab -> Some (if event.mods.shift then Back_tab else Tab)
    | Left -> Some Left
    | Right -> Some Right
    | Up -> Some Up
    | Down -> Some Down
    | Backspace | Insert | Home | End | Page_up | Page_down | Function _ -> None

let find bindings key = List.find_map (fun binding -> List.assoc_opt key binding.keys) bindings

let quiet change t = (change t, [])
let show panel = quiet (Models_store.show panel)
let change panel = quiet (Models_store.change panel)
let tell says = quiet (Models_store.tell says)
let asks request t = (t, [ request ])
let save edit = Models_store.ask (Change edit)
let close ~ko ~en = on ~key:Escape "Esc" ~ko ~en (quiet Models_store.close)
let refuses letter says = { hint = None; keys = [ (Letter letter, tell says) ] }

let remove_order (settings : Wire_models.t) name =
  let order = List.find_opt (fun (o : order) -> String.equal o.name name) settings.orders in
  let is_default = Option.equal String.equal settings.default_order (Some name) in
  match order with
  | Some { fusion_seats = _ :: _ as seats; _ } ->
      let seats = Models_fusion.seats seats in
      tell
        (Say.make
           ~ko:
             (Printf.sprintf
                "%s에서도 이 순서를 사용합니다. 설정의 「Keeper · 조직」 아래 Panel Deliberation에서 먼저 변경하세요."
                seats.ko)
           ~en:
             (Printf.sprintf
                "Also used by %s. Change it in Settings, under Keepers & Organizations, Panel Deliberation."
                seats.en))
  | Some _ when List.length settings.orders = 1 ->
      tell
        (Say.make
           ~ko:"하나뿐인 순서라 삭제할 수 없습니다. 새 순서를 먼저 만드세요."
           ~en:"This is the only order and cannot be deleted. Create another order first.")
  | Some _ when is_default || Models_rows.walkers settings name <> [] ->
      show (Models_panel.find_order settings ~from:None (Users_go name))
  | Some _ | None -> save (Remove_order { order = name; keepers_to = None })
