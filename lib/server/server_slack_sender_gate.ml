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
  | Guest_admitted : Authz_types.Slack_guest_grant_id.t -> takes_guests verdict
  | Turned_away :
      { notice : string option
      ; receipt : (Gw.ingress_receipt, Gw.ingress_refusal) result
      }
      -> _ verdict

let mention slack_user_id = "<@" ^ Authz_types.Slack_user_id.to_string slack_user_id ^ ">"

let answers_only_the_allowed = "이 Keeper는 허락받은 사람에게만 답해요."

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
  | Access.Direct_message -> true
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

let linked_by_code_notice person =
  "연결했어요. 이제 이 Slack 계정으로 Keeper에게 한 말은 masc 사용자 "
  ^ Authz_types.User_id.to_string person
  ^ "의 말이 돼요. 직접 받은 코드가 아니면 바로 운영자에게 알려 주세요."
;;

let code_link_failed_notice = "연결하지 못했어요. masc 대시보드에서 새 코드를 받아 다시 보내 주세요."
let guest_by_code_notice = "이 Keeper의 손님이 됐어요. 이제 하고 싶은 말을 보내 주세요."

let guest_code_failed_notice =
  "손님이 되지 못했어요. 코드를 준 분에게 새 코드를 받아 다시 보내 주세요."
;;

let not_allowed_notice = "이 Slack 계정에 연결된 masc 계정은 이 Keeper와 대화할 수 없습니다."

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

(* A writer the Keeper answers neither by a link nor by a grant may become
   its guest with a code, which writes a grant that names them: so may a
   writer in a channel whose held grant names only the channel. Any other
   refusal stands: a guest grant would not let a held unlink, a disabled
   person or a person without the turn permission in
   ({!Slack_sender_access}). Nor would a code help a writer to a Person
   Keeper whose owner is disabled or held, since only that owner takes its
   codes and the zone refuses them as the author, or a writer whose own
   grant is held, which stays live, so a second is refused as granted. *)
let takes_guest_code = function
  | Access.Not_linked
  | Access.Guest_refused
      { linked = _
      ; refusal =
          ( Authz_slack_guest.Not_a_guest
          | Authz_slack_guest.Channel_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t) )
      } -> true
  | Access.Guest_refused
      { linked = _
      ; refusal =
          ( Authz_slack_guest.Person_grant_revocation_pending (_ : Authz_types.Slack_guest_grant_id.t)
          | Authz_slack_guest.Owner_inactive (_ : Authz_types.User_id.t)
          | Authz_slack_guest.Owner_revocation_pending (_ : Authz_types.User_id.t) )
      }
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Links_not_in_force
  | Access.Guest { grant = _; linked = _ }
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Zone_uncertain (_ : Authz_zone.uncertain)
  | Access.No_access_environment -> false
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
  match decision with
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t) | Access.Links_not_in_force -> Admitted
  | Access.Guest { grant; linked } ->
    (match path with
     | Turn -> Guest_admitted grant
     | Ambient | Home ->
       (* Neither takes a guest: turned away as the link left them, told
          nothing. *)
       refused ~path ~notice:ask_for_a_code (link_reason ~linked))
  | Access.Not_linked -> refused ~path ~notice:ask_for_a_code Gw.Sender_not_linked
  | Access.Guest_refused { linked; refusal = _ } ->
    (* Told to ask for a code only when one would let them in. *)
    let no_code () = if linked then not_allowed_notice else answers_only_the_allowed in
    let notice = if takes_guest_code decision then ask_for_a_code else no_code in
    refused ~path ~notice (link_reason ~linked)
  | Access.Linked_not_allowed (_ : Access.refusal) ->
    refused ~path ~notice:(fun () -> not_allowed_notice) Gw.Sender_not_allowed
  | Access.Zone_uncertain uncertain ->
    Turned_away
      { notice = None
      ; receipt = Error (Gw.Retryable_refusal (Authz_zone.uncertain_to_string uncertain))
      }
  | Access.No_access_environment ->
    Turned_away { notice = None; receipt = Ok (Gw.Intentionally_ignored Gw.Sender_unjudged) }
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

(* A writer whose account no live link names may link it with a code. One
   with a live link never does: their message is theirs, and stays a turn. *)
let has_no_live_link = function
  | Access.Not_linked
  | Access.Guest_refused { linked = false; refusal = _ }
  | Access.Guest { grant = _; linked = false } -> true
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Access.Links_not_in_force
  | Access.Guest { grant = _; linked = true }
  | Access.Guest_refused { linked = true; refusal = _ }
  | Access.Linked_not_allowed (_ : Access.refusal)
  | Access.Zone_uncertain (_ : Authz_zone.uncertain)
  | Access.No_access_environment -> false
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
    -> (Authz_types.User_id.t * (Authz_types.Slack_link_id.t, Authz_slack_link.error) result) option
  =
  fun path environment decision ~place ~text ~sender_team_id ~user_id ->
  let ( let* ) = Option.bind in
  let* () =
    match path, place with
    | Turn, Access.Direct_message -> if has_no_live_link decision then Some () else None
    | Turn, Access.Channel { team_id = _; channel_id = _ }
    | (Ambient | Home), (Access.Direct_message | Access.Channel { team_id = _; channel_id = _ }) -> None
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

(* ---- a guest code sent by direct message (user decision 2026-12-18) ---- *)

(* Why a spent code let nobody in. *)
type not_let_in =
  | Path_not_open of Slack_guest_routes.path_refusal
  | Not_granted of Authz_slack_guest.error

let not_let_in_to_string = function
  | Path_not_open refusal -> Slack_guest_routes.path_refusal_to_string refusal
  | Not_granted error -> Authz_slack_guest.error_to_string error
;;

(* [Some] when [text] was a live guest code of [keeper_name]: the code is
   spent, whether or not the grant is then written, and the zone judges
   whether its taker may still change the Keeper. The Keeper's guest path is
   opened before the grant is written, as on the card
   ({!Slack_guest_routes.grant}). [None] leaves the message to the decision.
   The code itself is never logged. *)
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
  let ( let* ) = Option.bind in
  let* () =
    match path, place with
    | Turn, Access.Direct_message -> if takes_guest_code decision then Some () else None
    | Turn, Access.Channel { team_id = _; channel_id = _ }
    | (Ambient | Home), (Access.Direct_message | Access.Channel { team_id = _; channel_id = _ }) -> None
  in
  let* text = text in
  let* zone =
    match environment with
    | Runtime_account_access.Multi_account_zone zone -> Some zone
    | Runtime_account_access.Test_operator_access | Runtime_account_access.No_keeper_access -> None
  in
  let* engine_name = Result.to_option (Authz_types.Engine_name.of_string keeper_name) in
  let* team_id, slack_user_id = Access.account ~sender_team_id ~sender_user_id:user_id in
  let* author =
    Slack_guest_codes.redeem
      Server_slack_guest_codes.store
      ~now:(Ptime_clock.now ())
      ~engine_name
      (String.trim text)
  in
  Some
    ( author
    , match Server_slack_guest_patch.open_path ~base_path ~zone ~author engine_name with
      | Error refusal -> Error (Path_not_open refusal)
      | Ok () ->
        Authz_slack_guest.grant
          zone
          ~author
          ~engine_name
          ~subject:(Authz_slack_guest_event.Person { team_id; slack_user_id })
          ~draw:(fun () -> Random_id.hex ~bytes:record_id_bytes)
        |> Result.map_error (fun error -> Not_granted error) )
;;

let code_sent ~tell notice reason =
  tell notice;
  Turned_away { notice = Some notice; receipt = Ok (Gw.Intentionally_ignored reason) }
;;

(* What the decision makes of an event that carried no live code: logged,
   told and handed back. *)
let judged
  : type paths.
    path:paths path
    -> tell:(string -> unit)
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
   | Access.Linked_and_allowed (_ : Authz_types.User_id.t) | Access.Links_not_in_force -> ()
   | Access.Guest { grant = _; linked = _ } ->
     (match path with
      | Turn -> ()
      | Ambient | Home -> turned_away "a guest is answered on the turn path only")
   | Access.Not_linked -> turned_away "-"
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
   | Turned_away { notice = Some text; receipt = _ } -> tell text
   | Turned_away { notice = None; receipt = _ } | Admitted -> ()
   | Guest_admitted (_ : Authz_types.Slack_guest_grant_id.t) -> ());
  verdict
;;

let gate
  : type paths.
    path:paths path
    -> base_path:string
    -> tell:(string -> unit)
    -> name_guest:(Authz_types.Slack_guest_grant_id.t -> unit)
    -> keeper_name:string
    -> channel_id:string
    -> event_id:string
    -> user_id:string
    -> sender_team_id:string option
    -> place:Access.place
    -> text:string option
    -> paths verdict
  =
  fun ~path ~base_path ~tell ~name_guest ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place ~text ->
  let environment = Runtime_account_access.keeper_access_environment () in
  let decision =
    Access.decide environment ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id ~place
  in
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
        linked_by_code_notice person
      | Error error ->
        Log.Server.error
          "Slack account not linked by a spent link code keeper=%s channel=%s user=%s team=%s person=%s event=%s: %s"
          keeper_name channel_id user_id
          (Option.value sender_team_id ~default:"(none)")
          (Authz_types.User_id.to_string person)
          event_id (Authz_slack_link.error_to_string error);
        code_link_failed_notice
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
           guest_by_code_notice
         | Error error ->
           Log.Server.error
             "Slack guest not granted by a spent guest code keeper=%s channel=%s user=%s team=%s author=%s event=%s: %s"
             keeper_name channel_id user_id
             (Option.value sender_team_id ~default:"(none)")
             (Authz_types.User_id.to_string author)
             event_id (not_let_in_to_string error);
           guest_code_failed_notice
       in
       let turned_away = code_sent ~tell notice Gw.Guest_code_sent in
       (* The notice first: both wait on the same lane, and Slack can be slow
          to give a name. *)
       (match granted with
        | Error _ -> ()
        | Ok grant_id ->
          (try name_guest grant_id with
           | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn -> raise exn
           | _ -> Log.Server.warn "Slack guest name handoff failed keeper=%s" keeper_name));
       turned_away
     | None ->
       judged ~path ~tell ~environment ~keeper_name ~channel_id ~event_id ~user_id ~sender_team_id ~place decision)
;;

let presser_of_decision = function
  | Access.Links_not_in_force -> Slack_tool_approval.Links_not_in_force
  | Access.Linked_and_allowed (_ : Authz_types.User_id.t) -> Slack_tool_approval.Linked_and_allowed
  | ( Access.Guest { grant = _; linked = _ }
    | Access.Not_linked
    | Access.Linked_not_allowed (_ : Access.refusal)
    | Access.Guest_refused { linked = _; refusal = _ }
    | Access.Zone_uncertain (_ : Authz_zone.uncertain)
    | Access.No_access_environment ) as refused ->
    Slack_tool_approval.Not_allowed (Access.decision_code refused)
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
  | Access.Links_not_in_force
  | Access.No_access_environment -> Ok { presser = presser_of_decision decision; operator_keeper }
;;

let approval_refusal_notice = function
  | Slack_tool_approval.Not_an_operator_keeper ->
    "Slack에서는 Operator Keeper의 도구 승인만 받습니다. 대시보드 또는 TUI에서 승인해 주세요."
  | Slack_tool_approval.Presser_not_allowed (_ : string) ->
    "이 도구 승인 요청은 이 Keeper를 다룰 수 있는 masc 계정에 연결된 Slack 계정만 응답할 수 있습니다. 대시보드 또는 TUI에서 승인해 주세요."
  | Slack_tool_approval.No_clicking_user
  | Slack_tool_approval.No_user_only_operator
  | Slack_tool_approval.Blank_user_only_operator
  | Slack_tool_approval.Not_the_user_only_operator { clicking = _; operator_id = _ } ->
    "이 도구 승인 요청은 설정된 운영자만 Slack에서 응답할 수 있습니다. 대시보드 또는 TUI에서 승인해 주세요."
;;
