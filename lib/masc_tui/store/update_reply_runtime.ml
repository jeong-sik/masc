open Masc_tui_core
open Masc_tui_protocol

type form =
  | Preset
  | Declaration
  | Browser

(* Keep the mapping exhaustive in one place. *)
let matches form kind =
  match form, kind with
  | Preset, Nav.Preset_create_form
  | Declaration, Nav.Addon_decl_form _
  | Browser, Nav.Browser_interact_form _ -> true
  | (Preset | Declaration | Browser),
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

let addon_action ~now ~instance_id ~request_id ~submission_id ~operation
    (result : (Wire_lane_addons.addon_action_receipt, Msg.http_error) result) (m : Model.t) =
  let result = match result with
    | Ok receipt when List.exists (fun (item : Runtime_state.pending_action) ->
        String.equal item.worker instance_id && String.equal item.request request_id
        && not (Agent_core_sha256.equal item.input receipt.action_digest)) m.runtime.addon_pending_actions ->
        Error (Msg.Decode_error "The Add-on receipt identifies different input")
    | (Ok _ | Error _) as answer -> answer
  in
  (* A GET refusal or a lost reply says nothing about whether the original
     POST took effect. No later lookup can turn either into a fresh POST. *)
  let resolved = match result with
    | Ok { state = (Confirmed | Failed_before_effect); _ } -> true
    | Ok { state = (Queued | Running | Outcome_unknown); _ } -> false
    | Error (Msg.Http_error { status = (400 | 401 | 403 | 404 | 409 | 422); _ }) -> operation = `Post
    | Error (Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _) -> false in
  let runtime =
    if not resolved then m.runtime else
      { m.runtime with addon_pending_actions =
          List.filter (fun (item : Runtime_state.pending_action) ->
            not (String.equal item.worker instance_id && String.equal item.request request_id))
            m.runtime.addon_pending_actions }
  in
  let own_form = match m.inline_modal with
    | Some modal -> modal.submitting && Int.equal modal.submission_id submission_id
    | None -> false in
  let current = runtime.addon_action_visit = Some submission_id in
  let finish m error =
    if not own_form then m else
    match error, m.Model.inline_modal with
    | Some detail, Some modal ->
        { m with inline_modal = Some { modal with submitting = false; error = Some detail } }
    | None, Some _ ->
        { m with nav = { m.nav with overlay = m.nav.return_overlay; return_overlay = None }; inline_modal = None }
    | _, None -> m
  in
  match result with
  | Error err ->
      let detail = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
      let message =
        if resolved then detail else
          Say.resolve m.lang (Say.make
            ~ko:(Printf.sprintf "결과 미확인 · %s · 같은 입력은 기존 요청만 조회합니다. %s" request_id detail)
            ~en:(Printf.sprintf "Result unverified · %s · Repeating the input checks this request. %s" request_id detail)) in
      let next = finish { m with runtime } (Some message) in
      let context = Say.make ~ko:"Add-on 작업 확인" ~en:"Add-on action receipt" in
      let next, cmds = Update_incident.record_http_incident ~now ~source:(Health.Source_runtime "addons") ~context err next in
      if not current then next, cmds else
        Model.with_toast ~now ~level:Model.Toast_error (Say.make ~ko:message ~en:message) next, cmds
  | Ok receipt ->
      let runtime = if current then Runtime_addons_store.apply_addon_action_receipt ~observed_at:now receipt runtime else runtime in
      let state = Wire_lane_addons.action_state_name receipt.state in
      let label = Printf.sprintf "%s · %s" request_id state in
      let level, issue = match receipt.state with
        | Confirmed -> Model.Toast_success, None
        | Queued | Running -> Model.Toast_info, None
        | Failed_before_effect -> Model.Toast_error, Some label
        | Outcome_unknown -> Model.Toast_warning, Some label in
      let next = finish { m with runtime } issue in
      let next = if current then Model.with_toast ~now ~level (Say.make ~ko:label ~en:label) next else next in
      let cmds = match operation with
        | `Post -> [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ]
        | `Lookup -> [] in
      next, cmds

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
