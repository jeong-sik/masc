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
      | Nav.Task_cancel _ | Nav.Goal_drop _ | Nav.Goal_measure_form _
      | Nav.Schedule_form | Nav.Connector_form
      | Nav.Repo_add_form | Nav.Board_new_post | Nav.Board_goal_proposal
      | Nav.Goal_confirm _ | Nav.Memory_act_form | Nav.Wiki_edit_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _ | Nav.Ma_provider_verify_form _
      | Nav.Keeper_group_create_form
      | Nav.Ma_keeper_create_form | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _ | Nav.Board_comment _ | Nav.Board_author_form _
      | Nav.Github_token_form _
      | Nav.Code_finder_form | Nav.Skill_create_form | Nav.Preset_create_form
      | Nav.Skill_edit_form _ | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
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
  let detail = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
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
        Say.make ~ko:("Add-on 선언 저장: " ^ file_name)
          ~en:("Save addon declaration: " ^ file_name)
      in
      fail ~now ~source:(Health.Source_runtime "addons") ~context Declaration err m
  | Ok ({ document; durability; owner_recheck_required } : Wire_lane_addons.addon_declaration_receipt) ->
      let runtime =
        Runtime_addons_store.apply_addon_declaration_doc ~observed_at:now
          ~source_path:document.source_path document m.runtime
      in
      let runtime =
        {
          runtime with
          lane_addons = Observed.invalidate runtime.lane_addons;
        }
      in
      let ko = "Add-on 선언 저장 완료 · " ^ file_name
        ^ (if owner_recheck_required then " · 현재 파일과 소유자를 다시 확인하세요" else "") in
      let en = "Add-on declaration saved · " ^ file_name
        ^ (if owner_recheck_required then " · Check the current file and its owner" else "") in
      let level, toast =
        match durability with
        | Wire_lane_addons.Declaration_durable ->
            (if owner_recheck_required then Model.Toast_warning else Model.Toast_success), Say.make ~ko ~en
        | Wire_lane_addons.Declaration_unconfirmed detail ->
            let detail = Chat_secrets.scrub_secrets_in_text detail in
            ( Model.Toast_warning
            , Say.make
                ~ko:
                  (ko ^ " · 디스크에 남았는지는 확인하지 못했습니다: " ^ detail)
                ~en:
                  (en ^ " · Whether it reached the disk is not known: "
                 ^ detail) )
      in
      ( close Declaration { m with runtime }
        |> Model.with_toast ~now ~level toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )

let addon_action ~now result (m : Model.t) =
  match result with
  | Error err ->
      let context = Say.make ~ko:"Add-on 액션 실행" ~en:"Add-on action" in
      fail ~now ~source:(Health.Source_runtime "addons") ~context Addon_action err m
  | Ok recp ->
      let runtime =
        Runtime_addons_store.apply_addon_action_receipt ~observed_at:now recp m.runtime
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "Add-on 액션 접수: %s [%s]" recp.request_id recp.state)
          ~en:
            (Printf.sprintf "Add-on action receipt: %s [%s]" recp.request_id
               recp.state)
      in
      ( close Addon_action { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )

let browser ~now ~label result (m : Model.t) =
  match result with
  | Error err ->
      fail ~now ~source:(Health.Source_runtime "browser") ~context:label Browser err m
  | Ok (recp : Wire_browser_lane.browser_op_receipt) ->
      let runtime = Runtime_browser_store.apply_browser_op_receipt ~observed_at:now recp m.runtime in
      let next, level, toast =
        if recp.ok then close Browser m, Model.Toast_success, label
        else
          let clean =
            Chat_secrets.scrub_secrets_in_text
              (Option.value ~default:recp.summary recp.error)
          in
          ( form_error Browser clean m
          , Model.Toast_warning
          , Say.make ~ko:("브라우저 오류: " ^ clean) ~en:("Browser error: " ^ clean) )
      in
      Model.with_toast ~now ~level toast { next with runtime }, []
