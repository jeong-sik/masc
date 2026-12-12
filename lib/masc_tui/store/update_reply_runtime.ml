open Masc_tui_core
open Masc_tui_protocol

type form =
  | Lane_create
  | Lane_edit of string
  | Lane_delete of string
  | Preset
  | Routing
  | Declaration
  | Addon_action
  | Browser

(* Keep the mapping exhaustive in one place. Lane replies identify
   an operation and an ID. Only pending lane forms can settle. *)
let matches form kind =
  match form, kind with
  | Lane_create, Nav.Runtime_lane_create
  | Preset, Nav.Preset_create_form
  | Routing, (Nav.Default_route_edit | Nav.Lane_rename_form _)
  | Declaration, Nav.Addon_decl_form _
  | Addon_action, Nav.Addon_act_form _
  | Browser, Nav.Browser_interact_form _ -> true
  | Lane_edit id, Nav.Runtime_lane_edit { lane_id; _ }
  | Lane_delete id, Nav.Runtime_lane_delete { lane_id; _ } ->
      String.equal id lane_id
  | (Lane_create | Lane_edit _ | Lane_delete _ | Preset | Routing
    | Declaration | Addon_action | Browser),
    ( Nav.Runtime_lane_create | Nav.Runtime_lane_edit _ | Nav.Runtime_lane_delete _
      | Nav.Btw_query | Nav.Default_route_edit | Nav.Lane_rename_form _
      | Nav.Addon_decl_form _ | Nav.Addon_act_form _ | Nav.Browser_interact_form _
      | Nav.Gate_reject _ | Nav.Verification_reject _ | Nav.Harness_overrule _
      | Nav.Task_cancel _ | Nav.Goal_drop _ | Nav.Schedule_form | Nav.Connector_form
      | Nav.Repo_add_form | Nav.Board_new_post | Nav.Board_goal_proposal
      | Nav.Goal_confirmation_proof | Nav.Memory_act_form | Nav.Wiki_edit_form
      | Nav.Fusion_launch_form | Nav.Runtime_assign_form | Nav.Setup_account_key_form
      | Nav.Setup_login_start_form | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _ | Nav.Ma_provider_verify_form _
      | Nav.Ma_keeper_create_form | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _ | Nav.Board_comment _ | Nav.Github_token_form _
      | Nav.Code_finder_form | Nav.Skill_create_form | Nav.Preset_create_form
      | Nav.Skill_edit_form _ | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _ | Nav.Runtime_param_set_form _
      | Nav.Tool_execute_form _ | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _ | Nav.Keeper_operator_note_form _
      | Nav.Discord_reply_form _ | Nav.Code_search_form | Nav.Task_create_form
      | Nav.Task_transition_form _ | Nav.Task_link_goal _ | Nav.Goal_upsert_form _
      | Nav.Board_delete_post _ | Nav.Keeper_lifecycle_form _
      | Nav.Keeper_purge_confirm _ | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _ | Nav.Addon_invoke_action _
      | Nav.Setup_login_input_form _ ) -> false

let close form (m : Model.t) =
  if Option.exists (fun (modal : Model.inline_modal_state) -> matches form modal.kind) m.inline_modal
  then { m with nav = { m.nav with overlay = None }; inline_modal = None }
  else m

let form_error form detail (m : Model.t) =
  match m.inline_modal with
  | Some modal when matches form modal.kind ->
      { m with inline_modal = Some { modal with submitting = false; error = Some detail } }
  | Some _ | None -> m

let fail ~now ~source ~context form err m =
  let detail = Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err) in
  let next, cmds =
    Update_incident.record_http_incident ~now ~source ~context err (form_error form detail m)
  in
  Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next, cmds

let lane_success ~now ~lane_id ~operation ~form ~deleting ~submitting (m : Model.t) =
  let leave_detail =
    deleting && m.nav.zoomed
    && Nav.equal_workspace m.nav.workspace Nav.Runtime
    && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_failover_lanes
  in
  let nav =
    let nav0 =
      if leave_detail then { m.nav with zoomed = false; pre_zoom_pane_index = None }
      else m.nav
    in
    if not submitting then nav0
    else
      match nav0.overlay with
      | Some (Nav.Inline_action k) when matches form k ->
          { nav0 with overlay = nav0.return_overlay; return_overlay = None }
      | Some
          ( Nav.Inline_action _
          | Nav.Palette
          | Nav.Account
          | Nav.Settings _
          | Nav.Incidents
          | Nav.Queue_context _
          | Nav.Ask_answer
          | Nav.Help
          | Nav.System_gate _ )
      | None ->
          nav0
  in
  let infra = if leave_detail then { m.infra with show_raw_json = false } else m.infra in
  let inline_modal = if submitting then None else m.inline_modal in
  let toast_msg =
    match operation with
    | `Create ->
        Say.make
          ~ko:("레인 생성 완료: " ^ lane_id)
          ~en:("Lane created: " ^ lane_id)
    | `Update ->
        Say.make
          ~ko:("레인 후보 업데이트 완료: " ^ lane_id)
          ~en:("Lane updated: " ^ lane_id)
    | `Delete ->
        Say.make
          ~ko:("레인 삭제 완료: " ^ lane_id)
          ~en:("Lane deleted: " ^ lane_id)
  in
  let next =
    { m with nav; infra; inline_modal }
    |> Model.with_toast ~now ~level:Model.Toast_success toast_msg
  in
  ( next
  , [
      Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
      Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
      Cmd.Http_get
        { epoch = m.epoch; req = Cmd.Get_runtime_probe { force = false } };
    ] )

let lane_failure ~now ~lane_id ~operation ~form ~submitting err m =
  let is_conflict =
    match err with
    | Msg.Http_error { status = 409; _ } -> true
    | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
    | Msg.Decode_error _ ->
        false
  in
  let detail =
    if is_conflict then
      "Revision conflict (409): runtime.toml changed; refresh and retry ("
      ^ Msg.http_error_detail err ^ ")"
    else Msg.http_error_detail err
  in
  let m = if submitting then form_error form detail m else m in
  let ctx_say =
    match operation with
    | `Create ->
        Say.make
          ~ko:("레인 생성: " ^ lane_id)
          ~en:("Create lane: " ^ lane_id)
    | `Update ->
        Say.make
          ~ko:("레인 편집: " ^ lane_id)
          ~en:("Edit lane: " ^ lane_id)
    | `Delete ->
        Say.make
          ~ko:("레인 삭제: " ^ lane_id)
          ~en:("Delete lane: " ^ lane_id)
  in
  let next, inc_cmds =
    Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "lanes")
      ~context:ctx_say err m
  in
  let refresh_cmds =
    if is_conflict then
      [
        Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
        Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
      ]
    else []
  in
  ( Model.with_toast ~now ~level:Model.Toast_error
      (Msg.http_error_summary err) next
  , inc_cmds @ refresh_cmds )

let lane ~now ~lane_id ~operation result (m : Model.t) =
  let form, deleting =
    match operation with
    | `Create -> Lane_create, false
    | `Update -> Lane_edit lane_id, false
    | `Delete -> Lane_delete lane_id, true
  in
  let submitting =
    Option.exists (fun (modal : Model.inline_modal_state) ->
      modal.submitting && matches form modal.kind) m.inline_modal
  in
  match result with
  | Ok () -> lane_success ~now ~lane_id ~operation ~form ~deleting ~submitting m
  | Error err -> lane_failure ~now ~lane_id ~operation ~form ~submitting err m

let preset ~now ~label result (m : Model.t) =
  match result with
  | Error err -> fail ~now ~source:Health.Source_client_http ~context:label Preset err m
  | Ok () ->
      let runtime =
        {
          m.runtime with
          presets_listing = Observed.invalidate m.runtime.presets_listing;
          preset_detail = Observed.absent;
        }
      in
      ( close Preset { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_presets } ] )

let routing ~now ~label result (m : Model.t) =
  match result with
  | Error err ->
      fail ~now ~source:(Health.Source_runtime "routing") ~context:label Routing err m
  | Ok () ->
      let runtime =
        {
          m.runtime with
          runtime_resolved = Observed.invalidate m.runtime.runtime_resolved;
          runtime_config_raw = Observed.invalidate m.runtime.runtime_config_raw;
        }
      in
      let refetch =
        [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
        ]
      in
      ( close Routing { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      , refetch )

let declaration ~now ~file_name result (m : Model.t) =
  match result with
  | Error err ->
      let context =
        Say.make ~ko:("애드온 선언 저장: " ^ file_name)
          ~en:("Save addon declaration: " ^ file_name)
      in
      fail ~now ~source:(Health.Source_runtime "addons") ~context Declaration err m
  | Ok (doc : Wire_runtime.addon_declaration_document) ->
      let runtime =
        Runtime_store.apply_addon_declaration_doc ~observed_at:now
          ~source_path:doc.source_path doc m.runtime
      in
      let runtime =
        {
          runtime with
          lane_addons = Observed.invalidate runtime.lane_addons;
        }
      in
      let toast =
        Say.make ~ko:("애드온 선언 저장 완료: " ^ file_name)
          ~en:("Addon declaration saved: " ^ file_name)
      in
      ( close Declaration { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )

let addon_action ~now result (m : Model.t) =
  match result with
  | Error err ->
      let context = Say.make ~ko:"애드온 액션 실행" ~en:"Addon action" in
      fail ~now ~source:(Health.Source_runtime "addons") ~context Addon_action err m
  | Ok recp ->
      let runtime =
        Runtime_store.apply_addon_action_receipt ~observed_at:now recp m.runtime
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "애드온 액션 접수: %s [%s]" recp.request_id recp.state)
          ~en:
            (Printf.sprintf "Addon action receipt: %s [%s]" recp.request_id
               recp.state)
      in
      ( close Addon_action { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )

let browser ~now ~label result (m : Model.t) =
  match result with
  | Error err ->
      fail ~now ~source:(Health.Source_runtime "browser") ~context:label Browser err m
  | Ok (recp : Wire_runtime.browser_op_receipt) ->
      let runtime = Runtime_store.apply_browser_op_receipt ~observed_at:now recp m.runtime in
      let next, level, toast =
        if recp.ok then close Browser m, Model.Toast_success, label
        else
          let clean =
            Chat_transcript.scrub_secrets_in_text
              (Option.value ~default:recp.summary recp.error)
          in
          ( form_error Browser clean m
          , Model.Toast_warning
          , Say.make ~ko:("브라우저 오류: " ^ clean) ~en:("Browser error: " ^ clean) )
      in
      Model.with_toast ~now ~level toast { next with runtime }, []
