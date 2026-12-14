(* The Slack gateway against a real zone: who a Keeper answers through a
   Slack app (user decision 2026-12-14), on the turn path, on the ambient
   path and on a tool approval button. The channel is bound to the Operator
   Keeper "luna"; the Admin's and a member's Slack accounts are linked
   through ID tokens signed with the shared fixture key. No network: there
   is no bot token, and every ephemeral is caught. *)

open Alcotest
open Masc
module F = Masc_test_rbac_fixture
module G = Server_slack_in_process_gateway
module Gate = Server_slack_sender_gate
module Gw = Slack_gateway_state
module State = Channel_gate_slack_state

let keeper = "luna"
let channel = "C123"
let team = "T0TEAM1"
let host_team = "T0HOST"
let base_url = "https://masc.example"

(* ---- the Slack side, as test_slack_sender_access plays it ---- *)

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
       Oidc_slack.verify ~jwks:(Slack_id_token_fixture.jwks ()) ~now ~client_id ~nonce
         (Slack_id_token_fixture.sign claims)
     with
     | Ok identity -> identity
     | Error error -> failf "the fixture token was refused: %s" (Oidc_slack.error_to_string error))
;;

let link (t : F.t) ~person ~account =
  match
    Authz_slack_link.link t.zone ~person
      ~draw:(fun () -> "link-" ^ String.lowercase_ascii account)
      (proof account)
  with
  | Ok (_ : Authz_types.Slack_link_id.t) -> ()
  | Error error -> failf "no link was written: %s" (Authz_slack_link.error_to_string error)
;;

(* ---- the gateway, with what it would send caught ---- *)

type rig =
  { submit : Gw.slack_event -> (Gw.ingress_receipt, Gw.ingress_refusal) result
  ; click : operator_keeper:bool -> Gw.slack_event -> (Gw.ingress_receipt, Gw.ingress_refusal) result
  ; ambient : Gw.slack_event -> (Gw.ingress_receipt, Gw.ingress_refusal) result
  ; turns : int ref
  ; ephemerals : string list ref  (** Newest first. *)
  ; drain : unit -> unit
  ; kept : unit -> int * int  (** Attention rows and queued stimuli of the Keeper. *)
  }

let with_temp_base f =
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-slack-sender-gate-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Masc_test_deps.with_process_env Env_config_core.base_path_env_key (Some base) (fun () ->
    Fun.protect ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote base))) f)
;;

let with_rig f =
  with_temp_base @@ fun () ->
  Masc_test_deps.with_process_env "MASC_HTTP_BASE_URL" (Some base_url) @@ fun () ->
  Masc_test_deps.with_process_env "SLACK_BOT_TOKEN" (Some "") @@ fun () ->
  (match State.bind ~channel_id:channel ~keeper_name:keeper ~actor_name:"test" with
   | Ok _ -> ()
   | Error detail -> fail detail);
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  F.with_fixture ~operator_keepers:[ keeper ] @@ fun t ->
  link t ~person:t.admin_user_id ~account:"U0ADMIN1";
  link t ~person:t.worker_user_id ~account:"U0MEMBER1";
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let base_dir = Env_config_core.base_path () in
  let turns = ref 0 in
  let dispatch ~channel ~channel_user_id:_ ~channel_user_name:_ ~channel_workspace_id:_
      ~keeper_name ~idempotency_key ~metadata:_ ~content:_ =
    incr turns;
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
  let post_ephemeral ~channel_id:_ ~user_id:_ ?thread_ts:_ ~text () =
    ephemerals := text :: !ephemerals;
    Ok ()
  in
  let submit ?approval_operator_keeper_authorized ev =
    G.For_testing.submit_event ~app:G.Shared_gateway ~team_id:host_team ~deliver:(fun () -> ())
      ?approval_operator_keeper_authorized ~approval_trigger_policy:Gw.Mention_or_thread
      ~post_ephemeral ingress ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir ev
  in
  let drain () =
    let done_p, done_r = Eio.Promise.create () in
    match
      Connector_ingress_lane.submit ingress ~lane:(Connector_ingress_lane.Keeper_lane keeper)
        ~event_id:{ Connector_ingress_lane.source = "test_barrier"; opaque_id = "drain" }
        (fun () -> Eio.Promise.resolve done_r ())
    with
    | Ok () -> Eio.Promise.await done_p
    | Error error -> fail (Connector_ingress_lane.submit_error_to_string error)
  in
  let kept () =
    let queue =
      match Keeper_registry_event_queue.snapshot_result ~base_path:base_dir keeper with
      | Ok queue -> List.length (Keeper_event_queue.to_list queue)
      | Error detail -> fail detail
    in
    List.length (Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:keeper), queue
  in
  f
    { submit = (fun ev -> submit ev)
    ; click =
        (fun ~operator_keeper ev -> submit ~approval_operator_keeper_authorized:operator_keeper ev)
    ; ambient =
        (fun ev ->
          G.For_testing.submit_ambient_event ~app:G.Shared_gateway ~team_id:host_team ingress
            ~dispatch_for_delivery:(fun _ -> dispatch) ~clock ~base_dir ev)
    ; turns
    ; ephemerals
    ; drain
    ; kept
    }
;;

let message ?(sender_team_id = Some team) ?(mentions_bot = true) ~user_id ~ts () =
  Gw.Message_create
    { channel_id = channel; thread_ts = Some "1710000000.000001"; user_id; user_name = None
    ; text = "wake the keeper"; ts; parent_user_id = None; mentioned_user_ids = []
    ; mentions_bot; bot_id = None; files = []; conversation = None; team_id = Some host_team
    ; sender_team_id; context_entities = [] }
;;

let receipt_label = function
  | Ok Gw.Durable_accepted -> "durable"
  | Ok (Gw.Intentionally_ignored Gw.Sender_not_linked) -> "sender_not_linked"
  | Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed) -> "sender_not_allowed"
  | Ok (Gw.Intentionally_ignored Gw.Sender_unjudged) -> "sender_unjudged"
  | Ok (Gw.Intentionally_ignored _) -> "ignored"
  | Error (Gw.Retryable_refusal detail) -> "refused: " ^ detail
;;

let contains text part =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0
;;

(* ---- the turn path ---- *)

let an_unlinked_writer_is_told_to_link_and_no_turn_runs () =
  with_rig @@ fun rig ->
  check string "turned away" "sender_not_linked"
    (receipt_label (rig.submit (message ~user_id:"U0STRANGER" ~ts:"1710000000.000002" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing of the message is kept" (0, 0) (rig.kept ());
  match !(rig.ephemerals) with
  | [ text ] ->
    check bool "with the link page on the writer's workspace" true
      (contains text (base_url ^ "/auth/slack/link?team=" ^ team))
  | _ -> failf "expected one ephemeral, got %d" (List.length !(rig.ephemerals))
;;

let a_linked_allowed_writer_reaches_a_turn () =
  with_rig @@ fun rig ->
  check string "admitted" "durable"
    (receipt_label (rig.submit (message ~user_id:"U0ADMIN1" ~ts:"1710000000.000003" ())));
  rig.drain ();
  check int "one turn" 1 !(rig.turns);
  check int "no notice" 0 (List.length !(rig.ephemerals))
;;

let a_linked_writer_who_may_not_talk_is_told_so () =
  with_rig @@ fun rig ->
  check string "turned away" "sender_not_allowed"
    (receipt_label (rig.submit (message ~user_id:"U0MEMBER1" ~ts:"1710000000.000004" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  match !(rig.ephemerals) with
  | [ text ] -> check bool "says the Keeper does not talk to them" true (contains text "대화할 수 없습니다")
  | _ -> failf "expected one ephemeral, got %d" (List.length !(rig.ephemerals))
;;

(* In a Slack Connect channel [team] and the wrapper name the host; the
   writer's own workspace is [user_team], and the link holds that one. A
   gateway that judged by the wrapper's team would find no link here. *)
let a_mention_is_judged_by_the_writers_own_workspace () =
  with_rig @@ fun rig ->
  let payload =
    `Assoc
      [ "type", `String "app_mention"; "channel", `String channel; "user", `String "U0ADMIN1"
      ; "text", `String "<@UBOT> hi"; "ts", `String "1710000000.000005"
      ; "user_team", `String team; "team", `String host_team ]
  in
  match
    Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some host_team) ~event_type:"app_mention"
      ~payload
  with
  | Error detail -> fail detail
  | Ok ev ->
    check string "admitted" "durable" (receipt_label (rig.submit ev));
    check int "one turn" 1 !(rig.turns)
;;

(* ---- the ambient path ---- *)

let ambient_writers_are_kept_only_when_admitted () =
  with_rig @@ fun rig ->
  check string "an unlinked writer" "sender_not_linked"
    (receipt_label
       (rig.ambient (message ~mentions_bot:false ~user_id:"U0STRANGER" ~ts:"1710000000.000006" ())));
  check string "a linked writer who may not talk" "sender_not_allowed"
    (receipt_label
       (rig.ambient (message ~mentions_bot:false ~user_id:"U0MEMBER1" ~ts:"1710000000.000007" ())));
  rig.drain ();
  check (pair int int) "no row and no stimulus" (0, 0) (rig.kept ());
  check int "nobody is told" 0 (List.length !(rig.ephemerals));
  check string "the Admin" "durable"
    (receipt_label
       (rig.ambient (message ~mentions_bot:false ~user_id:"U0ADMIN1" ~ts:"1710000000.000008" ())));
  check (pair int int) "one row and one stimulus" (1, 1) (rig.kept ());
  check int "no turn" 0 !(rig.turns)
;;

(* ---- a tool approval button ---- *)

(* No prompt is registered, so an authorized presser is told the request
   is over and a refused one why: the notice shows how the presser was
   judged. *)
let approval_click ~user_team_id =
  Gw.Tool_approval_action
    { channel_id = channel; message_ts = "1710000000.000100"; thread_ts = None
    ; user_id = "U0ADMIN1"; keeper_name = keeper; approval_id = "ap-none"
    ; decision = Slack_tool_approval.Approve; team_id = Some host_team; user_team_id }
;;

let a_presser_is_judged_by_their_link () =
  with_rig @@ fun rig ->
  let notice ~operator_keeper ~user_team_id =
    rig.ephemerals := [];
    ignore (rig.click ~operator_keeper (approval_click ~user_team_id));
    rig.drain ();
    match !(rig.ephemerals) with
    | [ text ] -> text
    | _ -> failf "expected one ephemeral, got %d" (List.length !(rig.ephemerals))
  in
  check bool "the linked Admin is authorized" true
    (contains (notice ~operator_keeper:true ~user_team_id:(Some team)) "만료된");
  check bool "the same id named by no workspace is refused as not linked" true
    (contains (notice ~operator_keeper:true ~user_team_id:None) "연결된 Slack 계정만");
  check bool "on a Person Keeper the reason is the Keeper" true
    (contains (notice ~operator_keeper:false ~user_team_id:(Some team)) "Operator Keeper의 도구 승인만")
;;

let () =
  run
    "server_slack_sender_gate"
    [ ( "turn"
      , [ test_case "an unlinked writer" `Quick an_unlinked_writer_is_told_to_link_and_no_turn_runs
        ; test_case "a linked allowed writer" `Quick a_linked_allowed_writer_reaches_a_turn
        ; test_case "a linked writer not allowed" `Quick a_linked_writer_who_may_not_talk_is_told_so
        ; test_case "the writer's own workspace" `Quick
            a_mention_is_judged_by_the_writers_own_workspace
        ] )
    ; ( "ambient"
      , [ test_case "kept only when admitted" `Quick ambient_writers_are_kept_only_when_admitted ] )
    ; ( "tool approval"
      , [ test_case "the presser's link" `Quick a_presser_is_judged_by_their_link ] )
    ]
;;
