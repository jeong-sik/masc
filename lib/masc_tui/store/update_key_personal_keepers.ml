open Masc_tui_core
open Masc_tui_keymap

let takes_keys (m : Model.t) =
  Option.is_none m.nav.overlay
  && Option.is_none (Model.active_inspector m)
  && (not (Sidebar_layout.sidebar_has_focus m))
  && (not m.nav.filter_focused)
  && (not (Drafts.is_focused m.drafts))
  && Nav.equal_workspace m.nav.workspace Nav.Keepers
  && Model.is_personal_keepers_mode m
  && Rbac.is_allowed m.auth_session Rbac.Manage_own_keeper

let read_conversation (m : Model.t) ~keeper_id conversation_id =
  Cmd.Http_get
    {
      epoch = m.epoch;
      req = Cmd.Get_auth_keeper_conversation { keeper_id; conversation_id };
    }

(* --- Moving: the Keepers are in the first pane, and the conversation of the
   selected one in the second --- *)

let page_lines = 8

let scroll_transcript delta (m : Model.t) =
  let _, conv_r =
    Pane_layout.personal_keepers_panes ~bp:m.breakpoint
      (Pane_layout.body_rect m)
  in
  let pane_w, pane_h =
    if Rect.is_empty conv_r then (m.viewport.cols, m.viewport.rows)
    else (conv_r.Rect.w, conv_r.Rect.h)
  in
  let max_scroll =
    Personal_keepers_store.max_transcript_scroll ~lang:m.lang ~pane_w ~pane_h
      m.personal_keepers
  in
  ( {
      m with
      personal_keepers =
        Personal_keepers_store.scroll_transcript ~max_scroll ~delta
          m.personal_keepers;
    }
  , [] )

let select_keeper delta (m : Model.t) =
  let next =
    {
      m with
      personal_keepers =
        Personal_keepers_store.move_keeper_selection ~delta m.personal_keepers;
    }
  in
  let selected (m : Model.t) =
    Personal_keepers_store.selected_keeper_id m.personal_keepers
  in
  if Option.equal String.equal (selected m) (selected next) then (next, [])
  else (next, View_fetches.fetches_for_current_view next)

let step delta (m : Model.t) =
  if m.nav.pane_index = 1 then scroll_transcript delta m
  else select_keeper delta m

let select_conversation delta (m : Model.t) =
  match Personal_keepers_store.selected_keeper_id m.personal_keepers with
  | None -> (m, [])
  | Some keeper_id ->
      let personal_keepers, to_read =
        Personal_keepers_store.select_conversation_by_delta ~delta
          m.personal_keepers
      in
      let next = { m with personal_keepers } in
      let read conversation_id =
        if
          Option.is_some personal_keepers.own_keeper_forbidden
          || Option.is_some personal_keepers.conversation_forbidden
        then []
        else [ read_conversation next ~keeper_id conversation_id ]
      in
      ( next
      , match to_read with
        | Personal_keepers_store.Fetch_none -> []
        | Personal_keepers_store.Fetch_current -> read None
        | Personal_keepers_store.Fetch_conversation id -> read (Some id) )

(* --- Acting on the selected Keeper --- *)

let assign_model ~now (m : Model.t) =
  match Personal_keepers_store.selected_keeper_id m.personal_keepers with
  | Some keeper_id ->
      Nav_forms.open_inline_modal m (Nav.Ma_keeper_assign_form { keeper_id })
  | None ->
      Notice.warn ~now
        (Say.make ~ko:"개인 Keeper를 먼저 생성하거나 선택하세요 ([n])"
           ~en:"Create or select a personal keeper first ([n])")
        m

(* A Keeper is talked to when one is selected and it has a model. *)
let with_the_keeper_to_talk_to ~now (m : Model.t) act =
  match Personal_keepers_store.selected_keeper m.personal_keepers with
  | Some { keeper_id; runtime_id = Some _; _ } -> act keeper_id
  | Some { keeper_id; runtime_id = None; _ } ->
      Notice.warn ~now
        (Say.make
           ~ko:
             (Printf.sprintf "%s에 연결된 모델이 없습니다 ([a] 연결)" keeper_id)
           ~en:
             (Printf.sprintf "%s has no model (press [a] to connect one)"
                keeper_id))
        m
  | None ->
      Notice.warn ~now
        (Say.make ~ko:"선택된 개인 Keeper가 없습니다"
           ~en:"No personal keeper selected")
        m

let start_conversation ~now (m : Model.t) =
  with_the_keeper_to_talk_to ~now m (fun keeper_id ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:("새 대화 시작 중: " ^ keeper_id)
             ~en:("Starting new conversation: " ^ keeper_id))
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_auth_keeper_conversation_start { keeper_id };
            };
        ] ))

(* One turn is sent at a time, whichever Keeper it is for. *)
let turn_in_flight_say ~keeper_id in_flight =
  let ko =
    if String.equal in_flight keeper_id then
      Printf.sprintf "%s에 대한 턴이 이미 전송 중입니다 — 완료 후 다시 시도하세요"
        keeper_id
    else
      Printf.sprintf
        "다른 Keeper(%s)의 턴이 전송 중입니다 — 완료 후 다시 시도하세요" in_flight
  in
  Say.make ~ko
    ~en:
      (Printf.sprintf
         "A turn for %s is already in flight — wait for it to finish" in_flight)

let compose_turn ~now (m : Model.t) =
  with_the_keeper_to_talk_to ~now m (fun keeper_id ->
      let store = m.personal_keepers in
      match
        ( store.turn_in_flight
        , Personal_keepers_store.turn_target_for_selected store )
      with
      | Some (in_flight, _), _ ->
          Notice.warn ~now (turn_in_flight_say ~keeper_id in_flight) m
      | None, Compose_with expected_conversation_id ->
          Nav_forms.open_inline_modal m
            (Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id })
      | None, Refresh_current ->
          let personal_keepers =
            Personal_keepers_store.set_requested_conversation None store
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:
                   "현재 대화를 불러오고 있습니다. 확인한 뒤 [s]로 메시지를 작성하세요."
                 ~en:
                   "Refreshing the current conversation. Review it, then press \
                    [s] to compose.")
              { m with personal_keepers }
          , [ read_conversation m ~keeper_id None ] ))

(* The first press asks, and the second deletes. *)
let delete_conversation ~now (m : Model.t) =
  let store = m.personal_keepers in
  match
    ( store.delete_in_flight
    , Personal_keepers_store.selected_keeper_id store
    , Personal_keepers_store.delete_target_conversation_id store )
  with
  | Some deleting, _, _ ->
      Notice.warn ~now
        (Say.make
           ~ko:
             (Printf.sprintf
                "대화 삭제가 이미 진행 중입니다 (%s) — 완료 후 다시 시도하세요"
                deleting)
           ~en:
             (Printf.sprintf
                "Conversation delete already in flight (%s) — wait for it to \
                 finish"
                deleting))
        { m with personal_keepers = Personal_keepers_store.disarm_delete store }
  | None, Some keeper_id, Some conversation_id
    when Option.equal String.equal store.delete_armed_conv_id
           (Some conversation_id) ->
      let personal_keepers =
        Personal_keepers_store.start_delete_in_flight ~conversation_id store
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:("대화 삭제 중: " ^ conversation_id)
             ~en:("Deleting conversation: " ^ conversation_id))
          { m with personal_keepers }
      , [
          Cmd.Http_delete
            {
              epoch = m.epoch;
              req =
                Cmd.Delete_auth_keeper_conversation
                  { keeper_id; conversation_id };
            };
        ] )
  | None, Some _, Some conversation_id ->
      Notice.warn ~now
        (Say.make
           ~ko:
             (Printf.sprintf
                "한 번 더 [d]를 누르면 「%s」 대화를 삭제합니다 (Esc 취소)"
                conversation_id)
           ~en:
             (Printf.sprintf
                "Press [d] again to delete conversation %s (Esc to cancel)"
                conversation_id))
        {
          m with
          personal_keepers =
            Personal_keepers_store.arm_delete ~conversation_id store;
        }
  | None, _, None | None, None, _ ->
      Notice.warn ~now
        (Say.make ~ko:"삭제할 대화가 없습니다" ~en:"No conversation to delete")
        m

(* Ask again for what was refused, as after the token was given its scope. *)
let reload (m : Model.t) =
  let next =
    {
      m with
      personal_keepers =
        Personal_keepers_store.clear_forbidden m.personal_keepers;
      account = { m.account with own_provider_forbidden = None };
    }
    |> Model.mark_all_domains_stale
  in
  (next, View_fetches.fetches_for_current_view ~force:true next)

(* Capture the address of the row the person picked. A list refresh must not
   readdress an open draft, and a Runtime is only needed for conversations. *)
let compose_board_post ~now (m : Model.t) =
  match Personal_keepers_store.selected_keeper m.personal_keepers with
  | None ->
      Notice.warn ~now
        (Say.make ~ko:"내 Keeper를 먼저 고르세요." ~en:"Choose a personal Keeper first.") m
  | Some keeper when not (Board_addressing.is_routable_target keeper.engine_name) ->
      Notice.warn ~now
        (Say.make ~ko:"이 Keeper의 게시판 주소를 쓸 수 없습니다."
           ~en:"This Keeper has no usable Board address.") m
  | Some keeper ->
      let opened, commands = Nav_forms.open_inline_modal m Nav.Board_new_post in
      match opened.inline_modal with
      (* Reopening a send must keep its address even after a new selection. *)
      | Some _ when Option.is_some m.direct_attempt -> opened, commands
      | Some modal when Nav.equal_inline_action_kind modal.kind Nav.Board_new_post ->
          let fields =
            List.map
              (fun (field : Model.modal_form_field) ->
                if String.equal field.key "body" then
                  { field with value = "@" ^ keeper.engine_name ^ "\n" }
                else field)
              modal.fields
          in
          let draft = { modal with fields; board_draft = Model.Direct_draft } in
          { opened with inline_modal = Some draft }, commands
      | Some _ | None -> opened, commands

let dispatch_letter ~now (m : Model.t) letter =
  let single_pane = Pane_layout.focusable_pane_count m = 1 in
  let conversation_is_open = m.nav.pane_index >= 1 || single_pane in
  match letter with
  | "j" -> Some (step 1 m)
  | "k" -> Some (step (-1) m)
  | "[" when conversation_is_open -> Some (select_conversation (-1) m)
  | "]" when conversation_is_open -> Some (select_conversation 1 m)
  | "n" -> Some (Nav_forms.open_inline_modal m Nav.Ma_keeper_create_form)
  | "a" -> Some (assign_model ~now m)
  | "B" -> Some (compose_board_post ~now m)
  | "N" -> Some (start_conversation ~now m)
  | "s" | "i" -> Some (compose_turn ~now m)
  | "d" -> Some (delete_conversation ~now m)
  | "F" when single_pane -> Some (Nav_tabs.cycle_sub_tab m Keymap.Next)
  | "r" -> Some (reload m)
  | _ -> None

let dispatch_ma_personal_keepers_key ~now (m : Model.t)
    (raw_norm : Keymap.Input.key_event) =
  let norm = Keymap.replay_ime_event raw_norm in
  (* A key held with Ctrl or Alt ends here, an arrow or Page key included, so
     no arm below asks for the modifiers again. *)
  if not (Update_key_text.is_printable_key norm) then None
  else
    match norm.key with
    | Keymap.Input.Char letter -> dispatch_letter ~now m letter
    | Keymap.Input.Down -> Some (step 1 m)
    | Keymap.Input.Up -> Some (step (-1) m)
    | Keymap.Input.Page_down -> Some (scroll_transcript page_lines m)
    | Keymap.Input.Page_up -> Some (scroll_transcript (-page_lines) m)
    | Keymap.Input.Enter
    | Keymap.Input.Tab
    | Keymap.Input.Backspace
    | Keymap.Input.Escape
    | Keymap.Input.Delete
    | Keymap.Input.Insert
    | Keymap.Input.Left
    | Keymap.Input.Right
    | Keymap.Input.Home
    | Keymap.Input.End
    | Keymap.Input.Function _ ->
        None
