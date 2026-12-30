(* See the interface. *)

type refusal =
  | Link_revocation_pending
  | Principal_inactive of Authz_types.User_id.t
  | Principal_revocation_pending of Authz_types.User_id.t
  | Lacks_turn_permission of
      { person : Authz_types.User_id.t
      ; reason : Auth_gate.reason
      }
  | Keeper_refuses of Authz_types.User_id.t

type grant =
  | Invitation of Authz_types.Slack_guest_grant_id.t
  | Channel_mention

type decision =
  | Linked_and_allowed of Authz_types.User_id.t
  | Guest of
      { grant : grant
      ; linked : bool
      }
  | Not_linked
  | Linked_not_allowed of refusal
  | Guest_refused of
      { linked : bool
      ; refusal : Authz_slack_guest.refusal
      }
  | Test_operator
  | Zone_uncertain of Authz_zone.uncertain
  | Mention_path_unread of Patchbay_toml.cable_read_error
  | No_access_environment
  | Wrong_installation

let role = function
  | Linked_and_allowed _ | Test_operator -> Connector_laws.Owner
  | Guest _ -> Connector_laws.Code_guest
  | Not_linked | Linked_not_allowed _ | Guest_refused _
  | Zone_uncertain _ | Mention_path_unread _ | No_access_environment | Wrong_installation -> Connector_laws.Outside
;;

let guest_refusal_code = function
  | Authz_slack_guest.Not_a_guest -> "not_a_guest"
  | Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t) ->
    "person_grant_revocation_pending"
  | Authz_slack_guest.Owner_inactive (_ : Authz_types.User_id.t) -> "owner_inactive"
  | Authz_slack_guest.Owner_revocation_pending (_ : Authz_types.User_id.t) ->
    "owner_revocation_pending"
;;

let decision_code = function
  | Linked_and_allowed (_ : Authz_types.User_id.t) -> "linked_and_allowed"
  | Guest { grant = Channel_mention; _ } -> "channel_mention_guest"
  | Guest { grant = Invitation _; linked = true } -> "linked_guest"
  | Guest { grant = Invitation _; linked = false } -> "guest"
  | Not_linked -> "not_linked"
  | Guest_refused { linked = true; refusal } -> "linked_guest_refused_" ^ guest_refusal_code refusal
  | Guest_refused { linked = false; refusal } -> "guest_refused_" ^ guest_refusal_code refusal
  | Linked_not_allowed Link_revocation_pending -> "link_revocation_pending"
  | Linked_not_allowed (Principal_inactive (_ : Authz_types.User_id.t)) -> "principal_inactive"
  | Linked_not_allowed (Principal_revocation_pending (_ : Authz_types.User_id.t)) ->
    "principal_revocation_pending"
  | Linked_not_allowed (Lacks_turn_permission { person = _; reason = _ }) -> "lacks_turn_permission"
  | Linked_not_allowed (Keeper_refuses (_ : Authz_types.User_id.t)) -> "keeper_refuses"
  | Test_operator -> "test_operator"
  | Zone_uncertain (_ : Authz_zone.uncertain) -> "zone_uncertain"
  | Mention_path_unread Storage_unavailable -> "mention_storage_unavailable"
  | Mention_path_unread Wiring_rejected -> "mention_wiring_rejected"
  | No_access_environment -> "no_access_environment"
  | Wrong_installation -> "wrong_installation"
;;

(* The account a link would hold. An event that names no workspace, or ids
   outside Slack's alphabet, names no account a link could hold. *)
let account ~sender_team_id ~sender_user_id =
  match sender_team_id with
  | None -> None
  | Some team ->
    (match
       Authz_types.Slack_team_id.of_string team, Authz_types.Slack_user_id.of_string sender_user_id
     with
     | Ok team_id, Ok slack_user_id -> Some (team_id, slack_user_id)
     | Ok (_ : Authz_types.Slack_team_id.t), Error (_ : Authz_id.error)
     | Error (_ : Authz_id.error), (Ok (_ : Authz_types.Slack_user_id.t) | Error (_ : Authz_id.error))
       -> None)
;;

(* The dashboard's turn route asks this before the Keeper ([Auth_gate.decide]
   on its [Tool_actor] access), and so does a Slack app: one catalog entry
   names the permission for both. *)
let holds_turn_permission state person =
  let principal = Authz_types.Principal.Human person in
  Result.bind
    (Auth_gate.tool_permission Keeper_access.turn_tool_name)
    (Auth_gate.permits
       ~role:(Auth_gate.role_of state principal)
       ~narrowing:(Auth.narrowing_of_principal state principal)
       ~pat_binding:Authz_types.Pat_binding.Not_pat)
;;

let judge_link (trusted : Authz_zone.trusted) ~keeper ~sender_team_id ~sender_user_id =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match state.Authz_state.mode with
  | Authz_mode_state.Not_bootstrapped | Authz_mode_state.Off (_ : Authz_types.Workspace_id.t) ->
    No_access_environment
  | Authz_mode_state.Multi_account (_ : Authz_types.Workspace_id.t) ->
    (match account ~sender_team_id ~sender_user_id with
     | None -> Not_linked
     | Some (team_id, slack_user_id) ->
       (match Authz_slack_link.owner trusted ~team_id ~slack_user_id with
        | Error Authz_slack_link.Not_linked -> Not_linked
        | Error (Authz_slack_link.Link_revocation_pending (_ : Authz_types.User_id.t)) ->
          Linked_not_allowed Link_revocation_pending
        | Error (Authz_slack_link.Principal_inactive person) ->
          Linked_not_allowed (Principal_inactive person)
        | Error (Authz_slack_link.Principal_revocation_pending person) ->
          Linked_not_allowed (Principal_revocation_pending person)
        | Ok person ->
          (match holds_turn_permission state person with
           | Error reason -> Linked_not_allowed (Lacks_turn_permission { person; reason })
           | Ok () ->
             if
               (match Authz_types.Engine_name.of_string keeper with
                | Error _ -> false
                | Ok engine ->
                  match Authz_state.slack_owner state engine with
                  | None -> false
                  | Some (_, owner) ->
                    Authz_types.User_id.equal person owner.owner
                    && Authz_types.Slack_team_id.equal team_id owner.team_id
                    && Authz_types.Slack_user_id.equal slack_user_id owner.slack_user_id)
               && Keeper_access.check
                 ~state
                 ~caller:(Keeper_access.Slack_linked_person person)
                 ~scope:Keeper_access_scope.Private_mutate
                 ~keeper
             then Linked_and_allowed person
             else Linked_not_allowed (Keeper_refuses person))))
;;

type place =
  | Direct_message of string option
  | Channel of
      { team_id : string option
      ; channel_id : string
      }

(* A token rotation leaves the App ID and workspace unchanged. Do not
   substitute a fresh installation for the one the owner authorized. Keep
   checking the reservation during an unlink, before inspecting any code. *)
let installed_bot (trusted : Authz_zone.trusted) ~keeper =
  let open Option.Syntax in
  let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
  let* bot, _ = Slack_apps.open_keeper_bot ~keeper_name:keeper in
  let state = (trusted :> Authz_zone.snapshot).state in
  match Authz_slack_link_state.registration state.slack_links engine with
  | None -> Some bot
  | Some registered ->
    if Authz_slack_link_state.matches_installation registered
         ~app_id:bot.bot_app_id ~team_id:bot.team_id
    then Some bot else None
;;

let installed_workspace trusted ~keeper =
  Option.map (fun (bot : Slack_app.bot_identity) -> bot.team_id)
    (installed_bot trusted ~keeper)
;;

let receiving_workspace trusted ~keeper ~place =
  let workspace = match place with Direct_message team_id | Channel { team_id; _ } -> team_id in
  match workspace, installed_workspace trusted ~keeper with
  | Some received, Some installed -> String.equal received installed
  | None, _ | Some _, None -> false
;;

(* Guest admission always uses the same trusted snapshot as owner admission. *)
let judge_guest trusted ~linked ~keeper ~sender_team_id ~sender_user_id =
  match Authz_types.Engine_name.of_string keeper, account ~sender_team_id ~sender_user_id with
  | Error (_ : Authz_id.error), (Some (_ : Authz_types.Slack_team_id.t * Authz_types.Slack_user_id.t) | None)
  | Ok (_ : Authz_types.Engine_name.t), None ->
    Guest_refused { linked; refusal = Authz_slack_guest.Not_a_guest }
  | Ok engine_name, Some (team_id, slack_user_id) ->
    (match
       Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id
     with
     | Ok grant -> Guest { grant = Invitation grant; linked }
     | Error refusal -> Guest_refused { linked; refusal })
;;

(* Only an account no link names and a linked person the Keeper refuses
   fall through to the guest grants. A held unlink, a person who is
   disabled or whose revocation is held, and a person without the turn
   permission stay refused. *)
let judge trusted ~keeper ~sender_team_id ~sender_user_id =
  let guest ~linked = judge_guest trusted ~linked ~keeper ~sender_team_id ~sender_user_id in
  match judge_link trusted ~keeper ~sender_team_id ~sender_user_id with
  | Not_linked -> guest ~linked:false
  | Linked_not_allowed (Keeper_refuses (_ : Authz_types.User_id.t)) -> guest ~linked:true
  | ( Linked_and_allowed (_ : Authz_types.User_id.t)
    | Guest { grant = _; linked = _ }
    | Linked_not_allowed
        ( Link_revocation_pending
        | Principal_inactive (_ : Authz_types.User_id.t)
        | Principal_revocation_pending (_ : Authz_types.User_id.t)
        | Lacks_turn_permission { person = _; reason = _ } )
    | Guest_refused { linked = _; refusal = _ }
    | Test_operator
    | Zone_uncertain (_ : Authz_zone.uncertain)
    | Mention_path_unread _
    | No_access_environment
    | Wrong_installation ) as decided -> decided
;;

(* Return the registration that authorized the message, without reading a
   second snapshot or publishing the record reference to the conversation. *)
let owner_registration (trusted : Authz_zone.trusted) ~keeper =
  let open Option.Syntax in
  let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
  let* binding, _ = Authz_state.slack_owner (trusted :> Authz_zone.snapshot).state engine in
  Some (Authz_record.Hash.to_hex binding.owner_link)
;;

(* A grant id is never reused, including after the same person rejoins.
   Preserve the private route format without leaking an id or confusing
   the guest's receipt with the owner's. *)
let guest_registration trusted ~keeper grant =
  Option.map
    (fun owner ->
      let data =
        Yojson.Safe.to_string
          (`List [ `String "masc.slack.guest.v1"; `String owner
                 ; `String (Authz_types.Slack_guest_grant_id.to_string grant) ])
      in
      Agent_core_sha256.hex data)
    (owner_registration trusted ~keeper)
;;

let mention_base_path () =
  match Runtime_account_access.current () with
  | Some (Multi_account { base_path; _ }) -> Some base_path
  | Some (Host_tool _) | None -> None
;;

(* Only the registered app's own workspace can supply a member. The
   authorization is read from the active Guest request cable itself. A
   switched-off, ambiguous or unreadable path confers no authority. *)
let mention_context trusted ~keeper ~sender_team_id ~sender_user_id ~place =
  let open Option.Syntax in
  let* workspace, channel_id =
    match place, sender_team_id with
    | Channel { team_id = Some received; channel_id }, Some sender
      when String.equal received sender -> Some (received, channel_id)
    | Channel _, _ | Direct_message _, _ -> None
  in
  let* _, _ = account ~sender_team_id ~sender_user_id in
  let* owner = owner_registration trusted ~keeper in
  let* bot = installed_bot trusted ~keeper in
  let* base_path = mention_base_path () in
  if String.equal bot.bot_user_id sender_user_id || not (String.equal workspace bot.team_id)
     || Runtime_account_access.trusted_engine_keeper_admission trusted keeper
        <> Runtime_account_access.Registered_operator_keeper
  then None
  else Some (owner, bot.bot_app_id, workspace, channel_id, base_path)
;;

type mention_check = New_mention | Saved_mention

let saved_mention registration = Option.map (fun _ -> Saved_mention) registration

let selected_mention ~config_root ~keeper ~channel_id ~sender_user_id =
  let open Result.Syntax in
  let scan = Patchbay_toml.scan_cables ~config_root in
  let+ path = Patchbay_connector_path.read ~scan ~keeper_name:keeper ~writer:Guest `Message in
  match path with
  | Carried { patch; cable } when Patchbay_toml.has_operator_authority patch ->
    (match Patchbay_signal.slack_mentions cable.filter with
     | Some allow when Patchbay_slack_mentions.allows allow ~channel_id ~user_id:sender_user_id ->
       Some (patch, cable, Patchbay_slack_mentions.generation allow)
     | Some _ | None -> None)
  | Carried _ | Filtered _ | Turned_off _ | Not_wired -> None
;;

let mention_read ~keeper ~base_path ~channel_id ~sender_user_id use =
  let result =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
      let read () = selected_mention ~config_root ~keeper ~channel_id ~sender_user_id in
      use ~config_root read)
  in
  Result.iter_error (fun failure ->
    Log.Keeper.warn "Slack mention not judged keeper=%s reason=%s" keeper
      (decision_code (Mention_path_unread failure))) result;
  result
;;

let listed_for_bot_lookup ~keeper ~channel_id ~sender_user_id =
  match mention_base_path (), Authz_types.Slack_user_id.of_string sender_user_id with
  | Some base_path, Ok _ ->
    mention_read ~keeper ~base_path ~channel_id ~sender_user_id @@ fun ~config_root:_ read ->
    Result.map Option.is_some (read ())
  | None, _ | Some _, Error _ -> Ok false
;;

let mention_registration check trusted ~keeper ~sender_team_id ~sender_user_id ~place =
  match mention_context trusted ~keeper ~sender_team_id ~sender_user_id ~place with
  | None -> Ok None
  | Some (owner, app_id, workspace, channel_id, base_path) ->
    mention_read ~keeper ~base_path ~channel_id ~sender_user_id (fun ~config_root read ->
      let open Result.Syntax in
      let* before = read () in
      (* An unversioned selection cannot speak for any queued turn. Only a
         matching, newly arriving request may establish a grant. Re-read
         after the lock in case another editor or another request won. *)
      let* current =
        match before, check with
        | Some (patch, _, None), New_mention ->
          let* () = Patchbay_patch_files.register_mentions ~config_root patch in
          read ()
        | _, Saved_mention | (Some (_, _, Some _) | None), New_mention -> Ok before
      in
      match current, check with
      | None, _ | Some (_, _, None), Saved_mention -> Ok None
      | Some (_, _, None), New_mention -> Error Patchbay_toml.Storage_unavailable
      | Some (patch, cable, Some generation), _ ->
        let selection = Patchbay_cable_changes.canonical_filter cable.filter in
        let fields =
          [ "masc.slack.mention.v2"; owner; keeper; app_id; workspace; channel_id;
            sender_user_id; patch.id; cable.id; Patchbay_toml.filter_to_string selection; generation ]
        in
        let encoded = Yojson.Safe.to_string (`List (List.map (fun s -> `String s) fields)) in
        Ok (Some (Agent_core_sha256.hex encoded)))
;;

let judged_registration trusted ~keeper ~sender_team_id ~sender_user_id ~place ~mention =
  match judge trusted ~keeper ~sender_team_id ~sender_user_id with
  | Linked_and_allowed _ as decision -> decision, owner_registration trusted ~keeper
  | Guest { grant = Invitation grant; _ } as decision ->
    (match guest_registration trusted ~keeper grant with
     | Some _ as reference -> decision, reference
     | None -> Wrong_installation, None)
  | Guest { grant = Channel_mention; _ } -> Wrong_installation, None
  | Guest_refused { refusal; linked } as refused ->
    (match refusal, mention with
     | Not_a_guest, Some check ->
       (match mention_registration check trusted ~keeper ~sender_team_id ~sender_user_id ~place with
        | Ok (Some _ as reference) -> Guest { grant = Channel_mention; linked }, reference
        | Ok None -> refused, None
        | Error failure -> Mention_path_unread failure, None)
     | Not_a_guest, None
     | (Person_grant_revocation_pending _ | Owner_inactive _ | Owner_revocation_pending _), _ ->
       refused, None)
  | (Not_linked | Linked_not_allowed _ | Test_operator
    | No_access_environment | Zone_uncertain _ | Mention_path_unread _ | Wrong_installation) as decision ->
    decision, None
;;

let lookup_registration ~mention environment ~keeper ~sender_team_id ~sender_user_id ~place =
  match environment with
  | Runtime_account_access.No_keeper_access -> No_access_environment, None
  | Runtime_account_access.Test_operator_access -> Test_operator, None
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> Zone_uncertain uncertain, None
     | Ok trusted ->
       if receiving_workspace trusted ~keeper ~place then
         judged_registration trusted ~keeper ~sender_team_id ~sender_user_id ~place ~mention
       else Wrong_installation, None)
;;

let decide_with_registration ?(direct_mention = false) environment ~keeper ~sender_team_id ~sender_user_id ~place =
  let mention = if direct_mention then Some New_mention else None in
  lookup_registration ~mention environment ~keeper ~sender_team_id ~sender_user_id ~place
;;

let may_stop_own environment ~keeper ~sender_team_id ~sender_user_id ~place =
  let decision, registration =
    decide_with_registration environment ~keeper ~sender_team_id ~sender_user_id ~place
  in
  match decision with
  | Zone_uncertain uncertain -> Error (Authz_zone.uncertain_to_string uncertain)
  | Mention_path_unread _ | No_access_environment -> Error (decision_code decision)
  | Linked_and_allowed _ | Guest _ | Guest_refused _ | Not_linked | Linked_not_allowed _
  | Test_operator | Wrong_installation ->
    if Connector_laws.admit_own_stop (role decision) (Option.is_some registration)
    then Ok registration else Ok None
;;

let decide environment ~keeper ~sender_team_id ~sender_user_id ~place =
  fst (decide_with_registration environment ~keeper ~sender_team_id ~sender_user_id ~place)
;;

let same_registration = Connector_laws.same_registration String.equal

(* Links, invitations and channel mentions each bind the original writer. *)
let by_registration = function
  | Linked_and_allowed _ | Guest _ -> true
  | Guest_refused _ | Not_linked | Linked_not_allowed _ | Test_operator
  | No_access_environment | Zone_uncertain _ | Mention_path_unread _ | Wrong_installation -> false
;;

let check_saved ~registration (decision, current) =
  Connector_laws.judged_again String.equal by_registration Wrong_installation registration
    decision current
;;

let decide_saved environment ~keeper ~sender_team_id ~sender_user_id ~place ~registration =
  check_saved ~registration
    (lookup_registration ~mention:(saved_mention registration)
       environment ~keeper ~sender_team_id ~sender_user_id ~place)
;;

type givers =
  | No_one_grants
  | Granters of Authz_types.Slack_user_id.t list

(* Mention only the account that actually registered this Keeper. *)
let guest_code_givers environment ~keeper ~team_id =
  let open Option.Syntax in
  let owner =
    let* zone =
      match environment with
      | Runtime_account_access.Multi_account_zone zone -> Some zone
      | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access -> None
    in
    let* trusted = Result.to_option (Authz_zone.read zone) in
    let* _ = installed_workspace trusted ~keeper in
    let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
    Authz_state.slack_owner (trusted :> Authz_zone.snapshot).state engine
  in
  match owner with
  | None -> No_one_grants
  | Some (_, link) ->
    (match team_id with
     | Some team when String.equal team (Authz_types.Slack_team_id.to_string link.team_id) ->
       Granters [ link.slack_user_id ]
     | Some _ | None -> Granters [])
;;

type presser =
  { decision : decision
  ; operator_keeper : bool
  }

(* [Keeper_access.check_in_process] for [Operator_keeper_turn], on the
   snapshot the decision read. A guest grant lets a person talk to the
   Keeper, never settle its tool approvals, so only the link is judged. *)
let decide_presser_with_registration environment ~keeper ~sender_team_id ~sender_user_id =
  let refuse decision = { decision; operator_keeper = false }, None in
  match environment with
  | Runtime_account_access.No_keeper_access | Runtime_account_access.Test_operator_access ->
    refuse No_access_environment
  | Runtime_account_access.Multi_account_zone zone ->
    (match Authz_zone.read zone with
     | Error uncertain -> refuse (Zone_uncertain uncertain)
     | Ok trusted when Option.is_none (installed_workspace trusted ~keeper) ->
       refuse Wrong_installation
     | Ok trusted ->
       let decision = judge_link trusted ~keeper ~sender_team_id ~sender_user_id in
       let operator_keeper =
         Keeper_access.check
           ~state:(trusted :> Authz_zone.snapshot).Authz_zone.state
           ~caller:Keeper_access.Operator_keeper_turn
           ~scope:Keeper_access_scope.Private_mutate
           ~keeper
       in
       let registration =
         match decision with
         | Linked_and_allowed _ -> owner_registration trusted ~keeper
         | Guest _ | Guest_refused _ | Not_linked | Linked_not_allowed _ | Test_operator
         | No_access_environment | Zone_uncertain _ | Mention_path_unread _ | Wrong_installation -> None
       in
       { decision; operator_keeper }, registration)
;;

let decide_presser environment ~keeper ~sender_team_id ~sender_user_id =
  fst (decide_presser_with_registration environment ~keeper ~sender_team_id ~sender_user_id)
;;

let decide_saved_presser environment ~keeper ~sender_team_id ~sender_user_id ~registration =
  let current, live =
    decide_presser_with_registration environment ~keeper ~sender_team_id ~sender_user_id
  in
  match current.decision with
  | Linked_and_allowed _ when not (same_registration registration live) ->
    { decision = Wrong_installation; operator_keeper = false }
  | Linked_and_allowed _ | Guest _ | Guest_refused _ | Not_linked | Linked_not_allowed _
  | Test_operator | No_access_environment | Zone_uncertain _ | Mention_path_unread _ | Wrong_installation -> current
;;

let route_matches ~workspace ~direct_messages_team_id ~team_id =
  let here = String.equal workspace in
  match direct_messages_team_id, team_id with
  | None, None -> false
  | Some team, None | None, Some team -> here team
  | Some direct, Some team -> here direct && here team
;;

let judge_saved_route trusted ~keeper (route : Keeper_continuation_channel.t) =
  match route with
  | Slack { sender_team_id; user_id; team_id; channel_id; direct_messages_team_id; registration; _ } ->
    (match installed_workspace trusted ~keeper with
     | Some workspace when route_matches ~workspace ~direct_messages_team_id ~team_id ->
       check_saved ~registration
         (judged_registration trusted ~keeper ~sender_team_id ~sender_user_id:user_id
            ~place:(Channel { team_id; channel_id })
            ~mention:(if Option.is_none direct_messages_team_id then saved_mention registration else None))
     | Some _ | None -> Wrong_installation)
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    Wrong_installation
;;

let same_workspace ~workspace ~sender_team_id ~direct_messages_team_id ~team_id =
  Option.equal String.equal sender_team_id (Some workspace)
  && route_matches ~workspace ~direct_messages_team_id ~team_id
;;

let with_writer environment ~keeper ~app_workspace route ~otherwise check =
  match (route : Keeper_continuation_channel.t), app_workspace with
  | Slack { user_id; sender_team_id; direct_messages_team_id; team_id; channel_id; registration; _ },
    Some workspace ->
    let place =
      match direct_messages_team_id with
      | Some _ -> Direct_message (Some workspace)
      | None -> Channel { team_id; channel_id }
    in
    let decision, live =
      lookup_registration ~mention:(saved_mention registration)
        environment ~keeper ~sender_team_id ~sender_user_id:user_id ~place
    in
    let current_app = route_matches ~workspace ~direct_messages_team_id ~team_id in
    let original = same_registration registration live in
    let same_team = Option.equal String.equal sender_team_id (Some workspace) in
    check decision ~current_app ~same_team ~original
  | Slack _, None
  | (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _), _ ->
    otherwise
;;

let may_post_guest_reply environment ~keeper ~app_workspace route =
  with_writer environment ~keeper ~app_workspace route ~otherwise:false
    (fun decision ~current_app ~same_team:_ ~original ->
      Connector_laws.permit_delivery (role decision) current_app (Isolated_answer original))
;;

(* The workspace that received an observed channel message, its author and the
   registration it was observed under. The Keeper was not called with it, and
   only the route of such a message names a channel and leaves out the
   workspace of its author. *)
let observed_message (route : Keeper_continuation_channel.t) =
  match route with
  | Slack { team_id = Some received; direct_messages_team_id = None
          ; sender_team_id = None; user_id; registration; _ } ->
    Some (received, user_id, registration)
  | Slack _ | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    None
;;

(* A file or a notice belongs to the original writer. Read the app, the
   writer's standing and the registration together, including on retries. *)
let may_reach_writer environment ~keeper ~app_workspace route =
  with_writer environment ~keeper ~app_workspace route ~otherwise:false
    (fun decision ~current_app ~same_team ~original ->
      Connector_laws.permit_writer_access (role decision) current_app same_team original)
;;

let may_post_notice = may_reach_writer

let may_deliver purpose environment ~keeper ~app_workspace route =
  match (route : Keeper_continuation_channel.t) with
  | Slack { user_id; sender_team_id; direct_messages_team_id; team_id; registration; _ } ->
    let same_app =
      match app_workspace with
      | None -> false
      | Some workspace ->
        same_workspace ~workspace ~sender_team_id ~direct_messages_team_id ~team_id
    in
    let { decision; operator_keeper } =
      decide_saved_presser environment ~keeper ~sender_team_id ~sender_user_id:user_id ~registration
    in
    let delivery =
      match purpose with
      | `Answer -> Connector_laws.Ordinary_answer
      | `Approval -> Approval_prompt (operator_keeper, Option.is_some direct_messages_team_id)
    in
    Connector_laws.permit_delivery (role decision) same_app delivery
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    false
;;

let may_post_approval = may_deliver `Approval
let may_post_reply = may_deliver `Answer

(* A human review of an external effect is tied to two people. Read both
   from the same snapshot, including any pending reductions. A fresh grant
   to the same account cannot speak for the original request. *)
let current_guest_of_reviewer environment ~keeper ~app_workspace ~reviewer route =
  match environment, (route : Keeper_continuation_channel.t) with
  | Runtime_account_access.Multi_account_zone zone,
    Slack { user_id; sender_team_id; team_id; direct_messages_team_id; registration; _ } ->
    let open Option.Syntax in
    let current =
      let* trusted = Result.to_option (Authz_zone.read zone) in
      let* workspace = installed_workspace trusted ~keeper in
      let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
      let state = (trusted :> Authz_zone.snapshot).state in
      let* _, owner = Authz_state.slack_owner state engine in
      let principal = Authz_types.Principal.Human owner.owner in
      Some
        (String.equal workspace app_workspace
         && route_matches ~workspace ~direct_messages_team_id ~team_id
         && String.equal (Auth_gate.actor_of_principal principal) reviewer
         && Result.is_ok (Auth_gate.permits ~role:(Auth_gate.role_of state principal)
              ~narrowing:(Auth.narrowing_of_principal state principal)
              ~pat_binding:Authz_types.Pat_binding.Not_pat Masc_domain.CanAdmin)
         && Keeper_access.check ~state ~caller:(Keeper_access.Slack_linked_person owner.owner)
              ~scope:Keeper_access_scope.Private_mutate ~keeper
         && match judge trusted ~keeper ~sender_team_id ~sender_user_id:user_id with
            | Guest { grant = Invitation grant; _ } ->
              same_registration registration (guest_registration trusted ~keeper grant)
            | Guest { grant = Channel_mention; _ }
            | Linked_and_allowed _ | Not_linked | Guest_refused _ | Linked_not_allowed _
            | Test_operator | Zone_uncertain _ | Mention_path_unread _
            | No_access_environment | Wrong_installation -> false)
    in
    Option.value current ~default:false
  | (Runtime_account_access.No_keeper_access | Test_operator_access), Slack _
  | _, (Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) -> false
;;

(* An observed channel message wakes the operator, never a person.
   Check the operator's ability to post without making the observation a
   direct request. Only the account in the current registration can qualify.
   The workspace of a Slack Connect author never comes from the envelope. *)
let observation_writer_in trusted ~keeper route =
  let open Option.Syntax in
  let* received, user_id, registration = observed_message route in
  let* workspace = installed_workspace trusted ~keeper in
  let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
  let state = (trusted :> Authz_zone.snapshot).state in
  let* _, owner = Authz_state.slack_owner state engine in
  let team = Authz_types.Slack_team_id.to_string owner.team_id in
  let decision =
    judge_link trusted ~keeper ~sender_team_id:(Some team) ~sender_user_id:user_id
  in
  if
    String.equal workspace received && String.equal team workspace
    && same_registration registration (owner_registration trusted ~keeper)
    && Keeper_access.check ~state ~caller:Keeper_access.Operator_keeper_turn
         ~scope:Keeper_access_scope.Private_mutate ~keeper
    && Connector_laws.route_for (role decision) Observation = Owner_turn
  then Some owner.owner
  else None
;;

type registered_owner =
  { user_id : string
  ; registration : string
  }

let registered_owner environment ~keeper ~(bot : Slack_app.bot_identity) =
  match environment with
  | Runtime_account_access.No_keeper_access | Test_operator_access -> Ok None
  | Multi_account_zone zone ->
    Authz_zone.read zone
    |> Result.map (fun (trusted : Authz_zone.trusted) ->
      let open Option.Syntax in
      let* engine = Result.to_option (Authz_types.Engine_name.of_string keeper) in
      let* ((binding, owner) as registered) =
        Authz_state.slack_owner (trusted :> Authz_zone.snapshot).state engine
      in
      if Authz_slack_link_state.matches_installation registered
           ~app_id:bot.bot_app_id ~team_id:bot.team_id
         && Slack_apps.installation_is_current ~keeper_name:keeper bot
      then
        Some
          { user_id = Authz_types.Slack_user_id.to_string owner.slack_user_id
          ; registration = Authz_record.Hash.to_hex binding.owner_link
          }
      else None)
;;

let observation_current trusted ~keeper route =
  Option.is_some (observation_writer_in trusted ~keeper route)
;;

(* [Error] when the accounts cannot be read now, which says nothing about the
   route. Each caller refuses on it. *)
let read_observation_writer environment ~keeper route =
  match environment with
  | Runtime_account_access.Multi_account_zone zone ->
    Authz_zone.read zone
    |> Result.map (fun trusted -> observation_writer_in trusted ~keeper route)
  | No_keeper_access | Test_operator_access -> Ok None
;;

let observation_writer environment ~keeper route =
  Result.value ~default:None (read_observation_writer environment ~keeper route)
;;

let may_post_observation environment ~keeper route =
  Option.is_some (observation_writer environment ~keeper route)
;;

type read_refusal = Read_withdrawn | Read_verification_timed_out | Read_unavailable

let check_turn_read environment ~keeper ~app_workspace route =
  let judge current_app basis =
    match Connector_laws.refuse_read current_app basis with
    | None -> Ok ()
    | Some Connector_laws.Read_withdrawn -> Error Read_withdrawn
    | Some Connector_laws.Read_unavailable -> Error Read_unavailable
  in
  match observed_message route with
  | Some (received, _, _) ->
    judge
      (Option.equal String.equal app_workspace (Some received))
      (match read_observation_writer environment ~keeper route with
       | Ok writer -> Connector_laws.Observed_message (Option.is_some writer)
       | Error (_ : Authz_zone.uncertain) -> Connector_laws.Accounts_unread)
  | None ->
    with_writer environment ~keeper ~app_workspace route ~otherwise:(Error Read_unavailable)
      (fun decision ~current_app ~same_team ~original ->
        judge current_app
          (match decision with
           | Zone_uncertain _ | Mention_path_unread _ -> Connector_laws.Accounts_unread
           | No_access_environment | Linked_and_allowed _ | Linked_not_allowed _ | Guest _
           | Guest_refused _ | Not_linked | Test_operator | Wrong_installation ->
             Connector_laws.Direct_writer (role decision, same_team, original)))
;;

(* A turn that an observed message opened posts on the condition it reads on. *)
let may_act_from_turn environment ~keeper ~app_workspace route =
  match observed_message route with
  | Some _ -> Result.is_ok (check_turn_read environment ~keeper ~app_workspace route)
  | None -> may_post_reply environment ~keeper ~app_workspace route
;;

let authorize check ~keeper ~token route () =
  Slack_apps.permits_delivery ~keeper_name:keeper ~token (fun ~app_workspace ->
    check (Runtime_account_access.keeper_access_environment ())
      ~keeper ~app_workspace:(Some app_workspace) route)
;;

let authorize_read = authorize may_reach_writer
let authorize_mark = authorize may_reach_writer
let authorize_reply = authorize may_post_reply
let authorize_action = authorize may_act_from_turn

(* Keep the original registration on the route and pin the token before
   touching the data.
   A page, all its user lookups and the result share one verification
   deadline. A failed check ends this read even if the app reopens. *)
let with_verified_read ~keeper ~clock route read =
  let open Result.Syntax in
  let deadline = Option.map (fun clock ->
    clock, Eio.Time.now clock +. Slack_rest_client.default_http_timeout_sec) clock in
  let current_app () =
    match Slack_apps.open_keeper_bot ~keeper_name:keeper, deadline with
    | Some app, _ -> Ok app
    | None, None -> Error Read_unavailable
    | None, Some (clock, until) ->
      let timeout_sec = Some (until -. Eio.Time.now clock) in
      match Slack_apps.await_verified_app ~keeper_name:keeper ~clock ~timeout_sec with
      | App_ready ->
        Slack_apps.open_keeper_bot ~keeper_name:keeper |> Option.to_result ~none:Read_unavailable
      | App_unavailable -> Error Read_unavailable
      | Verification_timed_out -> Error Read_verification_timed_out
  in
  let check expected =
    let* bot, token = current_app () in
    if Option.exists (fun original -> not (String.equal token original)) expected then
      Error Read_withdrawn
    else
      let* () = check_turn_read (Runtime_account_access.keeper_access_environment ())
        ~keeper ~app_workspace:(Some bot.Slack_app.team_id) route in
      Ok token
  in
  let* token = check None in
  (* The REST transport only takes a bool. Preserve the reason for a
     refusal there and never rerun the caller's read to recover it. *)
  let status = ref (Ok ()) in
  let verify () =
    status := Result.bind !status (fun () -> Result.map ignore (check (Some token)));
    !status
  in
  let answer = read ~token ~authorize:(fun () -> Result.is_ok (verify ())) in
  let* () = verify () in
  Ok answer
;;
