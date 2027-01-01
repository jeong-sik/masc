(* See the interface. *)

module Gw = Slack_gateway_state
module Access = Slack_sender_access

type takes_guests = Takes_guests
type takes_no_guests = Takes_no_guests

type _ path =
  | Turn : takes_guests path
  | Ambient : takes_no_guests path
  | Home : takes_no_guests path

type _ verdict =
  | Admitted : _ verdict
  | Guest_admitted : Access.grant -> takes_guests verdict
  | Turned_away :
      { notice : string option
      ; receipt : (Gw.ingress_receipt, Gw.ingress_refusal) result
      }
      -> _ verdict

let mention slack_user_id = "<@" ^ Authz_types.Slack_user_id.to_string slack_user_id ^ ">"

let answers_only_the_allowed = "이 Keeper는 허락받은 사람에게만 답합니다."

type asked =
  { givers : Access.givers
  ; by_direct_message : bool
  }

let ask_notice { givers; by_direct_message } =
  match givers with
  | Access.No_one_grants -> answers_only_the_allowed
  | Access.Granters accounts ->
    let who =
      match accounts with
      | [] -> "이 Keeper 주인에게"
      | [ giver ] -> mention giver ^ " 님에게"
      | accounts -> String.concat ", " (List.map mention accounts) ^ " 님 중 한 분에게"
    in
    let request =
      if by_direct_message
      then "손님 코드를 받아 이 앱에 DM으로 보내 주세요."
      else "손님으로 허락해 달라고 해 주세요."
    in
    String.concat " " [ answers_only_the_allowed; who; request ]
;;

(* A direct message already reached the Keeper. From a channel, a Keeper's
   own app takes every direct message to it while that app is open. *)
let direct_messages_reach ~keeper_name ~place =
  match (place : Access.place) with
  | Access.Direct_message _ -> true
  | Access.Channel { team_id = _; channel_id = _ } ->
    (match Channel_gate_slack_state.of_keeper ~keeper_name with
     | Channel_gate_slack_state.Through_own_app { team_id = _ } -> true
     | Channel_gate_slack_state.Unreachable (_ : Slack_app.unreachable) -> false)
;;

let asked ~environment ~keeper_name ~sender_team_id ~place () =
  { givers = Access.guest_code_givers environment ~keeper:keeper_name ~team_id:sender_team_id
  ; by_direct_message = direct_messages_reach ~keeper_name ~place
  }
;;

type notice =
  | Information of string
  | Sender_refused of string
  | Linked_by_code of { person : Authz_types.User_id.t; link_id : Authz_types.Slack_link_id.t }
  | Owner_by_code of { person : Authz_types.User_id.t; link_id : Authz_types.Slack_link_id.t }
  | Guest_by_code of Authz_types.Slack_guest_grant_id.t

let notice_text = function
  | Information text | Sender_refused text -> text
  | Linked_by_code { person; link_id = _ } ->
    "이 Slack 계정을 MASC 사용자 "
    ^ Authz_types.User_id.to_string person
    ^ "에 연결했습니다. Keeper와 대화하려면 해당 Keeper의 주인 인증 또는 손님 초대가 필요합니다."
  | Owner_by_code { person; link_id = _ } ->
    "이 Slack 계정을 MASC 사용자 "
    ^ Authz_types.User_id.to_string person
    ^ "의 계정으로 이 Keeper의 주인에 등록했습니다. 이제 하고 싶은 말을 보내 주세요."
  | Guest_by_code _ ->
    "이 Keeper의 손님이 되었습니다. 이제 하고 싶은 말을 보내 주세요. 손님이 되기 전에 보낸 말에는 답하지 않으니, 필요하면 다시 보내 주세요."
;;

let notice_current ~keeper_name ~app_workspace ~sender_team_id ~user_id = function
  | Information _ | Sender_refused _ -> true
  | Linked_by_code { person; link_id } ->
    let environment = Runtime_account_access.keeper_access_environment () in
    (match environment, Access.account ~sender_team_id ~sender_user_id:user_id with
     | Runtime_account_access.Multi_account_zone zone, Some (team_id, slack_user_id) ->
       (match Authz_zone.read zone with
        | Error _ -> false
        | Ok trusted ->
          (match Authz_slack_link.active_link trusted ~team_id ~slack_user_id with
           | Ok (id, owner) ->
             Authz_types.Slack_link_id.equal id link_id && Authz_types.User_id.equal owner person
           | Error _ -> false))
     | Runtime_account_access.Multi_account_zone _, None
     | (Runtime_account_access.No_keeper_access | Test_operator_access), _ -> false)
  | Owner_by_code { person = _; link_id } ->
    (match
       ( Runtime_account_access.keeper_access_environment ()
       , Authz_types.Engine_name.of_string keeper_name )
     with
     | Runtime_account_access.Multi_account_zone zone, Ok engine_name ->
       (match Authz_zone.read zone with
        | Error (_ : Authz_zone.uncertain) -> false
        | Ok trusted ->
          (match Authz_state.slack_owner (trusted :> Authz_zone.snapshot).Authz_zone.state engine_name with
           | Some (binding, _) -> Authz_types.Slack_link_id.equal binding.link_id link_id
           | None -> false))
     | Runtime_account_access.Multi_account_zone _, Error (_ : Authz_id.error)
     | (Runtime_account_access.No_keeper_access | Test_operator_access), _ -> false)
  | Guest_by_code grant_id ->
    let decision =
      Access.decide (Runtime_account_access.keeper_access_environment ())
        ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id
        ~place:(Access.Direct_message (Some app_workspace))
    in
    (match decision with
     | Access.Guest { grant = Invitation grant; _ } -> Authz_types.Slack_guest_grant_id.equal grant grant_id
     | Access.Guest { grant = Channel_mention; _ }
     | Access.Linked_and_allowed _ | Access.Test_operator | Access.Not_linked
     | Access.Linked_not_allowed _ | Access.Guest_refused _ | Access.Zone_uncertain _
     | Access.Mention_path_unread _ | Access.No_access_environment | Access.Wrong_installation -> false)
;;

let code_link_failed_notice = "연결하지 못했습니다. MASC 대시보드에서 새 코드를 받아 다시 보내 주세요."

let owner_code_failed_notice =
  "주인으로 등록하지 못했습니다. MASC 대시보드에서 새 코드를 받아 다시 보내 주세요."
;;

(* The code was spent, so a retry needs a new one. What a new code cannot
   change is said instead. *)
let owner_not_registered_notice error =
  let module Failure = Slack_link_failure in
  let with_a_new_code sentence = sentence ^ " 그다음 MASC 대시보드에서 새 코드를 받아 보내 주세요." in
  match Failure.of_callback_error error with
  | Failure.Not_allowed ->
    "주인으로 등록하지 못했습니다. 이 Keeper에 주인을 등록한 적이 있으면 그때의 MASC 사용자와 Slack 계정으로만 다시 \
     등록할 수 있습니다. 처음 등록하는 경우라면 코드를 받은 사람이 이 Keeper를 관리하는지 확인해 주세요."
  | Failure.Already_linked ->
    with_a_new_code
      "주인으로 등록하지 못했습니다. 이 Slack 계정은 이미 MASC 계정에 연결되어 있습니다. 다른 사람의 MASC 계정이면 그 사람이 \
       계정 설정에서 연결을 먼저 끊어 주세요."
  | Failure.Signed_out ->
    "주인으로 등록하지 못했습니다. 코드를 받은 로그인이 끝났습니다. MASC 대시보드에 로그인한 상태로 새 코드를 받아 보내 주세요."
  | Failure.Keeper_app_unavailable ->
    with_a_new_code "주인으로 등록하지 못했습니다. 이 Keeper의 Slack 앱 연결을 먼저 확인해 주세요."
  | Failure.Unlink_pending ->
    with_a_new_code
      "주인으로 등록하지 못했습니다. 이 Slack 계정의 연결 끊기가 아직 끝나지 않았습니다. 연결했던 사람이 계정 설정에서 먼저 \
       마쳐 주세요."
  | Failure.Unavailable ->
    "주인으로 등록하지 못했습니다. 지금은 서버가 등록을 받을 수 없습니다. 잠시 뒤에 MASC 대시보드에서 새 코드를 받아 보내 주세요."
  | Failure.Bad_request | Failure.Workspace_differs | Failure.Not_finished | Failure.Another_person
  | Failure.Several_sessions | Failure.Not_configured | Failure.Keeper_login_unavailable
  | Failure.Not_found | Failure.Internal_error | Failure.Bad_gateway ->
    owner_code_failed_notice
;;

let guest_code_failed_notice =
  "손님이 되지 못했습니다. 코드를 준 분에게 새 코드를 받아 다시 보내 주세요."
;;

let not_allowed_notice = "이 Slack 계정에 연결된 MASC 계정은 이 Keeper와 대화할 수 없습니다."

(* The notice is made only for the turn path, so whom to ask is looked up
   only for a writer who is told. *)
let refused : type paths. path:paths path -> notice:(unit -> string) -> Gw.ignored_reason -> paths verdict =
  fun ~path ~notice reason ->
  let notice =
    match path with
    | Turn -> Some (notice ())
    | Ambient | Home -> None
  in
  Turned_away { notice; receipt = Ok (Gw.Intentionally_ignored reason) }
;;

let link_reason ~linked = if linked then Gw.Sender_not_allowed else Gw.Sender_not_linked

(* A mention list does not redeem a personal code. No code overrides an
   account restriction, a held personal grant or an inactive owner. *)
let takes_guest_code = function
  | Access.Not_linked
  | Access.Guest_refused { refusal = Authz_slack_guest.Not_a_guest; _ } -> true
  | Access.Guest_refused
      { linked = _
      ; refusal =
          ( Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t)
          | Authz_slack_guest.Owner_inactive (_ : Authz_types.User_id.t)
          | Authz_slack_guest.Owner_revocation_pending (_ : Authz_types.User_id.t) )
      }
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Test_operator
  | Access.Guest { grant = _; linked = _ }
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Zone_uncertain (_ : Authz_zone.uncertain)
  | Access.Mention_path_unread _
  | Access.No_access_environment | Access.Wrong_installation -> false
;;

let mention_failure = function
  | Patchbay_toml.Storage_unavailable ->
    Error (Gw.Retryable_refusal "Slack mention policy storage is unavailable")
  | Wiring_rejected -> Ok (Gw.Intentionally_ignored Gw.Sender_unjudged)
;;

let verdict
  : type paths.
    path:paths path
    -> asked:(unit -> asked)
    -> Access.decision
    -> paths verdict
  =
  fun ~path ~asked decision ->
  let ask_for_a_code () = ask_notice (asked ()) in
  let surface = match path with Turn -> Connector_laws.Conversation | Ambient | Home -> Observation in
  match Connector_laws.route_for (Access.role decision) surface, decision with
  | Owner_turn, (Access.Linked_and_allowed _ | Access.Test_operator) -> Admitted
  | (Isolated_reply | Decline), (Access.Linked_and_allowed _ | Access.Test_operator) ->
    refused ~path ~notice:(fun () -> answers_only_the_allowed) Gw.Sender_unjudged
  | route, Access.Guest { grant; linked } ->
    (match path, route with
     | Turn, Isolated_reply -> Guest_admitted grant
     | Turn, (Owner_turn | Decline) | (Ambient | Home), (Owner_turn | Isolated_reply | Decline) ->
       refused ~path ~notice:ask_for_a_code (link_reason ~linked))
  | (Owner_turn | Isolated_reply | Decline), Access.Not_linked -> refused ~path ~notice:ask_for_a_code Gw.Sender_not_linked
  | (Owner_turn | Isolated_reply | Decline), Access.Guest_refused { linked; refusal = _ } ->
    (* Told to ask for a code only when one would let them in. *)
    let no_code () = if linked then not_allowed_notice else answers_only_the_allowed in
    let notice = if takes_guest_code decision then ask_for_a_code else no_code in
    refused ~path ~notice (link_reason ~linked)
  | (Owner_turn | Isolated_reply | Decline), Access.Linked_not_allowed (_ : Access.refusal) ->
    refused ~path ~notice:(fun () -> not_allowed_notice) Gw.Sender_not_allowed
  | (Owner_turn | Isolated_reply | Decline), Access.Zone_uncertain uncertain ->
    Turned_away
      { notice = None
      ; receipt = Error (Gw.Retryable_refusal (Authz_zone.uncertain_to_string uncertain))
      }
  | (Owner_turn | Isolated_reply | Decline), Access.Mention_path_unread error ->
    Turned_away { notice = None; receipt = mention_failure error }
  | (Owner_turn | Isolated_reply | Decline), Access.No_access_environment ->
    Turned_away { notice = None; receipt = Ok (Gw.Intentionally_ignored Gw.Sender_unjudged) }
  | (Owner_turn | Isolated_reply | Decline), Access.Wrong_installation ->
    Turned_away { notice = None; receipt = Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) }
;;

let path_label : type paths. paths path -> string = function
  | Turn -> "turn"
  | Ambient -> "ambient"
  | Home -> "home"
;;

(* What the authorization said, for the operator: a permission and the name
   of a permission set, never message text. *)
let refusal_detail = function
  | Access.Lacks_turn_permission { person = _; reason } -> Auth_gate.reason_to_string reason
  | Access.Link_revocation_pending
  | Access.Principal_inactive (_ : Authz_types.User_id.t)
  | Access.Principal_revocation_pending (_ : Authz_types.User_id.t)
  | Access.Keeper_refuses (_ : Authz_types.User_id.t) -> "-"
;;

(* ---- a link code sent by direct message (RFC a-keeper-app-links-its-owners-slack-account, D6) ---- *)

(* Only a writer whose account no live link names can redeem a link code. *)
let has_no_live_link = function
  | Access.Not_linked
  | Access.Guest_refused { linked = false; refusal = _ }
  | Access.Guest { grant = _; linked = false } -> true
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Test_operator
  | Access.Guest { grant = _; linked = true }
  | Access.Guest_refused { linked = true; refusal = _ }
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Zone_uncertain (_ : Authz_zone.uncertain)
  | Access.Mention_path_unread _
  | Access.No_access_environment | Access.Wrong_installation -> false
;;

(* A link id and a guest grant id, drawn as the server draws them: 64
   lowercase hex characters. *)
let record_id_bytes = 32

(* [Some] when [text] was a live code: the code is spent, whether or not the
   link is then written. [None] leaves the message to the decision. The
   code itself is never logged. *)
let link_by_code
  : type paths.
    paths path
    -> Runtime_account_access.keeper_access_environment
    -> Access.decision
    -> place:Access.place
    -> text:string option
    -> sender_team_id:string option
    -> user_id:string
    -> (Authz_types.User_id.t * (Authz_types.Slack_link_id.t, Authz_write.error) result) option
  =
  fun path environment decision ~place ~text ~sender_team_id ~user_id ->
  let open Option.Syntax in
  let* () =
    match path, place with
    | Turn, Access.Direct_message _ -> if has_no_live_link decision then Some () else None
    | Turn, Access.Channel { team_id = _; channel_id = _ }
    | (Ambient | Home), (Access.Direct_message _ | Access.Channel { team_id = _; channel_id = _ }) -> None
  in
  let* text = text in
  let* team = sender_team_id in
  let* zone =
    match environment with
    | Runtime_account_access.Multi_account_zone zone -> Some zone
    | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access -> None
  in
  let* team_id = Result.to_option (Authz_types.Slack_team_id.of_string team) in
  let* slack_user_id = Result.to_option (Authz_types.Slack_user_id.of_string user_id) in
  let* { Slack_account.Link_codes.person; account } =
    Slack_account.Link_codes.redeem
      Server_slack_link_codes.store
      ~now:(Ptime_clock.now ())
      ~team_id
      ~slack_user_id
      (String.trim text)
  in
  Some (person, Authz_slack_link.link zone ~person ~draw:(fun () -> Random_id.hex ~bytes:record_id_bytes) account)
;;

(* ---- an owner code sent by direct message (user decision 2026-12-22) ---- *)

(* [Some] when [text] was a live owner code of [keeper_name] that an account
   of the workspace its app is installed in sent there: the code is spent,
   whether or not the registration is then written. Whatever the account is
   already, the zone judges whether it becomes the owner, so the decision is
   not asked. A code from or to another workspace stays live. The code itself
   is never logged. *)
let owner_by_code
  : type paths.
    paths path
    -> Runtime_account_access.keeper_access_environment
    -> keeper_name:string
    -> place:Access.place
    -> text:string option
    -> sender_team_id:string option
    -> user_id:string
    -> (Authz_types.User_id.t * (Authz_types.Slack_link_id.t, Slack_link_flow.callback_error) result) option
  =
  fun path environment ~keeper_name ~place ~text ~sender_team_id ~user_id ->
  let open Option.Syntax in
  let* received_in =
    match path, place with
    | Turn, Access.Direct_message team -> team
    | Turn, Access.Channel { team_id = _; channel_id = _ }
    | (Ambient | Home), (Access.Direct_message (_ : string option) | Access.Channel { team_id = _; channel_id = _ }) ->
      None
  in
  let* code = Option.map String.trim text in
  let* zone =
    match environment with
    | Runtime_account_access.Multi_account_zone zone -> Some zone
    | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access -> None
  in
  let* engine_name = Result.to_option (Authz_types.Engine_name.of_string keeper_name) in
  let* team_id, slack_user_id = Access.account ~sender_team_id ~sender_user_id:user_id in
  let* app = Server_slack_link_codes.installation engine_name in
  let* () =
    if Authz_types.Slack_team_id.equal app.team_id team_id
       && String.equal (Authz_types.Slack_team_id.to_string app.team_id) received_in
    then Some ()
    else None
  in
  let* redeemed =
    Slack_account.Owner_codes.redeem
      Server_slack_link_codes.owners
      ~now:(Ptime_clock.now ())
      ~engine_name
      ~app
      ~slack_user_id
      code
  in
  (* The card that shows the code reads the owner again. *)
  Fun.protect
    ~finally:(fun () -> Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack)
    (fun () ->
      Some
        ( redeemed.manager
        , Slack_link_flow.register_by_code
            zone
            ~engine_name
            ~installation_matches:(fun () -> Server_slack_link_codes.still_installed engine_name app)
            ~draw:(fun () -> Random_id.hex ~bytes:record_id_bytes)
            redeemed ))
;;

(* ---- a guest code sent by direct message (user decision 2026-12-18) ---- *)

(* Why a spent code let nobody in. *)
type not_let_in =
  | Path_not_open of Slack_guest_routes.path_refusal
  | Not_granted of Authz_write.error

let not_let_in_to_string = function
  | Path_not_open refusal -> Slack_guest_routes.path_refusal_to_string refusal
  | Not_granted error -> Authz_write.error_to_string error
;;

(* [Some] when [text] was a live guest code of [keeper_name]: the code is
   spent, whether or not the grant is then written, and the zone judges
   whether its taker may still change the Keeper. The Keeper's guest path is
   opened before the grant is written, only for an invitation issued under the current registration. [None] leaves the message to the decision.
   That is so for a code whose end could not be saved, too: it lets nobody in
   now, and the writer is told to check the invitation, not to ask for a new
   one. The code itself is never logged. *)
let guest_by_code
  : type paths.
    paths path
    -> Runtime_account_access.keeper_access_environment
    -> Access.decision
    -> keeper_name:string
    -> place:Access.place
    -> text:string option
    -> sender_team_id:string option
    -> user_id:string
    -> base_path:string
    -> (Authz_types.User_id.t * (Authz_types.Slack_guest_grant_id.t, not_let_in) result) option
  =
  fun path environment decision ~keeper_name ~place ~text ~sender_team_id ~user_id ~base_path ->
  let open Option.Syntax in
  let* () =
    match path, place with
    | Turn, Access.Direct_message _ -> if takes_guest_code decision then Some () else None
    | Turn, Access.Channel { team_id = _; channel_id = _ }
    | (Ambient | Home), (Access.Direct_message _ | Access.Channel { team_id = _; channel_id = _ }) -> None
  in
  let* text = text in
  let* zone =
    match environment with
    | Runtime_account_access.Multi_account_zone zone -> Some zone
    | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access -> None
  in
  let* engine_name = Result.to_option (Authz_types.Engine_name.of_string keeper_name) in
  let* team_id, slack_user_id = Access.account ~sender_team_id ~sender_user_id:user_id in
  let* author, owner_link =
    match
      Slack_guest_codes.redeem
        (Slack_guest_codes.in_workspace ~base_path)
        ~now:(Ptime_clock.now ())
        ~engine_name
        (String.trim text)
    with
    | Ok redeemed -> redeemed
    | Error error ->
      Log.Server.error
        "Slack guest code not judged keeper=%s user=%s: %s"
        keeper_name user_id (Slack_guest_codes.storage_error_to_string error);
      None
  in
  (* A guest code from an older owner registration may no longer create
     the Keeper's guest path, even when the same person owns both. Check
     before patch I/O and again before committing the grant. *)
  let current () =
    match Authz_zone.read zone with
    | Error _ -> Error Slack_guest_routes.Patch_not_saved
    | Ok trusted ->
      let state = (trusted :> Authz_zone.snapshot).state in
      match Authz_state.slack_owner state engine_name with
      | Some (binding, owner)
        when Authz_record.Hash.equal binding.owner_link owner_link
             && Authz_types.User_id.equal owner.owner author
             && Option.is_some (Access.installed_workspace trusted ~keeper:keeper_name) ->
        Ok ()
      | Some _ | None -> Error Slack_guest_routes.Not_the_granter
  in
  let open_path () =
    let open Result.Syntax in
    let* () = current () in
    let* () = Server_slack_guest_patch.open_path ~base_path ~zone ~author engine_name in
    current ()
  in
  (* The code has been spent. Refresh after the path and grant attempts so
     a reader sees their result, including when a refusal leaves no guest. *)
  Fun.protect
    ~finally:(fun () -> Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack)
    (fun () ->
      Some
        ( author
        , match open_path () with
          | Error refusal -> Error (Path_not_open refusal)
          | Ok () ->
            Authz_slack_guest.grant
              zone
              ~author
              ~engine_name
              ~subject:(Authz_slack_guest_event.By_code { owner_link; team_id; slack_user_id })
              ~draw:(fun () -> Random_id.hex ~bytes:record_id_bytes)
            |> Result.map_error (fun error -> Not_granted error) ))
;;

let code_sent ~tell notice reason =
  tell notice;
  Turned_away { notice = Some (notice_text notice); receipt = Ok (Gw.Intentionally_ignored reason) }
;;

(* What the decision makes of an event that carried no live code: logged,
   told and handed back. *)
let judged
  : type paths.
    path:paths path
    -> tell:(notice -> unit)
    -> environment:Runtime_account_access.keeper_access_environment
    -> keeper_name:string
    -> channel_id:string
    -> event_id:string
    -> user_id:string
    -> sender_team_id:string option
    -> place:Access.place
    -> Access.decision
    -> paths verdict
  =
  fun ~path ~tell ~environment ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place decision ->
  let turned_away detail =
    Log.Server.info
      "Slack sender turned away path=%s keeper=%s channel=%s user=%s team=%s event=%s decision=%s detail=%s"
      (path_label path) keeper_name channel_id user_id
      (Option.value sender_team_id ~default:"(none)")
      event_id (Access.decision_code decision) detail
  in
  (match decision with
   | Access.Linked_and_allowed (_ : Authz_types.User_id.t) | Access.Test_operator -> ()
   | Access.Guest { grant = _; linked = _ } ->
     (match path with
      | Turn -> ()
      | Ambient | Home -> turned_away "a guest is answered on the turn path only")
   | Access.Not_linked | Access.Wrong_installation | Access.Mention_path_unread _ -> turned_away "-"
   | Access.Linked_not_allowed refusal -> turned_away (refusal_detail refusal)
   | Access.Guest_refused { linked = _; refusal } ->
     turned_away (Authz_slack_guest.refusal_to_string refusal)
   | Access.Zone_uncertain uncertain ->
     Log.Server.error
       "Slack sender not judged, the authorization zone is uncertain path=%s keeper=%s channel=%s event=%s: %s"
       (path_label path) keeper_name channel_id event_id (Authz_zone.uncertain_detail uncertain)
   | Access.No_access_environment ->
     Log.Server.error
       "Slack sender not judged, the process published no access path=%s keeper=%s channel=%s event=%s"
       (path_label path) keeper_name channel_id event_id);
  let verdict = verdict ~path ~asked:(asked ~environment ~keeper_name ~sender_team_id ~place) decision in
  (match verdict with
   | Turned_away { notice = Some text; receipt = _ } -> tell (Sender_refused text)
   | Turned_away { notice = None; receipt = _ } | Admitted -> ()
   | Guest_admitted (_ : Access.grant) -> ());
  verdict
;;

(* The stores match the whole trimmed DM. An embedded code is still
   private, but asking for a replacement would discard a usable code.
   Describe an existing registration only to the sender in the app DM. *)
let unspent_notice ~place (decision : Access.decision) code =
  let open Slack_control_code in
  let reason =
    match code with
    | Alone Link | Embedded Link -> Gw.Link_code_sent
    | Alone Owner | Embedded Owner -> Gw.Owner_code_sent
    | Alone Guest | Embedded Guest -> Gw.Guest_code_sent
  in
  let notice =
    match place with
    (* {!handle_codes} has ended it, whoever posted it. *)
    | Access.Channel _ when (match code with
                             | Alone Owner | Embedded Owner -> true
                             | Alone (Link | Guest) | Embedded (Link | Guest) -> false) ->
      "채널에 올린 주인 등록 코드는 다른 사람도 볼 수 있어서 더는 쓸 수 없습니다. MASC에서 새 코드를 받아 이 앱의 DM으로 보내 주세요."
    | Access.Channel _ -> "코드는 채널에 올리지 말고 이 앱의 DM으로 보내 주세요."
    | Access.Direct_message _ ->
      match code with
      | Embedded _ -> "설명이나 서식을 빼고 코드만 이 앱의 DM으로 보내 주세요."
      | Alone Link ->
        (match decision with
         | Linked_and_allowed _ | Guest { linked = true; _ } | Guest_refused { linked = true; _ }
         | Linked_not_allowed (Keeper_refuses _ | Lacks_turn_permission _) ->
           "이 Slack 계정은 이미 MASC에 연결되어 있습니다."
         | Linked_not_allowed (Link_revocation_pending | Principal_inactive _
                               | Principal_revocation_pending _)
         | Test_operator | No_access_environment | Wrong_installation | Zone_uncertain _ | Mention_path_unread _ ->
           "지금은 연결 상태를 확인할 수 없습니다. MASC에서 계정 상태를 확인해 주세요."
         | Guest { linked = false; _ } | Guest_refused { linked = false; _ } | Not_linked ->
           "이 연결 코드를 확인하지 못했습니다. MASC에서 연결 상태와 코드의 유효 시간을 확인해 주세요.")
      | Alone Owner ->
        (match decision with
         | Linked_and_allowed _ -> "이미 이 Keeper의 주인입니다."
         | Test_operator | No_access_environment | Wrong_installation | Zone_uncertain _ | Mention_path_unread _
         | Linked_not_allowed _ | Guest _ | Guest_refused _ | Not_linked ->
           "이 주인 등록 코드를 확인하지 못했습니다. 코드를 만든 Keeper의 앱에, 그 앱을 설치한 워크스페이스의 계정으로 보냈는지 확인해 주세요. \
            맞다면 MASC에서 새 코드를 받아 주세요.")
      | Alone Guest ->
        (match decision with
         | Guest _ -> "이미 이 Keeper의 손님입니다."
         | Linked_and_allowed _ -> "이미 이 Keeper와 대화할 수 있습니다."
         | Test_operator | No_access_environment | Wrong_installation | Zone_uncertain _ | Mention_path_unread _
         | Linked_not_allowed _ | Guest_refused _ | Not_linked ->
           "이 초대를 확인하지 못했습니다. 초대한 분에게 앱과 초대 상태를 확인해 주세요.")
  in
  reason, notice
;;

let handle_codes
  : type paths.
    Runtime_account_access.keeper_access_environment
    -> Access.decision
    -> path:paths path
    -> base_path:string
    -> tell:(notice -> unit)
    -> keeper_name:string
    -> channel_id:string
    -> event_id:string
    -> user_id:string
    -> sender_team_id:string option
    -> place:Access.place
    -> text:string option
    -> paths verdict
  =
  fun environment decision ~path ~base_path ~tell ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place ~text ->
  (* Anyone in a channel can send an owner code they read there, and the
     first owner cannot be replaced. *)
  (match place, text with
   | Access.Channel { team_id = _; channel_id = _ }, Some text ->
     Slack_account.Owner_codes.withdraw Server_slack_link_codes.owners ~now:(Ptime_clock.now ()) text
   | Access.Channel { team_id = _; channel_id = _ }, None
   | Access.Direct_message (_ : string option), (Some _ | None) -> ());
  match owner_by_code path environment ~keeper_name ~place ~text ~sender_team_id ~user_id with
  | Some (person, registered) ->
    let notice =
      match registered with
      | Ok link_id ->
        Log.Server.info
          "Slack owner registered by an owner code keeper=%s channel=%s user=%s team=%s person=%s link=%s event=%s"
          keeper_name channel_id user_id
          (Option.value sender_team_id ~default:"(none)")
          (Authz_types.User_id.to_string person)
          (Authz_types.Slack_link_id.to_string link_id)
          event_id;
        Owner_by_code { person; link_id }
      | Error error ->
        Log.Server.error
          "Slack owner not registered by a spent owner code keeper=%s channel=%s user=%s team=%s person=%s event=%s: %s"
          keeper_name channel_id user_id
          (Option.value sender_team_id ~default:"(none)")
          (Authz_types.User_id.to_string person)
          event_id (Slack_link_flow.callback_error_to_string error);
        Information (owner_not_registered_notice error)
    in
    code_sent ~tell notice Gw.Owner_code_sent
  | None ->
  match link_by_code path environment decision ~place ~text ~sender_team_id ~user_id with
  | Some (person, linked) ->
    let notice =
      match linked with
      | Ok link_id ->
        Log.Server.info
          "Slack account linked by a link code keeper=%s channel=%s user=%s team=%s person=%s link=%s event=%s"
          keeper_name channel_id user_id
          (Option.value sender_team_id ~default:"(none)")
          (Authz_types.User_id.to_string person)
          (Authz_types.Slack_link_id.to_string link_id)
          event_id;
        Linked_by_code { person; link_id }
      | Error error ->
        Log.Server.error
          "Slack account not linked by a spent link code keeper=%s channel=%s user=%s team=%s person=%s event=%s: %s"
          keeper_name channel_id user_id
          (Option.value sender_team_id ~default:"(none)")
          (Authz_types.User_id.to_string person)
          event_id (Authz_write.error_to_string error);
        Information code_link_failed_notice
    in
    code_sent ~tell notice Gw.Link_code_sent
  | None ->
    (match
       guest_by_code path environment decision ~keeper_name ~place ~text ~sender_team_id ~user_id
         ~base_path
     with
     | Some (author, granted) ->
       let notice =
         match granted with
         | Ok grant_id ->
           Log.Server.info
             "Slack guest granted by a guest code keeper=%s channel=%s user=%s team=%s author=%s grant=%s event=%s"
             keeper_name channel_id user_id
             (Option.value sender_team_id ~default:"(none)")
             (Authz_types.User_id.to_string author)
             (Authz_types.Slack_guest_grant_id.to_string grant_id)
             event_id;
           Guest_by_code grant_id
         | Error error ->
           Log.Server.error
             "Slack guest not granted by a spent guest code keeper=%s channel=%s user=%s team=%s author=%s event=%s: %s"
             keeper_name channel_id user_id
             (Option.value sender_team_id ~default:"(none)")
             (Authz_types.User_id.to_string author)
             event_id (not_let_in_to_string error);
           Information guest_code_failed_notice
       in
       code_sent ~tell notice Gw.Guest_code_sent
     | None ->
       match Option.bind text Slack_control_code.presentation with
       | Some code ->
         let reason, notice = unspent_notice ~place decision code in
         (match path with
          | Turn -> code_sent ~tell (Information notice) reason
          | Ambient | Home -> refused ~path ~notice:(fun () -> notice) reason)
       | None ->
         judged ~path ~tell ~environment ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place decision)
;;

let gate ~path ~direct_mention ~base_path ~tell ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place ~text =
  let environment = Runtime_account_access.keeper_access_environment () in
  let decision, registration =
    Access.decide_with_registration ~direct_mention environment ~keeper:keeper_name
      ~sender_team_id ~sender_user_id:user_id ~place
  in
  (* An app put in place of the registered one is not the owner's yet, and an
     owner code is how they make it so. *)
  let holds_owner_code = Option.fold ~none:false ~some:Slack_account.Owner_codes.is_owner_code text in
  let result =
    match decision with
    | (Access.Linked_and_allowed _ | Access.Guest _) when Option.is_none registration ->
      refused ~path ~notice:(fun () -> not_allowed_notice) Gw.Sender_unjudged
    | Access.Zone_uncertain _ | Access.Mention_path_unread _ ->
      judged ~path ~tell ~environment ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place decision
    | Access.Wrong_installation when not holds_owner_code ->
      judged ~path ~tell ~environment ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place decision
    | Access.Wrong_installation
    | Access.Linked_and_allowed _ | Access.Guest _ | Access.Not_linked
    | Access.Linked_not_allowed _ | Access.Guest_refused _ | Access.Test_operator
    | Access.No_access_environment ->
      handle_codes environment decision ~path ~base_path ~tell ~keeper_name ~channel_id ~event_id ~user_id
        ~sender_team_id ~place ~text
  in
  result, registration
;;

let presser_of_decision decision =
  match Connector_laws.route_for (Access.role decision) Management with
  | Owner_turn -> Slack_tool_approval.Linked_and_allowed
  | Decline | Isolated_reply -> Slack_tool_approval.Not_allowed (Access.decision_code decision)
;;

type presser_judgment =
  { presser : Slack_tool_approval.presser
  ; operator_keeper : bool
  }

let judge_presser ~keeper_name ~user_team_id ~user_id =
  let { Access.decision; operator_keeper } =
    Access.decide_presser
      (Runtime_account_access.keeper_access_environment ())
      ~keeper:keeper_name
      ~sender_team_id:user_team_id
      ~sender_user_id:user_id
  in
  match decision with
  | Access.Zone_uncertain uncertain ->
    Log.Server.error
      "Slack tool approval not judged, the authorization zone is uncertain keeper=%s user=%s: %s"
      keeper_name user_id (Authz_zone.uncertain_detail uncertain);
    Error (Gw.Retryable_refusal (Authz_zone.uncertain_to_string uncertain))
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Guest { grant = _; linked = _ }
  | Access.Not_linked
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Guest_refused { linked = _; refusal = _ }
  | Access.Test_operator
  | Access.Mention_path_unread _
  | Access.No_access_environment | Access.Wrong_installation ->
    Ok { presser = presser_of_decision decision; operator_keeper }
;;

let approval_refusal_notice = function
  | Slack_tool_approval.Not_an_operator_keeper ->
    "Slack에서는 운영 Keeper의 도구 승인만 받습니다. 대시보드 또는 TUI에서 승인해 주세요."
  | Slack_tool_approval.Presser_not_allowed (_ : string) ->
    "이 도구 승인 요청은 이 Keeper에 주인으로 등록한 Slack 계정만 응답할 수 있습니다. 대시보드 또는 TUI에서 승인해 주세요."
  | Slack_tool_approval.No_clicking_user -> "Slack 사용자 정보를 확인할 수 없습니다."
;;
