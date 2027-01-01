(* Who a Keeper answers through a Slack app (user decision 2026-12-14): the
   gateway against a real zone ({!Slack_sender_gate_rig}) on the turn path,
   the ambient path, the app's Messages tab and a tool approval button, its
   guests ({!Slack_guest_gateway_cases}), reactions on the bot's messages
   ({!Slack_reaction_turn_cases}), and the pure verdicts
   ({!Slack_sender_gate_verdict_cases}). A refusal is told apart by its
   receipt and by the notice its variant gives, never by the wording. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Gate = Server_slack_sender_gate
module Access = Slack_sender_access
module A = Slack_tool_approval
module Gw = Slack_gateway_state
module Guest_code = Slack_guest_code_gateway_cases
module Link_code = Slack_link_code_gateway_cases
module Owner_code = Slack_owner_code_gateway_cases

let told = Rig.told

let nothing_kept_of (rig : Rig.t) account =
  check bool (account ^ " was not looked up") false (List.mem account !(rig.looked_up));
  check (option string) (account ^ " has no name on disk") None (rig.remembered account)
;;

let named (rig : Rig.t) account =
  check (option string) (account ^ " is named on disk") (Some (Rig.display_name account))
    (rig.remembered account)
;;

(* ---- the turn path ---- *)

let an_unlinked_writer_is_told_to_ask_for_a_guest_code_and_no_turn_runs () =
  Rig.with_rig @@ fun rig ->
  check string "turned away" "sender_not_linked"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0STRANGER" ~ts:"1710000000.000002" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing of the message is kept" (0, 0) (rig.kept ());
  check (list string) "told to ask the Admin to be let in" [ told ~by_direct_message:true Access.Not_linked ]
    !(rig.ephemerals);
  nothing_kept_of rig "U0STRANGER"
;;

let check_refused_mention_notices ?first_notice_error ~attempts ~delivered (user_id, refusal) =
  Rig.with_rig ?first_notice_error @@ fun rig ->
  let ts = "1710000000.000240" in
  let conversation = Some Gw.Public_channel in
  let message = Rig.message ~conversation ~thread_ts:None ~user_id ~ts () in
  let mention =
    Gw.App_mention
      { conversation; channel_id = Rig.channel; thread_ts = None; user_id; user_name = None
      ; text = "wake the keeper"; blocks = Slack_block_text.none; ts; bot_id = None
      ; files = []; team_id = Some Rig.team; sender_team_id = Some Rig.team }
  in
  check string "the message is refused" refusal (Rig.receipt_label (rig.submit message));
  check string "the mention is refused" refusal (Rig.receipt_label (rig.submit mention));
  rig.drain ();
  let posts = List.filter (String.equal "chat.postEphemeral") !(rig.slack_calls) in
  check int ("post attempts for " ^ refusal) attempts (List.length posts);
  check int ("successful posts for " ^ refusal) delivered (List.length !(rig.ephemerals))
;;

let a_refused_mention_sends_one_notice_across_both_events () =
  List.iter (fun sender -> check_refused_mention_notices ~attempts:1 ~delivered:1 sender)
    [ "U0STRANGER", "sender_not_linked"; "U0MEMBER1", "sender_not_allowed" ]
;;

let a_refused_mention_retries_after_not_sent () =
  check_refused_mention_notices ~first_notice_error:(Slack_rest_client.Http_status { code = 429; body = "" })
    ~attempts:2 ~delivered:1 ("U0STRANGER", "sender_not_linked")
;;

let a_refused_mention_does_not_retry_after_maybe_sent () =
  check_refused_mention_notices ~first_notice_error:(Slack_rest_client.Other "unreadable reply")
    ~attempts:1 ~delivered:0 ("U0STRANGER", "sender_not_linked")
;;

let a_refused_dm_and_unmentioned_thread_each_send_one_notice () =
  Rig.with_rig @@ fun rig ->
  let user_id = "U0STRANGER" in
  let ts = "1710000000.000241" in
  let dm =
    Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
      ~mentions_bot:false ~user_id ~ts ()
  in
  check string "DM refused" "sender_not_linked" (Rig.receipt_label (rig.own_app dm));
  rig.drain ();
  check int "one DM notice" 1 (List.length !(rig.ephemerals));
  let reply =
    Gw.Message_create
      { channel_id = Rig.channel; thread_ts = Some "1710000000.000001"; user_id; user_name = None
      ; text = "a reply"; blocks = Slack_block_text.none; ts; parent_user_id = Some Rig.own_bot
      ; mentioned_user_ids = []; mentions_bot = false; bot_id = None; files = []
      ; conversation = Some Gw.Public_channel; team_id = Some Rig.team; sender_team_id = Some Rig.team
      ; context_entities = [] }
  in
  check string "reply refused" "sender_not_linked"
    (Rig.receipt_label (rig.own_app_thread ~bot_user_id:Rig.own_bot reply));
  rig.drain ();
  check int "one more notice for the thread in a different channel" 2 (List.length !(rig.ephemerals))
;;

let a_linked_allowed_writer_reaches_a_turn () =
  Rig.with_rig @@ fun rig ->
  check string "admitted" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0ADMIN1" ~ts:"1710000000.000003" ())));
  rig.drain ();
  check int "one turn" 1 !(rig.turns);
  check (list string) "no notice" [] !(rig.ephemerals);
  named rig "U0ADMIN1"
;;

(* Channel admission keeps a Slack turn under the name its workspace, channel
   and timestamp give it. The request carries that same name, so the receipt
   the gateway holds finds the turn when it takes its 👀 back. *)
let a_turn_is_asked_for_under_the_name_admission_keeps () =
  Rig.with_rig @@ fun rig ->
  check string "admitted" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0ADMIN1" ~ts:"1710000000.000007" ())));
  rig.drain ();
  match !(rig.asked) with
  | [ { Rig.operation_id; delivery; _ } ] ->
    (match delivery.Gate_keeper_backend.continuation_channel, delivery.external_message_id with
     | Keeper_continuation_channel.Slack { team_id = Some team; channel_id; _ }, Some message ->
       check string "the turn's own name"
         (Keeper_fork_dialogue.slack_operation ~team ~channel:channel_id ~message)
         operation_id
     | Keeper_continuation_channel.Slack { team_id = None; _ }, (Some _ | None)
     | Keeper_continuation_channel.Slack { team_id = Some _; _ }, None ->
       fail "the Slack turn names no workspace or no message"
     | ( Keeper_continuation_channel.Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _
       | Keeper _ | Unrouted _ ),
       (Some _ | None) ->
       fail "not a Slack turn")
  | [] | _ :: _ :: _ -> fail "expected one turn"
;;

let a_linked_writer_who_may_not_talk_is_told_so () =
  Rig.with_rig @@ fun rig ->
  check string "turned away" "sender_not_allowed"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0MEMBER1" ~ts:"1710000000.000004" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (list string) "told to ask the Admin to be let in"
    [ told ~by_direct_message:true (Access.Guest_refused { linked = true; refusal = Authz_slack_guest.Not_a_guest }) ]
    !(rig.ephemerals);
  nothing_kept_of rig "U0MEMBER1"
;;

(* The account is one the gate admits, so only [bot_id] keeps the mention from
   a turn. Without it two Keepers' apps could go on answering each other. *)
let a_mention_a_bot_wrote_starts_no_turn () =
  Rig.with_rig @@ fun rig ->
  let mention ~ts extra =
    let payload =
      `Assoc
        ([ "type", `String "app_mention"; "channel", `String Rig.channel
         ; "user", `String "U0ADMIN1"; "user_team", `String Rig.team
         ; "text", `String "<@UBOT> done"; "ts", `String ts ]
         @ extra)
    in
    match
      Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some Rig.team)
        ~event_type:"app_mention" ~payload
    with
    | Ok event -> Rig.receipt_label (rig.submit event)
    | Error error -> fail error
  in
  check string "a bot's mention is dropped" "bot_echo"
    (mention ~ts:"1710000000.000021" [ "bot_id", `String "B0OTHER" ]);
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check string "a person's mention is taken" "durable" (mention ~ts:"1710000000.000022" []);
  rig.drain ();
  check int "one turn" 1 !(rig.turns)
;;

(* An app that posts for a person sends the person's words and a line naming
   the app as two blocks, and both again as one [text]. The Keeper reads the
   post once, by the names Slack shows. *)
let a_post_an_app_made_for_a_person_is_read_once () =
  Rig.with_rig @@ fun rig ->
  let payload =
    `Assoc
      [ "type", `String "message"; "channel", `String Rig.channel
      ; "channel_type", `String "channel"; "user", `String "U0ADMIN1"
      ; "user_team", `String Rig.team; "app_id", `String "A0POSTER"
      ; "ts", `String "1710000000.000031"
      ; "text", `String "<@UOWNBOT> 배포 상태 알려줘\n*Sent using* <@U0ROBOT|앱>"
      ; ( "blocks"
        , Yojson.Safe.from_string
            {|[{"type":"rich_text","elements":[{"type":"rich_text_section","elements":[
                 {"type":"user","user_id":"UOWNBOT"},
                 {"type":"text","text":" 배포 상태 알려줘"}]}]},
               {"type":"context","elements":[
                 {"type":"mrkdwn","text":"*Sent using* <@U0ROBOT|앱>"}]}]|} )
      ]
  in
  (match
     Gw.decode_event ~bot_user_id:(Some Rig.own_bot) ~team_id:(Some Rig.team)
       ~event_type:"message" ~payload
   with
   | Ok event -> check string "a turn" "durable" (Rig.receipt_label (rig.with_bot event))
   | Error error -> fail error);
  rig.drain ();
  match !(rig.asked) with
  | [ { Rig.content; _ } ] ->
    check string "what the Keeper reads"
      ("@" ^ Rig.keeper ^ " 배포 상태 알려줘\n\n*Sent using* @앱")
      content
  | [] | _ :: _ :: _ -> fail "expected one turn"
;;

(* The same Slack user id in the visitor's workspace is not the owner.
   Judging by the wrapper's team would wrongly open an owner turn. *)
let a_mention_is_judged_by_the_writers_own_workspace () =
  Rig.with_rig @@ fun rig ->
  let payload =
    `Assoc
      [ "type", `String "app_mention"; "channel", `String Rig.channel; "user", `String "U0ADMIN1"
      ; "text", `String "<@UBOT> hi"; "ts", `String "1710000000.000005"
      ; "user_team", `String Rig.host_team; "team", `String Rig.team ]
  in
  match
    Gw.decode_event ~bot_user_id:(Some "UBOT") ~team_id:(Some Rig.team)
      ~event_type:"app_mention" ~payload
  with
  | Error detail -> fail detail
  | Ok ev ->
    check string "not the registered account" "sender_not_linked" (Rig.receipt_label (rig.submit ev));
    check int "no turn" 0 !(rig.turns)
;;

(* ---- the ambient path ---- *)

(* The writer's workspace each chat row of [account] keeps. *)
let kept_writer_workspaces account =
  match
    Keeper_chat_store.load_history_page_result ~base_dir:(Env_config_core.base_path ())
      ~keeper_name:Rig.keeper ()
  with
  | Error error -> fail (Keeper_chat_history_page.error_to_string error)
  | Ok page ->
    List.filter_map
      (fun (m : Keeper_chat_store.chat_message) ->
        match m.speaker with
        | Some { speaker_id = Some id; _ } when String.equal id account ->
          Some (Option.value m.sender_workspace_id ~default:"-")
        | Some _ | None -> None)
      page.Keeper_chat_store.history_messages
;;

(* The Admin's row also keeps the writer's workspace so a later read can
   resolve the Admin's link. *)
let ambient_writers_are_kept_only_when_admitted () =
  Rig.with_rig @@ fun rig ->
  let sat_in ~user_id ~ts = rig.ambient (Rig.message ~mentions_bot:false ~user_id ~ts ()) in
  check string "an unlinked writer" "sender_not_linked"
    (Rig.receipt_label (sat_in ~user_id:"U0STRANGER" ~ts:"1710000000.000006"));
  check string "a linked writer who may not talk" "sender_not_allowed"
    (Rig.receipt_label (sat_in ~user_id:"U0MEMBER1" ~ts:"1710000000.000007"));
  rig.drain ();
  check (pair int int) "no row and no stimulus" (0, 0) (rig.kept ());
  check (list string) "nobody is told" [] !(rig.ephemerals);
  nothing_kept_of rig "U0STRANGER";
  nothing_kept_of rig "U0MEMBER1";
  check string "the Admin" "durable"
    (Rig.receipt_label (sat_in ~user_id:"U0ADMIN1" ~ts:"1710000000.000008"));
  check (pair int int) "one row and one stimulus" (1, 1) (rig.kept ());
  check int "no turn" 0 !(rig.turns);
  check (list string) "the writer's workspace" [ Rig.team ] (kept_writer_workspaces "U0ADMIN1");
  named rig "U0ADMIN1"
;;

let codes_are_private_in_ambient_messages_and_guest_replies () =
  Rig.with_rig @@ fun rig ->
  let guest = Slack_guest_gateway_cases.guest in
  ignore (Rig.grant_guest rig Slack_guest_gateway_cases.guest_subject);
  let root = "1710000000.000601" in
  check string "a guest starts a thread" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:guest ~ts:root ())));
  (* Each path carries a code of its own, so each shows what it does to one. *)
  let send ~take ~still_live ~live reason ~ambient_ts ~reply_ts ~mention_ts =
    let sent path submit =
      let code = take () in
      check string path reason (submit ("코드 " ^ code ^ "\n"));
      check bool (path ^ ": the code is live") live (still_live code)
    in
    sent "app mention containing a code" (fun text ->
      Rig.receipt_label
        (rig.submit
           (Gw.App_mention
              { conversation = None; channel_id = Rig.channel; thread_ts = None; user_id = "U0ADMIN1"; user_name = None
              ; text = "<@UBOT> " ^ text; blocks = Slack_block_text.none; ts = mention_ts; bot_id = None; files = []
              ; team_id = Some Rig.team; sender_team_id = Some Rig.team })));
    sent "ambient owner message" (fun text ->
      Rig.receipt_label
        (rig.ambient (Rig.message ~thread_ts:None ~user_id:"U0ADMIN1" ~mentions_bot:false
                        ~ts:ambient_ts ~text ())));
    sent "guest thread reply" (fun text ->
      Slack_guest_gateway_cases.reply rig ~root ~user_id:guest ~ts:reply_ts ~text ())
  in
  let app =
    { Oidc_login_transaction.Slack_link.app_id = "AOWN"
    ; team_id = Owner_code.slack_id Authz_types.Slack_team_id.of_string Rig.team }
  in
  send "guest_code_sent" ~live:true
    ~take:(fun () -> Guest_code.take_code rig rig.fixture.admin_user_id)
    ~still_live:(fun code -> Guest_code.still_live code)
    ~ambient_ts:"1710000000.000602" ~reply_ts:"1710000000.000603" ~mention_ts:"1710000000.000606";
  send "link_code_sent" ~live:true
    ~take:(fun () -> Link_code.take_code rig.fixture.player_user_id)
    ~still_live:(fun code -> Link_code.still_live code)
    ~ambient_ts:"1710000000.000604" ~reply_ts:"1710000000.000605" ~mention_ts:"1710000000.000607";
  send "owner_code_sent" ~live:false
    ~take:(fun () -> Owner_code.(take_code ~keeper:Rig.keeper ~app (admin rig)))
    ~still_live:(fun code -> Owner_code.still_live ~keeper:Rig.keeper ~app code)
    ~ambient_ts:"1710000000.000608" ~reply_ts:"1710000000.000609" ~mention_ts:"1710000000.000610";
  rig.drain ();
  check int "only the initial guest turn" 1 !(rig.turns);
  check (pair int int) "no ambient rows or stimuli" (1, 0) (rig.kept ());
  check (list string) "only the original guest call reached the queue" [ "wake the keeper" ]
    (List.map (fun (asked : Rig.asked) -> asked.content) !(rig.asked));
  nothing_kept_of rig "U0ADMIN1"
;;

(* ---- the Messages tab ---- *)

(* The viewing context is the opener's: none is kept for someone the Keeper
   does not talk to. *)
let only_an_admitted_opener_leaves_a_viewing_context () =
  Rig.with_rig @@ fun rig ->
  List.iter
    (fun user_id ->
      check string (user_id ^ " is acknowledged") "observational"
        (Rig.receipt_label (rig.open_home ~user_id)))
    [ "U0STRANGER"; "U0MEMBER1" ];
  check int "no viewing context kept for them" 0 (Slack_context_cache.length rig.context_cache);
  check string "the Admin is acknowledged" "observational"
    (Rig.receipt_label (rig.open_home ~user_id:"U0ADMIN1"));
  check int "and their viewing context is kept" 1 (Slack_context_cache.length rig.context_cache)
;;

let only_the_registered_viewer_updates_context () =
  Rig.with_rig @@ fun rig ->
  ignore (Rig.grant_guest rig Slack_guest_gateway_cases.guest_subject);
  let owner = "U0ADMIN1" in
  let channel = Gw.Channel_context { channel_id = Rig.channel; team_id = Some Rig.team } in
  let changed ?(team_id = Some Rig.team) user_id context_entities =
    check string "context change acknowledged" "observational"
      (Rig.receipt_label (rig.own_app (Gw.App_context_changed { user_id; team_id; context_entities })))
  in
  List.iter (fun user -> changed user [ channel ])
    [ None; Some "U0STRANGER"; Some "U0MEMBER1"; Some Slack_guest_gateway_cases.guest ];
  changed ~team_id:None (Some owner) [ channel ];
  changed ~team_id:(Some Rig.host_team) (Some owner) [ channel ];
  check int "no context from unauthorised or unidentified viewers" 0
    (Slack_context_cache.length rig.context_cache);
  changed (Some owner) [ channel ];
  changed None [];
  changed (Some Slack_guest_gateway_cases.guest) [];
  let context () =
    let registration = Authz_record.Hash.to_hex (Rig.F.slack_owner_link rig.fixture ~keeper:Rig.keeper) in
    Slack_context_cache.lookup ~registration rig.context_cache ~keeper_name:Rig.keeper
      ~team_id:(Some Rig.team) ~user_id:owner
  in
  check bool "only the owner can replace or clear their context" true (context () = [ channel ]);
  changed (Some owner) [];
  check bool "the owner can clear it" true (context () = []);
  changed (Some owner) [ channel ];
  List.iter
    (fun app_id ->
       ignore (Rig.F.register_slack_owner rig.fixture ~app_id ~keeper:Rig.keeper
          ~owner:rig.fixture.admin_user_id ~team:Rig.team ~user:owner))
    [ "AREPLACEMENT"; "AOWN" ];
  check bool "returning to the first app does not restore its old viewing context" true
    (context () = [])
;;

(* ---- a tool approval button ---- *)

(* No prompt is registered, so an authorized presser is told the request is
   over and a refused one why: the notice shows how the presser was judged.
   Whether the Keeper is an Operator Keeper comes from the zone. *)
let approval_click ?(channel_id = Rig.channel) ?(keeper_name = Rig.keeper)
    ?(team_id = Rig.team) ~user_team_id () =
  Gw.Tool_approval_action
    { channel_id; message_ts = "1710000000.000100"; thread_ts = None; user_id = "U0ADMIN1"
    ; keeper_name; approval_id = "ap-none"; decision = A.Approve; team_id = Some team_id
    ; user_team_id }
;;

let refusal_notices =
  List.map Gate.approval_refusal_notice
    [ A.Not_an_operator_keeper; A.No_clicking_user; A.Presser_not_allowed "any"
    ]
;;

let a_presser_is_judged_by_their_link () =
  Rig.with_rig @@ fun rig ->
  let notice ?(send = rig.own_app) click =
    rig.ephemerals := [];
    check string "acknowledged" "observational" (Rig.receipt_label (send click));
    rig.drain ();
    match !(rig.ephemerals) with
    | [ text ] -> text
    | _ -> failf "expected one ephemeral, got %d" (List.length !(rig.ephemerals))
  in
  check bool "the linked Admin is authorized" false
    (List.mem (notice (approval_click ~user_team_id:(Some Rig.team) ())) refusal_notices);
  check string "a foreign workspace cannot resolve an approval" "sender_not_allowed"
    (Rig.receipt_label (rig.own_app (approval_click ~user_team_id:(Some Rig.host_team) ())));
  check string "the same id named by no workspace is not linked"
    (Gate.approval_refusal_notice (A.Presser_not_allowed (Access.decision_code Access.Not_linked)))
    (notice (approval_click ~user_team_id:None ()));
  check string "a Keeper that is no Operator Keeper is refused for the Keeper"
    (Gate.approval_refusal_notice A.Not_an_operator_keeper)
    (notice ~send:rig.submit_other
       (approval_click ~channel_id:Rig.other_channel ~keeper_name:Rig.other_keeper
          ~team_id:Rig.host_team ~user_team_id:(Some Rig.host_team) ()))
;;

(* ---- a zone that cannot be trusted ---- *)

(* Nobody is judged against a state the zone does not trust: each entry
   asks Slack to send the event again, and nothing is told or kept. *)
let an_uncertain_zone_turns_every_entry_into_a_retry () =
  Rig.with_rig @@ fun rig ->
  let invitation = Guest_code.take_code rig rig.fixture.admin_user_id in
  let link = Link_code.take_code rig.fixture.player_user_id in
  Rig.stop_the_log rig;
  let send text ts =
    Rig.receipt_label (rig.own_app (Guest_code.direct ~user_id:"U0STRANGER" ~text ~ts))
  in
  check string "invitation retried" "retryable" (send invitation "1710000000.000011");
  check string "link retried" "retryable" (send link "1710000000.000012");
  check bool "invitation not spent" true (Guest_code.still_live invitation);
  check bool "link not spent" true (Link_code.still_live link);
  check string "a turn" "retryable"
    (Rig.receipt_label (rig.submit (Rig.message ~user_id:"U0ADMIN1" ~ts:"1710000000.000009" ())));
  check string "a message sat in on" "retryable"
    (Rig.receipt_label
       (rig.ambient (Rig.message ~mentions_bot:false ~user_id:"U0ADMIN1" ~ts:"1710000000.000010" ())));
  check string "an approval click" "retryable"
    (Rig.receipt_label (rig.own_app (approval_click ~user_team_id:(Some Rig.team) ())));
  check string "a session stop" "retryable"
    (Rig.receipt_label (rig.own_app (Gw.Agent_session_stopped
       { channel_id = Rig.channel; thread_ts = "1710000000.000100"; user_id = "U0ADMIN1"
       ; event_ts = "1710000000.000101"; team_id = Some Rig.team })));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing kept" (0, 0) (rig.kept ());
  check (list string) "nobody is told" [] !(rig.ephemerals)
;;

let () =
  run
    "server_slack_sender_gate"
    [ "verdict", Slack_sender_gate_verdict_cases.cases
    ; ( "turn"
      , [ test_case "an unlinked writer" `Quick an_unlinked_writer_is_told_to_ask_for_a_guest_code_and_no_turn_runs
        ; test_case "one notice per refused mention" `Quick a_refused_mention_sends_one_notice_across_both_events
        ; test_case "retry refused notice after not sent" `Quick a_refused_mention_retries_after_not_sent
        ; test_case "keep refused notice after maybe sent" `Quick a_refused_mention_does_not_retry_after_maybe_sent
        ; test_case "one notice for a DM and for an unmentioned reply" `Quick
            a_refused_dm_and_unmentioned_thread_each_send_one_notice
        ; test_case "a linked allowed writer" `Quick a_linked_allowed_writer_reaches_a_turn
        ; test_case "named as admission keeps it" `Quick
            a_turn_is_asked_for_under_the_name_admission_keeps
        ; test_case "a linked writer not allowed" `Quick a_linked_writer_who_may_not_talk_is_told_so
        ; test_case "the writer's own workspace" `Quick
            a_mention_is_judged_by_the_writers_own_workspace
        ; test_case "a mention a bot wrote" `Quick a_mention_a_bot_wrote_starts_no_turn
        ; test_case "a post an app made for a person" `Quick
            a_post_an_app_made_for_a_person_is_read_once
        ] )
    ; "reaction", Slack_reaction_turn_cases.cases
    ; "guest", Slack_guest_gateway_cases.cases
    ; "owner code", Slack_owner_code_gateway_cases.cases
    ; "link code", Slack_link_code_gateway_cases.cases
    ; "guest code", Slack_guest_code_gateway_cases.cases
    ; "writer's workspace", Slack_sender_team_lookup_cases.cases
    ; ( "ambient"
      , [ test_case "kept only when admitted" `Quick ambient_writers_are_kept_only_when_admitted
        ; test_case "control messages in channels and guest threads" `Quick
            codes_are_private_in_ambient_messages_and_guest_replies
        ] )
    ; ( "messages tab"
      , [ test_case "a viewing context only from an admitted opener" `Quick
            only_an_admitted_opener_leaves_a_viewing_context
        ; test_case "context only for the registered viewer" `Quick
            only_the_registered_viewer_updates_context
        ] )
    ; ( "tool approval"
      , [ test_case "the presser's link" `Quick a_presser_is_judged_by_their_link ] )
    ; ( "uncertain zone"
      , [ test_case "every entry is retried" `Quick an_uncertain_zone_turns_every_entry_into_a_retry ]
      )
    ]
;;
