type message =
  { person_caller : Keeper_chat_operation_payload.person_caller option
  ; dashboard_sender : Authz_types.User_id.t option
  }

type t =
  | Message of message
  | Cadence
  | Woken of Keeper_event_queue.stimulus list

let kind = function
  | Message _ -> Turn_record.Direct
  | Cadence | Woken _ -> Turn_record.Autonomous
;;

let payload (stimulus : Keeper_event_queue.stimulus) = stimulus.payload

let wake_reason = function
  | Message _ -> Keeper_registry.Chat_request
  | Cadence -> Keeper_registry.Proactive_tick
  | Woken stimuli -> Keeper_registry.Woken (List.map payload stimuli)
;;

let stimuli = function
  | Message _ | Cadence -> []
  | Woken stimuli -> stimuli
;;

let dashboard_sender = function
  | Message { dashboard_sender; person_caller = _ } -> dashboard_sender
  | Cadence | Woken _ -> None
;;

let refuse refusal = Error (Keeper_walk_owner.account_refused refusal)

let deny denial =
  refuse (Runtime_account_access.Turn_refused (Authz_keeper_turn.Denied denial))
;;

let deny_writer = function
  | Slack_turn_admission_laws.Invocation_not_allowed ->
    deny Authz_decision.Invocation_not_allowed
  | Slack_turn_admission_laws.Authorization_uncertain ->
    deny Authz_decision.Authorization_uncertain
;;

let operator_turn ~keeper_name ~chat_writer opening =
  let fleet_turn = Ok (Keeper_walk_owner.Fleet_keeper_turn { keeper_name }) in
  match opening with
  | Cadence | Woken _ -> fleet_turn
  | Message { person_caller = Some _; dashboard_sender = _ } ->
    refuse (Runtime_account_access.No_operator_keeper keeper_name)
  (* The writer the chat names, judged when the turn opened (RFC
     connector-requests-and-human-approval §3.4). A guest's turn is an operator
     turn too; only its speaker differs. *)
  | Message { person_caller = None; dashboard_sender = _ } ->
    (match Slack_turn_admission_laws.judge_operator (Lazy.force chat_writer) with
     | Slack_turn_admission_laws.Run () | Slack_turn_admission_laws.Run_guest_turn -> fleet_turn
     | Slack_turn_admission_laws.Refuse reason -> deny_writer reason)
;;

let person_keeper_turn ~owner ~keeper_id ~keeper_name ~chat_writer opening =
  let owners_turn channel stored_scope =
    Ok
      (Keeper_walk_owner.Person_keeper_turn
         { owner
         ; keeper_id
         ; engine_name = keeper_name
         ; channel
         ; stored_scope
         ; pat = Authz_types.Pat_binding.Not_pat
         })
  in
  let message_of person stored_scope =
    if Authz_types.User_id.equal owner person
    then owners_turn Authz_types.Channel.Direct stored_scope
    else deny Authz_decision.Invocation_not_allowed
  in
  let own_turn () =
    owners_turn Authz_types.Channel.Autonomous Authz_types.Authorization_scope.all
  in
  match opening with
  | Message { person_caller = Some caller; dashboard_sender = _ } ->
    message_of caller.user_id caller.stored_scope
  (* No dashboard person: a chat route names an account, which the judgment
     read when the turn opened turns into a person. Its scope is that of a
     session turn, as [admit_person_caller] gives one without a token. *)
  | Message { person_caller = None; dashboard_sender = _ } ->
    (match Slack_turn_admission_laws.judge_person (Lazy.force chat_writer) with
     | Slack_turn_admission_laws.Run person ->
       message_of person (Authz_types.Pat_binding.scope Authz_types.Pat_binding.Not_pat)
     | Slack_turn_admission_laws.Run_guest_turn ->
       Ok
         (Keeper_walk_owner.Person_keeper_guest_turn
            { owner; keeper_id; engine_name = keeper_name })
     | Slack_turn_admission_laws.Refuse reason -> deny_writer reason)
  (* The Keeper's own cadence, or a due schedule read beside an empty batch:
     the wake does not tell them apart, so a person's Keeper is kept from the
     second where the cycle is decided
     ([Keeper_world_observation.keeper_cycle_decision]). *)
  | Cadence -> own_turn ()
  | Woken (_ :: _ as stimuli)
    when List.for_all
           (fun stimulus -> Keeper_person_wake.row_opens_a_turn (payload stimulus))
           stimuli -> own_turn ()
  | Woken _ ->
    deny (Authz_decision.Channel_out_of_scope [ Authz_decision.Policy_scope ])
;;

let owner ~keeper_name ~chat_writer opening =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper ->
    operator_turn ~keeper_name ~chat_writer opening
  | Runtime_account_access.Active_person_keeper { owner; keeper_id; runtime_assigned = _ } ->
    person_keeper_turn ~owner ~keeper_id ~keeper_name ~chat_writer opening
  | Runtime_account_access.Owner_disabled _ ->
    deny (Authz_decision.Principal_inactive Authz_decision.Owner)
  | Runtime_account_access.Unregistered_keeper ->
    refuse (Runtime_account_access.No_operator_keeper keeper_name)
  | Runtime_account_access.Authz_uncertain -> deny Authz_decision.Authorization_uncertain
;;
