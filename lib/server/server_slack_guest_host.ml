(* See the interface. *)

module Line = Keeper_slack_guest_inbox_line
module Conversation = Keeper_slack_guest_conversation
module Message = Server_slack_guest_message
module Access = Slack_sender_access
module Gate = Server_slack_sender_gate

let ( let* ) = Result.bind

let recheck (received : Line.received) : Message.recheck =
  let { Conversation.engine_name; team_id; channel_id; thread; sender; _ } = received.conversation in
  let { Conversation.team = sender_team; user = sender_user } = sender in
  let sender_team_id = Some (Authz_types.Slack_team_id.to_string sender_team) in
  let place =
    match thread with
    | Conversation.Direct_message -> Access.Direct_message (Some team_id)
    | Conversation.Thread (_ : string) -> Access.Channel { team_id = Some team_id; channel_id }
  in
  let environment = Runtime_account_access.keeper_access_environment () in
  let decision =
    Access.decide
      environment
      ~keeper:engine_name
      ~sender_team_id
      ~sender_user_id:(Authz_types.Slack_user_id.to_string sender_user)
      ~place
  in
  match decision with
  | Access.Zone_uncertain uncertain -> Message.Undecided (Authz_zone.uncertain_to_string uncertain)
  | Access.No_access_environment -> Message.Undecided "the process published no access to judge with"
  | Access.Wrong_installation ->
    (match Slack_apps.open_keeper_bot ~keeper_name:engine_name with
     | None -> Message.Undecided "the Keeper app is unavailable"
     | Some _ -> Message.Refused { notice = None; detail = Access.decision_code decision })
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Test_operator
  | Access.Guest { grant = _; linked = _ }
  | Access.Not_linked
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Guest_refused { linked = _; refusal = _ } ->
    let asked = Gate.asked ~environment ~keeper_name:engine_name ~sender_team_id ~place in
    let verdict = Gate.verdict ~path:Gate.Turn ~asked decision in
    (match verdict with
     | Gate.Guest_admitted grant ->
       (match Slack_apps.open_keeper_bot ~keeper_name:engine_name with
        | None -> Message.Undecided "the Keeper app is unavailable"
        | Some (bot, _) ->
          let same_grant = Authz_types.Slack_guest_grant_id.equal grant received.grant_id in
          if Connector_laws.permit_delivery (Access.role decision)
               (String.equal bot.team_id team_id) (Isolated_answer same_grant)
          then Message.Still_admitted
          else Message.Refused { notice = None; detail = "the guest grant or workspace changed" })
     | Gate.Admitted ->
       Message.Refused { notice = None; detail = "the admitted guest grant changed" }
     | Gate.Turned_away { notice = _; receipt = _ } ->
       Message.Refused
         { notice = Server_slack_guest_notice.turned_away verdict
         ; detail = Access.decision_code decision
         })
;;

(* The Keeper's instructions as its turns read them: the persisted meta with
   the profile laid over it. *)
let persona ~state ~engine_name =
  let config = Mcp_server.workspace_config state in
  match Keeper_meta_store.read_meta config engine_name with
  | Error detail -> Error (Message.Persona_unreadable detail)
  | Ok None -> Error (Message.Persona_unreadable "the Keeper has no meta")
  | Ok (Some entry_meta) ->
    (match
       Keeper_unified_turn_pre_dispatch.turn_profile_and_meta
         ~base_path:config.Workspace.base_path
         ~entry_meta
     with
     | Error error -> Error (Message.Persona_unreadable (Agent_core.Error.to_string error))
     | Ok (profile_defaults, meta) ->
       Ok (Keeper_unified_prompt.effective_instructions ~meta ~profile_defaults ()))
;;

let resolve_host ~state ~engine_name =
  let named guest_host =
    match Keeper_meta_contract.runtime_route_of_keeper_name engine_name with
    | None -> Error (Message.No_guest_host "the Keeper has no runtime assigned")
    | Some runtime_id ->
      let* persona = persona ~state ~engine_name in
      Ok { Message.host = guest_host; runtime_id; persona }
  in
  match Runtime_account_access.engine_keeper_admission engine_name with
  | Runtime_account_access.Registered_operator_keeper ->
    named (Keeper_slack_guest_walk_parts.operator_host ~keeper_name:engine_name)
  | Runtime_account_access.Active_person_keeper { owner; keeper_id; runtime_assigned = _ } ->
    named (Keeper_turn_driver.Person_host { owner; keeper_id; engine_name })
  | Runtime_account_access.Owner_disabled { owner = _; keeper_id = _ } ->
    Error (Message.No_guest_host "the owner of the Keeper is disabled")
  | Runtime_account_access.Unregistered_keeper ->
    Error (Message.No_guest_host "no Keeper of this engine name is registered")
  | Runtime_account_access.Authz_uncertain ->
    Error (Message.Host_undecided "the authorization zone is uncertain")
;;
