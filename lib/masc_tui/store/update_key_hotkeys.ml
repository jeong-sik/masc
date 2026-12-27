open Masc_tui_core
open Masc_tui_keymap

(* A key that no scope of the keymap binds on this screen. *)
type key =
  | Letter of string
  | Alt of string

let key_of_event (event : Keymap.Input.key_event) =
  let typed = Update_key_text.key_char_opt event.key in
  if Update_key_text.is_printable_key event then Option.map (fun c -> Letter c) typed
  else if event.mods.alt && not event.mods.ctrl then Option.map (fun c -> Alt c) typed
  else None

(* {1 What a key asks for} *)

let permitted ~now right (m : Model.t) act =
  match Rbac.decide m.auth_session right with
  | Allowed -> act ()
  | Denied reason -> Update_action_steps.rbac_denied_toast ~now reason m

let saying ~now ~ko ~en m = Model.with_toast ~now ~level:Model.Toast_info (Say.make ~ko ~en) m

let post ~now ~ko ~en req (m : Model.t) =
  (saying ~now ~ko ~en m, [ Cmd.Http_post { epoch = m.epoch; req } ])

let refresh_skills ~now m =
  permitted ~now Rbac.Admin_only m (fun () ->
      post ~now ~ko:"스킬 카탈로그 새로고침 중…" ~en:"Refreshing skill catalog…"
        Cmd.Post_skills_refresh m)

let preview_skill ~now reference m =
  permitted ~now Rbac.Admin_only m (fun () ->
      match Update_reply_skill_read.preview_source ~reference m with
      | None -> (m, [])
      | Some { reference_json; source_text; _ } ->
          post ~now ~ko:"스킬 미리보기 검증 중…" ~en:"Validating skill preview…"
            (Cmd.Post_skill_editor_preview { reference; reference_json; source_text })
            m)

let on_selected_tab ~now (m : Model.t) act =
  permitted ~now Rbac.Workspace_read m (fun () ->
      match
        ( Runtime_browser_store.selected_browser_client m.runtime
        , Runtime_browser_store.selected_browser_tab m.runtime )
      with
      | Some client, Some tab -> act ~client_id:client.client_id ~tab_id:tab.id
      | Some _, None | None, (Some _ | None) -> (m, []))

let read_browser_scene ~now m =
  on_selected_tab ~now m (fun ~client_id ~tab_id ->
      post ~now
        ~ko:(Printf.sprintf "브라우저 장면 로드 중 (#%d)…" tab_id)
        ~en:(Printf.sprintf "Fetching browser scene (#%d)…" tab_id)
        (Cmd.Post_browser_scene { client_id; tab_id; view = `Content })
        m)

let take_browser_screenshot ~now m =
  on_selected_tab ~now m (fun ~client_id ~tab_id ->
      post ~now
        ~ko:(Printf.sprintf "브라우저 스크린샷 캡처 중 (#%d)…" tab_id)
        ~en:(Printf.sprintf "Capturing browser screenshot (#%d)…" tab_id)
        (Cmd.Post_browser_screenshot { client_id; tab_id })
        m)

let observe_addon ~now (m : Model.t) =
  permitted ~now Rbac.Workspace_write m (fun () ->
      match Runtime_addons_store.selected_addon_instance m.runtime with
      | None -> (m, [])
      | Some { instance_id; _ } ->
          post ~now
            ~ko:("Add-on 관측 트리거 중: " ^ instance_id)
            ~en:("Triggering addon observe: " ^ instance_id)
            (Cmd.Post_lane_addon_observe { instance_id })
            m)

let read_addon_observations ~now (m : Model.t) =
  permitted ~now Rbac.Workspace_read m (fun () ->
      match Runtime_addons_store.inspected_instance m.runtime with
      | None -> (m, [])
      | Some { instance_id; _ } ->
          let req =
            Cmd.Get_lane_addon_slice
              { run_id = None; instance_id = Some instance_id; lane_id = None }
          in
          ( saying ~now ~ko:"Add-on 관측 기록 조회 중" ~en:"Reading observations" m
          , [ Cmd.Http_get { epoch = m.epoch; req } ] ))

(* {1 The keys of each screen}

   [None] is a key that the screen has no use for. *)

let skill_inspector_key ~now reference m = function
  | Letter "R" -> Some (refresh_skills ~now m)
  | Letter "p" -> Some (preview_skill ~now reference m)
  | Letter _ | Alt _ -> None

let addons_key ~now (m : Model.t) key =
  match (m.runtime.addon_view, m.nav.pane_index, key) with
  | Browser, 1, Letter "O" -> Some (read_browser_scene ~now m)
  | Browser, 1, Letter "W" -> Some (take_browser_screenshot ~now m)
  | Installations, _, Letter "O" -> Some (observe_addon ~now m)
  | (Installations | History), 0, Letter "D" -> Some (read_addon_observations ~now m)
  | (Installations | History | Catalog | Browser | Logs _), _, (Letter _ | Alt _) -> None

(* The prompts nobody changed are hidden until this key shows them. *)
let show_default_prompts (m : Model.t) =
  match m.runtime.pp_section with
  | Sec_prompts ->
      Some ({ m with runtime = Runtime_prompts_store.toggle_pp_customized_only m.runtime }, [])
  | Sec_presets | Sec_async_requests -> None

let tools_key ~now (m : Model.t) key =
  match (m.runtime.tools_subview, key) with
  | Tools_keeper_skills, Letter "R" -> Some (refresh_skills ~now m)
  | Tools_prompts_presets, Alt "m" -> show_default_prompts m
  | ( ( Tools_usage_calls | Tools_catalog_tree | Tools_keeper_skills | Tools_quality_gate
      | Tools_prompts_presets )
    , (Letter _ | Alt _) ) ->
      None

let runtime_key ~now (m : Model.t) key =
  match m.runtime.active_tab with
  | Runtime_addons_browser -> addons_key ~now m key
  | Runtime_tools_usage -> tools_key ~now m key
  | Runtime_models | Runtime_efficiency_spend | Runtime_job_runs | Runtime_connectors -> None

let keepers_key ~now (m : Model.t) key =
  let shows_memory () =
    (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
    && Option.is_some (Model.selected_keeper_name m)
    && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
  in
  match key with
  | Letter "*" -> Some (Update_action_steps.open_wardrobe_gift_windows m)
  | Letter "%" -> Some (Update_action_steps.toggle_shop_receipts m)
  | Letter "A" when shows_memory () ->
      Some (Update_actions.execute_action ~now m Keymap.Open_memory_recovery)
  | Letter "E" when shows_memory () ->
      Some (Update_actions.execute_action ~now m Keymap.Open_personal_memory)
  | Letter _ | Alt _ -> None

let knowledge_key ~now (m : Model.t) = function
  | Letter "A" when Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_memory ->
      Some (Update_actions.execute_action ~now m Keymap.Open_memory_recovery)
  | Letter _ | Alt _ -> None

let keeper_of_attention : Attention.payload -> string option = function
  | Payload_ask ask -> Some ask.keeper
  | Payload_tool_approval approval -> Some approval.keeper
  | Payload_gate gate when not (String.equal (String.trim gate.keeper) "") -> Some gate.keeper
  | Payload_gate _ | Payload_goal_confirmation _ -> None

let work_key (m : Model.t) = function
  | Letter "C"
    when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
         && Work_store.equal_inbox_subview m.work.inbox_subview Work_store.Inbox_queue ->
      Option.bind
        (Attention.current_filtered_item ~query:m.work.filter_query m.attention)
        (fun (entry : Attention.entry) -> keeper_of_attention entry.payload)
      |> Option.map (Nav_jump.jump_to_keeper ~preserve_return:true ~tab:Nav.Keeper_chat m)
  | Letter _ | Alt _ -> None

let screen_key ~now (m : Model.t) key =
  match Model.active_inspector m with
  | Some (Nav.Skill_inspector reference) -> skill_inspector_key ~now reference m key
  | Some
      ( Nav.Verification_inspector _ | Nav.Tool_inspector _ | Nav.Exact_run_inspector _
      | Nav.File_inspector _ ) ->
      None
  | None -> (
      match m.nav.workspace with
      | Nav.Runtime -> runtime_key ~now m key
      | Nav.Keepers -> keepers_key ~now m key
      | Nav.Knowledge -> knowledge_key ~now m key
      | Nav.Work -> work_key m key
      | Nav.Infra | Nav.Pulse -> None)

let dispatch_contextual_hotkey ~now (m : Model.t) event =
  let event = Keymap.replay_ime_event event in
  if Sidebar_layout.sidebar_has_focus m then (m, [])
  else if Update_key_text.holds_ctrl "e" event then
    Update_actions.execute_action ~now m Keymap.Open_external_editor
  else
    match key_of_event event with
    | None -> (m, [])
    | Some (Letter ".") when Option.is_some (Memory_diagram.active_memory_scope_rect m) ->
        Memory_diagram_open.open_memory_diagram ~now ~kind:Knowledge_state.Diagram_pele_card m
    | Some ((Letter _ | Alt _) as key) ->
        Option.value (screen_key ~now m key) ~default:(m, [])

(* [Keymap.dispatch] does not see the screen. A bare [R] is bound to the
   wardrobe request, which does nothing without a wardrobe. Left alone, it
   would end the key there and the [R] of the Runtime skills and lanes, in
   [dispatch_contextual_hotkey], would never run. *)
let dispatch_keymap_on_screen (m : Model.t) norm =
  match Keymap.dispatch ~scope_chain:(Pane_focus.focus_scope_chain m) norm with
  | Some act
    when Keymap.equal_action act Keymap.Draft_wardrobe_request
         && Option.is_none (Update_action_reads.active_wardrobe_target m) ->
      None
  | (Some _ | None) as dispatched -> dispatched
