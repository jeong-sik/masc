(* Who a Keeper answers through a Slack app (user decision 2026-12-14),
   against a real zone: an installation with an Admin, a member, an Operator
   Keeper and a member's Person Keeper, where Slack accounts are linked
   through ID tokens signed with an RSA key made for the run. No network. *)

open Alcotest
open Masc
module F = Masc_test_rbac_fixture
module A = Slack_sender_access
module G = Server_slack_in_process_gateway
module Gw = Slack_gateway_state
module State = Channel_gate_slack_state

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

let key =
  lazy
    (Mirage_crypto_rng_unix.use_default ();
     Jose.Jwk.make_priv_rsa ~use:`Sig (Mirage_crypto_pk.Rsa.generate ~bits:2048 ()))
;;

let proof account =
  let key = Lazy.force key in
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
  let token =
    match
      Jose.Jws.sign
        ~header:(Jose.Header.make_header ~typ:"JWT" key)
        ~payload:(Yojson.Safe.to_string (`Assoc claims))
        key
    with
    | Ok jws -> Jose.Jws.to_string jws
    | Error (`Msg message) -> fail message
  in
  let jwks =
    Yojson.Safe.to_string
      (`Assoc [ "keys", `List [ Jose.Jwk.to_pub_json (Jose.Jwk.pub_of_priv key) ] ])
  in
  match Ptime.of_float_s (Float.of_int token_now_s) with
  | None -> fail "the clock left the range of Ptime"
  | Some now ->
    (match Oidc_slack.verify ~jwks ~now ~client_id ~nonce token with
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
    disable t t.worker_user_id;
    let state = (Authz_zone.snapshot t.zone).Authz_zone.state in
    check (list bool) "a disabled owner on their Person Keeper" [ false; false; false; false ]
      (judgments state (linked t.worker_user_id) person_keeper))
;;

(* ---- the gateway: an unlinked writer gets one ephemeral and no turn ---- *)

let with_temp_base f =
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-slack-sender-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key (Some base) (fun () ->
    Fun.protect ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote base))) f)
;;

let message ~user_id ~ts =
  Gw.Message_create
    { channel_id = "C123"; thread_ts = Some "1710000000.000001"; user_id; user_name = None
    ; text = "wake the keeper"; ts; parent_user_id = None; mentioned_user_ids = []
    ; mentions_bot = true; bot_id = None; files = []; conversation = None; team_id = Some "T0HOST"
    ; sender_team_id = Some team; context_entities = [] }
;;

let an_unlinked_writer_is_told_to_link_and_no_turn_runs () =
  with_temp_base @@ fun () ->
  Masc_test_deps.with_process_env "MASC_HTTP_BASE_URL" (Some "https://masc.example") @@ fun () ->
  (match State.bind ~channel_id:"C123" ~keeper_name:operator_keeper ~actor_name:"test" with
   | Ok _ -> ()
   | Error detail -> fail detail);
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  F.with_fixture ~operator_keepers:[ operator_keeper ] @@ fun t ->
  link t ~person:t.admin_user_id ~account:"U0ADMIN1";
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let dispatched = ref 0 in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name ~idempotency_key ~metadata:_ ~content:_ =
    incr dispatched;
    Gate_protocol.Reply
      { content = "queued"; structured = None; stats = None
      ; message_request =
          Some
            { Gate_protocol.request_id = idempotency_key; destination_type = "keeper"
            ; destination_id = keeper_name; channel; actor_id = None
            ; status = Gate_protocol.Queued; modalities = [ "text" ]; transport = Some channel
            ; metadata = [] } }
  in
  let ephemerals = ref [] in
  let submit ~user_id ~ts =
    G.For_testing.submit_event ~app:G.Shared_gateway ~team_id:"T0HOST"
      ~deliver:(fun () -> ())
      ~post_ephemeral:(fun ~channel_id ~user_id ?thread_ts ~text () ->
        ephemerals := (channel_id, user_id, thread_ts, text) :: !ephemerals;
        Ok ())
      ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock:(Eio.Stdenv.clock env)
      ~base_dir:(Env_config_core.base_path ()) (message ~user_id ~ts)
  in
  (match submit ~user_id:"U0STRANGER" ~ts:"1710000000.000002" with
   | Ok (Gw.Intentionally_ignored Gw.Sender_not_linked) -> ()
   | Ok (Gw.Intentionally_ignored _ | Gw.Durable_accepted) -> fail "the writer was not turned away"
   | Error (Gw.Retryable_refusal detail) -> fail detail);
  let done_p, done_r = Eio.Promise.create () in
  (match
     Connector_ingress_lane.submit ingress ~lane:(Connector_ingress_lane.Keeper_lane operator_keeper)
       ~event_id:{ Connector_ingress_lane.source = "test_barrier"; opaque_id = "drain" }
       (fun () -> Eio.Promise.resolve done_r ())
   with
   | Ok () -> Eio.Promise.await done_p
   | Error error -> fail (Connector_ingress_lane.submit_error_to_string error));
  check int "no turn" 0 !dispatched;
  check int "nothing of the message is kept" 0
    (List.length
       (Keeper_external_attention.load_events ~base_path:(Env_config_core.base_path ())
          ~keeper_name:operator_keeper));
  match !ephemerals with
  | [ (channel_id, user_id, thread_ts, text) ] ->
    check string "in the channel" "C123" channel_id;
    check string "to the writer" "U0STRANGER" user_id;
    check (option string) "in the thread" (Some "1710000000.000001") thread_ts;
    let url = "https://masc.example/auth/slack/link?team=" ^ team in
    let n = String.length url in
    let rec has i = i + n <= String.length text && (String.sub text i n = url || has (i + 1)) in
    check bool "with the link page on the writer's workspace" true (has 0)
  | _ -> failf "expected one ephemeral, got %d" (List.length !ephemerals)
;;

let () =
  run
    "slack_sender_access"
    [ ( "decision"
      , [ test_case "an Admin, an Operator Keeper" `Quick an_admin_talks_to_an_operator_keeper
        ; test_case "a member, an Operator Keeper" `Quick a_member_does_not_talk_to_an_operator_keeper
        ; test_case "not linked" `Quick an_unlinked_account_is_asked_to_link
        ; test_case "a disabled owner" `Quick a_disabled_owner_does_not_talk
        ; test_case "links not in force" `Quick links_are_not_in_force_without_accounts
        ] )
    ; ( "keeper_access"
      , [ test_case "as their session" `Quick a_linked_person_is_judged_as_their_session ] )
    ; ( "gateway"
      , [ test_case "an unlinked writer" `Quick an_unlinked_writer_is_told_to_link_and_no_turn_runs ] )
    ]
;;
