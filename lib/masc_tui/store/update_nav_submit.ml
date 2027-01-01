open Masc_tui_core
open Result.Syntax
module Form = Update_submit_form
module Work = Update_submit_work
module Knowledge = Update_submit_knowledge
module Infra = Update_submit_infra
module Connectors = Update_submit_connectors
module Keepers = Update_submit_keepers
module Accounts = Update_submit_accounts
module Addons = Update_submit_addons
module Runtime = Update_submit_runtime

let submit ~append (form : Form.t) =
  match form.modal.kind with
  | Nav.Btw_query ->
      Ok
        (Chat_submit.start_btw_query ~now:form.now
           ~prompt:(Form.text form "prompt") form.m)
  | Nav.Gate_reject id -> Work.reject_gate form id
  | Nav.Verification_reject target -> Work.reject_verification form target
  | Nav.Harness_overrule notes_hash -> Work.overrule_harness form ~notes_hash ~append
  | Nav.Task_create_form -> Work.create_task form
  | Nav.Task_transition_form { task_id } -> Work.change_task form ~task_id
  | Nav.Task_cancel task_id -> Work.cancel_task form ~task_id
  | Nav.Task_link_goal { task_id } -> Work.link_task_to_goal form ~task_id
  | Nav.Goal_upsert_form id -> Work.save_goal form ~id
  | Nav.Goal_measure_form target -> Work.record_goal_measurement form target
  | Nav.Goal_drop goal_id -> Work.drop_goal form ~goal_id
  | Nav.Goal_confirm { goal_id } -> Work.confirm_goal form ~goal_id
  | Nav.Schedule_form -> Work.create_schedule form
  | Nav.Board_new_post -> Knowledge.post_to_board form
  | Nav.Board_goal_proposal -> Knowledge.propose_goal form
  | Nav.Board_author_form { post_id; node_id; revision; action } ->
      Knowledge.author_change form ~post_id ~node_id ~revision ~action
  | Nav.Board_comment { post_id; parent_id } ->
      Knowledge.comment form ~post_id ~parent_id
  | Nav.Board_delete_post { post_id; node_id; title = _ } ->
      Knowledge.delete_post form ~post_id ~node_id
  | Nav.Memory_act_form -> Knowledge.recover_memory form
  | Nav.Wiki_edit_form -> Knowledge.save_wiki_page form
  | Nav.Repo_add_form -> Infra.add_repository form
  | Nav.Code_finder_form -> Infra.open_file form
  | Nav.Code_search_form -> Infra.search_code form
  | Nav.Connector_form -> Connectors.bind form
  | Nav.Discord_reply_form _ -> Connectors.reply_on_discord form
  | Nav.Keeper_lifecycle_form { keeper } ->
      Keepers.change_lifecycle form ~keeper
  | Nav.Keeper_purge_confirm { keeper } -> Keepers.purge form ~keeper
  | Nav.Keeper_control_confirm { keeper; action } ->
      Keepers.control form ~keeper action
  | Nav.Keeper_clear_form keeper -> Keepers.clear_conversation form ~keeper
  | Nav.Keeper_operator_note_form keeper ->
      Keepers.write_operator_note form ~keeper
  | Nav.Github_token_form keeper -> Keepers.save_github_token form ~keeper
  | Nav.Ma_provider_login_form -> Accounts.start_login form
  | Nav.Ma_provider_key_add_form -> Accounts.add_key form
  | Nav.Ma_provider_key_replace_form { provider_account_id; integration_id = _ }
    ->
      Accounts.replace_key form ~provider_account_id
  | Nav.Ma_provider_key_remove_confirm
      { provider_account_id; integration_id = _ } ->
      Accounts.remove_key form ~provider_account_id
  | Nav.Ma_provider_verify_form { provider_account_id; integration_id } ->
      Accounts.check form ~provider_account_id ~integration_id
  | Nav.Keeper_group_create_form -> Keepers.create_group form
  | Nav.Ma_keeper_create_form -> Accounts.create_keeper form
  | Nav.Ma_keeper_assign_form { keeper_id } ->
      Accounts.connect_model form ~keeper_id
  | Nav.Ma_keeper_turn_form { keeper_id; expected_conversation_id } ->
      Accounts.send_turn form ~keeper_id ~expected_conversation_id
  | Nav.Addon_attach_form -> Addons.attach form
  | Nav.Addon_detach_confirm { target; title = _ } ->
      Addons.detach form ~target
  | Nav.Addon_invoke_action { instance_id; action_selector } ->
      Addons.invoke_action form ~instance_id ~action_selector
  | Nav.Addon_act_form { instance_id; expected_incarnation } ->
      Addons.act form ~instance_id ~expected_incarnation
  | Nav.Addon_decl_form { file_name; mode; expected_source_revision } ->
      Addons.save_declaration form ~file_name ~mode ~expected_source_revision
  | Nav.Browser_interact_form { client_id; tab_id; expected_url } ->
      Addons.interact_with_browser form ~client_id ~tab_id ~expected_url
  | Nav.Setup_login_input_form { login_id } ->
      Runtime.answer_login form ~login_id
  | Nav.Tool_execute_form { tool_name; args_json = _ } ->
      Runtime.call_tool form ~tool_name
  | Nav.Skill_create_form -> Runtime.create_skill form
  | Nav.Skill_edit_form { reference } -> Runtime.save_skill form ~reference
  | Nav.Skill_delete_confirm { reference } ->
      Runtime.delete_skill form ~reference
  | Nav.Prompt_override_form _ -> Runtime.override_prompt form
  | Nav.Preset_create_form -> Runtime.create_preset form

let submit_with ~now send (m : Model.t) =
  match m.inline_modal with
  | None -> (m, [])
  | Some modal when modal.submitting || Option.is_some modal.note_prefill_id ->
      (m, [])
  | Some modal -> (
      match Rbac_policy.decide_inline_action m.auth_session modal.kind with
      | Rbac.Denied reason ->
          let nav = { m.nav with overlay = None; return_overlay = None } in
          Notice.denied ~now reason { m with nav; inline_modal = None }
      | Rbac.Allowed ->
          let form = { Form.now; modal; m } in
          let sent =
            let* () = Form.required_fields_filled form in
            send form
          in
          Result.fold sent ~ok:Fun.id ~error:(Form.refuse form))

let submit_inline_modal ~now m = submit_with ~now (submit ~append:false) m

let append_harness_judgment ~now (m : Model.t) =
  let recovery = Option.bind m.inline_modal
      (fun (modal : Model.inline_modal_state) -> modal.correction_recovery) in
  match recovery with
  | Some (Model.Reviewed_label _) -> submit_with ~now (submit ~append:true) m
  | Some (Model.Checking_label _) | None -> (m, [])

let publish_direct ~now m = submit_with ~now Knowledge.publish_direct m
