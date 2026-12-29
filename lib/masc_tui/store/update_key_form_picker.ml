open Masc_tui_core
open Masc_tui_protocol

(* Round the ends, and to the first choice from a value that is none of them. *)
let next_choice choices ~delta current =
  match List.find_index (String.equal current) choices with
  | None -> List.nth_opt choices 0
  | Some index ->
      let count = List.length choices in
      List.nth_opt choices ((index + delta + count) mod count)

let fill modal value =
  Modal_form.modal_update_active_field (Fun.const value) modal

let target_ids (m : Model.t) modal ~connector_id =
  match Modal_form.connector_form_names_scope modal with
  | None -> []
  | Some scope ->
      Runtime_connectors_store.connector_target_names ~connector_id ~scope
        m.runtime
      |> List.map (fun (name : Wire_connectors.connector_name_mapping) ->
             name.id)

let picked_from ids value = String.equal value "" || List.mem value ids

(* The channel follows the connector, unless it was typed by hand. *)
let pick_connector ~delta (m : Model.t) modal current =
  let connectors =
    Runtime_connectors_store.bindable_connectors m.runtime
    |> List.map (fun (row : Wire_connectors.connector_row) -> row.connector_id)
  in
  next_choice connectors ~delta current
  |> Option.map (fun connector_id ->
         let form : Model.inline_modal_state = fill modal connector_id in
         let old_ids = target_ids m modal ~connector_id:current in
         let first_id =
           match target_ids m modal ~connector_id with
           | first :: _ -> first
           | [] -> ""
         in
         let follow (field : Model.modal_form_field) =
           if
             String.equal field.key "channel"
             && picked_from old_ids (String.trim field.value)
           then { field with value = first_id }
           else field
         in
         { form with fields = List.map follow form.fields })

let pick_delivery ~delta (m : Model.t) (modal : Model.inline_modal_state)
    current =
  match Discord_reply_store.cycle_delivery ~delta current with
  | Some next -> fill modal next
  | None ->
      (* A value typed by hand is not turned into another one. It is reported
         and kept. *)
      let error =
        Say.resolve m.lang Discord_reply_draft.discord_reply_unknown_delivery
      in
      { modal with error = Some error }

let pick_check ~delta (m : Model.t) modal ~integration_id ~key current =
  match
    Account_check_form.to_choose
      (Account_store.offer_of ~integration_id m.account)
  with
  | Error (_ : Say.t) -> None
  | Ok models ->
      next_choice (Account_check_form.choices ~models ~key modal) ~delta current
      |> Option.map (fun next ->
             Account_check_form.choose ~models ~key next modal)

let step_field ~delta (m : Model.t) (modal : Model.inline_modal_state)
    (field : Model.modal_form_field) =
  let value = String.trim field.value in
  let pick choices current =
    Option.map (fill modal) (next_choice choices ~delta current)
  in
  match (modal.kind, field.key) with
  | Nav.Connector_form, "connector" -> pick_connector ~delta m modal value
  | Nav.Connector_form, "kind" ->
      let current =
        match Modal_form.connector_form_names_scope modal with
        | Some Wire_connectors.Channel_names -> "channel"
        | Some Wire_connectors.Server_names -> "server"
        | Some Wire_connectors.Person_names | None -> value
      in
      pick
        (if Modal_form.connector_form_allows_server modal then
           [ "channel"; "server" ]
         else [ "channel" ])
        current
  | Nav.Connector_form, "channel" ->
      let connector_id = Modal_form.modal_field_value ~key:"connector" modal in
      let ids = target_ids m modal ~connector_id in
      if picked_from ids value then pick ids value else None
  | Nav.Task_transition_form _, "task_action" ->
      pick
        [ "claim"; "start"; "release"; "submit_for_verification" ]
        (String.lowercase_ascii value)
  | Nav.Goal_upsert_form goal_id, "goal_measure_kind" ->
      let kinds = [ "done_when"; "count"; "quantity" ] in
      (* A blank kind leaves the measure of a Goal that exists as it is. *)
      pick
        (if Option.is_some goal_id then "" :: kinds else kinds)
        (String.lowercase_ascii value)
  | Nav.Keeper_lifecycle_form _, "lifecycle_action" ->
      pick
        [ "boot"; "pause"; "resume"; "shutdown"; "reset" ]
        (String.lowercase_ascii value)
  | Nav.Addon_decl_form { mode = `Create; _ }, key when Study_registration.is_source key ->
      pick Study_registration.switches value
  | Nav.Addon_invoke_action { action_selector; _ }, "addon_action_name" ->
      pick (List.map fst (Nav.addon_action_options action_selector)) value
  | Nav.Ma_keeper_create_form, key when String.equal key Modal_form.personal_activation_key ->
      (* A repeated arrow stays on the same choice. Wrapping left from the
         default would enable automatic turns on the owner's account. *)
      let module Mode = Wire_personal_keepers.Activation in
      if delta = -1 then Some (fill modal (Mode.to_string Mode.On_demand))
      else if delta = 1 then Some (fill modal (Mode.to_string Mode.Autonomous))
      else None
  | Nav.Ma_keeper_assign_form _, "ma_runtime_id" ->
      pick
        (Account_store.all_runtimes m.account
        |> List.map (fun (runtime : Wire_account.provider_runtime) ->
               runtime.runtime_id))
        value
  | Nav.Discord_reply_form _, key -> (
      match Discord_reply_store.field_of_key key with
      | Some Discord_reply_store.Delivery ->
          Some (pick_delivery ~delta m modal value)
      | Some Discord_reply_store.Content | None -> None)
  | Nav.Ma_provider_verify_form { integration_id; _ }, key ->
      pick_check ~delta m modal ~integration_id ~key value
  | ( ( Nav.Connector_form
      | Nav.Task_transition_form _
      | Nav.Goal_upsert_form _
      | Nav.Keeper_lifecycle_form _
      | Nav.Addon_invoke_action _
      | Nav.Ma_keeper_assign_form _
      | Nav.Btw_query
      | Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Goal_measure_form _
      | Nav.Schedule_form
      | Nav.Repo_add_form
      | Nav.Board_new_post
      | Nav.Board_goal_proposal
      | Nav.Goal_confirm _
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Keeper_group_create_form
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_turn_form _
      | Nav.Board_comment _
      | Nav.Board_author_form _
      | Nav.Github_token_form _
      | Nav.Code_finder_form
      | Nav.Code_search_form
      | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _
      | Nav.Keeper_operator_note_form _
      | Nav.Tool_execute_form _
      | Nav.Skill_create_form
      | Nav.Skill_edit_form _
      | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
      | Nav.Preset_create_form
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
      | Nav.Task_create_form
      | Nav.Task_link_goal _
      | Nav.Board_delete_post _
      | Nav.Keeper_purge_confirm _
      | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _
      | Nav.Setup_login_input_form _ )
    , _ ) ->
      None

let step ~delta m (modal : Model.inline_modal_state) =
  Option.bind
    (List.nth_opt modal.fields modal.active_field)
    (step_field ~delta m modal)
