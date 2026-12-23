open Masc_tui_core
open Masc_tui_protocol

type form =
  | Preset
  | Declaration
  | Addon_action
  | Browser

(* Keep the mapping exhaustive in one place. *)
let matches form kind =
  match form, kind with
  | Preset, Nav.Preset_create_form
  | Declaration, Nav.Addon_decl_form _
  | Addon_action, Nav.Addon_act_form _
  | Browser, Nav.Browser_interact_form _ -> true
  | (Preset | Declaration | Addon_action | Browser),
    ( Nav.Btw_query | Nav.Addon_decl_form _ | Nav.Addon_act_form _ | Nav.Browser_interact_form _
      | Nav.Gate_reject _ | Nav.Verification_reject _ | Nav.Harness_overrule _
      | Nav.Task_cancel _ | Nav.Goal_drop _ | Nav.Schedule_form | Nav.Connector_form
      | Nav.Repo_add_form | Nav.Board_new_post | Nav.Board_goal_proposal
      | Nav.Goal_confirmation_proof | Nav.Memory_act_form | Nav.Wiki_edit_form
      | Nav.Setup_account_key_form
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
