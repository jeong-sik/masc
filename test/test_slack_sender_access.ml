(* Who a Keeper answers through a Slack app (user decision 2026-12-14),
   against a real zone: an installation with an Admin, a member, a Player,
   an Operator Keeper and a member's Person Keeper, where Slack accounts are
   linked through ID tokens signed with an RSA key made for the run. The
   gateway that applies the decision is tested in
   test_server_slack_sender_gate. The "turn" group checks that a queued
   Slack message's turn finds its person from the link log when it starts.
   No network. *)

open Alcotest
open Masc
module F = Masc_test_rbac_fixture
module A = Slack_sender_access

let operator_keeper = "luna"
let person_keeper = "worker-keeper"
let team = "T0TEAM1"

let get = function
  | Ok value -> value
  | Error _ -> fail "fixture value rejected"
;;

(* ---- the Slack side: Oidc_slack.verify alone makes what a link names ---- *)

let client_id = "fixture-client.slack"
let nonce = "nonce-of-this-link"
let token_now_s = 1_797_206_400

let proof account =
  let claims =
    [ "iss", `String Oidc_slack.issuer
    ; "aud", `String client_id
    ; "nonce", `String nonce
    ; "iat", `Int token_now_s
    ; "exp", `Int (token_now_s + 3600)
    ; "https://slack.com/team_id", `String team
    ; "https://slack.com/user_id", `String account
    ]
  in
  match Ptime.of_float_s (Float.of_int token_now_s) with
  | None -> fail "the clock left the range of Ptime"
  | Some now ->
    (match
       Oidc_slack.verify
         ~jwks:(Slack_id_token_fixture.jwks ())
         ~now
         ~client_id
         ~nonce
         (Slack_id_token_fixture.sign claims)
     with
     | Ok identity -> identity
     | Error error -> failf "the fixture token was refused: %s" (Oidc_slack.error_to_string error))
;;

let link (t : F.t) ~person ~account =
  match Authz_slack_link.link t.zone ~person ~draw:(fun () -> "link-" ^ String.lowercase_ascii account) (proof account) with
  | Ok (_ : Authz_types.Slack_link_id.t) -> ()
  | Error error -> failf "no link was written: %s" (Authz_slack_link.error_to_string error)
;;

let commit (t : F.t) ~author ~kind body =
  match Authz_zone.commit t.zone { Authz_zone.author; kind; body } with
  | Ok (_ : Authz_zone.committed) -> ()
  | Error error -> failf "the record was refused: %s" (Authz_zone.error_detail error)
;;

let disable (t : F.t) user_id =
  commit
    t
    ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human t.admin_user_id))
    ~kind:Authz_record.Kind.Principal
    (get (Authz_principal_event.to_body (Authz_principal_event.Disabled { user_id })))
;;

(* A permission set that holds [permissions] only, attached to [user_id]. *)
let narrow (t : F.t) user_id permissions =
  let author = Authz_records.Author.Authenticated (Authz_types.Principal.Human t.admin_user_id) in
  let permission_set_id = get (Authz_types.Permission_set_id.of_string "ps-narrow") in
  commit
    t
    ~author
    ~kind:Authz_record.Kind.Permission_set
    (get
       (Authz_permission_set_event.to_body
          (Authz_permission_set_event.Created
             { permission_set_id
             ; definition =
                 { name = get (Authz_permission_set_event.Name.of_string "narrow")
                 ; permissions = Authz_permission_set_event.Permissions.of_list permissions
                 ; scope =
                     { runtimes = Authz_types.Runtime_scope.all
                     ; allowed_effects = Authz_types.Effect_scope.all
                     }
                 }
             })));
  commit
    t
    ~author
    ~kind:Authz_record.Kind.Permission_set_attachment
    (get
       (Authz_permission_set_attachment_event.to_body
          (Authz_permission_set_attachment_event.Attached { user_id; permission_set_id })))
;;

let turn_accounts_off (t : F.t) =
  commit
    t
    ~author:Authz_records.Author.Local_operator
    ~kind:Authz_record.Kind.Mode_event
    (get
       (Authz_mode_event.to_body
          { Authz_mode_event.event = Authz_mode_event.Off; workspace_id = t.workspace_id }))
;;

(* An Admin with a linked account, a member with one, an Operator Keeper and
   the member's Person Keeper. *)
let with_installation f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    F.create_person_keeper t ~owner:t.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
    link t ~person:t.admin_user_id ~account:"U0ADMIN1";
    link t ~person:t.worker_user_id ~account:"U0MEMBER1";
    link t ~person:t.player_user_id ~account:"U0PLAYER1";
    f t)
;;

let decide (t : F.t) ?(team_id = Some team) ~keeper account =
  A.decide (Runtime_account_access.Multi_account_zone t.zone) ~keeper ~sender_team_id:team_id
    ~sender_user_id:account
;;

let code = A.decision_code

(* ---- the decision ---- *)

let an_admin_talks_to_an_operator_keeper () =
  with_installation (fun t ->
    match decide t ~keeper:operator_keeper "U0ADMIN1" with
    | A.Linked_and_allowed person ->
      check bool "for the Admin" true (Authz_types.User_id.equal person t.admin_user_id)
    | other -> failf "the Admin was turned away: %s" (code other))
;;

let a_member_does_not_talk_to_an_operator_keeper () =
  with_installation (fun t ->
    check string "a member on an Operator Keeper" "keeper_refuses"
      (code (decide t ~keeper:operator_keeper "U0MEMBER1"));
    check string "the member on their own Person Keeper" "linked_and_allowed"
      (code (decide t ~keeper:person_keeper "U0MEMBER1"));
    check string "an Admin on another person's Person Keeper" "keeper_refuses"
      (code (decide t ~keeper:person_keeper "U0ADMIN1")))
;;

let an_unlinked_account_is_asked_to_link () =
  with_installation (fun t ->
    check string "no link names it" "not_linked" (code (decide t ~keeper:operator_keeper "U0STRANGER"));
    check string "the Admin's id in another workspace" "not_linked"
      (code (decide t ~team_id:(Some "T0OTHER") ~keeper:operator_keeper "U0ADMIN1"));
    check string "an event that names no workspace" "not_linked"
      (code (decide t ~team_id:None ~keeper:operator_keeper "U0ADMIN1")))
;;

(* The dashboard's turn route asks the permission of its tool before the
   Keeper; so does a Slack app, so a person the dashboard refuses a turn is
   refused in Slack too. *)
let a_person_without_the_turn_permission_does_not_talk () =
  with_installation (fun t ->
    check string "a Player" "lacks_turn_permission"
      (code (decide t ~keeper:operator_keeper "U0PLAYER1"));
    narrow t t.worker_user_id [ Masc_domain.CanReadState ];
    check string "a member whose set leaves out the turn, on their own Keeper"
      "lacks_turn_permission" (code (decide t ~keeper:person_keeper "U0MEMBER1")))
;;

let a_disabled_owner_does_not_talk () =
  with_installation (fun t ->
    disable t t.worker_user_id;
    check string "on their own Keeper" "principal_inactive"
      (code (decide t ~keeper:person_keeper "U0MEMBER1")))
;;

let links_are_not_in_force_without_accounts () =
  with_installation (fun t ->
    turn_accounts_off t;
    check string "accounts off" "links_not_in_force"
      (code (decide t ~keeper:operator_keeper "U0STRANGER")));
  check string "a test with operator access" "links_not_in_force"
    (code
       (A.decide Runtime_account_access.Test_operator_access ~keeper:operator_keeper
          ~sender_team_id:(Some team) ~sender_user_id:"U0STRANGER"));
  check string "no access published" "no_access_environment"
    (code
       (A.decide Runtime_account_access.No_keeper_access ~keeper:operator_keeper
          ~sender_team_id:(Some team) ~sender_user_id:"U0STRANGER"))
;;

(* ---- Keeper_access: a linked person is judged as their browser session ---- *)

let scopes =
  Keeper_access_scope.[ Private_read; Private_mutate; Sandbox_or_stop; Operator_admin ]
;;

let session_of state user_id =
  let principal = Authz_types.Principal.Human user_id in
  Keeper_access.Caller
    { Auth_gate.principal
    ; binding = Auth_gate.Session (get (Authz_types.Session_id.of_string "fixture-session"))
    ; pat_binding = Authz_types.Pat_binding.Not_pat
    ; role = Auth_gate.role_of state principal
    ; narrowing = Auth.narrowing_of_principal state principal
    }
;;

let judgments state caller keeper =
  List.map (fun scope -> Keeper_access.check ~state ~caller ~scope ~keeper) scopes
;;

let a_linked_person_is_judged_as_their_session () =
  with_installation (fun t ->
    let state = (Authz_zone.snapshot t.zone).Authz_zone.state in
    let linked user_id = Keeper_access.Slack_linked_person user_id in
    let both label user_id keeper expected =
      check (list bool) (label ^ ", as the session") (judgments state (session_of state user_id) keeper)
        (judgments state (linked user_id) keeper);
      check (list bool) label expected (judgments state (linked user_id) keeper)
    in
    (* Private_read, Private_mutate, Sandbox_or_stop, Operator_admin. *)
    both "Admin on an Operator Keeper" t.admin_user_id operator_keeper [ true; true; true; true ];
    both "member on an Operator Keeper" t.worker_user_id operator_keeper [ false; false; false; false ];
    both "owner on their Person Keeper" t.worker_user_id person_keeper [ true; true; true; false ];
    both "Admin on another's Person Keeper" t.admin_user_id person_keeper [ false; false; true; false ];
    both "an unregistered Keeper" t.admin_user_id "nobody" [ false; false; false; false ];
    both "Player on an Operator Keeper" t.player_user_id operator_keeper [ false; false; false; false ];
    (match
       Authz_keeper.set_readers t.zone ~user_id:t.worker_user_id
         ~keeper_id:(get (Authz_types.Keeper_id.of_string "keeper-w"))
         Authz_keeper_event.Shared_pool
     with
     | Ok () -> ()
     | Error error -> fail (Authz_keeper.error_detail error));
    let state = (Authz_zone.snapshot t.zone).Authz_zone.state in
    let both label user_id keeper expected =
      check (list bool) (label ^ ", as the session") (judgments state (session_of state user_id) keeper)
        (judgments state (linked user_id) keeper);
      check (list bool) label expected (judgments state (linked user_id) keeper)
    in
    both "Admin on a shared Person Keeper" t.admin_user_id person_keeper [ true; false; true; false ];
    both "Player on a shared Person Keeper" t.player_user_id person_keeper [ false; false; false; false ];
    disable t t.worker_user_id;
    let state = (Authz_zone.snapshot t.zone).Authz_zone.state in
    check (list bool) "a disabled owner on their Person Keeper" [ false; false; false; false ]
      (judgments state (linked t.worker_user_id) person_keeper))
;;

(* ---- the turn finds its speaker when it starts ---- *)

(* A DM to the Person Keeper's own app, as the gateway routes it. *)
let dm_route ?(sender_team_id = Some team) account =
  match
    Keeper_continuation_channel.slack_direct_message ~sender_team_id
      ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:"D0WORKER"
      ~thread_ts:None ~user_id:account
  with
  | Ok route -> route
  | Error detail -> failf "the fixture route was refused: %s" detail
;;

(* The owner check of a queued Slack message's turn, which carries no
   dashboard person. *)
let turn_owner ?route keeper =
  match
    Keeper_agent_run.resolve_turn_walk_owner ~keeper_name:keeper
      ~turn_kind:Turn_record.Direct ~wake_reason:(Some Keeper_registry.Chat_request)
      ~person_caller:None ~continuation_channel:route
  with
  | Ok (Keeper_turn_driver.Person_keeper_turn { owner; _ }) ->
    "person " ^ Authz_types.User_id.to_string owner
  | Ok (Keeper_turn_driver.Fleet_keeper_turn _) -> "fleet"
  | Ok Keeper_turn_driver.One_shot_walk -> "one-shot"
  | Ok (Keeper_turn_driver.Guest_walk (Person_host _ | Operator_host _)) -> "guest"
  | Error (_ : Agent_core.Error.t) -> "refused"
;;

let person (user_id : Authz_types.User_id.t) = "person " ^ Authz_types.User_id.to_string user_id

let the_owner_s_slack_message_starts_their_keeper_s_turn () =
  with_installation (fun t ->
    check string "the owner's DM" (person t.worker_user_id)
      (turn_owner ~route:(dm_route "U0MEMBER1") person_keeper))
;;

let an_account_that_is_not_the_owner_starts_no_turn () =
  with_installation (fun t ->
    ignore (t : F.t);
    check string "an unlinked account" "refused" (turn_owner ~route:(dm_route "U0STRANGER") person_keeper);
    check string "the Admin's linked account" "refused"
      (turn_owner ~route:(dm_route "U0ADMIN1") person_keeper);
    check string "no workspace named" "refused"
      (turn_owner ~route:(dm_route ~sender_team_id:None "U0MEMBER1") person_keeper);
    check string "no route" "refused" (turn_owner person_keeper))
;;

let an_unlink_while_the_message_waits_stops_the_turn () =
  with_installation (fun t ->
    let route = dm_route "U0MEMBER1" in
    check string "linked when it arrived" (person t.worker_user_id) (turn_owner ~route person_keeper);
    (match
       Authz_slack_link.unlink t.zone ~person:t.worker_user_id
         (get (Authz_types.Slack_link_id.of_string "link-u0member1"))
     with
     | Ok () -> ()
     | Error error -> failf "the unlink was refused: %s" (Authz_slack_link.error_to_string error));
    check string "unlinked before it started" "refused" (turn_owner ~route person_keeper))
;;

let an_operator_keeper_s_turn_does_not_read_the_route () =
  with_installation (fun t ->
    ignore (t : F.t);
    check string "the Admin's DM" "fleet" (turn_owner ~route:(dm_route "U0ADMIN1") operator_keeper))
;;

let () =
  run
    "slack_sender_access"
    [ ( "decision"
      , [ test_case "an Admin, an Operator Keeper" `Quick an_admin_talks_to_an_operator_keeper
        ; test_case "a member, an Operator Keeper" `Quick a_member_does_not_talk_to_an_operator_keeper
        ; test_case "not linked" `Quick an_unlinked_account_is_asked_to_link
        ; test_case "no turn permission" `Quick a_person_without_the_turn_permission_does_not_talk
        ; test_case "a disabled owner" `Quick a_disabled_owner_does_not_talk
        ; test_case "links not in force" `Quick links_are_not_in_force_without_accounts
        ] )
    ; ( "keeper_access"
      , [ test_case "as their session" `Quick a_linked_person_is_judged_as_their_session ] )
    ; ( "turn"
      , [ test_case "the owner's DM" `Quick the_owner_s_slack_message_starts_their_keeper_s_turn
        ; test_case "anyone else" `Quick an_account_that_is_not_the_owner_starts_no_turn
        ; test_case "unlinked while queued" `Quick an_unlink_while_the_message_waits_stops_the_turn
        ; test_case "an Operator Keeper" `Quick an_operator_keeper_s_turn_does_not_read_the_route
        ] )
    ]
;;
