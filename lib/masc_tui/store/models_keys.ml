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
      | Off_services | Job _ | Follows_default _ | Quiet_jobs )
  | None ->
      None

let is_on_a_model (row : Models_rows.t option) =
  match row with
  | Some (Step _) -> true
  | Some
      ( Without_order | Order _ | Empty_seat _ | Unused_orders | Context_cap | Service _
      | Account _ | Described _ | Off_services | Job _ | Follows_default _ | Quiet_jobs )
  | None ->
      false

(* While a person is asked whether the last save still goes back, only the answer
   does it. Once it went back, another press does nothing until the settings are
   read. A press waits for a change that is on its way, and takes that one back.
   Making a save again has a letter of its own: a Korean keyboard has no other one
   for Shift and u. *)
let ways (store : Models_store.t) =
  let back = on "u" ~ko:"되돌리기" ~en:"Undo" (Models_store.ask (Go Back)) in
  let again = on "y" ~ko:"다시 적용" ~en:"Redo" (Models_store.ask (Go Again)) in
  let goes way = not (List.is_empty (Models_save.ahead way store.save)) in
  match store.save.progress with
  | Settling { action = Go _; _ }
  | Stopped { action = Go _; _ }
  | Unanswered { sent = { action = Go _; _ }; _ } ->
      []
  | Sending { action = Change _ | Connect _; _ }
  | Rereading { action = Change _ | Connect _; _ } ->
      if goes Back || goes Again then [ back ] else []
  | Quiet
  | Sending { action = Go _ | Read_file; _ }
  | Rereading { action = Go _ | Read_file; _ }
  | Settling { action = Change _ | Connect _ | Read_file; _ }
  | Stopped { action = Change _ | Connect _ | Read_file; _ }
  | Unanswered { sent = { action = Change _ | Connect _ | Read_file; _ }; _ } ->
      (if goes Back then [ back ] else []) @ if goes Again then [ again ] else []

let read_in = on "r" ~ko:"다시 불러오기" ~en:"Reload" Models_store.read_in

(* A change that was not saved is answered before anything else. *)
let stopped (store : Models_store.t) (settings : Wire_models.t) =
  let close = on ~key:Escape "Esc" ~ko:"닫기" ~en:"Close" Models_store.let_go in
  let or_not key ~ko ~en =
    [
      on key ~ko ~en Models_store.go_on;
      on ~key:Escape "Esc" ~ko:"취소" ~en:"Discard" Models_store.let_go;
    ]
  in
  let again (action : Models_save.action) =
    match action with
    | Read_file -> or_not "r" ~ko:"다시 불러오기" ~en:"Reload"
    | Change _ -> or_not "s" ~ko:"다시 저장" ~en:"Save again"
    | Go Back -> or_not "s" ~ko:"다시 되돌리기" ~en:"Undo again"
    | Go Again -> or_not "s" ~ko:"다시 적용" ~en:"Redo"
    (* The window it was sent from is where it is sent again. *)
    | Connect _ -> [ close ]
  in
  match store.save.progress with
  | Unanswered { sent = { action; _ }; since; doubt = _ } -> (
      match action, since with
      (* The settings are on their way, and say what became of it. *)
      | (Change _ | Go _ | Read_file), Not_read ->
          if Models_store.could_not_read store then
            [ on "r" ~ko:"다시 불러오기" ~en:"Reload" Models_store.go_on; close ]
          else [ close ]
      | Connect _, Not_read
      | (Change _ | Connect _ | Go _ | Read_file), (As_before | Moved_on) ->
          again action)
  | Stopped { action; why } -> (
      match action, why with
      | (Change _ | Go _), (Refused _ | Obstacle _) -> [ close ]
      | Change _, (Overtaken | File_changed) -> or_not "s" ~ko:"저장" ~en:"Save"
      | Go Back, (Overtaken | File_changed) -> or_not "s" ~ko:"되돌리기" ~en:"Undo"
      | Go Again, (Overtaken | File_changed) -> or_not "s" ~ko:"다시 적용" ~en:"Redo"
      | (Change _ | Go _), Not_saved _
      | ( (Read_file | Connect _)
        , (Refused _ | Overtaken | File_changed | Obstacle _ | Not_saved _) ) ->
          again action)
  | Quiet -> (
      let read ~ko ~en = [ on "r" ~ko ~en (Models_store.ask Read_file) ] in
      match settings.file with
      | Unread { is_running = true; _ } -> read ~ko:"다시 불러오기" ~en:"Reload"
      | Unread { is_running = false; _ } -> read ~ko:"지금 불러오기" ~en:"Load now"
      (* The person corrects the file, and has the server read it. *)
      | Rejected _ -> [ read_in ]
      | Running | No_model_yet -> if Models_store.could_not_read store then [ read_in ] else [])
  | Sending _ | Rereading _ | Settling _ -> []

let connect =
  on "a" ~ko:"모델 계정 연결" ~en:"Model account" Models_connect_keys.look

let anywhere (store : Models_store.t) (settings : Wire_models.t) =
  let keepers =
    match settings.keepers with
    | [] -> []
    | _ :: _ ->
        [
          on "w" ~ko:"Keeper 옮기기" ~en:"Move Keepers"
            (show (Models_panel.find_keepers settings (order_of store.place.row)));
        ]
  in
  let make for_everybody =
    show (Model (Models_choice.start settings (New_order { for_everybody; chosen = [] })))
  in
  let new_order = on "n" ~ko:"새 순서" ~en:"New order" (make false) in
  (* The first order there is becomes everybody's by itself. *)
  let for_everybody =
    match settings.orders, settings.keepers with
    | _ :: _, _ :: _ ->
        [ on "*" ~ko:"모든 Keeper의 모델 정하기" ~en:"Set models for all Keepers" (make true) ]
    | [], _ | _ :: _, [] -> []
  in
  (* On a model the same key replaces that one. *)
  let replace =
    let finder = Models_find.start settings Replace in
    if is_on_a_model store.place.row || Option.is_none finder.chosen then []
    else [ on "e" ~ko:"모든 곳에서 모델 바꾸기" ~en:"Replace a model everywhere" (show (Find finder)) ]
  in
  let context =
    on "c" ~ko:"기본 컨텍스트 상한" ~en:"Default context limit"
      (show (Models_panel.write settings Context_of_every_order))
  in
  let part =
    pair "Tab" ~ko:"다음 섹션" ~en:"Next section"
      [
        (Tab, quiet (Models_store.jump 1)); (Back_tab, quiet (Models_store.jump (-1)));
      ]
  in
  (* While nothing is chosen, that is what the line of keys begins with. *)
  let lines =
    match store.place.row with
    | None -> []
    | Some _ -> [ Models_line_keys.another_line ]
  in
  (* The line on top says how many there are, and this goes to them. *)
  let asked_for =
    match Models_headline.places settings with
    | [] -> []
    | _ :: _ as places ->
        let nth, count = Models_place.passed settings places store.place in
        let of_all =
          match nth with
          | Some nth -> Printf.sprintf " (%d/%d)" nth count
          | None -> Printf.sprintf " (%d)" count
        in
        [
          on "f" ~ko:("조치할 곳" ^ of_all) ~en:("What needs you" ^ of_all)
            (quiet (Models_store.next places));
        ]
  in
  let by_name =
    on "/" ~ko:"검색" ~en:"Find" (show (Find (Models_find.start settings Go)))
  in
  (* A narrow screen has no room for the last ones, so first comes how to get
     about. *)
  lines
  @ (part :: by_name :: asked_for)
  @ ways store
  @ (connect :: for_everybody)
  @ (new_order :: keepers)
  @ replace
  @ [ context ]

type all = { on_line : Models_binding.t list; on_screen : Models_binding.t list }

let all (store : Models_store.t) =
  match Models_store.over store, Observed.to_option store.settings with
  | Some (settings, panel), _ ->
      { on_line = Models_panel_keys.bindings store settings panel; on_screen = [] }
  | None, None ->
      let on_line =
        match store.settings with
        | Failed _ -> [ read_in ]
        | Value _ | Loading _ | Absent | Unreported -> []
      in
      { on_line; on_screen = [] }
  | None, Some settings ->
      let line =
        match store.place.row with
        | Some row -> Models_line_keys.bindings store settings row
        | None -> Models_line_keys.nothing_chosen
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
  let changed panel = Some (Models_store.change panel store, []) in
  match bound store event, distance ~page ~letters:(not writes) event, read event with
  | Some act, _, _ -> Some (act store)
  | None, Some by, _ -> changed (Models_panel_keys.move settings by panel)
  | None, None, Some (Letter text) when writes ->
      changed (Models_panel_keys.type_text settings text panel)
  | ( None
    , None
    , Some (Letter _ | Enter | Escape | Tab | Back_tab | Left | Right | Up | Down) ) ->
      Some (store, [])
  | None, None, (Some Delete | None) -> (
      match event.key with
      | Backspace when writes && not (event.mods.ctrl || event.mods.alt) ->
          changed (Models_panel_keys.backspace settings panel)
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
  | None, None ->
      let act = bound quiet (Keymap.replay_ime_event event) in
      Option.map (fun act -> act quiet) act

let scroll by (store : Models_store.t) =
  match Models_store.over store with
  | Some (settings, panel) ->
      Models_store.change (Models_panel_keys.move settings by panel) store
  | None -> Models_store.move by store

type pasted = Nothing_open | Taken of Models_store.t | Not_taken

let paste text (store : Models_store.t) =
  match Models_store.over store with
  | None -> Nothing_open
  | Some (settings, panel) when Models_store.types_text store ->
      (* A line break in what was copied is not part of a name or a number. *)
      let line = String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c) text in
      let text = String.trim line in
      if String.equal text "" then Taken store
      else Taken (Models_store.change (Models_panel_keys.paste settings text panel) store)
  | Some _ -> Not_taken
