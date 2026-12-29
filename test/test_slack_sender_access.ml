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
  match Authz_slack_link.link t.zone ~person ~draw:(fun () -> "link-" ^ String.lowercase_ascii account) (Slack_account.of_id_token (proof account)) with
  | Ok (_ : Authz_types.Slack_link_id.t) -> ()
  | Error error -> failf "no link was written: %s" (Authz_write.error_to_string error)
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

let open_app keeper_name ~workspace =
  let bot_user_id, bot_app_id =
    if String.equal keeper_name operator_keeper then "U0ADMINBOT", "A0OPERATOR"
    else "U0MEMBERBOT", "A0PERSON"
  in
  let bot : Slack_app.bot_identity =
    { bot_user_id; bot_app_id; team_id = workspace; bot_name = None; team_name = None }
  in
  Slack_apps.upsert_keeper_app ~keeper_name
    (Slack_apps.Starting { bot_token = "xoxb-fixture-" ^ bot_app_id });
  get (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot_app_id))
;;

let with_apps f =
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[] [];
  List.iter (fun keeper -> open_app keeper ~workspace:team) [ operator_keeper; person_keeper ];
  f ()
;;

(* An Admin with a linked account, a member with one, an Operator Keeper and
   the member's Person Keeper. *)
let with_installation f =
  F.with_fixture_eio ~operator_keepers:[ operator_keeper ] (fun t ->
    with_apps @@ fun () ->
    F.create_person_keeper t ~owner:t.worker_user_id ~keeper_id:"keeper-w" ~engine_name:person_keeper;
    link t ~person:t.admin_user_id ~account:"U0ADMIN1";
    link t ~person:t.worker_user_id ~account:"U0MEMBER1";
    link t ~person:t.player_user_id ~account:"U0PLAYER1";
    let register keeper person account =
      let registration =
        get (Authz_slack_link.register_owner t.zone ~person
          ~app_id:(get (Authz_types.Slack_app_id.of_string
            (if String.equal keeper operator_keeper then "A0OPERATOR" else "A0PERSON")))
          ~engine_name:(get (Authz_types.Engine_name.of_string keeper))
          ~guard:(fun _ ~at_ms:_ -> Ok ())
          ~draw:(fun () -> "owner-link") (Slack_account.of_id_token (proof account)))
      in
      check bool "registered with the verified app" true (Result.is_ok registration)
    in
    register operator_keeper t.admin_user_id "U0ADMIN1";
    register person_keeper t.worker_user_id "U0MEMBER1";
    f t)
;;

let general = "C0GENERAL"
let in_general = A.Channel { team_id = Some team; channel_id = general }

let decide (t : F.t) ?(team_id = Some team) ?(place = in_general) ~keeper account =
  A.decide (Runtime_account_access.Multi_account_zone t.zone) ~keeper ~sender_team_id:team_id
    ~sender_user_id:account ~place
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

(* A linked person the Keeper refuses is asked about guest grants; with none
   they are refused as before, now saying they are linked. *)
let a_member_does_not_talk_to_an_operator_keeper () =
  with_installation (fun t ->
    check string "a member on an Operator Keeper" "linked_guest_refused_not_a_guest"
      (code (decide t ~keeper:operator_keeper "U0MEMBER1"));
    check string "the member on their own Person Keeper" "linked_and_allowed"
      (code (decide t ~keeper:person_keeper "U0MEMBER1"));
    check string "an Admin on another person's Person Keeper" "linked_guest_refused_not_a_guest"
      (code (decide t ~keeper:person_keeper "U0ADMIN1")))
;;

let an_unlinked_account_is_asked_to_link () =
  with_installation (fun t ->
    check string "no link names it" "guest_refused_not_a_guest"
      (code (decide t ~keeper:operator_keeper "U0STRANGER"));
    check string "the Admin's id in another workspace" "guest_refused_not_a_guest"
      (code (decide t ~team_id:(Some "T0OTHER") ~keeper:operator_keeper "U0ADMIN1"));
    check string "an event that names no workspace" "guest_refused_not_a_guest"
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
    check string "accounts off" "no_access_environment"
      (code (decide t ~keeper:operator_keeper "U0STRANGER")));
  check string "a test with operator access" "test_operator"
    (code
       (A.decide Runtime_account_access.Test_operator_access ~keeper:operator_keeper
          ~sender_team_id:(Some team) ~sender_user_id:"U0STRANGER" ~place:in_general));
  check string "no access published" "no_access_environment"
    (code
       (A.decide Runtime_account_access.No_keeper_access ~keeper:operator_keeper
          ~sender_team_id:(Some team) ~sender_user_id:"U0STRANGER" ~place:in_general))
;;

(* ---- guests: which refusals fall through to the guest grants ---- *)

let skip_for_superuser () = if Unix.geteuid () = 0 then skip ()

let grant ?(generation = "grant-") (t : F.t) ~author ~keeper subject =
  let engine_name = get (Authz_types.Engine_name.of_string keeper) in
  let subject =
    match (subject : Authz_slack_guest_event.subject) with
    | Person { team_id; slack_user_id } ->
      let binding, _ =
        Option.get (Authz_state.slack_owner (Authz_zone.snapshot t.zone).state engine_name)
      in
      Authz_slack_guest_event.By_code { owner_link = binding.owner_link; team_id; slack_user_id }
    | (Channel _ | By_code _) as value -> value
  in
  match
    Authz_slack_guest.grant t.zone ~author
      ~engine_name:(get (Authz_types.Engine_name.of_string keeper))
      ~subject ~draw:(fun () -> generation ^ keeper)
  with
  | Ok (_ : Authz_types.Slack_guest_grant_id.t) -> ()
  | Error error -> failf "no grant was written: %s" (Authz_write.error_to_string error)
;;

let person_subject account =
  Authz_slack_guest_event.Person
    { team_id = get (Authz_types.Slack_team_id.of_string team)
    ; slack_user_id = get (Authz_types.Slack_user_id.of_string account)
    }
;;

let access_follows_the_verified_app_and_not_its_token () =
  with_installation (fun t ->
    let keeper = operator_keeper and guest = "U0STRANGER" in
    grant t ~author:t.admin_user_id ~keeper (person_subject guest);
    let exchange ~app ~token ~user ~workspace =
      let bot : Slack_app.bot_identity =
        { bot_user_id = user; bot_app_id = app; team_id = workspace
        ; bot_name = None; team_name = None }
      in
      Slack_apps.upsert_keeper_app ~keeper_name:keeper (Slack_apps.Starting { bot_token = token });
      get (Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some app))
    in
    let standing () = List.map (fun user -> code (decide t ~keeper user)) [ "U0ADMIN1"; guest ] in
    let original ~workspace ~token =
      exchange ~app:"A0OPERATOR" ~user:"U0ADMINBOT" ~workspace ~token
    in
    (* The answer belongs to the app that asked, even if another app
       can see a conversation or a user with the same local id. *)
    let audience ?(on_owner = Fun.id) ?(channel = "D0OWNER") ~during body =
      let issued = get (Slack_apps.bot_token_for ~keeper_name:keeper) in
      let environment () =
        on_owner ();
        Runtime_account_access.Multi_account_zone t.zone
      in
      let read ~token ~channel_id =
        check bool "the request used the issued credential" true (String.equal issued token);
        check string "destination" channel channel_id;
        during ();
        Slack_rest_client.parse_conversation_audience_response ~status:200 ~body
      in
      Keeper_call_destination.For_testing.slack ~environment ~read
        ~keeper_name:keeper ~channel_id:channel ()
    in
    let dm =
      {|{"ok":true,"channel":{"id":"D0OWNER","is_im":true,"user":"U0ADMIN1"}}|}
    in
    let judge = option (testable Yojson.Safe.pp Yojson.Safe.equal) in
    let rotate () = original ~workspace:team ~token:"rotated-credential" in
    check judge "a rotated credential keeps the registered owner"
      (Some (`Assoc [ "place", `String "slack"; "kind", `String "direct_message"
                    ; "with_owner", `Bool true ]))
      (audience ~during:rotate dm);
    check (list string) "same app, new token" [ "linked_and_allowed"; "guest" ] (standing ());
    check judge "a workspace change during the owner read discards the whole answer" None
      (audience ~during:Fun.id
         ~on_owner:(fun () -> original ~workspace:"T0OTHER" ~token:"workspace-change") dm);
    rotate ();
    let replace () =
      exchange ~app:"A0NEWAPP" ~token:"other-app-credential" ~user:"U0NEWBOT" ~workspace:team
    in
    check judge "a channel has no facts from its previous app" None
      (audience ~channel:"C0PROJECT" ~during:replace
         ~on_owner:(fun () -> fail "a channel needs no owner lookup")
         {|{"ok":true,"channel":{"id":"C0PROJECT","name":"project","is_private":true}}|});
    check (list string) "new app in the same team"
      [ "wrong_installation"; "wrong_installation" ] (standing ());
    check judge "the new app does not inherit the old registration"
      (Some (`Assoc [ "place", `String "slack"; "kind", `String "direct_message" ]))
      (audience ~during:Fun.id dm);
    check judge "a closed installation has no audience" None
      (audience ~during:(fun () -> Slack_apps.set_keeper_apps ~folder_problems:[] []) dm);
    replace ();
    let pressed =
      A.decide_presser (Runtime_account_access.Multi_account_zone t.zone)
        ~keeper ~sender_team_id:(Some team) ~sender_user_id:"U0ADMIN1"
    in
    check string "the previous owner cannot approve on the new app"
      "wrong_installation" (code pressed.decision))
;;

let general_subject =
  Authz_slack_guest_event.Channel
    { team_id = get (Authz_types.Slack_team_id.of_string team)
    ; channel_id = get (Authz_types.Slack_channel_id.of_string general)
    }
;;

(* [write] cannot append its record: the log is read-only while the zone
   writes it, so the store keeps an intent that no record follows, and the
   next start holds its block (design 8.3). *)
let blocked (t : F.t) write =
  Unix.chmod t.log_path 0o400;
  Fun.protect ~finally:(fun () -> Unix.chmod t.log_path 0o600) (fun () ->
    if write t then fail "the read-only log took the record");
  match
    Authz_zone.open_at_start ~changes:None ~now_ms:t.now_ms ~log_path:t.log_path
      ~store_path:t.store_path
  with
  | Ok zone -> { t with zone }
  | Error error -> failf "zone not reopened: %s" (Authz_zone.open_error_to_string error)
;;

(* One account on the Operator Keeper, without and then with an Admin's
   grant of it: [setup] makes the refusal, [held] a refusal that needs the
   zone reopened, which is made after the grant. *)
let fall_through ?(setup = fun (_ : F.t) -> ()) ?held ~account ~absent ~present label =
  let run ~granted =
    with_installation (fun t ->
      setup t;
      if granted then grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject account);
      let t =
        match held with
        | None -> t
        | Some write -> blocked t write
      in
      code (decide t ~keeper:operator_keeper account))
  in
  check string (label ^ ", no grant") absent (run ~granted:false);
  check string (label ^ ", granted") present (run ~granted:true)
;;

(* Only an unlinked account and a linked person whom the Keeper
   refuses can fall through to guest access. A held unlink, a
   disabled person, a held revocation of the person and a person without the
   turn permission stay refused though a grant names them; a person the
   Keeper answers stays theirs. *)
let only_two_refusals_fall_through_to_a_guest_grant () =
  fall_through ~account:"U0STRANGER" ~absent:"guest_refused_not_a_guest" ~present:"guest"
    "not linked";
  fall_through ~account:"U0MEMBER1" ~absent:"linked_guest_refused_not_a_guest"
    ~present:"linked_guest" "linked, the Keeper refuses";
  fall_through ~account:"U0PLAYER1" ~absent:"lacks_turn_permission"
    ~present:"lacks_turn_permission" "no turn permission";
  fall_through ~account:"U0PLAYER1"
    ~setup:(fun t -> disable t t.player_user_id)
    ~absent:"principal_inactive" ~present:"principal_inactive" "a disabled person";
  fall_through ~account:"U0ADMIN1" ~absent:"linked_and_allowed" ~present:"linked_and_allowed"
    "the Keeper answers the person";
  skip_for_superuser ();
  fall_through ~account:"U0MEMBER1"
    ~held:(fun t ->
      Result.is_ok
        (Authz_slack_link.unlink t.zone ~person:t.worker_user_id
           (get (Authz_types.Slack_link_id.of_string "link-u0member1"))))
    ~absent:"link_revocation_pending" ~present:"link_revocation_pending" "a held unlink";
  fall_through ~account:"U0PLAYER1"
    ~held:(fun t ->
      Result.is_ok
        (Authz_zone.commit t.zone
           { Authz_zone.author =
               Authz_records.Author.Authenticated (Authz_types.Principal.Human t.admin_user_id)
           ; kind = Authz_record.Kind.Principal
           ; body =
               get
                 (Authz_principal_event.to_body
                    (Authz_principal_event.Disabled { user_id = t.player_user_id }))
           }))
    ~absent:"principal_revocation_pending" ~present:"principal_revocation_pending"
    "a held revocation of the person"
;;

(* A grant of a channel names the workspace that holds it and the channel; a
   direct message is no channel, and an event that names no workspace of the
   writer matches no grant. A tool approval button is judged by the link
   alone. *)
let a_channel_does_not_admit_its_writers () =
  with_installation (fun t ->
    grant t ~author:t.admin_user_id ~keeper:operator_keeper general_subject;
    let stranger ?team_id ?place () = code (decide t ?team_id ?place ~keeper:operator_keeper "U0STRANGER") in
    check string "in the channel" "guest_refused_not_a_guest" (stranger ());
    check string "a direct message" "guest_refused_not_a_guest"
      (stranger ~place:(A.Direct_message (Some team)) ());
    check string "a direct message of an unknown app" "wrong_installation"
      (stranger ~place:(A.Direct_message None) ());
    check string "the channel's workspace unknown" "wrong_installation"
      (stranger ~place:(A.Channel { team_id = None; channel_id = general }) ());
    check string "a channel of that id in another workspace" "wrong_installation"
      (stranger ~place:(A.Channel { team_id = Some "T0OTHER"; channel_id = general }) ());
    check string "the writer's workspace unknown" "guest_refused_not_a_guest"
      (stranger ~team_id:None ());
    check string "the button of the same writer" "not_linked"
      (code
         (A.decide_presser (Runtime_account_access.Multi_account_zone t.zone)
            ~keeper:operator_keeper ~sender_team_id:(Some team) ~sender_user_id:"U0STRANGER")
           .A.decision))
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
let bound_route t keeper route =
  let reference = Authz_record.Hash.to_hex (F.slack_owner_link t ~keeper) in
  get (Keeper_continuation_channel.with_slack_registration route reference)
;;

let dm_route ?(sender_team_id = Some team) ?thread_ts (t : F.t) keeper account =
  match
    Keeper_continuation_channel.slack_direct_message ~sender_team_id
      ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:"D0WORKER"
      ~thread_ts ~user_id:account
  with
  | Ok route ->
    let _, registration =
      A.decide_with_registration (Runtime_account_access.Multi_account_zone t.zone)
        ~keeper ~sender_team_id ~sender_user_id:account ~place:(Direct_message (Some team))
    in
    (match registration with
     | Some reference -> get (Keeper_continuation_channel.with_slack_registration route reference)
     | None -> route)
  | Error detail -> failf "the fixture route was refused: %s" detail
;;

(* A channel message's route. The gateway leaves [sender_team_id] out of the
   route of one that did not address the Keeper. *)
let room_route ?sender_team_id t keeper account =
  get
    (Keeper_continuation_channel.slack ~sender_team_id ~team_id:(Some team)
       ~channel_id:"C0ROOM" ~thread_ts:None ~user_id:account)
  |> bound_route t keeper
;;

let files_follow_the_original_writer () =
  with_installation @@ fun t ->
  let keeper = operator_keeper and guest = "U0STRANGER" and owner = "U0ADMIN1" in
  let environment = Runtime_account_access.Multi_account_zone t.zone in
  let raw sender_team_id user_id =
    get (Keeper_continuation_channel.slack ~sender_team_id ~team_id:(Some team)
      ~channel_id:general ~thread_ts:None ~user_id)
  in
  let admitted ?(sender = team) user_id =
    let sender_team_id = Some sender in
    let route = raw sender_team_id user_id in
    let _, registration =
      A.decide_with_registration environment ~keeper ~sender_team_id ~sender_user_id:user_id
        ~place:in_general
    in
    match registration with
    | None -> route
    | Some reference -> get (Keeper_continuation_channel.with_slack_registration route reference)
  in
  let token () = snd (Option.get (Slack_apps.open_keeper_bot ~keeper_name:keeper)) in
  let read route = A.authorize_read ~keeper ~token:(token ()) route in
  let owner_read = read (admitted owner) in
  check bool "the owner can attach files" true (owner_read ());
  check bool "an owner route must carry its original registration"
    false (read (raw (Some team) owner) ());
  let invite generation = grant ~generation t ~author:t.admin_user_id ~keeper (person_subject guest) in
  invite "initial-";
  let route = admitted guest in
  let read_first = read route in
  check bool "an invited writer can attach files" true (read_first ());
  check bool "the message must carry the invitation" false (read (raw (Some team) guest) ());
  check bool "a file grants no general posting rights" false
    (A.may_post_reply environment ~keeper ~app_workspace:(Some team) route);
  let invitation = get (Authz_types.Slack_guest_grant_id.of_string ("initial-" ^ keeper)) in
  get (Authz_slack_guest.revoke t.zone ~author:t.admin_user_id invitation);
  check bool "a transport retry must observe revocation" false (read_first ());
  invite "next-";
  check bool "a new invitation does not reopen an old download" false (read_first ());
  check bool "a new message uses the new invitation" true (read (admitted guest) ());
  let partner = "T0PARTNER" and user = "U0PARTNER" in
  grant ~generation:"connect-" t ~author:t.admin_user_id ~keeper
    (Authz_slack_guest_event.Person
      { team_id = get (Authz_types.Slack_team_id.of_string partner)
      ; slack_user_id = get (Authz_types.Slack_user_id.of_string user) });
  let connected = admitted ~sender:partner user in
  check bool "a Slack Connect writer keeps their home team" true (read connected ());
  let bot, _ = Option.get (Slack_apps.open_keeper_bot ~keeper_name:keeper) in
  let bot = { bot with bot_app_id = "A0NEWAPP"; bot_user_id = "U0NEWBOT" } in
  Slack_apps.upsert_keeper_app ~keeper_name:keeper (Slack_apps.Starting { bot_token = "replacement" });
  get (Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some bot.bot_app_id));
  check bool "an old token cannot fetch files" false (owner_read ());
  check bool "even a new token cannot borrow the previous app's invitation" false
    (read connected ())
;;


(* A message no dashboard person sent. *)
let chat_message =
  Keeper_turn_opening.Message { person_caller = None; dashboard_sender = None }
;;

(* The owner check of a queued Slack message's turn, which carries no
   dashboard person, or of the turn [woken_by] rows of the queue. *)
let turn_owner ?route ?woken_by keeper =
  let opening =
    match woken_by with
    | None -> chat_message
    | Some rows -> Keeper_turn_opening.Woken rows
  in
  match
    Keeper_turn_opening.owner ~keeper_name:keeper opening
      ~chat_writer:(lazy (Keeper_chat_writer.of_route ~keeper_name:keeper route))
  with
  | Ok (Keeper_walk_owner.Person_keeper_turn { owner; _ }) ->
    "person " ^ Authz_types.User_id.to_string owner
  | Ok (Keeper_walk_owner.Fleet_keeper_turn _) -> "fleet"
  | Ok (Keeper_walk_owner.Fork_walk _) -> "fork"
  | Ok (Keeper_walk_owner.Patch_walk _) -> "patch walk"
  | Ok Keeper_walk_owner.One_shot_walk -> "one-shot"
  | Ok (Keeper_walk_owner.Person_keeper_guest_turn { owner; _ }) ->
    "guest of " ^ Authz_types.User_id.to_string owner
  | Error (_ : Agent_core.Error.t) -> "refused"
;;

let person (user_id : Authz_types.User_id.t) = "person " ^ Authz_types.User_id.to_string user_id

let the_owner_s_slack_message_starts_their_keeper_s_turn () =
  with_installation (fun t ->
    check string "the owner's DM" (person t.worker_user_id)
      (turn_owner ~route:(dm_route t person_keeper "U0MEMBER1") person_keeper))
;;

let an_account_that_is_not_the_owner_starts_no_turn () =
  with_installation (fun t ->
    ignore (t : F.t);
    check string "an unlinked account" "refused" (turn_owner ~route:(dm_route t person_keeper "U0STRANGER") person_keeper);
    check string "the Admin's linked account" "refused"
      (turn_owner ~route:(dm_route t person_keeper "U0ADMIN1") person_keeper);
    check string "no workspace named" "refused"
      (turn_owner ~route:(dm_route t person_keeper ~sender_team_id:None "U0MEMBER1") person_keeper);
    check string "no route" "refused" (turn_owner person_keeper))
;;

let an_unlink_while_the_message_waits_stops_the_turn () =
  with_installation (fun t ->
    let route = dm_route t person_keeper "U0MEMBER1" in
    check string "linked when it arrived" (person t.worker_user_id) (turn_owner ~route person_keeper);
    (match
       Authz_slack_link.unlink t.zone ~person:t.worker_user_id
         (get (Authz_types.Slack_link_id.of_string "link-u0member1"))
     with
     | Ok () -> ()
     | Error error -> failf "the unlink was refused: %s" (Authz_write.error_to_string error));
    check string "unlinked before it started" "refused" (turn_owner ~route person_keeper))
;;

(* A person Keeper's guest opens a turn of that Keeper, which asks for its
   accounts as the owner's guest. Revoking the grant while the message
   waits stops the turn. *)
let a_guest_s_message_is_a_guest_turn_of_the_owner_s_keeper () =
  with_installation (fun t ->
    grant t ~author:t.worker_user_id ~keeper:person_keeper (person_subject "U0STRANGER");
    check string "the gate sees a guest" "guest"
      (code (decide t ~place:(A.Direct_message (Some team)) ~keeper:person_keeper "U0STRANGER"));
    let initial = dm_route t person_keeper "U0STRANGER" in
    check string "the turn" ("guest of " ^ Authz_types.User_id.to_string t.worker_user_id)
      (turn_owner ~route:initial person_keeper);
    (match
       Authz_slack_guest.revoke t.zone ~author:t.worker_user_id
         (get (Authz_types.Slack_guest_grant_id.of_string ("grant-" ^ person_keeper)))
     with
     | Ok () -> ()
     | Error error -> failf "the revoke was refused: %s" (Authz_write.error_to_string error));
    check string "the grant revoked before the turn" "refused"
      (turn_owner ~route:initial person_keeper))
;;

(* An operator Keeper admits both an allowed writer and a guest.
   A refused writer cannot start a turn. A turn
   with no chat route runs as before. *)
let an_operator_keeper_s_turn_reads_its_writer () =
  with_installation (fun t ->
    check string "the Admin's DM" "fleet" (turn_owner ~route:(dm_route t operator_keeper "U0ADMIN1") operator_keeper);
    check string "a member it refuses" "refused"
      (turn_owner ~route:(dm_route t operator_keeper "U0MEMBER1") operator_keeper);
    check string "a stranger" "refused" (turn_owner ~route:(dm_route t operator_keeper "U0STRANGER") operator_keeper);
    check string "no route" "fleet" (turn_owner operator_keeper);
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0STRANGER");
    let initial = dm_route t operator_keeper "U0STRANGER" in
    check string "the stranger, now its guest" "fleet"
      (turn_owner ~route:initial operator_keeper);
    (match
       Authz_slack_guest.revoke t.zone ~author:t.admin_user_id
         (get (Authz_types.Slack_guest_grant_id.of_string ("grant-" ^ operator_keeper)))
     with
     | Ok () -> ()
     | Error error -> failf "the revoke was refused: %s" (Authz_write.error_to_string error));
    check string "the guest's grant revoked before the turn" "refused"
      (turn_owner ~route:initial operator_keeper))
;;

(* Messages waiting in a Keeper's queue share a turn only when their writer
   and route agree ({!Keeper_chat_operation_batch}). A guest's two replies
   in one thread are one turn, each judged a guest's at the turn start; the
   owner's reply between them and the guest's after it are turns of their
   own. Both see the same progress on their message. The ⏳ while a turn
   runs becomes ✅ on success or ❌ if the answer could not be posted. *)
let a_guest_s_messages_share_a_turn_and_the_owner_s_do_not () =
  with_installation (fun t ->
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0STRANGER");
    let ok label = function
      | Ok value -> value
      | Error error -> failf "%s: %s" label (Keeper_chat_operation_store.error_to_string error)
    in
    let store = ok "open" (Keeper_chat_operation_store.open_or_create ~path:(Filename.concat t.root "operations.sqlite3")) in
    Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store : (unit, Keeper_chat_operation_store.error) result))
    @@ fun () ->
    let root = "1710000000.000100" in
    (* The source the Slack gateway's delivery is queued with
       ({!Gate_keeper_backend}). *)
    let submit account ts =
      let source =
        match
          Keeper_chat_operation_payload.source_to_json ~submitted_by:account
            ~thread_id:operator_keeper ~continuation_channel:(dm_route t operator_keeper ~thread_ts:root account)
            ~surface:
              (Surface_ref.Slack
                 { team_id = Some team; channel_id = "D0WORKER"; channel_name = None
                 ; thread_ts = Some root })
            ~channel:"slack" ~channel_user_id:account ~channel_user_name:account
            ~channel_workspace_id:team ~conversation_id:(Some "D0WORKER")
            ~external_message_id:(Some ts) ~workspace_id:(Some team) ~extra_mentions:[]
            ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
        with
        | Ok source -> source
        | Error detail -> failf "no source: %s" detail
      in
      let input =
        Keeper_chat_operation_payload.input_to_json ~message:ts ~user_blocks:[]
          ~turn_instructions:None ~surface_context:None ~attachments:[]
      in
      match
        ok "submit"
          (Keeper_chat_operation_queue.submit store ~now:1.0
             ~operation_id:(get (Keeper_chat_operation.Operation_id.of_string ts)) ~source ~input)
      with
      | Keeper_chat_operation_queue.Accepted (_ : Keeper_chat_operation.t) -> ()
      | Keeper_chat_operation_queue.Existing (_ : Keeper_chat_operation.t) -> fail "a replay"
    in
    let judged (member : Keeper_chat_operation.t) =
      match Keeper_chat_operation_payload.source_of_json member.source with
      | Error detail -> failf "an unreadable source: %s" detail
      | Ok source ->
        (match
           Keeper_chat_writer.of_route ~keeper_name:operator_keeper
             (Some source.continuation_channel)
         with
         | Slack_turn_admission_laws.Guest -> "guest"
         | Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t) -> "allowed"
         | Slack_turn_admission_laws.Refused | Slack_turn_admission_laws.Zone_unreadable
         | Slack_turn_admission_laws.Links_off | Slack_turn_admission_laws.No_environment
         | Slack_turn_admission_laws.Not_slack -> "refused")
    in
    let mark_label = function
      | Server_slack_turn_reactions.Received -> "received"
      | Server_slack_turn_reactions.Working -> "working"
      | Server_slack_turn_reactions.Answered -> "answered"
      | Server_slack_turn_reactions.Failed -> "failed"
      | Server_slack_turn_reactions.Stopped -> "stopped"
    in
    (* The message a member's reactions go on. *)
    let marked (member : Keeper_chat_operation.t) =
      match Server_slack_turn_reactions.target_of_source member.source with
      | Some { Server_slack_turn_reactions.channel_id; message_ts; _ } -> channel_id ^ "/" ^ message_ts
      | None -> "no message"
    in
    let marks members =
      List.map
        (fun ((_ : Keeper_chat_operation.t), mark) -> mark_label mark)
        (Server_slack_turn_reactions.marks_of_batch members)
    in
    (* One turn: each member's id, writer at the turn start and marked
       message, then each member's mark while it runs and after [settle]
       ends it. *)
    let next_turn settle =
      match ok "claim" (Keeper_chat_operation_queue.claim_next ~batch:Keeper_chat_operation_batch.select store ~now:2.0) with
      | None -> fail "no turn waits"
      | Some head ->
        let members () = ok "members" (Keeper_chat_operation_store.batch_operations store ~operation_id:head.operation_id) in
        let running = members () in
        let (_ : Keeper_chat_operation.t) = ok "settle" (settle head.operation_id) in
        ( List.map
            (fun (member : Keeper_chat_operation.t) ->
              String.concat " "
                [ Keeper_chat_operation.Operation_id.to_string member.operation_id
                ; judged member
                ; marked member
                ])
            running
        , marks running
        , marks (members ()) )
    in
    let answered operation_id =
      Keeper_chat_operation_settlement.succeed_running store ~now:2.5 ~operation_id ~outcome_ref:"answered"
    in
    let not_posted operation_id =
      Keeper_chat_operation_settlement.fail_running store ~now:2.5 ~operation_id ~kind:Keeper_chat_operation.Delivery_failed
        ~detail:"the answer was not posted" ~outcome_ref:None
    in
    let turn = triple (list string) (list string) (list string) in
    submit "U0STRANGER" "1710000000.000101";
    submit "U0STRANGER" "1710000000.000102";
    submit "U0ADMIN1" "1710000000.000103";
    submit "U0STRANGER" "1710000000.000104";
    check turn "the guest's two replies"
      ( [ "1710000000.000101 guest D0WORKER/1710000000.000101"
        ; "1710000000.000102 guest D0WORKER/1710000000.000102"
        ]
      , [ "working"; "working" ]
      , [ "answered"; "answered" ] )
      (next_turn answered);
    check turn "the owner's"
      ([ "1710000000.000103 allowed D0WORKER/1710000000.000103" ], [ "working" ], [ "answered" ])
      (next_turn answered);
    check turn "the guest's after it, whose answer was not posted"
      ([ "1710000000.000104 guest D0WORKER/1710000000.000104" ], [ "working" ], [ "failed" ])
      (next_turn not_posted))
;;

(* An Operator Keeper that cannot read the zone does not know whether the
   writer is its guest, so it refuses the turn as uncertain. A turn with no
   chat writer to judge runs as before. *)
let an_operator_keeper_refuses_a_turn_it_cannot_place () =
  with_installation (fun t ->
    ignore (t : F.t);
    let judged writer =
      match
        Keeper_turn_opening.owner ~keeper_name:operator_keeper chat_message
          ~chat_writer:(Lazy.from_val writer)
      with
      | Ok (Keeper_walk_owner.Fleet_keeper_turn _) -> "fleet"
      | Ok (_ : Keeper_walk_owner.walk_owner) -> "another walk"
      | Error error -> Agent_core.Error.to_string error
    in
    let uncertain =
      Agent_core.Error.to_string
        (Keeper_walk_owner.account_refused
           (Runtime_account_access.Turn_refused
              (Authz_keeper_turn.Denied Authz_decision.Authorization_uncertain)))
    in
    check string "a zone it cannot read" uncertain (judged Slack_turn_admission_laws.Zone_unreadable);
    check string "no access environment" uncertain (judged Slack_turn_admission_laws.No_environment);
    check string "no chat writer" "fleet" (judged Slack_turn_admission_laws.Not_slack);
    check bool "an Autonomous turn reads no writer" true
      (match
         Keeper_turn_opening.owner ~keeper_name:operator_keeper Keeper_turn_opening.Cadence
           ~chat_writer:(lazy (fail "an Autonomous turn forced the chat writer"))
       with
       | Ok (Keeper_walk_owner.Fleet_keeper_turn _) -> true
       | Ok (_ : Keeper_walk_owner.walk_owner) | Error (_ : Agent_core.Error.t) -> false))
;;

(* A person Keeper's turn with no masc person and a route that is not
   Slack's names nobody it could run as. *)
let a_person_keeper_s_turn_from_another_connector_starts_no_turn () =
  with_installation (fun t ->
    ignore (t : F.t);
    let route =
      get
        (Keeper_continuation_channel.discord ~guild_id:(Some "G1") ~channel_id:"C1"
           ~parent_channel_id:None ~thread_id:None ~user_id:"D0MEMBER1" ())
    in
    check string "a Discord route" "refused" (turn_owner ~route person_keeper))
;;

let a_guest_answer_is_bound_to_its_original_grant () =
  with_installation (fun t ->
    let keeper = operator_keeper and guest = "U0STRANGER" in
    let environment = Runtime_account_access.Multi_account_zone t.zone in
    let invite generation =
      grant ~generation t ~author:t.admin_user_id ~keeper (person_subject guest)
    in
    let stop account =
      get (A.may_stop_own environment ~keeper ~sender_team_id:(Some team)
             ~sender_user_id:account ~place:(A.Direct_message (Some team)))
    in
    let post route check = check environment ~keeper ~app_workspace:(Some team) route in
    let before = dm_route t keeper guest in
    check bool "no guest stop without a grant" false (Option.is_some (stop guest));
    invite "grant-";
    let route = dm_route t keeper guest in
    let first = stop guest in
    check bool "a guest may stop their own work" true (Option.is_some first);
    check bool "a guest cannot stop the owner" false (A.same_registration first (stop "U0ADMIN1"));
    check bool "guest answer" true (post route A.may_post_guest_reply);
    check bool "guest notice" true (post route A.may_post_notice);
    check bool "no notice for a guest without the original tag" false
      (post before A.may_post_notice);
    let shared = room_route ~sender_team_id:team t keeper "U0ADMIN1" in
    check bool "notice for a channel owner" true (post shared A.may_post_notice);
    check bool "a different app cannot send a notice" false
      (A.may_post_notice environment ~keeper ~app_workspace:(Some "TOTHER") shared);
    check bool "legacy route" false (post before A.may_post_guest_reply);
    check bool "guest cannot post as owner" false (post route A.may_post_reply);
    check bool "guest cannot approve tools" false (post route A.may_post_approval);
    check bool "owner cannot impersonate a guest" false
      (post (dm_route t keeper "U0ADMIN1") A.may_post_guest_reply);
    check bool "work cannot go to another app" false
      (A.may_post_guest_reply environment ~keeper ~app_workspace:(Some "TOTHER") route);
    check bool "no general guest posts" true
      (Result.is_error (Keeper_chat_writer.takes_posts ~keeper_name:keeper (Some route)));
    (match Authz_slack_guest.revoke t.zone ~author:t.admin_user_id
             (get (Authz_types.Slack_guest_grant_id.of_string ("grant-" ^ keeper))) with
     | Ok () -> ()
     | Error error -> fail (Authz_write.error_to_string error));
    check bool "revoked" false (post route A.may_post_guest_reply);
    check bool "no more stops" false (Option.is_some (stop guest));
    invite "next-";
    check bool "a new grant cannot withdraw old work" false (A.same_registration first (stop guest));
    check bool "a new grant cannot deliver old work" false (post route A.may_post_guest_reply);
    check bool "a new grant cannot inherit a notice" false (post route A.may_post_notice);
    check string "a new grant cannot open old work" "refused" (turn_owner ~route keeper);
    let current = dm_route t keeper guest in
    check bool "new work is deliverable" true (post current A.may_post_guest_reply);
    let reviewed () =
      A.current_guest_of_reviewer environment ~keeper ~app_workspace:team
        ~reviewer:(Authz_types.User_id.to_string t.admin_user_id) current
    in
    check bool "current owner can review this guest's request" true (reviewed ());
    let assign_admin by event =
      commit t ~author:(Authz_records.Author.Authenticated (Authz_types.Principal.Human by))
        ~kind:Authz_record.Kind.Admin_assignment (get (Authz_admin_event.to_body event))
    in
    assign_admin t.admin_user_id (Granted { user_id = t.worker_user_id });
    assign_admin t.worker_user_id (Revoked { user_id = t.admin_user_id; cause = Operational });
    check bool "losing review permission cancels the effect" false (reviewed ()))
;;

let approvals_are_private_to_the_live_owner () =
  with_installation (fun t ->
    let may_post ?(keeper = operator_keeper) ?(workspace = Some team) route =
      A.may_post_approval (Runtime_account_access.Multi_account_zone t.zone)
        ~keeper ~app_workspace:workspace route
    in
    let reply ?(workspace = Some team) route =
      A.may_post_reply (Runtime_account_access.Multi_account_zone t.zone)
        ~keeper:operator_keeper ~app_workspace:workspace route
    in
    let owner = dm_route t operator_keeper "U0ADMIN1" in
    check bool "owner response" true (reply owner);
    check bool "no app" false (reply ~workspace:None owner);
    check bool "installation changed" false (reply ~workspace:(Some "TOTHER") owner);
    check bool "different sender" false (reply (dm_route t operator_keeper "U0STRANGER"));
    check bool "no sender team" false (reply (dm_route t operator_keeper ~sender_team_id:None "U0ADMIN1"));
    check bool "owner DM" true (may_post owner);
    check bool "another workspace" false (may_post ~workspace:(Some "TOTHER") owner);
    check bool "installation unavailable" false (may_post ~workspace:None owner);
    check bool "no sender workspace" false (may_post (dm_route t operator_keeper ~sender_team_id:None "U0ADMIN1"));
    check bool "other account" false (may_post (dm_route t operator_keeper "U0STRANGER"));
    let personal = dm_route t person_keeper "U0MEMBER1" in
    check bool "person Keeper" false (may_post ~keeper:person_keeper personal);
    (match Keeper_tool_approval_gate.origin_of_channel ~keeper_name:person_keeper personal with
     | Slack { authorize; _ } ->
       check bool "the personal owner can still review on the dashboard" true (authorize ())
     | Non_slack -> fail "the personal owner's Slack route lost its scope");
    let shared = room_route ~sender_team_id:team t operator_keeper "U0ADMIN1" in
    check bool "owner in a shared channel" false (may_post shared);
    check bool "ordinary answer in a channel" true (reply shared);
    ignore (get (Authz_slack_link.unlink t.zone ~person:t.admin_user_id
      (get (Authz_types.Slack_link_id.of_string "link-u0admin1"))));
    check bool "disconnect after the turn started" false (may_post owner);
    check bool "no further previews after unlink" false (reply owner);
    check bool "no further channel posts" false (reply shared))
;;

let a_queued_operation_cannot_cross_registrations () =
  with_installation (fun t ->
    let keeper = operator_keeper and account = "U0ADMIN1" in
    let old = dm_route t keeper account in
    let route_without_registration =
      get (Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
        ~direct_messages_team_id:team ~team_id:(Some team)
        ~channel_id:"D0WORKER" ~thread_ts:None ~user_id:account)
    in
    let check_route label allowed route =
      let live = Runtime_account_access.Multi_account_zone t.zone in
      let post check = check live ~keeper ~app_workspace:(Some team) route in
      let token = get (Slack_apps.bot_token_for ~keeper_name:keeper) in
      check bool (label ^ " tool access") allowed (A.authorize_reply ~keeper ~token route ());
      check bool (label ^ " mark") allowed (A.authorize_mark ~keeper ~token route ());
      check bool (label ^ " answer") allowed (post A.may_post_reply);
      check bool (label ^ " notice") allowed (post A.may_post_notice);
      check bool (label ^ " approval") allowed (post A.may_post_approval);
      check string (label ^ " queued turn") (if allowed then "fleet" else "refused")
        (turn_owner ~route keeper)
    in
    check_route "legacy" false route_without_registration;
    check_route "before" true old;
    let install app_id =
      let bot : Slack_app.bot_identity =
        { bot_user_id = "U0ADMINBOT"; bot_app_id = app_id; team_id = team
        ; bot_name = None; team_name = None }
      in
      Slack_apps.upsert_keeper_app ~keeper_name:keeper
        (Slack_apps.Starting { bot_token = "xoxb-fixture-" ^ app_id });
      get (Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some app_id));
      let registration = get (Authz_slack_link.register_owner t.zone ~person:t.admin_user_id
        ~engine_name:(get (Authz_types.Engine_name.of_string keeper))
        ~app_id:(get (Authz_types.Slack_app_id.of_string app_id))
        ~guard:(fun _ ~at_ms:_ -> Ok ()) ~draw:(fun () -> "owner-link") (Slack_account.of_id_token (proof account))) in
      check bool "same owner reauthenticates" true (Result.is_ok registration)
    in
    install "A0OPERATOR";
    check_route "same app" true old;
    install "AREPLACED";
    check_route "after replacement" false old;
    check_route "replacement" true (dm_route t keeper account);
    (* A running turn still carries the same principal. The newly registered
       app in this workspace must never supply data to that turn. *)
    let config = Workspace.default_config t.base_path in
    let meta = get (Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper; "trace_id", `String "previous-slack-app" ])) in
    let refused label fields =
      let result =
        Keeper_surface_read_tool.handle_surface_read_with_outcome
          ~config ~meta ~continuation_channel:(Some old)
          ~principal:(Outside_text_laws.Person t.admin_user_id)
          ~args:(`Assoc (("surface", `String "slack") :: fields))
      in
      let body = Yojson.Safe.from_string result.raw_output in
      check string ("old turn cannot read " ^ label) "precondition_failed"
        Yojson.Safe.Util.(member "error_code" body |> to_string)
    in
    let mode value = "mode", `String value in
    let channel = "channel_id", `String general in
    refused "messages" [ mode "messages"; channel ];
    refused "thread" [ mode "thread"; channel; "thread_ts", `String "1700000000.000100" ];
    refused "emojis" [ mode "emojis" ];
    refused "local history" [ mode "local" ];
    refused "default history" [];
    let post =
      Keeper_surface_post_tool.surface_post_with_outcome
        ~config ~meta ~release_post:(fun _ ~draft:_ -> Ok ()) ~continuation_channel:old
        ~args:(`Assoc [ "surface", `String "slack"; channel; "content", `String "hello"
                     ; "mention_user_ids", `List [ `String "U0SILENT" ] ])
        ()
    in
    check bool "the old turn cannot look up a member through the replacement app" true
      (post.disposition = Tool_result.Failed Tool_result.Policy_rejection
       && post.failure_effect_disposition = Tool_result.Proven_pre_effect);
    install "A0OPERATOR";
    check_route "after restoring the first app" false old;
    check_route "restored" true (dm_route t keeper account))
;;

let operator_slack_turn_rechecks_owner () =
  with_installation (fun t ->
    let route = dm_route t operator_keeper "U0ADMIN1" in
    let run () = turn_owner ~route operator_keeper in
    check string "the registered owner" "fleet" (run ());
    link t ~person:t.admin_user_id ~account:"U0ALSOADMIN";
    check string "another linked account" "refused"
      (turn_owner ~route:(dm_route t operator_keeper "U0ALSOADMIN") operator_keeper);
    ignore (get (Authz_slack_link.unlink t.zone ~person:t.admin_user_id
      (get (Authz_types.Slack_link_id.of_string "link-u0admin1"))));
    check string "owner disconnected while queued" "refused" (run ());
    check bool "the first registration stays reserved" true
      (Result.is_error (Authz_slack_link.register_owner t.zone ~person:t.admin_user_id
        ~app_id:(get (Authz_types.Slack_app_id.of_string "A0OPERATOR"))
        ~engine_name:(get (Authz_types.Engine_name.of_string operator_keeper))
        ~guard:(fun _ ~at_ms:_ -> Ok ())
        ~draw:(fun () -> "another-link") (Slack_account.of_id_token (proof "U0ALSOADMIN")))))
;;

let unlink_admin (t : F.t) =
  get
    (Authz_slack_link.unlink t.zone ~person:t.admin_user_id
       (get (Authz_types.Slack_link_id.of_string "link-u0admin1")))
;;

let a_read_waits_for_its_registration () =
  with_installation (fun t ->
    let keeper = operator_keeper and clock = Eio_mock.Clock.make () in
    let route = dm_route t keeper "U0ADMIN1" in
    let bot, token = Option.get (Slack_apps.open_keeper_bot ~keeper_name:keeper) in
    let verifying bot_token =
      Slack_apps.upsert_keeper_app ~keeper_name:keeper (Slack_apps.Starting { bot_token })
    in
    let hello () =
      get (Slack_apps.claim_keeper_hello ~keeper_name:keeper ~bot ~app_id:(Some bot.bot_app_id))
    in
    let calls = ref 0 in
    let read query =
      A.with_verified_read ~keeper ~clock:(Some clock) route (fun ~token:_ ~authorize ->
        incr calls; query authorize)
    in
    let waiting operation resume =
      Eio.Switch.run @@ fun sw ->
      let result = Eio.Fiber.fork_promise ~sw operation in
      check bool "verification holds the result" false (Eio.Promise.is_resolved result);
      resume ();
      Eio.Promise.await_exn result
    in
    verifying token;
    let first = waiting (fun () -> read (fun authorize -> authorize ())) (fun () ->
      check int "no early query" 0 !calls;
      hello ()) in
    check bool "the original registration reads" true (first = Ok true);
    let second = waiting (fun () ->
      read (fun _ -> verifying token; "history")) hello in
    check bool "the completed query survives verification" true (second = Ok "history");
    check int "one query per read" 2 !calls;
    let limit = Slack_rest_client.default_http_timeout_sec in
    let start = Eio.Time.now clock in
    let expired = waiting (fun () ->
      read (fun authorize ->
        Eio_mock.Clock.set_time clock (start +. limit /. 2.);
        verifying token;
        check bool "no request after the deadline" false (authorize ());
        hello ();
        check bool "a later hello cannot revive the failed read" false (authorize ())))
      (fun () -> Eio_mock.Clock.advance clock)
    in
    check bool "timeout is not a revocation" true (expired = Error A.Read_verification_timed_out);
    check (float 0.) "one shared verification deadline" (start +. limit) (Eio.Time.now clock);
    let rotated = waiting (fun () ->
      read (fun _ -> verifying "rotated-fixture-token"; "private")) hello in
    check bool "a different token cannot release earlier data" true (rotated = Error A.Read_withdrawn);
    verifying token;
    check bool "without a clock the app is temporarily unavailable" true
      (A.with_verified_read ~keeper ~clock:None route
         (fun ~token:_ ~authorize:_ -> fail "no early query") = Error A.Read_unavailable);
    let revoked = waiting (fun () -> read (fun _ -> fail "the link is gone"))
      (fun () -> unlink_admin t; hello ()) in
    check bool "reopening cannot restore a revoked link" true (revoked = Error A.Read_withdrawn);
    check int "verification never replays a request" 4 !calls)
;;

let a_guest_read_requires_the_original_invitation () =
  with_installation (fun t ->
    let keeper = operator_keeper and guest = "U0STRANGER" in
    let invite generation =
      grant ~generation t ~author:t.admin_user_id ~keeper (person_subject guest)
    in
    let read route = A.with_verified_read ~keeper ~clock:None route in
    let refused route =
      read route (fun ~token:_ ~authorize:_ -> fail "no read without its original sender")
    in
    let before = dm_route t keeper guest in
    invite "first-";
    let dm = dm_route t keeper guest in
    let _, registration =
      A.decide_with_registration (Runtime_account_access.Multi_account_zone t.zone)
        ~keeper ~sender_team_id:(Some team) ~sender_user_id:guest ~place:in_general
    in
    let channel =
      get (Keeper_continuation_channel.slack ~sender_team_id:(Some team) ~team_id:(Some team)
             ~channel_id:general ~thread_ts:(Some "1700000000.000100") ~user_id:guest)
    in
    let thread =
      get (Keeper_continuation_channel.with_slack_registration channel (Option.get registration))
    in
    let allowed route =
      read route (fun ~token ~authorize ->
        check bool "a guest read grants no reaction" false (A.authorize_action ~keeper ~token route ());
        authorize ()) = Ok true
    in
    check bool "guest thread" true (allowed thread);
    check bool "guest DM" true (allowed dm);
    check bool "a missing registration cannot inherit the invitation" true
      (refused before = Error A.Read_withdrawn);
    check bool "an unreadable zone blocks the first query" true
      (F.with_unreadable_zone (fun () -> refused thread) = Error A.Read_unavailable);
    let unavailable = read thread (fun ~token:_ ~authorize ->
      F.with_unreadable_zone (fun () -> check bool "no lookup" false (authorize ()));
      check bool "access recovery cannot release an unverified page" false (authorize ()))
    in
    check bool "uncertainty is not revocation" true (unavailable = Error A.Read_unavailable);
    let withdrawn = read thread (fun ~token:_ ~authorize ->
      check bool "the first page may start" true (authorize ());
      get (Authz_slack_guest.revoke t.zone ~author:t.admin_user_id
             (get (Authz_types.Slack_guest_grant_id.of_string ("first-" ^ keeper))));
      check bool "no lookup after revocation" false (authorize ());
      "unreleased page")
    in
    check bool "no revoked result" true (withdrawn = Error A.Read_withdrawn);
    check bool "no read after revocation" true (refused dm = Error A.Read_withdrawn);
    invite "next-";
    check bool "a new invitation cannot reopen the old thread" true
      (refused thread = Error A.Read_withdrawn);
    let current = dm_route t keeper guest in
    check bool "the new invitation works" true (allowed current);
    let replaced = read current (fun ~token:_ ~authorize:_ ->
      open_app keeper ~workspace:"TOTHER";
      "unreleased history")
    in
    check bool "recheck the app even on a local read" true (replaced = Error A.Read_withdrawn))
;;

let slack_read_modes_share_the_verification_deadline () =
  with_installation (fun t ->
    let keeper = operator_keeper and clock = Eio_mock.Clock.make () in
    let continuation_channel = Some (dm_route t keeper "U0ADMIN1") in
    let config = Workspace.default_config t.F.base_path in
    let meta = get (Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper; "trace_id", `String "slack-read" ])) in
    let snapshot = Eio_context.snapshot_state () in
    Fun.protect ~finally:(fun () -> Eio_context.restore_state snapshot) @@ fun () ->
    Eio_context.set_clock (clock :> float Eio.Time.clock_ty Eio.Resource.t);
    let token = get (Slack_apps.bot_token_for ~keeper_name:keeper) in
    Slack_apps.upsert_keeper_app ~keeper_name:keeper (Slack_apps.Starting { bot_token = token });
    let timed_out (label, fields) =
      Eio.Switch.run @@ fun sw ->
      let result = Eio.Fiber.fork_promise ~sw (fun () ->
        Keeper_surface_read_tool.handle_surface_read_with_outcome
          ~config ~meta ~continuation_channel
          ~principal:(Outside_text_laws.Person t.admin_user_id)
          ~args:(`Assoc (("surface", `String "slack") :: fields))) in
      check bool (label ^ " waits for verification") false (Eio.Promise.is_resolved result);
      Eio_mock.Clock.advance clock;
      let result = Eio.Promise.await_exn result in
      let body = Yojson.Safe.from_string result.raw_output in
      check string label "timeout" Yojson.Safe.Util.(member "error_code" body |> to_string)
    in
    let mode value = "mode", `String value and channel = "channel_id", `String general in
    List.iter timed_out
      [ "messages", [mode "messages"; channel]
      ; "thread", [mode "thread"; channel; "thread_ts", `String "1700000000.000100"]
      ; "emoji", [mode "emojis"]
      ; "history", [mode "local"]
      ; "default history", [] ])
;;

let a_channel_observation_authorizes_the_operator_s_own_post_and_read () =
  with_installation (fun t ->
    let environment = Runtime_account_access.Multi_account_zone t.zone in
    let keeper = operator_keeper in
    let post ?(app_workspace = Some team) ~keeper route =
      A.may_act_from_turn environment ~keeper ~app_workspace route
    in
    let route = room_route t keeper "U0ADMIN1" in
    check bool "observed owner message" true (post ~keeper route);
    let read ?(meanwhile = ignore) route =
      A.with_verified_read ~keeper ~clock:None route (fun ~token:_ ~authorize ->
        check bool "each request is allowed" true (authorize ());
        meanwhile ();
        "the thread")
    in
    let refused route =
      A.with_verified_read ~keeper ~clock:None route
        (fun ~token:_ ~authorize:_ -> fail "a refused turn must not start a read")
    in
    check bool "the turn reads what it was called into" true (read route = Ok "the thread");
    check bool "another Slack account reads nothing" true
      (refused (room_route t keeper "U0STRANGER") = Error A.Read_withdrawn);
    check bool "an unknown DM sender reads nothing" true
      (refused (dm_route ~sender_team_id:None t keeper "U0ADMIN1") = Error A.Read_withdrawn);
    check bool "unreadable accounts read nothing yet" true
      (F.with_unreadable_zone (fun () -> refused route) = Error A.Read_unavailable);
    check bool "not a direct answer" false
      (A.may_post_reply environment ~keeper ~app_workspace:(Some team) route);
    check bool "not an approval" false
      (A.may_post_approval environment ~keeper ~app_workspace:(Some team) route);
    check bool "unknown DM sender" false
      (post ~keeper (dm_route ~sender_team_id:None t keeper "U0ADMIN1"));
    check bool "another Slack account" false (post ~keeper (room_route t keeper "U0STRANGER"));
    check bool "the member's Keeper does not wake" false
      (post ~keeper:person_keeper (room_route t person_keeper "U0MEMBER1"));
    check bool "different app workspace" false (post ~keeper ~app_workspace:(Some "TOTHER") route);
    check bool "app unavailable" false (post ~keeper ~app_workspace:None route);
    let token = get (Slack_apps.bot_token_for ~keeper_name:keeper) in
    check bool "post at send time" true (A.authorize_action ~keeper ~token route ());
    check bool "another token" false (A.authorize_action ~keeper ~token:"retired" route ());
    check bool "unbound observation" false
      (post ~keeper (get (Keeper_continuation_channel.slack ~sender_team_id:None
       ~team_id:(Some team) ~channel_id:"C0ROOM" ~thread_ts:None ~user_id:"U0ADMIN1")));
    check bool "the channel still takes posts" true
      (Result.is_ok (Keeper_chat_writer.takes_posts ~keeper_name:keeper (Some route)));
    check bool "an unlink during the read withholds what was read" true
      (read ~meanwhile:(fun () -> unlink_admin t) route = Error A.Read_withdrawn);
    check bool "no read after owner unlink" true (refused route = Error A.Read_withdrawn);
    check bool "no post after owner unlink" false (post ~keeper route))
;;

(* A refused autonomous turn would leave the row that woke it in the queue,
   to be picked and refused again on every cycle. *)
let a_wake_with_a_slack_route_opens_the_operator_keeper_s_turn () =
  with_installation (fun t ->
    let woken route =
      turn_owner operator_keeper ~route
        ~woken_by:
          [ { Keeper_event_queue.post_id = "event-1"
            ; urgency = Keeper_event_queue.Normal
            ; arrived_at = 1.0
            ; payload = Keeper_event_queue.Connector_attention { event_id = "event-1"; channel = route }
            }
          ]
    in
    let unaddressed = room_route t operator_keeper "U0ADMIN1" in
    check string "a message that did not address the Keeper" "fleet" (woken unaddressed);
    check string "no one speaks through its route" "refused"
      (turn_owner ~route:unaddressed operator_keeper);
    let asked = room_route t operator_keeper ~sender_team_id:team "U0ADMIN1" in
    check string "work the owner asked for" "fleet" (woken asked);
    unlink_admin t;
    check string "the owner left before it came due" "fleet" (woken asked);
    check string "the disconnected owner cannot start a direct turn" "refused"
      (turn_owner ~route:asked operator_keeper))
;;

(* ---- who wrote: Outside_text_writer on the same zone ---- *)

let reconnecting_the_owner_leaves_old_invitations_closed () =
  with_installation (fun t ->
    let guest fixture = code (decide fixture ~keeper:operator_keeper "U0STRANGER") in
    let live = Runtime_account_access.Multi_account_zone t.zone in
    let keeper = operator_keeper and sender_team_id = Some team and sender_user_id = "U0ADMIN1" in
    let owner_route () =
      let _, registration = A.decide_presser_with_registration live ~keeper ~sender_team_id ~sender_user_id in
      dm_route t keeper sender_user_id, registration
    in
    let check_route label allowed (route, registration) =
      check string (label ^ " queued turn") (if allowed then "fleet" else "refused")
        (turn_owner ~route keeper);
      check bool (label ^ " approval question") allowed
        (A.may_post_approval live ~keeper ~app_workspace:(Some team) route);
      let press = A.decide_saved_presser live ~keeper ~sender_team_id ~sender_user_id ~registration in
      check string (label ^ " saved question registration") (if allowed then "linked_and_allowed" else "wrong_installation")
        (code press.decision)
    in
    let queued = owner_route () in
    check_route "original registration" true queued;
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0STRANGER");
    check string "redeemed before unlink" "guest" (guest t);
    unlink_admin t;
    let owner =
      get (Authz_slack_link.register_owner t.zone ~person:t.admin_user_id
        ~app_id:(get (Authz_types.Slack_app_id.of_string "A0OPERATOR"))
        ~engine_name:(get (Authz_types.Engine_name.of_string operator_keeper))
        ~guard:(fun _ ~at_ms:_ -> Ok ())
        ~draw:(fun () -> "reconnected-owner") (Slack_account.of_id_token (proof "U0ADMIN1")))
    in
    check bool "the same owner can reauthenticate" true (Result.is_ok owner);
    check_route "previous registration after relinking" false queued;
    check_route "same app and accounts, new registration" true (owner_route ());
    let zone =
      get (Authz_zone.open_at_start ~changes:None ~now_ms:t.now_ms
        ~log_path:t.log_path ~store_path:t.store_path)
    in
    let replayed = { t with zone } in
    check string "owner after replay" "linked_and_allowed"
      (code (decide replayed ~keeper:operator_keeper "U0ADMIN1"));
    check string "a new owner link requires a new invitation" "guest_refused_not_a_guest"
      (guest replayed))
;;

module W = Outside_text_writer
module L = Outside_text_laws

let slack account : W.identity = L.Slack_account (Some team, account)

let writers (t : F.t) ?(environment = Runtime_account_access.Multi_account_zone t.zone) ~keeper
    principal identities =
  let facts = W.read_facts environment ~keeper in
  List.map (fun identity -> W.writer_label (W.writer facts principal identity)) identities
;;

(* One thread the member's Person Keeper reads for the member: the member's
   own account, a linked colleague, the Keeper's guest, a stranger, the
   member's account without a workspace, an app, the member and the Admin as
   masc persons, and the console of an install that ran without accounts. *)
let a_mixed_thread_names_each_writer () =
  with_installation (fun t ->
    grant t ~author:t.worker_user_id ~keeper:person_keeper (person_subject "U0GUEST1");
    check (list string) "for the member"
      [ "principal"; "linked_person"; "guest"; "stranger"; "unknown"; "bot"; "principal"
      ; "linked_person"; "linked_person" ]
      (writers t ~keeper:person_keeper (L.Person t.worker_user_id)
         [ slack "U0MEMBER1"; slack "U0ADMIN1"; slack "U0GUEST1"; slack "U0STRANGER"
         ; L.Slack_account (None, "U0MEMBER1"); L.Bot_app "B0APP"
         ; L.Masc_person t.worker_user_id; L.Masc_person t.admin_user_id; L.Operator_console ]);
    (* The grant is the Person Keeper's: the Operator Keeper has no guest. *)
    check (list string) "a grant of another Keeper" [ "stranger" ]
      (writers t ~keeper:operator_keeper (L.Person t.worker_user_id) [ slack "U0GUEST1" ]))
;;

let a_second_account_of_the_owner_is_a_guest_only_by_invitation () =
  with_installation (fun t ->
    let second = "U0ALSOADMIN" in
    link t ~person:t.admin_user_id ~account:second;
    let read () =
      writers t ~keeper:operator_keeper (L.Person t.admin_user_id)
        [ slack "U0ADMIN1"; slack second ]
    in
    check (list string) "a personal link is not a second owner"
      [ "principal"; "stranger" ] (read ());
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject second);
    check string "invited as a guest" "linked_guest"
      (code (decide t ~keeper:operator_keeper second));
    check (list string) "only the registered account speaks as the principal"
      [ "principal"; "guest" ] (read ());
    ignore (get (Authz_slack_guest.revoke t.zone ~author:t.admin_user_id
      (get (Authz_types.Slack_guest_grant_id.of_string ("grant-" ^ operator_keeper)))));
    check (list string) "revocation leaves the personal link without owner standing"
      [ "principal"; "stranger" ] (read ()))
;;

(* What a reply of the Operator Keeper brings to another Keeper: the owner's
   registered account and a linked colleague's go as those persons, and every
   other writer as recorded. Whether the app is open changes nothing. *)
let a_reply_names_the_persons_its_keeper_knows () =
  with_installation (fun t ->
    let second = "U0ALSOADMIN" and guest = "U0GUEST1" in
    link t ~person:t.admin_user_id ~account:second;
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject guest);
    let persons = [ slack "U0ADMIN1"; slack "U0MEMBER1" ] in
    let others =
      [ slack second; slack guest; slack "U0STRANGER"; L.Slack_account (None, "U0ADMIN1")
      ; L.Bot_app "B0APP"; L.Unknown_writer ]
    in
    let handed environment =
      W.handed (W.read_facts environment ~keeper:operator_keeper) (L.Recorded (persons @ others))
    in
    let accounts = Runtime_account_access.Multi_account_zone t.zone in
    let named = L.Masc_person t.admin_user_id :: L.Masc_person t.worker_user_id :: others in
    check bool "the app is open" true (handed accounts = named);
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    check bool "the app is closed" true (handed accounts = named);
    check bool "the accounts were not read" true
      (handed Runtime_account_access.No_keeper_access = persons @ others))
;;

let a_linked_colleague_admitted_by_code_is_a_guest () =
  with_installation (fun t ->
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0MEMBER1");
    check (list string) "guest of the Operator Keeper" [ "guest" ]
      (writers t ~keeper:operator_keeper (L.Person t.admin_user_id) [ slack "U0MEMBER1" ]);
    check (list string) "owner of their own Keeper" [ "principal" ]
      (writers t ~keeper:person_keeper (L.Person t.worker_user_id) [ slack "U0MEMBER1" ]))
;;

(* The same writers under another principal stand elsewhere. The Admin orders
   the Operator Keeper, so the Admin's words are the manager's in a turn
   another person opened and in a turn nobody opened. *)
let the_principal_decides_who_stands_where () =
  with_installation (fun t ->
    let thread = [ slack "U0MEMBER1"; slack "U0ADMIN1"; L.Operator_console ] in
    check (list string) "for the Admin" [ "linked_person"; "principal"; "linked_person" ]
      (writers t ~keeper:operator_keeper (L.Person t.admin_user_id) thread);
    check (list string) "for the console" [ "linked_person"; "manager"; "principal" ]
      (writers t ~keeper:operator_keeper L.Operator thread);
    check (list string) "for nobody" [ "linked_person"; "manager"; "linked_person" ]
      (writers t ~keeper:operator_keeper L.Nobody thread);
    check (list string) "an Admin does not order a person's Keeper"
      [ "manager"; "linked_person" ]
      (writers t ~keeper:person_keeper L.Nobody [ slack "U0MEMBER1"; slack "U0ADMIN1" ]))
;;

(* Guest admission describes who may talk to this Keeper. A rule reads
   the current standing of the recorded writer. An active code grant
   makes even a linked colleague a guest of this Keeper.
   Exercise the extracted decision under the guest speaker premise used by
   Composition.Guest. This does not enable approval enforcement on a lane. *)
let guest_rules_read_the_recorded_writers_standing () =
  let exercise user ~linked ~after_revocation =
    with_installation (fun t ->
      grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject user);
      let facts =
        W.read_facts (Runtime_account_access.Multi_account_zone t.zone)
          ~keeper:operator_keeper
      in
      let fact team user = W.account_fact facts ~team ~user in
      let equal = Authz_types.User_id.equal in
      let resumed = L.principal_of (L.Resumed (L.principal_of L.Unverified_channel_person)) in
      let grant_id =
        match decide t ~keeper:operator_keeper user with
        | A.Guest { grant = Invitation id; linked = is_linked } ->
          check bool "guest link at admission" linked is_linked;
          id
        | other -> failf "expected guest admission, got %s" (code other)
      in
      let place =
        Keeper_session_record.place ~base_path:t.base_path ~keeper_name:operator_keeper
      in
      let who = W.slack_writer ~team_id:(Some team) ~user_id:(Some user) ~bot_id:None in
      let decision rules action =
        L.decide equal String.equal (W.managers facts) operator_keeper rules
          (Keeper_session_record.record place) fact resumed action
      in
      let asks label expected rules =
        check bool label expected (decision rules L.Hands_off = L.Ask)
      in
      asks "no record" true L.Rules_unread;
      Masc_test_deps.start_session_record place;
      asks "empty record" false L.Rules_unread;
      get (Keeper_session_record.enter place [who]);
      asks "writer on disk" true L.Rules_unread;
      check bool "answering here is not outward" true
        (decision L.Rules_unread L.Answers_here = L.Run);
      check bool "standing seen by the reader" true
        (W.writer facts resumed who = W.Standing L.Guest);
      let rules writer =
        L.Rules_read
          [{rule_keeper = operator_keeper; rule_writers = [writer]; rule_ask = [L.Hands_off]}]
      in
      asks "guest row" true (rules L.Guest);
      asks "link does not override this Keeper's invitation" false (rules L.Linked_person);
      get (Authz_slack_guest.revoke t.zone ~author:t.admin_user_id grant_id);
      let current =
        W.read_facts (Runtime_account_access.Multi_account_zone t.zone) ~keeper:operator_keeper
      in
      check bool "after revocation, only the independent personal link remains" true
        (W.writer current resumed who = W.Standing after_revocation);
      check bool "no new turn after revocation" false
        (match decide t ~keeper:operator_keeper user with
         | A.Linked_and_allowed _ | Guest _ | Test_operator -> true
         | Not_linked | Linked_not_allowed _ | Guest_refused _
         | No_access_environment | Zone_uncertain _ | Mention_path_unread _ | Wrong_installation -> false))
  in
  exercise "U0STRANGER" ~linked:false ~after_revocation:L.Stranger;
  exercise "U0MEMBER1" ~linked:true ~after_revocation:L.Linked_person
;;

let names_person facts ~user person =
  match W.account_fact facts ~team ~user with
  | L.Linked (named, false) -> Authz_types.User_id.equal named person
  | L.Linked (_, true) | L.Admitted_guest | L.No_grant | L.Not_read -> false
;;

(* A disabled person's account, and one whose unlink is held, still name
   their person, who may not act: a stranger even to that person. *)
let a_link_that_may_not_act_is_a_stranger () =
  with_installation (fun t ->
    disable t t.player_user_id;
    check (list string) "a disabled person" [ "stranger" ]
      (writers t ~keeper:operator_keeper (L.Person t.player_user_id) [ slack "U0PLAYER1" ]);
    let facts =
      W.read_facts (Runtime_account_access.Multi_account_zone t.zone) ~keeper:operator_keeper
    in
    check bool "and the fact names them" true
      (names_person facts ~user:"U0PLAYER1" t.player_user_id));
  skip_for_superuser ();
  with_installation (fun t ->
    let t =
      blocked t (fun t ->
        Result.is_ok
          (Authz_slack_link.unlink t.zone ~person:t.worker_user_id
             (get (Authz_types.Slack_link_id.of_string "link-u0member1"))))
    in
    let facts =
      W.read_facts (Runtime_account_access.Multi_account_zone t.zone) ~keeper:person_keeper
    in
    check bool "a held unlink names its person" true
      (names_person facts ~user:"U0MEMBER1" t.worker_user_id);
    check (list string) "a held unlink" [ "stranger" ]
      (writers t ~keeper:person_keeper (L.Person t.worker_user_id) [ slack "U0MEMBER1" ]))
;;

(* Without a snapshot of accounts no Slack account is known, the principal's
   own included. *)
let without_accounts_every_account_is_unknown () =
  with_installation (fun t ->
    turn_accounts_off t;
    check (list string) "accounts off" [ "unknown"; "unknown" ]
      (writers t ~keeper:operator_keeper (L.Person t.admin_user_id)
         [ slack "U0ADMIN1"; slack "U0STRANGER" ]));
  with_installation (fun t ->
    List.iter
      (fun (label, environment) ->
        check (list string) label [ "unknown"; "bot" ]
          (writers t ~environment ~keeper:operator_keeper (L.Person t.admin_user_id)
             [ slack "U0ADMIN1"; L.Bot_app "B0APP" ]))
      [ "a test with operator access", Runtime_account_access.Test_operator_access
      ; "no access published", Runtime_account_access.No_keeper_access
      ])
;;

let a_slack_message_names_its_writer () =
  let writer ?team_id ?user_id ?bot_id () = W.slack_writer ~team_id ~user_id ~bot_id in
  check bool "an app" true (writer ~user_id:"U1" ~bot_id:"B1" () = L.Bot_app "B1");
  check bool "a person" true
    (writer ~team_id:team ~user_id:"U1" () = L.Slack_account (Some team, "U1"));
  check bool "no workspace" true (writer ~user_id:"U1" () = L.Slack_account (None, "U1"));
  check bool "a blank user" true (writer ~user_id:" " () = L.Unknown_writer);
  check bool "neither" true (writer () = L.Unknown_writer)
;;

(* ---- who wrote a stored line: Keeper_surface_read.row_writer ---- *)

let append_row (t : F.t) ~id ?sender_workspace_id ?external_message_id ?slack_bot_id
    ?slack_secondary_content ?dashboard_sender ~surface ~speaker () =
  let delivery_key =
    match Keeper_chat_delivery_identity.Request_id.of_string id with
    | Ok request -> Keeper_chat_delivery_identity.Operation request
    | Error detail -> fail detail
  in
  match
    Keeper_chat_store.append_user_message_once ~base_dir:t.base_path ~keeper_name:operator_keeper
      ~delivery_key ~content:id ~surface ~speaker ?sender_workspace_id ?external_message_id
      ?slack_bot_id ?slack_secondary_content ?dashboard_sender ()
  with
  | Ok (_ : Keeper_chat_store.append_once_result) -> ()
  | Error detail -> failf "the row %s was not written: %s" id detail
;;

let connector_speaker account =
  { Keeper_chat_store.speaker_id = Some account
  ; speaker_name = None
  ; speaker_authority = Keeper_chat_store.External
  }
;;

let in_slack channel_id =
  Surface_ref.Slack { team_id = Some team; channel_id; channel_name = None; thread_ts = None }
;;

(* Lines the Admin's turn reads back from the Keeper's chat history: the row
   keeps the writer's workspace, and each Slack line is asked in its own
   channel, so the channel's guest is a guest there only. The Admin's user id
   written from another workspace (Slack Connect), in a channel no grant names,
   is no link of the Admin. A dashboard line names the person its route
   verified: the Admin's is the principal's, a member's a linked person's. A
   line written without the writer's workspace, a dashboard line that kept no
   person and the Keeper's own line name nobody a link could find. *)
let a_stored_line_names_its_writer () =
  with_installation (fun t ->
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0STRANGER");
    let slack ~id ?(channel = general) ?(sender = Some team) ?slack_secondary_content account =
      append_row t ~id ?sender_workspace_id:sender ?slack_secondary_content ~surface:(in_slack channel)
        ~speaker:(connector_speaker account) ()
    in
    slack ~id:"admin" "U0ADMIN1";
    slack ~id:"member" "U0MEMBER1";
    slack ~id:"preview" ~slack_secondary_content:true "U0ADMIN1";
    slack ~id:"reaction" ~slack_secondary_content:false "U0ADMIN1";
    append_row t ~id:"bot" ~sender_workspace_id:team ~surface:(in_slack general)
      ~speaker:(connector_speaker "U0ROBOT") ~external_message_id:"1710000000.000771"
      ~slack_bot_id:(Result.get_ok (Authz_types.Slack_bot_id.of_string "B0PARTNER"))
      ~slack_secondary_content:true ();
    slack ~id:"guest-here" "U0STRANGER";
    slack ~id:"guest-elsewhere" ~channel:"C0OTHER" "U0STRANGER";
    slack ~id:"admin-no-workspace" ~sender:None "U0ADMIN1";
    slack ~id:"admin-connect" ~channel:"C0OTHER" ~sender:(Some "T0OTHER") "U0ADMIN1";
    append_row t ~id:"discord"
      ~surface:
        (Surface_ref.Discord
           { guild_id = Some "1000"; channel_id = "2000"; channel_name = None
           ; parent_channel_id = None; thread_id = None })
      ~speaker:(connector_speaker "55500001111") ();
    let dashboard ~id ?sender () =
      append_row t ~id ?dashboard_sender:sender
        ~surface:(Surface_ref.Dashboard { session_id = None })
        ~speaker:
          { Keeper_chat_store.speaker_id = None
          ; speaker_name = None
          ; speaker_authority = Keeper_chat_store.Owner
          }
        ()
    in
    dashboard ~id:"dashboard" ();
    dashboard ~id:"dashboard-admin" ~sender:t.admin_user_id ();
    dashboard ~id:"dashboard-member" ~sender:t.worker_user_id ();
    let rows =
      match
        Keeper_chat_store.load_history_page_result ~base_dir:t.base_path
          ~keeper_name:operator_keeper ()
      with
      | Ok page -> page.Keeper_chat_store.history_messages
      | Error error -> fail (Keeper_chat_history_page.error_to_string error)
    in
    let facts =
      W.read_facts (Runtime_account_access.Multi_account_zone t.zone) ~keeper:operator_keeper
    in
    let writer (m : Keeper_chat_store.chat_message) =
      match Keeper_surface_read.row_writer ~facts ~principal:(L.Person t.admin_user_id) m with
      | Some writer -> m.content ^ "=" ^ W.writer_label writer
      | None -> m.content ^ "=-"
    in
    check (list string) "each line"
      [ "admin=principal"; "member=linked_person"; "preview=principal"; "reaction=principal"
      ; "bot=bot"; "guest-here=guest"
      ; "guest-elsewhere=guest"; "admin-no-workspace=unknown"; "admin-connect=stranger"
      ; "discord=stranger"; "dashboard=unknown"; "dashboard-admin=principal"
      ; "dashboard-member=linked_person" ]
      (List.map writer rows);
    let writers id =
      let history_messages =
        List.filter (fun (row : Keeper_chat_store.chat_message) -> String.equal row.content id) rows in
      Keeper_surface_read.lane_writers ~surface:"slack" { history_messages; next_cursor = None }
    in
    let admin = L.Slack_account (Some team, "U0ADMIN1") in
    check bool "a legacy row keeps both the sender and an unknown source" true
      (writers "admin" = [ admin; L.Unknown_writer ]);
    check bool "a saved preview adds an unknown writer" true
      (writers "preview" = [ admin; L.Unknown_writer ]);
    check bool "a saved reaction only names the reacting account" true
      (writers "reaction" = [ admin ]);
    check bool "the bot and an attachment keep independent provenance" true
      (writers "bot" = [ L.Bot_app "B0PARTNER"; L.Unknown_writer ]);
    let bot = List.find (fun (r : Keeper_chat_store.chat_message) -> r.content = "bot") rows in
    check (option string) "the actual Slack member remains addressable" (Some "U0ROBOT")
      (Option.bind bot.speaker (fun s -> s.speaker_id));
    check bool "bot identity does not change channel equality" true (bot.surface = Some (in_slack general));
    let place = Keeper_session_record.place ~base_path:t.base_path ~keeper_name:operator_keeper in
    Masc_test_deps.start_session_record place;
    get (Keeper_session_record.enter place (writers "bot"));
    let bot_rule = L.Rules_read
        [{rule_keeper = operator_keeper; rule_writers = [L.Bot]; rule_ask = [L.Hands_off]}] in
    let fact team user = W.account_fact facts ~team ~user in
    check bool "a bot-only approval rule still asks on a later read" true
      (L.decide Authz_types.User_id.equal String.equal (W.managers facts) operator_keeper bot_rule
         (Keeper_session_record.record place) fact (L.Person t.admin_user_id) L.Hands_off = L.Ask);
    match rows with
    | first :: _ ->
      check string "the Keeper's own line" "admin=-"
        (writer { first with Keeper_chat_store.role = Keeper_chat_store.Role.Assistant })
    | [] -> fail "no row was read back")
;;

let a_malformed_bot_marker_never_speaks_as_a_person () =
  with_installation (fun t ->
    let base_dir = t.base_path and keeper_name = "slack-bot-rows" in
    let path = Keeper_chat_store.chat_path ~base_dir ~keeper_name in
    Fs_compat.mkdir_p (Filename.dirname path);
    let read markers =
      let surface = `Assoc
        ([ "kind", `String "slack"; "channel_id", `String general; "team_id", `String team ]
          @ List.map (fun value -> "bot_id", value) markers) in
      let row = `Assoc
        [ "id", `String "row"; "role", `String "user"; "ts", `Float 1.0
        ; "content", `String "a message"; "surface", surface
        ; "speaker_authority", `String "external"; "speaker_id", `String "U0ADMIN1"
        ; "external_message_id", `String "1710000000.000772"; "sender_workspace_id", `String team ] in
      Out_channel.with_open_bin path (fun out -> output_string out (Yojson.Safe.to_string row ^ "\n"));
      match Keeper_chat_store.load_all ~base_dir ~keeper_name,
            Keeper_chat_store.load_all_result ~base_dir ~keeper_name with
      | [row], Error { Keeper_chat_store.cause = Keeper_chat_store.Invalid_row_contract _; _ } ->
        check bool "a damaged marker cannot restore a personal account" true
          (Keeper_surface_read.user_line_writers row = [L.Unknown_writer])
      | _ -> fail "malformed bot metadata passed strict replay or lost the message"
    in
    read [`String "bad id"];
    read [`String "B1"; `String "B2"])
;;

let a_malformed_preview_marker_keeps_the_unknown_writer () =
  with_installation (fun t ->
    let base_dir = t.base_path and keeper_name = "slack-preview-rows" in
    let path = Keeper_chat_store.chat_path ~base_dir ~keeper_name in
    Fs_compat.mkdir_p (Filename.dirname path);
    let read markers =
      let row =
        `Assoc
          ([ "id", `String "row"; "role", `String "user"; "ts", `Float 1.0
           ; "content", `String "preview"; "surface", Surface_ref.to_json (in_slack general)
           ; "speaker_authority", `String "external"; "speaker_id", `String "U0ADMIN1"
           ; "sender_workspace_id", `String team ]
          @ List.map (fun value -> "slack_secondary_content", value) markers)
      in
      Out_channel.with_open_bin path (fun out ->
        output_string out (Yojson.Safe.to_string row ^ "\n"));
      match Keeper_chat_store.load_all ~base_dir ~keeper_name,
            Keeper_chat_store.load_all_result ~base_dir ~keeper_name with
      | [row], Error { Keeper_chat_store.cause = Keeper_chat_store.Invalid_row_contract _; _ } ->
        check bool "read keeps both sources" true
          (Keeper_surface_read.user_line_writers row
           = [L.Slack_account (Some team, "U0ADMIN1"); L.Unknown_writer])
      | _ -> fail "malformed secondary writer metadata passed strict replay or lost the message"
    in
    read [`String "false"];
    read [`Bool false; `Bool true])
;;

(* ---- whom a turn works for: Keeper_turn_principal ---- *)

(* A stored person is parsed when the line is read. A value that is not a user
   id, or one on a line that is not an owner's, is a broken writer: the
   permissive read keeps the line without it, and the fail-closed read refuses
   the transcript. *)
let a_stored_dashboard_person_is_parsed () =
  with_installation (fun t ->
    let base_dir = t.base_path and keeper_name = "dashboard-rows" in
    let path = Keeper_chat_store.chat_path ~base_dir ~keeper_name in
    let line ~authority sender =
      Yojson.Safe.to_string
        (`Assoc
            [ "id", `String "row"; "role", `String "user"; "ts", `Float 1.0
            ; "content", `String "hi"; "speaker_authority", `String authority
            ; "dashboard_sender", sender ])
    in
    let read_back row =
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun out -> output_string out (row ^ "\n"));
      ( Keeper_chat_store.load_all ~base_dir ~keeper_name
      , Keeper_chat_store.load_all_result ~base_dir ~keeper_name )
    in
    let admin = Authz_types.User_id.to_string t.admin_user_id in
    (match read_back (line ~authority:"owner" (`String admin)) with
     | [ { Keeper_chat_store.dashboard_sender = Some person; _ } ], Ok [ _ ] ->
       check string "the owner's line keeps its person" admin
         (Authz_types.User_id.to_string person)
     | _ -> fail "the owner's line lost its person");
    List.iter
      (fun (label, row) ->
        match read_back row with
        | [ { Keeper_chat_store.dashboard_sender = None; _ } ]
          , Error { Keeper_chat_store.cause = Keeper_chat_store.Invalid_row_contract _; _ } -> ()
        | _ -> failf "%s was not refused" label)
      [ "an id that does not parse", line ~authority:"owner" (`String "../x")
      ; "a number", line ~authority:"owner" (`Int 7)
      ; "an external line", line ~authority:"external" (`String admin)
      ])
;;

let principal_label = function
  | L.Person p -> person p
  | L.Operator -> "operator"
  | L.Nobody -> "nobody"
;;

(* A Slack account's message, marked as the server marks it: who spoke follows
   from the one judgment of the writer. *)
let slack_speaker ~chat_writer account =
  Keeper_input_speaker.Person
    (Keeper_request_speaker.person_of_parts ~chat_writer
       ~sender:Keeper_request_speaker.Route_speaker ~channel:"slack" ~channel_user_id:account
       ~channel_user_name:"")
;;

let sent_on route ~keeper account =
  slack_speaker ~chat_writer:(Keeper_chat_writer.of_route ~keeper_name:keeper (Some route)) account
;;

let guest_speaker account =
  Keeper_input_speaker.Person
    (Keeper_input_speaker.Guest { channel = "slack"; user_id = Some account; user_name = None })
;;

(* Who spoke decides the principal without a zone. Only a chat account's
   message asks who wrote it. *)
let the_speaker_decides_the_principal () =
  let owner = get (Authz_types.User_id.of_string "owner-1") in
  let linked = get (Authz_types.User_id.of_string "linked-1") in
  let own_keeper =
    Keeper_walk_owner.Person_keeper_turn
      { owner
      ; keeper_id = get (Authz_types.Keeper_id.of_string "keeper-w")
      ; engine_name = person_keeper
      ; channel = Authz_types.Channel.Direct
      ; stored_scope = Authz_types.Authorization_scope.all
      ; pat = Authz_types.Pat_binding.Not_pat
      }
  in
  let fleet = Keeper_walk_owner.Fleet_keeper_turn { keeper_name = operator_keeper } in
  let guest_turn =
    Keeper_walk_owner.Person_keeper_guest_turn
      { owner
      ; keeper_id = get (Authz_types.Keeper_id.of_string "keeper-w")
      ; engine_name = person_keeper
      }
  in
  let principal ?dashboard_sender ?(accounts_off = false) ?chat_writer walk_owner input_speaker =
    let chat_writer =
      match chat_writer with
      | Some writer -> Lazy.from_val writer
      | None -> lazy (fail "asked for a chat writer that this speaker does not have")
    in
    principal_label
      (L.principal_of
         (Keeper_turn_principal.speaker ~walk_owner ~input_speaker ~dashboard_sender
            ~accounts_off:(fun () -> accounts_off) ~chat_writer))
  in
  let wake = Keeper_input_speaker.Host_prompt (Keeper_input_speaker.Autonomous_wake { answered_asks = [] }) in
  let resume = Keeper_input_speaker.Host_prompt Keeper_input_speaker.Official_client_resume in
  let dashboard = Keeper_input_speaker.Person Keeper_input_speaker.Owner in
  let agent = Keeper_input_speaker.Person (Keeper_input_speaker.Agent_session "codex") in
  let other_keeper =
    match Keeper_identity.Keeper_id.of_string "luna" with
    | Some id -> Keeper_input_speaker.Person (Keeper_input_speaker.Keeper id)
    | None -> fail "the fixture Keeper id was refused"
  in
  List.iter
    (fun (label, input_speaker) ->
      check string ("a person's Keeper: " ^ label) (person owner)
        (principal ~chat_writer:(Slack_turn_admission_laws.Allowed owner) own_keeper input_speaker))
    [ "dashboard", dashboard
    ; "Slack", slack_speaker ~chat_writer:(Slack_turn_admission_laws.Allowed owner) "U0OWNER"
    ; "wake", wake
    ; "resume", resume
    ];
  List.iter
    (fun (label, walk_owner) ->
      check string (label ^ ": another Keeper") "nobody" (principal walk_owner other_keeper);
      check string (label ^ ": an agent session") "nobody" (principal walk_owner agent))
    [ "a person's Keeper", own_keeper; "an Operator Keeper", fleet ];
  (* A guest's turn of a person's Keeper acts for nobody, the owner
     included: the guest is no person it may act for. *)
  List.iter
    (fun (label, input_speaker) ->
      check string ("a guest's turn: " ^ label) "nobody" (principal guest_turn input_speaker))
    [ "the guest", guest_speaker "U0GUEST1"; "a resume", resume ];
  check string "the console of an install without accounts" "operator"
    (principal ~accounts_off:true fleet dashboard);
  check string "a dashboard person the route does not name" "nobody"
    (principal fleet dashboard);
  check string "the dashboard person the route verified" (person linked)
    (principal ~dashboard_sender:linked fleet dashboard);
  check string "a person's Keeper works for its owner whoever the route names" (person owner)
    (principal ~dashboard_sender:linked own_keeper dashboard);
  let judged ?dashboard_sender chat_writer account =
    principal ?dashboard_sender ~chat_writer fleet (slack_speaker ~chat_writer account)
  in
  check string "a route's person is not a channel message's writer" "nobody"
    (judged ~dashboard_sender:linked Slack_turn_admission_laws.Refused "U0STRANGER");
  check string "nor an agent session's" "nobody" (principal ~dashboard_sender:linked fleet agent);
  check string "a linked channel person" (person linked)
    (judged (Slack_turn_admission_laws.Allowed linked) "U0LINKED");
  check string "an unverified channel person" "nobody"
    (judged Slack_turn_admission_laws.Not_slack "U0STRANGER");
  check string "an Operator Keeper's wake" "nobody" (principal fleet wake);
  check string "an Operator Keeper's resume" "nobody" (principal fleet resume)
;;

let turn_principal ?resumes ?dashboard_sender ~route ~input_speaker keeper =
  let chat_writer = lazy (Keeper_chat_writer.of_route ~keeper_name:keeper (Some route)) in
  match
    Keeper_turn_opening.owner ~keeper_name:keeper chat_message ~chat_writer
  with
  | Error (_ : Agent_core.Error.t) -> "refused"
  | Ok walk_owner ->
    let turn_speaker =
      match resumes with
      | Some resumed -> Keeper_turn_principal.Resumes resumed
      | None -> Keeper_turn_principal.Spoke input_speaker
    in
    principal_label
      (Keeper_turn_principal.of_turn ~walk_owner ~turn_speaker ~dashboard_sender ~chat_writer)
;;

(* An Operator Keeper's turn whose speaker has no Slack route to judge. *)
let fleet_principal
    ?dashboard_sender
    ?(turn_speaker = fun spoke -> Keeper_turn_principal.Spoke spoke)
    ~input_speaker
    ()
  =
  principal_label
    (Keeper_turn_principal.of_turn
       ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn { keeper_name = operator_keeper })
       ~turn_speaker:(turn_speaker input_speaker) ~dashboard_sender
       ~chat_writer:(lazy Slack_turn_admission_laws.Not_slack))
;;

(* A Slack turn of an Operator Keeper works for the person the link names
   when that person may talk to the Keeper. A writer it refuses opens no
   turn, and its guest's turn works for nobody. The owner's Slack turn of
   their own Keeper works for the owner. *)
let a_slack_turn_works_for_the_linked_person () =
  with_installation (fun t ->
    let slack_turn account keeper =
      let route = dm_route t keeper account in
      turn_principal ~route ~input_speaker:(sent_on route ~keeper account) keeper
    in
    check string "the Admin, an Operator Keeper" (person t.admin_user_id)
      (slack_turn "U0ADMIN1" operator_keeper);
    check string "a member the Operator Keeper refuses" "refused"
      (slack_turn "U0MEMBER1" operator_keeper);
    check string "a stranger" "refused" (slack_turn "U0STRANGER" operator_keeper);
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0STRANGER");
    check string "the stranger, now a guest" "nobody" (slack_turn "U0STRANGER" operator_keeper);
    check string "the owner, their Keeper" (person t.worker_user_id)
      (slack_turn "U0MEMBER1" person_keeper);
    grant t ~author:t.worker_user_id ~keeper:person_keeper (person_subject "U0STRANGER");
    check string "the stranger, a guest of the owner's Keeper" "nobody"
      (slack_turn "U0STRANGER" person_keeper);
    let invited = dm_route t person_keeper "U0STRANGER" in
    check string "a resume of the guest's message" "nobody"
      (turn_principal ~resumes:(guest_speaker "U0STRANGER") ~route:invited
         ~input_speaker:(guest_speaker "U0STRANGER") person_keeper);
    (* The registration stored with a guest's message is the invitation's. It
       does not open the owner's turn, also when the account is the owner's. *)
    let invitation =
      match invited with
      | Keeper_continuation_channel.Slack { registration = Some invitation; _ } -> invitation
      | _ -> fail "the guest's route has no registration"
    in
    let owner_account_by_invitation =
      get
        (Result.bind
           (Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some team)
              ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:"D0WORKER"
              ~thread_ts:None ~user_id:"U0MEMBER1")
           (fun route -> Keeper_continuation_channel.with_slack_registration route invitation))
    in
    List.iter
      (fun input_speaker ->
        check string "the owner's account on a message stored as a guest's" "refused"
          (turn_principal ~route:owner_account_by_invitation ~input_speaker person_keeper))
      [ guest_speaker "U0MEMBER1"
      ; sent_on owner_account_by_invitation ~keeper:person_keeper "U0MEMBER1"
      ])
;;

(* The mark names the Keeper's owner only for the account that its owner
   registered with it. The two Keepers here have different owners, and to each
   the other's owner is an account like any other. *)
let only_the_registered_account_is_marked_as_the_owners () =
  with_installation (fun t ->
    let marked keeper account =
      sent_on (dm_route t keeper account) ~keeper account
      |> Keeper_input_speaker.to_json
      |> Yojson.Safe.Util.member "kind"
      |> Yojson.Safe.Util.to_string
    in
    check string "the Operator Keeper's owner" "owner_account" (marked operator_keeper "U0ADMIN1");
    check string "a member, to the Operator Keeper" "external" (marked operator_keeper "U0MEMBER1");
    check string "the member's own Keeper" "owner_account" (marked person_keeper "U0MEMBER1");
    check string "the Admin, to the member's Keeper" "external" (marked person_keeper "U0ADMIN1");
    check string "a stranger" "external" (marked operator_keeper "U0STRANGER");
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0STRANGER");
    check string "the stranger, now a guest" "guest" (marked operator_keeper "U0STRANGER"))
;;

let a_queued_slack_turn_requires_the_registered_installation () =
  with_installation (fun t ->
    let check_route keeper account owner ~channel_owner =
      let route = dm_route t keeper account in
      let direct () = turn_principal ~route ~input_speaker:(sent_on route ~keeper account) keeper in
      let channel () = turn_owner ~route:(room_route t keeper ~sender_team_id:team account) keeper in
      check string "the owner can speak" (person owner) (direct ());
      check string "the original channel is accepted" channel_owner (channel ());
      open_app keeper ~workspace:"T0REPLACEMENT";
      check string "a queued DM on a replaced installation" "refused" (direct ());
      check string "a queued channel turn on a replaced installation" "refused" (channel ());
      Slack_apps.remove_keeper_app ~keeper_name:keeper;
      check string "a queued DM without an open app" "refused" (direct ());
      open_app keeper ~workspace:team;
      check string "restoring the original installation" (person owner) (direct ());
      check string "the original channel is accepted again" channel_owner (channel ())
    in
    check_route operator_keeper "U0ADMIN1" t.admin_user_id ~channel_owner:"fleet";
    check_route person_keeper "U0MEMBER1" t.worker_user_id ~channel_owner:(person t.worker_user_id))
;;

(* The console works for the operator only while the installation runs
   without accounts. A person's channel message without a Slack route has no
   judgment to name them. *)
let the_console_works_for_the_operator_only_without_accounts () =
  with_installation (fun t ->
    let dashboard = Keeper_input_speaker.Person Keeper_input_speaker.Owner in
    check string "accounts on" "nobody" (fleet_principal ~input_speaker:dashboard ());
    check string "the person the route verified" (person t.admin_user_id)
      (fleet_principal ~dashboard_sender:t.admin_user_id ~input_speaker:dashboard ());
    check string "a resume of that person's message" (person t.admin_user_id)
      (fleet_principal ~dashboard_sender:t.admin_user_id
         ~turn_speaker:(fun spoke -> Keeper_turn_principal.Resumes spoke)
         ~input_speaker:dashboard ());
    check string "a member" (person t.worker_user_id)
      (fleet_principal ~dashboard_sender:t.worker_user_id ~input_speaker:dashboard ());
    disable t t.worker_user_id;
    check string "a person disabled while the message waited" "nobody"
      (fleet_principal ~dashboard_sender:t.worker_user_id ~input_speaker:dashboard ());
    check string "a channel person without a Slack route" "nobody"
      (fleet_principal
         ~input_speaker:(slack_speaker ~chat_writer:Slack_turn_admission_laws.Not_slack "U0ADMIN1")
         ());
    turn_accounts_off t;
    check string "accounts off" "operator" (fleet_principal ~input_speaker:dashboard ()))
;;

(* The chat request an approved question was asked in, and whom the question is
   read as asked for. *)
let asked_request ?dashboard_sender ?(account = "") ?workspace_id ?sender_keeper ~route ~surface
      ~channel () =
  let source =
    match
      Keeper_chat_operation_payload.source_to_json_with_dashboard_sender ~dashboard_sender
        ~submitted_by:"sender" ~thread_id:("keeper:" ^ operator_keeper)
        ~continuation_channel:route ~surface ~channel ~channel_user_id:account
        ~channel_user_name:account
        ~channel_workspace_id:(Option.value ~default:"" workspace_id)
        ~conversation_id:None ~external_message_id:None ~workspace_id ~extra_mentions:[]
        ~sender_keeper ~user_row_origin:Keeper_chat_store.Needs_append
    with
    | Ok source -> source
    | Error detail -> failf "no source: %s" detail
  in
  { Keeper_chat_operation.operation_id = get (Keeper_operation_id.of_string "asked")
  ; batch_membership = None; admission_digest = ""; execution_digest = ""; sequence = 1L
  ; source; input = None; state = Keeper_chat_operation.Queued; created_at = 1.0 }
;;

let asked_in_chat =
  Keeper_approval_origin.direct_operation
    ~operation_id:(get (Keeper_operation_id.of_string "asked"))
    ~turn_ref:(Ids.Turn_ref.make ~trace_id:"trace" ~absolute_turn:1)
;;

let asked_for ?(origin = asked_in_chat) ?(principal = L.Nobody) ~route stored =
  principal_label
    (Keeper_turn_principal.of_question ~keeper_name:operator_keeper
      ~walk_owner:(Keeper_walk_owner.Fleet_keeper_turn { keeper_name = operator_keeper })
      ~chat_writer:(lazy (Keeper_chat_writer.of_route ~keeper_name:operator_keeper (Some route)))
      ~principal
      ~read_operation:(fun operation_id ->
        check string "the question's own operation" "asked"
          (Keeper_operation_id.to_string operation_id);
        stored)
      origin)
;;

let console_route =
  get (Keeper_continuation_channel.dashboard ~thread_id:("keeper:" ^ operator_keeper))
;;

let asked_on_the_dashboard person =
  Ok
    (Some
       (asked_request ~dashboard_sender:person ~route:console_route
          ~surface:(Surface_ref.Dashboard { session_id = None }) ~channel:"" ()))
;;

(* A disable the store gave up holds its person: the log still calls them
   active, and the message they left waiting works for nobody. *)
let a_held_person_works_for_nobody () =
  skip_for_superuser ();
  with_installation (fun t ->
    let dashboard = Keeper_input_speaker.Person Keeper_input_speaker.Owner in
    let principal () =
      fleet_principal ~dashboard_sender:t.worker_user_id ~input_speaker:dashboard ()
    in
    let approved_question () =
      asked_for ~route:console_route (asked_on_the_dashboard t.worker_user_id)
    in
    check string "before the disable" (person t.worker_user_id) (principal ());
    check string "their question before the disable" (person t.worker_user_id)
      (approved_question ());
    let t =
      blocked t (fun t ->
        Result.is_ok
          (Authz_zone.commit t.zone
             { Authz_zone.author =
                 Authz_records.Author.Authenticated (Authz_types.Principal.Human t.admin_user_id)
             ; kind = Authz_record.Kind.Principal
             ; body =
                 get
                   (Authz_principal_event.to_body
                      (Authz_principal_event.Disabled { user_id = t.worker_user_id }))
             }))
    in
    Runtime_account_access.For_testing.with_published
      (Runtime_account_access.Multi_account
         { zone = t.zone
         ; base_path = t.base_path
         ; now = (fun () -> Float.of_int (t.now_ms ()) /. 1000.)
         })
      (fun () ->
        check string "while the disable is held" "nobody" (principal ());
        check string "their question while it is held" "nobody" (approved_question ())))
;;

(* The dashboard person rides in the durable operation, so the turn reads
   the person the route verified when it opens, after a restart too. Only a
   dashboard message names one: an agent session's message does not. *)
let the_dashboard_sender_travels_with_the_operation () =
  let admin = get (Authz_types.User_id.of_string "admin-1") in
  let thread_id = "keeper:" ^ operator_keeper in
  let continuation_channel = get (Keeper_continuation_channel.dashboard ~thread_id) in
  let source ?dashboard_sender ~surface ~channel () =
    Keeper_chat_operation_payload.source_to_json_with_dashboard_sender ~dashboard_sender
      ~submitted_by:"admin-1"
      ~thread_id ~continuation_channel ~surface ~channel ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
      ~external_message_id:None ~workspace_id:None ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append
  in
  let dashboard = Surface_ref.Dashboard { session_id = None } in
  let read encoded =
    match Result.bind encoded Keeper_chat_operation_payload.source_of_json with
    | Ok decoded ->
      (match decoded.Keeper_chat_operation_payload.dashboard_sender with
       | Some p -> person p
       | None -> "-")
    | Error (_ : string) -> "refused"
  in
  check string "a person" (person admin)
    (read (source ~dashboard_sender:admin ~surface:dashboard ~channel:"" ()));
  check string "none" "-" (read (source ~surface:dashboard ~channel:"" ()));
  check string "an agent session's message" "-"
    (read (source ~surface:Surface_ref.Agent ~channel:"agent" ()));
  check string "an agent session's message naming a person" "refused"
    (read (source ~dashboard_sender:admin ~surface:Surface_ref.Agent ~channel:"agent" ()));
  (* A hard cut: a source without the field, as an older server wrote it,
     is refused, under its own schema or under this one. *)
  let without_field ~schema =
    Result.map
      (function
        | `Assoc fields ->
          `Assoc
            (List.filter_map
               (fun (key, value) ->
                  match key with
                  | "dashboard_sender" -> None
                  | "schema" -> Some (key, `String schema)
                  | _ -> Some (key, value))
               fields)
        | (_ : Yojson.Safe.t) -> fail "the source is not an object")
      (source ~surface:dashboard ~channel:"" ())
  in
  check string "an older server's source" "refused"
    (read (without_field ~schema:"masc.keeper_chat_operation.source.v3"));
  check string "this schema without the field" "refused"
    (read (without_field ~schema:"masc.keeper_chat_operation.source.v5"))
;;

(* An approval wakes an autonomous turn. Whom its question was asked for is
   read from the stored request, as the turn that asked read it, and judged
   again: a person disabled since is nobody. *)
let an_approved_question_names_who_asked_it () =
  with_installation (fun t ->
    check string "a dashboard person" (person t.admin_user_id)
      (asked_for ~route:console_route (asked_on_the_dashboard t.admin_user_id));
    let worker = asked_on_the_dashboard t.worker_user_id in
    check string "a colleague" (person t.worker_user_id) (asked_for ~route:console_route worker);
    disable t t.worker_user_id;
    check string "the colleague, disabled since" "nobody" (asked_for ~route:console_route worker);
    let slack account =
      let route = dm_route t operator_keeper account in
      asked_for ~route
        (Ok (Some (asked_request ~account ~workspace_id:team ~route ~channel:"slack"
           ~surface:(Surface_ref.Slack
             { team_id = Some team; channel_id = "D0WORKER"; channel_name = None; thread_ts = None })
           ())))
    in
    check string "the Admin over Slack" (person t.admin_user_id) (slack "U0ADMIN1");
    grant t ~author:t.admin_user_id ~keeper:operator_keeper (person_subject "U0STRANGER");
    check string "a Slack guest" "nobody" (slack "U0STRANGER");
    let other_keeper = Option.get (Keeper_identity.Keeper_id.of_string "other") in
    check string "another Keeper" "nobody"
      (asked_for ~route:console_route
         (Ok (Some (asked_request ~sender_keeper:other_keeper ~route:console_route ~surface:Surface_ref.Agent
           ~channel:"agent" ()))));
    let running = L.Person t.admin_user_id in
    check string "a request no longer stored" (person t.admin_user_id)
      (asked_for ~principal:running ~route:console_route (Ok None));
    check string "a question no chat request asked" (person t.admin_user_id)
      (asked_for ~origin:Keeper_approval_origin.unavailable ~principal:running ~route:console_route
         (Error "not read"));
    check string "a request that cannot be read" (person t.admin_user_id)
      (asked_for ~principal:running ~route:console_route (Error "closed")))
;;

(* An official-client resume rechecks the original speaker on an operator
   Keeper. Without that speaker the principal is Nobody. Unlinking the
   speaker before the resume prevents the turn from starting. *)
let a_resume_works_for_the_turn_it_continues () =
  with_installation (fun t ->
    let resume = Keeper_input_speaker.Host_prompt Keeper_input_speaker.Official_client_resume in
    let admin_route = dm_route t operator_keeper "U0ADMIN1" in
    let sent = sent_on admin_route ~keeper:operator_keeper "U0ADMIN1" in
    let resume_admin () =
      turn_principal ~resumes:sent ~route:admin_route ~input_speaker:resume operator_keeper
    in
    check string "the Admin's Slack turn" (person t.admin_user_id) (resume_admin ());
    check string "no turn to continue" "nobody"
      (turn_principal ~route:admin_route ~input_speaker:resume operator_keeper);
    (match
       Authz_slack_link.unlink t.zone ~person:t.admin_user_id
         (get (Authz_types.Slack_link_id.of_string "link-u0admin1"))
     with
     | Ok () -> ()
     | Error error -> failf "the unlink was refused: %s" (Authz_write.error_to_string error));
    check string "the Admin unlinked before the resume" "refused" (resume_admin ()))
;;

let () =
  run
    "slack_sender_access"
    [ ( "decision"
      , [ test_case "an Admin, an Operator Keeper" `Quick an_admin_talks_to_an_operator_keeper
        ; test_case "app replacement and token rotation" `Quick access_follows_the_verified_app_and_not_its_token
        ; test_case "inbound files belong to the original Slack writer" `Quick
            files_follow_the_original_writer
        ; test_case "a member, an Operator Keeper" `Quick a_member_does_not_talk_to_an_operator_keeper
        ; test_case "not linked" `Quick an_unlinked_account_is_asked_to_link
        ; test_case "no turn permission" `Quick a_person_without_the_turn_permission_does_not_talk
        ; test_case "a disabled owner" `Quick a_disabled_owner_does_not_talk
        ; test_case "links not in force" `Quick links_are_not_in_force_without_accounts
        ] )
    ; ( "guest"
      , [ test_case "which refusals fall through" `Quick
            only_two_refusals_fall_through_to_a_guest_grant
        ; test_case "a channel grant" `Quick a_channel_does_not_admit_its_writers
        ] )
    ; ( "keeper_access"
      , [ test_case "as their session" `Quick a_linked_person_is_judged_as_their_session ] )
    ; ( "turn"
      , [ test_case "the owner's DM" `Quick the_owner_s_slack_message_starts_their_keeper_s_turn
        ; test_case "anyone else" `Quick an_account_that_is_not_the_owner_starts_no_turn
        ; test_case "unlinked while queued" `Quick an_unlink_while_the_message_waits_stops_the_turn
        ; test_case "installation changed while queued" `Quick
            a_queued_slack_turn_requires_the_registered_installation
        ; test_case "reconnect without reviving guests" `Quick
            reconnecting_the_owner_leaves_old_invitations_closed
        ; test_case "a Slack read waits for its original registration" `Quick a_read_waits_for_its_registration
        ; test_case "guest reads require the original invitation" `Quick
            a_guest_read_requires_the_original_invitation
        ; test_case "all Slack read modes share the verification timeout" `Quick slack_read_modes_share_the_verification_deadline
        ; test_case "a queued turn cannot cross registrations" `Quick a_queued_operation_cannot_cross_registrations
        ; test_case "private approval prompt" `Quick approvals_are_private_to_the_live_owner
        ; test_case "another Slack account" `Quick operator_slack_turn_rechecks_owner
        ; test_case "operator post and read after a channel observation" `Quick
            a_channel_observation_authorizes_the_operator_s_own_post_and_read
        ; test_case "a wake with a Slack route" `Quick
            a_wake_with_a_slack_route_opens_the_operator_keeper_s_turn
        ; test_case "queued work cannot follow a renewed invitation" `Quick
            a_guest_answer_is_bound_to_its_original_grant
        ; test_case "a guest" `Quick a_guest_s_message_is_a_guest_turn_of_the_owner_s_keeper
        ; test_case "an Operator Keeper" `Quick an_operator_keeper_s_turn_reads_its_writer
        ; test_case "a batch of a guest's messages" `Quick
            a_guest_s_messages_share_a_turn_and_the_owner_s_do_not
        ; test_case "an unreadable zone" `Quick an_operator_keeper_refuses_a_turn_it_cannot_place
        ; test_case "another connector" `Quick
            a_person_keeper_s_turn_from_another_connector_starts_no_turn
        ] )
    ; ( "writer"
      , [ test_case "a mixed thread" `Quick a_mixed_thread_names_each_writer
        ; test_case "a second account of the owner" `Quick
            a_second_account_of_the_owner_is_a_guest_only_by_invitation
        ; test_case "a reply names the persons its Keeper knows" `Quick
            a_reply_names_the_persons_its_keeper_knows
        ; test_case "a linked colleague invited by code" `Quick
            a_linked_colleague_admitted_by_code_is_a_guest
        ; test_case "the principal decides" `Quick the_principal_decides_who_stands_where
        ; test_case "guest admission and recorded writer standing" `Quick
            guest_rules_read_the_recorded_writers_standing
        ; test_case "a link that may not act" `Quick a_link_that_may_not_act_is_a_stranger
        ; test_case "without accounts" `Quick without_accounts_every_account_is_unknown
        ; test_case "a Slack message's writer" `Quick a_slack_message_names_its_writer
        ; test_case "a stored line" `Quick a_stored_line_names_its_writer
        ; test_case "malformed bot metadata cannot identify a person" `Quick
            a_malformed_bot_marker_never_speaks_as_a_person
        ; test_case "malformed Slack preview metadata" `Quick
            a_malformed_preview_marker_keeps_the_unknown_writer
        ; test_case "a stored dashboard person" `Quick a_stored_dashboard_person_is_parsed
        ] )
    ; ( "principal"
      , [ test_case "who spoke" `Quick the_speaker_decides_the_principal
        ; test_case "a Slack turn" `Quick a_slack_turn_works_for_the_linked_person
        ; test_case "whose account a message is marked with" `Quick
            only_the_registered_account_is_marked_as_the_owners
        ; test_case "the console" `Quick the_console_works_for_the_operator_only_without_accounts
        ; test_case "a held person" `Quick a_held_person_works_for_nobody
        ; test_case "the person an approved question was asked for" `Quick
            an_approved_question_names_who_asked_it
        ; test_case "the dashboard person in the operation" `Quick
            the_dashboard_sender_travels_with_the_operation
        ; test_case "a resume" `Quick a_resume_works_for_the_turn_it_continues
        ] )
    ]
;;
