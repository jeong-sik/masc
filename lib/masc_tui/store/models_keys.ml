open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Wire_models
open Wire_models_write
open Models_binding

let order_of (row : Models_rows.t option) =
  match row with
  | Some (Order name | Step { owner = In_order name; _ }) -> Some name
  | Some
      ( Without_order
      | Step { owner = In_job _ | In_seat _; _ }
      | Empty_seat _ | Unused_orders | Context_cap | Service _ | Account _ | Described _
      | Off_services | Job _ | Follows_default _ )
  | None ->
      None

let undo (store : Models_store.t) =
  match store.save.undo with
  | None -> []
  | Some { again; _ } ->
      let back = Models_store.ask Take_back in
      [
        (if again then on "u" ~ko:"다시 바꾸기" ~en:"Change again" back
         else on "u" ~ko:"되돌리기" ~en:"Undo" back);
      ]

(* A change that was not saved is answered before anything else. *)
let stopped (store : Models_store.t) (settings : Wire_models.t) =
  match store.save.progress with
  | Stopped { action; why } ->
      let let_go = quiet Models_store.let_go in
      let go_on key ~ko ~en = [ on key ~ko ~en Models_store.go_on ] in
      let again =
        match action, why with
        | Read_file, _ -> go_on "r" ~ko:"다시 읽기" ~en:"Read again"
        | (Change _ | Connect _ | Take_back), (Refused _ | Obstacle _) -> []
        | (Change _ | Take_back), (Overtaken | File_changed) ->
            go_on "s" ~ko:"저장" ~en:"Save"
        | (Change _ | Take_back), (Not_saved _ | Unknown _) ->
            go_on "s" ~ko:"다시 저장" ~en:"Save again"
        | Connect _, (Overtaken | File_changed) -> go_on "s" ~ko:"연결" ~en:"Connect"
        | Connect _, (Not_saved _ | Unknown _) ->
            go_on "s" ~ko:"다시 연결" ~en:"Connect again"
      in
      again
      @ [
          (if again = [] then on ~key:Escape "Esc" ~ko:"닫기" ~en:"Close" let_go
           else on ~key:Escape "Esc" ~ko:"그만두기" ~en:"Discard" let_go);
        ]
  | Quiet when Option.is_some settings.changed_revision ->
      [ on "r" ~ko:"다시 읽기" ~en:"Read again" (Models_store.ask Read_file) ]
  | Quiet | Sending _ | Rereading _ | Settling _ -> []

let connect =
  on "a" ~ko:"계정 연결" ~en:"Connect an account" (Models_connect_keys.look New_account)

let anywhere (store : Models_store.t) (settings : Wire_models.t) =
  let keepers =
    match settings.keepers with
    | [] -> []
    | _ :: _ ->
        [
          on "w" ~ko:"Keeper 옮기기" ~en:"Move Keepers"
            (show (Models_panel.find_keepers (order_of store.row)));
        ]
  in
  let new_order =
    on "n" ~ko:"새 순서" ~en:"New order" (show (Value { value = Name_of_new_order; text = "" }))
  in
  let part =
    pair "Tab" ~ko:"다음 묶음" ~en:"Next part"
      [
        (Tab, quiet (Models_store.jump 1)); (Back_tab, quiet (Models_store.jump (-1)));
      ]
  in
  undo store @ (connect :: new_order :: keepers) @ [ part ]

type all = { on_line : Models_binding.t list; on_screen : Models_binding.t list }

(* Of the account whose window is open. Closing that window first shows what
   is taken back. *)
let undo_connecting (store : Models_store.t) (panel : Models_panel.t) =
  match panel, store.save.undo with
  | Check { since = Connected _; _ }, Some { again = false; _ } ->
      let take_back : act =
       fun t ->
        let t, requests = Models_store.ask Take_back (Models_store.close t) in
        (t, Models_request.Hang_up :: requests)
      in
      [ on "u" ~ko:"연결 되돌리기" ~en:"Undo connecting it" take_back ]
  | Check { since = Connected _; _ }, (Some { again = true; _ } | None)
  | Check { since = Asked_for | Got_into; _ }, _
  | ( ( Model _ | Keepers _ | Orders _ | Menu _ | Value _ | Connect _ | Get_in _
      | Disconnect _ | Remove_login _ )
    , _ ) ->
      []

let all (store : Models_store.t) =
  match Models_store.over store, Observed.to_option store.settings with
  | Some (settings, panel), _ ->
      {
        on_line = Models_panel_keys.bindings settings panel;
        on_screen = undo_connecting store panel;
      }
  | None, None -> { on_line = []; on_screen = [] }
  | None, Some ({ services = []; _ } as settings) ->
      { on_line = stopped store settings @ [ connect ]; on_screen = undo store }
  | None, Some settings ->
      let line =
        Option.fold ~none:[] ~some:(Models_line_keys.bindings store settings) store.row
      in
      { on_line = stopped store settings @ line; on_screen = anywhere store settings }

type hints = { here : (string * Say.t) list; anywhere : (string * Say.t) list }

let hints store =
  let { on_line; on_screen } = all store in
  let shown = List.filter_map (fun binding -> binding.hint) in
  { here = shown on_line; anywhere = shown on_screen }

(* {1 A key} *)

(* Past either end of every list, and still a number after it is added to a
   place in one. *)
let far = max_int / 2

(* How many lines a key moves by. *)
let distance ~page ~letters (event : Keymap.Input.key_event) =
  if event.mods.ctrl || event.mods.alt then None
  else
    match event.key with
    | Up -> Some (-1)
    | Down -> Some 1
    | Page_up -> Some (-page)
    | Page_down -> Some page
    | Home -> Some (-far)
    | End -> Some far
    | Char "k" when letters -> Some (-1)
    | Char "j" when letters -> Some 1
    | Char _ | Enter | Tab | Backspace | Escape | Delete | Insert | Left | Right
    | Function _ ->
        None

let bound store event =
  let { on_line; on_screen } = all store in
  Option.bind (read event) (find (on_line @ on_screen))

(* What is open takes every key but the ones with Ctrl or Alt held: a letter
   that is no key there is not one of the list under it either. *)
let in_panel ~page event panel settings (store : Models_store.t) =
  let writes = Models_store.types_text store in
  let event = if writes then event else Keymap.replay_ime_event event in
  let shown panel = Some (Models_store.show panel store, []) in
  match bound store event, distance ~page ~letters:(not writes) event, read event with
  | Some act, _, _ -> Some (act store)
  | None, Some by, _ -> shown (Models_panel_keys.move settings by panel)
  | None, None, Some (Letter text) when writes -> shown (Models_panel_keys.type_text text panel)
  | ( None
    , None
    , Some (Letter _ | Enter | Escape | Tab | Back_tab | Left | Right | Up | Down) ) ->
      Some (store, [])
  | None, None, (Some Delete | None) -> (
      match event.key with
      | Backspace when writes && not (event.mods.ctrl || event.mods.alt) ->
          shown (Models_panel_keys.backspace panel)
      | Backspace | Char _ | Enter | Tab | Escape | Delete | Insert | Up | Down | Left
      | Right | Home | End | Page_up | Page_down | Function _ ->
          None)

let on_lines ~page event (store : Models_store.t) =
  let event = Keymap.replay_ime_event event in
  match distance ~page ~letters:true event with
  | Some by -> Some (Models_store.move by store, [])
  | None -> Option.map (fun act -> act store) (bound store event)

let press ~page event (store : Models_store.t) =
  let quiet = Models_store.hush store in
  match Models_store.over store, Observed.to_option store.settings with
  | Some (settings, panel), _ -> in_panel ~page event panel settings quiet
  | None, Some _ -> on_lines ~page event quiet
  | None, None -> None

let scroll by (store : Models_store.t) =
  match Models_store.over store with
  | Some (settings, panel) ->
      Models_store.show (Models_panel_keys.move settings by panel) store
  | None -> Models_store.move by store

let paste text (store : Models_store.t) =
  match Models_store.over store with
  | Some (_, panel) when Models_store.types_text store ->
      (* A line break in what was copied is not part of a name or a number. *)
      let line = String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c) text in
      Models_store.show (Models_panel_keys.type_text (String.trim line) panel) store
  | Some _ | None -> store
