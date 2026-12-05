open Masc_tui_core
open Masc_tui_protocol
open Update_action_reads

let open_custom_inline_modal ?setup_key_scope_id ~(kind : Nav.inline_action_kind) (m : Model.t)
    (fields : Model.modal_form_field list) =
  let modal = { (Model.inline_modal_for kind) with fields; setup_key_scope_id } in
  (* A form opened from the account overlay returns to it, as
     [Update_nav.open_inline_modal] does. *)
  let return_overlay =
    if Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account) then
      Some Nav.Account
    else None
  in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Model.modal_active_field_value modal);
    }
  in
  let drafts =
    m.drafts |> Drafts.set_focus false |> Update_nav.clear_btw_if_leaving m
  in
  let config = Config_store.cancel_edit_field m.config in
  ({ m with nav; drafts; config; inline_modal = Some modal }, [])

let open_goal_confirmation_proof_modal (m : Model.t) ~(goal_id : string)
    ~(criterion_revision : string) =
  let m, cmds =
    open_custom_inline_modal ~kind:Nav.Goal_confirmation_proof m
    [
      {
        key = "confirm_goal_id";
        label = Say.make ~ko:"목표 ID" ~en:"Goal ID";
        value = goal_id;
        required = true;
        secret = false;
      };
      {
        key = "confirm_criterion_revision";
        label = Say.make ~ko:"기준 리비전 (criterion_revision)" ~en:"Criterion revision";
        value = criterion_revision;
        required = true;
        secret = false;
      };
      {
        key = "confirm_request_id";
        label =
          Say.make ~ko:"서버 발급 request_id (GET /goals/confirmation)"
            ~en:"Server-issued request_id (GET /goals/confirmation)";
        value = "";
        required = true;
        secret = false;
      };
      {
        key = "confirm_verification_run_id";
        label =
          Say.make ~ko:"서버 발급 verification_run_id"
            ~en:"Server-issued verification_run_id";
        value = "";
        required = true;
        secret = false;
      };
      {
        key = "confirm_operator_id";
        label =
          Say.make ~ko:"운영자 ID (expected_operator_id)"
            ~en:"Operator ID (expected_operator_id)";
        value = "";
        required = true;
        secret = false;
      };
    ]
  in
  (* The manual fields stay for operators who prefer typing the proof, but
     the authoritative values already live on the server: fetch them and let
     the reply fill the blanks, so the common path is Enter-to-confirm. *)
  let fetch =
    Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_goal_confirmation { goal_id } }
  in
  (m, cmds @ [ fetch ])

let open_memory_act_modal (m : Model.t) ~(keeper_default : string) =
  open_custom_inline_modal ~kind:Nav.Memory_act_form m
    [
      {
        key = "memory_keeper";
        label = Say.make ~ko:"대상 키퍼" ~en:"Target keeper";
        value = keeper_default;
        required = true;
        secret = false;
      };
      {
        key = "memory_act";
        label =
          Say.make ~ko:"복구 액션 (resume|adopt|restart_reading|skip_item|skip_line)"
            ~en:"Recovery act (resume|adopt|restart_reading|skip_item|skip_line)";
        value = "resume";
        required = true;
        secret = false;
      };
      {
        key = "memory_arg";
        label =
          Say.make ~ko:"인자 (observed / turn_log:line / offset)"
            ~en:"Argument (observed / turn_log:line / offset)";
        value = "";
        required = false;
        secret = false;
      };
    ]

(* The form opens only on a page held fresh: right after a save the slot
   still holds the previous revision, marked stale, until the page is read
   again. The page it opens on becomes the edit's base, so the save names the
   revision the form's text came from. *)
let open_wiki_edit_modal ~now (m : Model.t) ~(slug : string) =
  match Knowledge_store.wiki_page_for ~slug m.knowledge with
  | Observed.Value { data = d; freshness = Observed.Fresh; _ } ->
      (Model.open_wiki_edit_modal_for_detail d m, [])
  | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _ | Observed.Absent
  | Observed.Unreported | Observed.Failed _ ->
      let m =
        {
          m with
          knowledge = Knowledge_store.request_wiki_edit ~slug m.knowledge;
        }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:
               ("위키 본문을 불러오는 중입니다 (" ^ slug
              ^ ") — 불러오면 편집 창이 자동으로 열립니다")
             ~en:
               ("Loading wiki page body (" ^ slug
              ^ ") — edit modal will open once loaded"))
          m
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_wiki_page { page = slug } };
        ] )

let open_fusion_launch_modal (m : Model.t) =
  let draft = m.runtime.fusion_launch_draft in
  let keeper_default =
    match draft.keeper with
    | Some k when not (String.equal (String.trim k) "") -> k
    | Some _ | None ->
        Option.value (Update_nav.resolve_target_keeper m) ~default:""
  in
  let topo_default =
    match draft.topology with
    | Some t -> Wire_runtime.fusion_topology_to_string t
    | None -> ""
  in
  let preset_default =
    match draft.preset with
    | Some p when not (String.equal (String.trim p) "") -> p
    | Some _ | None -> (
        match Observed.to_option m.runtime.fusion_config with
        | Some cfg when not (String.equal (String.trim cfg.default_preset) "")
          ->
            cfg.default_preset
        | Some { presets = first :: _; _ } -> first.name
        | Some { presets = []; _ } | None -> "")
  in
  open_custom_inline_modal ~kind:Nav.Fusion_launch_form m
    [
      {
        key = "fusion_keeper";
        label = Say.make ~ko:"실행 키퍼" ~en:"Keeper";
        value = keeper_default;
        required = true;
        secret = false;
      };
      {
        key = "fusion_prompt";
        label = Say.make ~ko:"Fusion 프롬프트" ~en:"Fusion prompt";
        value = draft.prompt;
        required = true;
        secret = false;
      };
      {
        key = "fusion_topology";
        label =
          Say.make ~ko:"토폴로지 (선택: simple|refine|conditional|judge_of_judges)"
            ~en:"Topology (optional: simple|refine|conditional|judge_of_judges)";
        value = topo_default;
        required = false;
        secret = false;
      };
      {
        key = "fusion_preset";
        label =
          Say.make ~ko:"프리셋 (선택 · [←→] 순환)" ~en:"Preset (optional · [←→] cycle)";
        value = preset_default;
        required = false;
        secret = false;
      };
    ]

let open_runtime_lane_create_modal (m : Model.t) =
  let m1, cmds1 = Update_nav.open_inline_modal m Nav.Runtime_lane_create in
  let rev_cmds =
    match runtime_config_revision_opt m1 with
    | Some _ -> []
    | None ->
        [ Cmd.Http_get { epoch = m1.epoch; req = Cmd.Get_runtime_config_raw } ]
  in
  (m1, cmds1 @ rev_cmds)

let open_runtime_lane_edit_modal ~now (m : Model.t)
    (lane : Wire_runtime.failover_lane) =
  if String.equal lane.id "default" then
    let next, cmds = Update_nav.open_inline_modal m Nav.Default_route_edit in
    let value = String.concat ", " lane.runtime_ids in
    let inline_modal = Option.map
      (fun (modal : Model.inline_modal_state) ->
        { modal with fields = List.map
            (fun (field : Model.modal_form_field) -> { field with value }) modal.fields })
      next.inline_modal
    in
    ({ next with nav = { next.nav with modal_edit_cursor = String.length value }; inline_modal }, cmds)
  else (
  let exact_output, bare_id =
    match Wire_runtime.classify_routing_lane lane.id with
    | Wire_runtime.Route_exact bare -> (true, bare)
    | Wire_runtime.Route_default | Wire_runtime.Route_named _ ->
        (false, lane.id)
  in
  let opened_revision = runtime_config_revision_opt m in
  let kind =
    Nav.Runtime_lane_edit { lane_id = bare_id; exact_output; opened_revision }
  in
  let modal0 = Model.inline_modal_for kind in
  let seeded = String.concat ", " lane.runtime_ids in
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        if String.equal f.key "lane_candidates" then { f with value = seeded }
        else f)
      modal0.fields
  in
  let modal = { modal0 with fields } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Model.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let config = Config_store.cancel_edit_field m.config in
  let rev_cmds =
    match opened_revision with
    | Some _ -> []
    | None ->
        [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw } ]
  in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, rev_cmds))

let open_named_lane_delete_modal (m : Model.t) lane_id =
  let opened_revision = runtime_config_revision_opt m in
  let kind = Nav.Runtime_lane_delete { lane_id; opened_revision } in
  let next, cmds = Update_nav.open_inline_modal m kind in
  let revision_cmds = match opened_revision with
    | Some _ -> []
    | None -> [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw } ]
  in
  (next, cmds @ revision_cmds)

let open_runtime_lane_delete_modal ~now (m : Model.t)
    (lane : Wire_runtime.failover_lane) =
  if (not lane.declared) || not (Wire_runtime.is_named_routing_lane lane.id)
  then
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (Say.make
           ~ko:"선언된 페일오버 레인만 삭제할 수 있습니다 (합성·예약 레인은 삭제 불가)"
           ~en:"Only declared failover lanes can be deleted (synthesized/reserved routes cannot be removed)")
        m
    , [] )
  else open_named_lane_delete_modal m lane.id

let default_task_transition_action (tk : Wire_work.task) =
  match tk.status with
  | Wire_work.Todo -> "claim"
  | Wire_work.Claimed _ -> "start"
  | Wire_work.InProgress _ -> "submit_for_verification"
  | Wire_work.AwaitingVerification _ | Wire_work.Done _ | Wire_work.Cancelled _
    ->
      "release"

let open_task_transition_modal ~now (m : Model.t) (tk : Wire_work.task) =
  match tk.status with
  | Wire_work.Done _ | Wire_work.Cancelled _ ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:"완료·취소된 작업은 상태를 전환할 수 없습니다"
             ~en:"Finished or cancelled tasks cannot be transitioned")
          m
      , [] )
  | Wire_work.Todo
  | Wire_work.Claimed _
  | Wire_work.InProgress _
  | Wire_work.AwaitingVerification _ ->
      let kind = Nav.Task_transition_form { task_id = tk.id } in
      let modal0 = Model.inline_modal_for kind in
      let def_act = default_task_transition_action tk in
      let fields =
        List.map
          (fun (f : Model.modal_form_field) ->
            if String.equal f.key "task_action" then { f with value = def_act }
            else f)
          modal0.fields
      in
      let modal = { modal0 with fields } in
      let nav =
        {
          m.nav with
          overlay = Some (Nav.Inline_action kind);
          return_overlay = None;
          filter_focused = false;
          sidebar_focused = false;
          modal_edit_cursor = String.length (Model.modal_active_field_value modal);
        }
      in
      let drafts = Drafts.set_focus false m.drafts in
      let config = Config_store.cancel_edit_field m.config in
      let ask_modal =
        if Model.has_preserved_ask_return nav then m.ask_modal else None
      in
      ( { m with nav; drafts; config; inline_modal = Some modal; ask_modal }
      , [] )

let open_task_link_goal_modal ~now (m : Model.t) (tk : Wire_work.task) =
  match tk.status with
  | Wire_work.Done _ | Wire_work.Cancelled _ ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"완료·취소된 작업은 목표에 연결할 수 없습니다"
             ~en:"Finished or cancelled tasks cannot be linked to a goal")
          m
      , [] )
  | Wire_work.Todo
  | Wire_work.Claimed _
  | Wire_work.InProgress _
  | Wire_work.AwaitingVerification _ -> (
      match Wire_work.check_goal_link_assignable tk with
      | Error detail ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:("이미 목표에 연결된 작업입니다 (미연결 작업만 연결 가능): " ^ detail)
                 ~en:("Goalless tasks only: " ^ detail))
              m
          , [] )
      | Ok () ->
          Update_nav.open_inline_modal m (Nav.Task_link_goal { task_id = tk.id }))

let open_goal_upsert_modal (m : Model.t) ?(goal : Wire_work.goal option) () =
  let id_opt = Option.map (fun (g : Wire_work.goal) -> g.id) goal in
  let kind = Nav.Goal_upsert_form id_opt in
  let modal0 = Model.inline_modal_for kind in
  let modal =
    match goal with
    | None -> modal0
    | Some g ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              match f.key with
              | "goal_title" -> { f with value = g.title }
              | "goal_procedure" -> { f with value = g.procedure }
              | "goal_priority" -> { f with value = string_of_int g.priority }
              | "goal_due_date" ->
                  { f with value = Option.value g.due_date ~default:"" }
              | _ -> f)
            modal0.fields
        in
        { modal0 with fields }
  in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Model.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])

let open_board_comment_for_selected (m : Model.t) =
  match selected_board_post_for_crud m with
  | None -> (m, [])
  | Some p ->
      if
        Model.is_board_detail_active m
        && m.knowledge.thread_view = Knowledge_store.Thread_comments
      then
        match Knowledge_store.selected_thread_comment ~post_id:p.id m.knowledge with
        | Some tc ->
            Update_nav.open_inline_modal m
              (Nav.Board_comment
                 { post_id = p.id; parent_id = Some tc.comment.id })
        | None -> (m, [])
      else
        Update_nav.open_inline_modal m
          (Nav.Board_comment { post_id = p.id; parent_id = None })

let open_keeper_lifecycle_modal (m : Model.t) ~keeper ~default_action =
  let kind = Nav.Keeper_lifecycle_form { keeper } in
  let modal0 = Model.inline_modal_for kind in
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        if String.equal f.key "lifecycle_action" then
          { f with value = default_action }
        else f)
      modal0.fields
  in
  let modal = { modal0 with fields } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Model.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])

let open_addon_attach_modal ?manifest_path ?run_id (m : Model.t) =
  let kind = Nav.Addon_attach_form in
  let modal0 = Model.inline_modal_for kind in
  let manifest_path =
    match manifest_path with
    | Some _ -> manifest_path
    | None when m.runtime.addon_catalog_mode -> (
        match Runtime_store.selected_addon_catalog_entry m.runtime with
        | Some (Wire_runtime.Catalog_package { manifest_path; _ }) -> Some manifest_path
        | Some (Wire_runtime.Catalog_issue _) | None -> None)
    | None -> None
  in
  let fields =
    List.map
      (fun (field : Model.modal_form_field) ->
        match field.key, manifest_path, run_id with
        | "addon_manifest_path", Some value, _ | "addon_run_id", _, Some value ->
            { field with value }
        | _ -> field)
      modal0.fields
  in
  let modal = { modal0 with fields } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Model.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Model.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])

let open_addon_ask_modal ~now (m : Model.t) =
  let open_asks = Runtime_store.open_lane_addon_asks m.runtime in
  let selected_decl_opt =
    Option.bind (Runtime_store.selected_addon_instance m.runtime)
      (fun (inst : Wire_runtime.addon_instance) -> inst.config_declaration_id)
  in
  let chosen =
    match selected_decl_opt with
    | Some decl_id -> (
        match
          List.find_opt
            (fun (a : Wire_runtime.lane_addon_ask_row) ->
              String.equal a.declaration_id decl_id)
            open_asks
        with
        | Some a -> Some a
        | None -> List.nth_opt open_asks 0)
    | None -> List.nth_opt open_asks 0
  in
  match chosen with
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"열린 애드온 질문(Ask)이 없습니다"
             ~en:"No open lane-addon asks")
          m
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_asks { include_resolved = false } } ] )
  | Some ask_row ->
      let ask_modal = Model.ask_modal_for_lane_addon ask_row in
      let nav =
        {
          m.nav with
          overlay = Some Nav.Ask_answer;
          return_overlay = None;
          filter_focused = false;
          sidebar_focused = false;
        }
      in
      let drafts = Drafts.set_focus false m.drafts in
      let config = Config_store.cancel_edit_field m.config in
      ( { m with nav; drafts; config; inline_modal = None; ask_modal = Some ask_modal }
      , [] )

let open_harness_overrule_for_selected ~verdict ~now (m : Model.t) =
  Update_nav.open_harness_overrule_for_context ~verdict ~now m

let open_connector_form_populated (m : Model.t) =
  let connector_default =
    match Runtime_store.selected_connector m.runtime with
    | Some c -> c.connector_id
    | None -> (
        match Runtime_store.filtered_connectors m.runtime with
        | c :: _ -> c.connector_id
        | [] -> "")
  in
  let channel_default =
    match Runtime_store.connector_channel_names ~connector_id:connector_default m.runtime with
    | first :: _ -> first.id
    | [] -> ""
  in
  let keeper_default =
    Option.value (Update_nav.resolve_target_keeper m) ~default:""
  in
  let modal0 = Model.inline_modal_for Nav.Connector_form in
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        if String.equal f.key "connector" then { f with value = connector_default }
        else if String.equal f.key "channel" then { f with value = channel_default }
        else if String.equal f.key "keeper" then
          { f with value = keeper_default }
        else f)
      modal0.fields
  in
  let modal = { modal0 with fields } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action Nav.Connector_form);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Model.modal_active_field_value modal);
    }
  in
  let drafts =
    m.drafts |> Drafts.set_focus false |> Update_nav.clear_btw_if_leaving m
  in
  let config = Config_store.cancel_edit_field m.config in
  ({ m with nav; drafts; config; inline_modal = Some modal }, [])

let open_runtime_assign_modal (m : Model.t) ?(keeper_default = "")
    ?(runtime_default = "") () =
  open_custom_inline_modal ~kind:Nav.Runtime_assign_form m
    [
      {
        key = "assign_keeper";
        label =
          Say.make ~ko:"대상 키퍼 (비우거나 default 입력 시 기본 경로 변경)"
            ~en:"Target keeper (blank or 'default' sets default route)";
        value = keeper_default;
        required = false;
        secret = false;
      };
      {
        key = "assign_runtime_id";
        label =
          Say.make ~ko:"런타임 또는 레인 ID (키퍼 배정 해제 시 비움)"
            ~en:"Runtime or lane ID (leave blank to clear keeper assignment)";
        value = runtime_default;
        required = false;
        secret = false;
      };
    ]

let open_setup_account_key_modal (m : Model.t) ?(integration_default = "")
    ?expected_scope_id () =
  open_custom_inline_modal ?setup_key_scope_id:expected_scope_id
    ~kind:Nav.Setup_account_key_form m
    [
      {
        key = "setup_key_integration";
        label =
          Say.make ~ko:"프로바이더/통합 ID (예: anthropic, openai, gemini)"
            ~en:"Integration ID (e.g. anthropic, openai, gemini)";
        value = integration_default;
        required = true;
        secret = false;
      };
      {
        key = "setup_key_secret";
        label = Say.make ~ko:"API 키" ~en:"API key";
        value = "";
        required = true;
        secret = true;
      };
    ]

let open_setup_login_modal (m : Model.t) ?(integration_default = "") () =
  let integration =
    {
      Model.key = "setup_login_integration";
      label =
        Say.make ~ko:"로그인 통합 ID (claude | codex)"
          ~en:"Login integration ID (claude | codex)";
      value =
        (if String.equal (String.trim integration_default) "" then "claude"
         else integration_default);
      required = true;
      secret = false;
    }
  in
  open_custom_inline_modal ~kind:Nav.Setup_login_start_form m [ integration ]
