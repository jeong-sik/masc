open Masc_tui_core
open Masc_tui_keymap

let dispatch_ma_personal_keepers_key ~now (m : Model.t)
    (raw_norm : Keymap.Input.key_event) =
  if
    Option.is_some m.nav.overlay
    || Option.is_some (Model.active_inspector m)
    || Sidebar_layout.sidebar_has_focus m
    || m.nav.filter_focused
    || Drafts.is_focused m.drafts
    || not (Nav.equal_workspace m.nav.workspace Nav.Keepers)
    || not (Model.is_personal_keepers_mode m)
    || not (Rbac.is_allowed m.auth_session Rbac.Manage_own_keeper)
  then None
  else
    let norm = Keymap.replay_ime_event raw_norm in
    let is_delete_key =
      Update_key_text.is_printable_key norm
      && Keymap.Input.equal_key norm.key (Keymap.Input.Char "d")
    in
    if
      Option.is_some m.personal_keepers.delete_armed_conv_id
      && Keymap.Input.equal_key norm.key Keymap.Input.Escape
      && (not norm.mods.ctrl) && not norm.mods.alt
    then
      Some
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make ~ko:"대화 삭제 취소됨" ~en:"Conversation delete cancelled")
            {
              m with
              personal_keepers =
                Personal_keepers_store.disarm_delete m.personal_keepers;
            }
        , [] )
    else
      let armed_conv_id = m.personal_keepers.delete_armed_conv_id in
      let m =
        if is_delete_key then m
        else
          {
            m with
            personal_keepers =
              Personal_keepers_store.disarm_delete m.personal_keepers;
          }
      in
      let pk_max_scroll (m : Model.t) =
        let pane_w, pane_h =
          match Pane_layout.pane_rects m with
          | _ :: r :: _ -> (r.Rect.w, r.Rect.h)
          | [ r ] -> (r.Rect.w, r.Rect.h)
          | [] -> (m.viewport.cols, m.viewport.rows)
        in
        Personal_keepers_store.max_transcript_scroll ~pane_w ~pane_h
          m.personal_keepers
      in
      let move_or_scroll delta =
        if m.nav.pane_index = 1 then
          let max_scroll = pk_max_scroll m in
          Some
            ( {
                m with
                personal_keepers =
                  Personal_keepers_store.scroll_transcript ~max_scroll ~delta
                    m.personal_keepers;
              }
            , [] )
        else
          let prev_id =
            Personal_keepers_store.selected_keeper_id m.personal_keepers
          in
          let pk =
            Personal_keepers_store.move_keeper_selection ~delta
              m.personal_keepers
          in
          let next = { m with personal_keepers = pk } in
          let next_id = Personal_keepers_store.selected_keeper_id pk in
          let cmds =
            if Option.equal String.equal prev_id next_id then []
            else View_fetches.fetches_for_current_view next
          in
          Some (next, cmds)
      in
      let cycle_conv delta =
        match Personal_keepers_store.selected_keeper_id m.personal_keepers with
        | None -> Some (m, [])
        | Some keeper_id ->
            let pk, fetch_target =
              Personal_keepers_store.select_conversation_by_delta ~delta
                m.personal_keepers
            in
            let next = { m with personal_keepers = pk } in
            let cmds =
              if
                Option.is_some pk.own_keeper_forbidden
                || Option.is_some pk.conversation_forbidden
              then []
              else
                match fetch_target with
                | Personal_keepers_store.Fetch_none -> []
                | Personal_keepers_store.Fetch_current ->
                    [
                      Cmd.Http_get
                        {
                          epoch = next.epoch;
                          req =
                            Cmd.Get_auth_keeper_conversation
                              { keeper_id; conversation_id = None };
                        };
                    ]
                | Personal_keepers_store.Fetch_conversation cid ->
                    [
                      Cmd.Http_get
                        {
                          epoch = next.epoch;
                          req =
                            Cmd.Get_auth_keeper_conversation
                              { keeper_id; conversation_id = Some cid };
                        };
                    ]
            in
            Some (next, cmds)
      in
      let single_pane = Pane_layout.focusable_pane_count m = 1 in
      let conversation_keys_active = m.nav.pane_index >= 1 || single_pane in
      match norm.key with
      | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm -> move_or_scroll 1
      | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm -> move_or_scroll (-1)
      | Keymap.Input.Down when (not norm.mods.ctrl) && not norm.mods.alt ->
          move_or_scroll 1
      | Keymap.Input.Up when (not norm.mods.ctrl) && not norm.mods.alt ->
          move_or_scroll (-1)
      | Keymap.Input.Page_down when (not norm.mods.ctrl) && not norm.mods.alt ->
          let max_scroll = pk_max_scroll m in
          Some
            ( {
                m with
                personal_keepers =
                  Personal_keepers_store.scroll_transcript ~max_scroll ~delta:8
                    m.personal_keepers;
              }
            , [] )
      | Keymap.Input.Page_up when (not norm.mods.ctrl) && not norm.mods.alt ->
          let max_scroll = pk_max_scroll m in
          Some
            ( {
                m with
                personal_keepers =
                  Personal_keepers_store.scroll_transcript ~max_scroll
                    ~delta:(-8) m.personal_keepers;
              }
            , [] )
      | Keymap.Input.Char "n" when Update_key_text.is_printable_key norm ->
          Some (Nav_forms.open_inline_modal m Nav.Ma_keeper_create_form)
      | Keymap.Input.Char "a" when Update_key_text.is_printable_key norm -> (
          match Personal_keepers_store.selected_keeper_id m.personal_keepers with
          | Some keeper_id ->
              Some
                (Nav_forms.open_inline_modal m
                   (Nav.Ma_keeper_assign_form { keeper_id }))
          | None ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:"개인 키퍼를 먼저 생성하거나 선택하세요 ([n])"
                       ~en:"Create or select a personal keeper first ([n])")
                    m
                , [] ))
      | Keymap.Input.Char "N" when Update_key_text.is_printable_key norm -> (
          match Personal_keepers_store.selected_keeper m.personal_keepers with
          | Some { keeper_id; runtime_id = Some _ } ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_info
                    (Say.make
                       ~ko:("새 대화 시작 중: " ^ keeper_id)
                       ~en:("Starting new conversation: " ^ keeper_id))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_auth_keeper_conversation_start { keeper_id };
                      };
                  ] )
          | Some { keeper_id; runtime_id = None } ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "%s에 연결된 모델이 없습니다 ([a] 연결)"
                            keeper_id)
                       ~en:
                         (Printf.sprintf
                            "%s has no model (press [a] to connect one)"
                            keeper_id))
                    m
                , [] )
          | None ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make ~ko:"선택된 개인 키퍼가 없습니다"
                       ~en:"No personal keeper selected")
                    m
                , [] ))
      | Keymap.Input.Char ("s" | "i") when Update_key_text.is_printable_key norm -> (
          match Personal_keepers_store.selected_keeper m.personal_keepers with
          | Some { keeper_id; runtime_id = Some _ } -> (
              match m.personal_keepers.turn_in_flight with
              | Some (tk, _) ->
                  let msg =
                    if String.equal tk keeper_id then
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "%s에 대한 턴이 이미 전송 중입니다 — 완료 후 다시 시도하세요"
                             keeper_id)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             keeper_id)
                    else
                      Say.make
                        ~ko:
                          (Printf.sprintf
                             "다른 키퍼(%s)의 턴이 전송 중입니다 — 완료 후 다시 시도하세요"
                             tk)
                        ~en:
                          (Printf.sprintf
                             "A turn for %s is already in flight — wait for it to finish"
                             tk)
                  in
                  Some (Model.with_toast ~now ~level:Model.Toast_warning msg m, [])
              | None -> (
                  let pk = m.personal_keepers in
                  match Personal_keepers_store.turn_target_for_selected pk with
                  | Refresh_current ->
                    let personal_keepers =
                      Personal_keepers_store.set_requested_conversation None pk
                    in
                    Some
                      ( Model.with_toast ~now ~level:Model.Toast_warning
                          (Say.make
                             ~ko:"현재 대화를 불러오고 있어요. 확인한 뒤 [s]로 메시지를 작성하세요."
                             ~en:"Refreshing the current conversation. Review it, then press [s] to compose.")
                          { m with personal_keepers }
                      , [ Cmd.Http_get
                            { epoch = m.epoch; req = Cmd.Get_auth_keeper_conversation
                                { keeper_id; conversation_id = None } } ] )
                  | Compose_with expected_conversation_id ->
                    Some
                      (Nav_forms.open_inline_modal m
                         (Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id }))))
          | Some { keeper_id; runtime_id = None } ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "%s에 연결된 모델이 없습니다 ([a] 연결)"
                            keeper_id)
                       ~en:
                         (Printf.sprintf
                            "%s has no model (press [a] to connect one)"
                            keeper_id))
                    m
                , [] )
          | None ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make ~ko:"선택된 개인 키퍼가 없습니다"
                       ~en:"No personal keeper selected")
                    m
                , [] ))
      | Keymap.Input.Char "d" when Update_key_text.is_printable_key norm -> (
          match m.personal_keepers.delete_in_flight with
          | Some deleting_cid ->
              Some
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "대화 삭제가 이미 진행 중입니다 (%s) — 완료 후 다시 시도하세요"
                            deleting_cid)
                       ~en:
                         (Printf.sprintf
                            "Conversation delete already in flight (%s) — wait for it to finish"
                            deleting_cid))
                    {
                      m with
                      personal_keepers =
                        Personal_keepers_store.disarm_delete m.personal_keepers;
                    }
                , [] )
          | None -> (
              match
                ( Personal_keepers_store.selected_keeper_id m.personal_keepers
                , Personal_keepers_store.delete_target_conversation_id
                    m.personal_keepers )
              with
              | Some keeper_id, Some cid ->
                  if Option.equal String.equal armed_conv_id (Some cid) then
                    let personal_keepers =
                      Personal_keepers_store.start_delete_in_flight
                        ~conversation_id:cid m.personal_keepers
                    in
                    Some
                      ( Model.with_toast ~now ~level:Model.Toast_info
                          (Say.make
                             ~ko:("대화 삭제 중: " ^ cid)
                             ~en:("Deleting conversation: " ^ cid))
                          { m with personal_keepers }
                      , [
                          Cmd.Http_delete
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Delete_auth_keeper_conversation
                                  { keeper_id; conversation_id = cid };
                            };
                        ] )
                  else
                    let personal_keepers =
                      Personal_keepers_store.arm_delete ~conversation_id:cid
                        m.personal_keepers
                    in
                    Some
                      ( Model.with_toast ~now ~level:Model.Toast_warning
                          (Say.make
                             ~ko:
                               (Printf.sprintf
                                  "한 번 더 [d]를 누르면 대화 %s를 삭제합니다 (Esc 취소)"
                                  cid)
                             ~en:
                               (Printf.sprintf
                                  "Press [d] again to delete conversation %s (Esc to cancel)"
                                  cid))
                          { m with personal_keepers }
                      , [] )
              | (Some _ | None), None | None, Some _ ->
                  Some
                    ( Model.with_toast ~now ~level:Model.Toast_warning
                        (Say.make ~ko:"삭제할 대화가 없습니다"
                           ~en:"No conversation to delete")
                        m
                    , [] )))
      | Keymap.Input.Char "[" when Update_key_text.is_printable_key norm && conversation_keys_active
        ->
          cycle_conv (-1)
      | Keymap.Input.Char "]" when Update_key_text.is_printable_key norm && conversation_keys_active
        ->
          cycle_conv 1
      | Keymap.Input.Char "F" when Update_key_text.is_printable_key norm && single_pane ->
          Some (Nav_tabs.cycle_sub_tab m Keymap.Next)
      | Keymap.Input.Char "r" when Update_key_text.is_printable_key norm ->
          let next =
            {
              m with
              personal_keepers =
                Personal_keepers_store.clear_forbidden m.personal_keepers;
              account = { m.account with own_provider_forbidden = None };
            }
            |> Model.mark_all_domains_stale
          in
          Some (next, View_fetches.fetches_for_current_view ~force:true next)
      | Keymap.Input.Char _
      | Keymap.Input.Enter
      | Keymap.Input.Tab
      | Keymap.Input.Backspace
      | Keymap.Input.Escape
      | Keymap.Input.Delete
      | Keymap.Input.Insert
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down
      | Keymap.Input.Left
      | Keymap.Input.Right
      | Keymap.Input.Home
      | Keymap.Input.End
      | Keymap.Input.Function _ ->
          None
