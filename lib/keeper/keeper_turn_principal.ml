module Laws = Outside_text_laws

type principal = Outside_text_writer.principal

(* A guest's turn of a person's Keeper is not its owner's, and no other walk
   has an owner. *)
let owner_of = function
  | Keeper_walk_owner.Person_keeper_turn { owner; _ } -> Some owner
  | Keeper_walk_owner.Person_keeper_guest_turn _
  | Keeper_walk_owner.Fleet_keeper_turn _ | Keeper_walk_owner.Fork_walk _
  | Keeper_walk_owner.Patch_walk _ | Keeper_walk_owner.One_shot_walk -> None
;;

(* One constructor for one, as [input_of] in
   proofs/slack_turn_admission/Composition.v. *)
let input_of ~dashboard_sender ~accounts_off ~chat_writer = function
  | Keeper_input_speaker.Host_prompt (Keeper_input_speaker.Autonomous_wake _) -> Laws.Host_woke
  | Keeper_input_speaker.Host_prompt
      (Keeper_input_speaker.Official_client_resume | Keeper_input_speaker.Request_sent_again _) ->
    Laws.Host_resumed
  | Keeper_input_speaker.Person Keeper_input_speaker.Owner ->
    Laws.Owner_spoke (dashboard_sender, accounts_off ())
  | Keeper_input_speaker.Person
      (Keeper_input_speaker.Owner_account _ | Keeper_input_speaker.External _) ->
    Laws.Account_spoke (Slack_turn_admission_laws.person_of (Lazy.force chat_writer))
  | Keeper_input_speaker.Person (Keeper_input_speaker.Guest _) -> Laws.Guest_spoke
  | Keeper_input_speaker.Person (Keeper_input_speaker.Keeper _) -> Laws.Keeper_spoke
  | Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session _) -> Laws.Session_spoke
;;

let speaker ~walk_owner ~input_speaker ~dashboard_sender ~accounts_off ~chat_writer =
  Laws.speaker_of (owner_of walk_owner)
    (input_of ~dashboard_sender ~accounts_off ~chat_writer input_speaker)
;;

let accounts_off () =
  match Runtime_account_access.keeper_access_environment () with
  | Runtime_account_access.Test_operator_access -> true
  | Runtime_account_access.No_keeper_access -> false
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> false
     | Ok trusted ->
       (match (trusted :> Authz_zone.snapshot).Authz_zone.state.Authz_state.mode with
        | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
          true
        | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) -> false))
;;

(* The dashboard person is judged again when the turn opens, as a Slack
   sender is: a person who no longer acts by then works for nobody.
   Without a zone to read, nobody is judged active. *)
let dashboard_sender_now = function
  | None -> None
  | Some person ->
    (match Runtime_account_access.keeper_access_environment () with
     | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access ->
       None
     | Runtime_account_access.Multi_account_zone zone ->
       (match Authz_zone.read zone with
        | Error (_ : Authz_zone.uncertain) -> None
        | Ok trusted ->
          let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
          if Authz_state.acts state person then Some person else None))
;;

type turn_speaker =
  | Spoke of Keeper_input_speaker.t
  | Resumes of Keeper_input_speaker.t

let input_speaker = function
  | Spoke speaker -> speaker
  | Resumes _ -> Keeper_input_speaker.Host_prompt Keeper_input_speaker.Official_client_resume
;;

let asked_by = function
  | Spoke speaker | Resumes speaker -> speaker
;;

let of_turn ~walk_owner ~turn_speaker ~dashboard_sender ~chat_writer =
  let dashboard_sender = dashboard_sender_now dashboard_sender in
  let principal_of_speaker input_speaker =
    Laws.principal_of
      (speaker ~walk_owner ~input_speaker ~dashboard_sender ~accounts_off ~chat_writer)
  in
  match turn_speaker with
  | Spoke input_speaker -> principal_of_speaker input_speaker
  | Resumes resumed -> Laws.principal_of (Laws.Resumed (principal_of_speaker resumed))
;;

let of_question ~keeper_name ~walk_owner ~chat_writer ~principal ~read_operation
    (origin : Keeper_approval_origin.t) =
  match origin.source with
  | Admitted_sources _ | No_admitted_source -> principal
  | Direct_operation operation_id ->
    let source =
      Result.bind (read_operation operation_id) (function
        | None -> Error "the request is no longer stored"
        | Some (operation : Keeper_chat_operation.t) ->
          Keeper_chat_operation_payload.source_of_json operation.source)
    in
    (match source with
     | Error detail ->
       Log.Keeper.warn ~keeper_name
         "whom an approved question was asked for is unknown; its approval is compared \
          for whom this turn works operation=%s: %s"
         (Keeper_operation_id.to_string operation_id) detail;
       principal
     | Ok (source : Keeper_chat_operation_payload.decoded_source) ->
       let speaker =
         Keeper_request_speaker.person_of_source ~chat_writer:(Lazy.force chat_writer) source
       in
       of_turn ~walk_owner
         ~turn_speaker:(Resumes (Keeper_input_speaker.Person speaker))
         ~dashboard_sender:(Keeper_chat_operation_payload.dashboard_writer source)
         ~chat_writer)
;;
