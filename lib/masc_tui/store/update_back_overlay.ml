open Masc_tui_core

let preserved_ask (m : Model.t) =
  if Pane_layout.has_preserved_ask_return m.nav then m.ask_modal else None

(* Returning to a Keeper view may change which configuration we need.
   Only request data when the target actually changed. *)
let close_and_sync ~overlay ~return_overlay (m : Model.t) =
  let closed =
    { m with
      nav = { m.nav with overlay; return_overlay; filter_focused = false };
      config = Config_store.cancel_edit_field m.config;
      inline_modal = None;
    }
    |> Nav_jump.sync_config_for_keeper_view
  in
  let cmds =
    if Config_store.equal_config_target m.config.target closed.config.target
    then []
    else View_fetches.fetches_for_current_view closed
  in
  closed, cmds

let restore_overlay (m : Model.t) =
  close_and_sync ~overlay:m.nav.return_overlay ~return_overlay:None m

let settings ~now (m : Model.t) =
  if Config_store.is_editing_field m.config then
    ({ m with config = Config_store.cancel_edit_field m.config }, [])
  else if not (String.equal m.config.search_query "") then
    ( { m with
        nav = { m.nav with filter_focused = false };
        config = Config_store.set_search_query "" m.config;
      }
    , [] )
  else
    let n = Config_store.dirty_count m.config in
    if n > 0 && not m.config.discard_confirm_armed then
      let config = Config_store.arm_discard_confirm m.config in
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:
               (Printf.sprintf
                  "저장하지 않은 변경 %d건 — [Ctrl+S] 저장 · [Esc] 다시 눌러 버리고 닫기"
                  n)
             ~en:
               (Printf.sprintf
                  "%d unsaved change(s) — [Ctrl+S] save · press [Esc] again to discard"
                  n))
          { m with config }
      , [] )
    else
      let config =
        if m.config.discard_confirm_armed then Config_store.clear_dirty m.config
        else Config_store.disarm_discard_confirm m.config
      in
      close_and_sync ~overlay:None ~return_overlay:None { m with config }

let account (m : Model.t) =
  let account =
    Account_store.close_token_editor m.account |> Account_store.disarm_clear_token
  in
  if m.account.token_editor.active then ({ m with account }, [])
  else
    ( { m with
        account;
        nav = { m.nav with overlay = None; return_overlay = None; filter_focused = false };
        inline_modal = None;
      }
    , [] )

let incidents (m : Model.t) =
  if m.incidents.zoomed && m.incidents.show_raw_json then
    ( { m with
        incidents = { m.incidents with show_raw_json = false; detail_scroll_offset = 0 };
      }
    , [] )
  else if m.incidents.zoomed then
    ({ m with incidents = Incidents.set_zoomed false m.incidents }, [])
  else if not (String.equal m.incidents.filter_query "") then
    ( { m with
        nav = { m.nav with filter_focused = false };
        incidents = Incidents.set_filter "" m.incidents;
      }
    , [] )
  else
    close_and_sync ~overlay:None ~return_overlay:m.nav.return_overlay
      { m with incidents = Incidents.reset_view m.incidents }

let inline_action kind (m : Model.t) =
  let drafts =
    if Nav.equal_inline_action_kind kind Nav.Btw_query then Drafts.clear_btw m.drafts
    else m.drafts
  in
  let discord_replies =
    match Discord_reply_store.target_of_form kind with
    | Some _ -> Discord_reply_store.close_form m.discord_replies
    | None -> m.discord_replies
  in
  restore_overlay { m with drafts; discord_replies }

let ask_answer (m : Model.t) =
  match m.ask_modal with
  | Some modal when modal.editing_free_text ->
      ({ m with ask_modal = Some (Ask_modal_draft.ask_modal_set_editing_free_text false modal) }, [])
  | Some _ | None ->
      let runtime =
        match m.ask_modal with
        | Some _ -> m.runtime
        | None -> { m.runtime with study_session = Study_session.leave m.runtime.study_session }
      in
      ( { m with
          nav = { m.nav with overlay = None; filter_focused = false };
          runtime;
          ask_modal = preserved_ask m;
        }
      , [] )

let close ~now overlay (m : Model.t) =
  match overlay with
  | Nav.System_gate (Nav.Micro_viewport | Nav.Auth_gate | Nav.Server_offline) ->
      m, []
  | Nav.Settings _ -> settings ~now m
  | Nav.Account -> account m
  | Nav.Incidents -> incidents m
  | Nav.Inline_action kind -> inline_action kind m
  | Nav.Ask_answer -> ask_answer m
  | Nav.Help ->
      if not (String.equal (String.trim m.nav.help_filter_query) "") then
        ( {
            m with
            nav =
              {
                m.nav with
                help_filter_query = "";
                help_scroll_offset = 0;
                filter_focused = false;
              };
          }
        , [] )
      else
        restore_overlay
          {
            m with
            nav =
              {
                m.nav with
                help_filter_query = "";
                help_scroll_offset = 0;
                filter_focused = false;
              };
          }
  | Nav.Palette ->
      close_and_sync ~overlay:None ~return_overlay:None
        {
          m with
          global_search = Global_search_store.reset m.global_search;
          image_inspector = None;
          ask_modal = preserved_ask m;
        }
  | Nav.Queue_context _ | Nav.System_gate Nav.Media_viewer ->
      close_and_sync ~overlay:None ~return_overlay:None
        { m with image_inspector = None; ask_modal = preserved_ask m }
