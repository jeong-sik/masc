(* A person's emoji on a message the app's bot wrote opens a turn of the
   Keeper (RFC a-keeper-uses-slack-to-the-full §3.3), against a real zone
   ({!Slack_sender_gate_rig}): what the Keeper is asked, where the answer
   goes, which reactions are one and which are two, and whose reaction is
   dropped. The state machine hands over only reactions on the bot's own
   messages; test_slack_gateway_state covers that. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Gw = Slack_gateway_state

let root_ts = "1710000000.000900"
let message_ts = "1710000000.000901"

let reaction ?(channel_id = Rig.channel) ?(conversation = Some Gw.Public_channel)
    ?(user_id = "U0ADMIN1") ?(emoji = "+1") ?(event_ts = "1710000001.000100") () =
  Gw.Reaction_added
    { channel_id; message_ts; user_id; reaction = emoji
    ; message_author_id = Some Rig.own_bot; conversation; event_ts; team_id = Some Rig.team }
;;

let reply : Slack_rest_client.thread_message =
  { message =
      { ts = message_ts; user_id = Some Rig.own_bot; team_id = None; bot_id = None; subtype = None
      ; thread_ts = Some root_ts; text = "배포할까요?\n지금은 조용해요."; blocks = Slack_block_text.none }
  ; files = []
  ; reactions = []
  }
;;

let page messages : Slack_rest_client.conversations_replies_ok =
  { messages; has_more = false; next_cursor = None }
;;

let channel_info ?name ?is_im ~channel_id () : Slack_rest_client.conversation_info_ok =
  { channel_id; channel_name = name; is_im; is_mpim = None }
;;

let react ?(channel = fun ~channel_id -> Ok (channel_info ~channel_id ()))
    ?(read = fun () -> Ok (page [ reply ])) (rig : Rig.t) event =
  let reads : Server_slack_reaction_turn.reads =
    { channel; message = (fun ~channel_id:_ ~ts:_ -> read ()) }
  in
  Rig.receipt_label (rig.react ~reads event)
;;

let not_read () = Error "the message was not to be read"

let last_channel_name (rig : Rig.t) =
  match !(rig.asked) with
  | [] -> fail "missing Slack turn"
  | { Rig.delivery; _ } :: _ ->
    match delivery.surface with
    | Surface_ref.Slack { channel_name; _ } -> channel_name
    | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
    | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ -> fail "not a Slack turn"
;;

let the_keeper_is_asked_in_the_message_s_thread () =
  Rig.with_rig @@ fun rig ->
  check string "a turn" "durable" (react rig (reaction ()));
  match !(rig.asked) with
  | [ { Rig.delivery; content; _ } ] ->
    check string "which emoji, on which message"
      "Reacted :+1: to your message (ts 1710000000.000901)."
      content;
    check (option string) "answered in the message's thread" (Some root_ts)
      (match delivery.continuation_channel with
       | Keeper_continuation_channel.Slack { thread_ts; _ } -> thread_ts
       | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
       | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
       | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
       | Keeper_continuation_channel.Unrouted _ -> fail "not a Slack answer");
    (* A turn mark goes on the message this names, and it is the Keeper's. *)
    check (option string) "no message to mark" None delivery.external_message_id;
    check (option string) "the reactor is named" (Some (Rig.display_name "U0ADMIN1"))
      (rig.remembered "U0ADMIN1")
  | [] | _ :: _ -> fail "expected one turn"
;;

(* A thread is joined by a turn received in it, whatever started the turn.
   The first question about a thread reads the attention log, and later ones
   a table the gateway adds to. [asked_before] has the first question come
   before the reaction, so that the second finds it in the table. *)
let a_reply_after_the_turn_needs_no_mention ~asked_before () =
  Rig.with_rig @@ fun rig ->
  let reply_without_a_mention ts =
    let (_ : Rig.receipt) =
      rig.thread
        (Rig.message ~thread_ts:(Some root_ts) ~mentions_bot:false ~user_id:"U0ADMIN1" ~ts ())
    in
    List.length !(rig.asked)
  in
  if asked_before then
    check int "ambient before" 0 (reply_without_a_mention "1710000002.000100");
  check string "a turn" "durable" (react rig (reaction ()));
  check int "a turn after" 2 (reply_without_a_mention "1710000003.000100")
;;

(* A turn from a direct message carries the app's workspace, so the answer
   opens in the DM. The app has to know that the reaction is in one, also
   when the event does not say. *)
let a_reaction_in_a_direct_message_finds_its_keeper () =
  Rig.with_rig @@ fun rig ->
  let never ~channel_id = failf "a direct conversation asked for a label on %s" channel_id in
  let in_dm ~event_ts conversation = reaction ~channel_id:"D0ADMIN1" ~conversation ~event_ts () in
  check string "the event says so" "durable"
    (react ~channel:never rig (in_dm ~event_ts:"1710000001.000100" (Some Gw.Direct_message)));
  check string "the app Home conversation" "durable"
    (react ~channel:never rig (in_dm ~event_ts:"1710000001.000200" (Some Gw.App_home_messages)));
  check string "Slack says so" "durable"
    (react ~channel:(fun ~channel_id -> Ok (channel_info ~channel_id ~is_im:true ()))
       rig (in_dm ~event_ts:"1710000002.000100" None));
  (* [keeper_surface_post] may answer in the DM only when the turn carries
     its workspace. *)
  check (list (option string)) "all direct turns carry their workspace"
    [ Some Rig.team; Some Rig.team; Some Rig.team ]
    (List.map
       (fun { Rig.delivery; _ } ->
          match delivery.continuation_channel with
          | Keeper_continuation_channel.Slack { direct_messages_team_id; _ } ->
            direct_messages_team_id
          | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
          | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
          | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
          | Keeper_continuation_channel.Unrouted _ -> None)
       !(rig.asked));
  check string "a channel Slack says is no DM is still the Keeper's" "durable"
    (react ~channel:(fun ~channel_id -> Ok (channel_info ~channel_id ~is_im:false ()))
       rig (in_dm ~event_ts:"1710000003.000100" None));
  match !(rig.asked) with
  | { Rig.delivery; _ } :: (_ : Rig.asked list) ->
    check (option string) "and its turn carries no DM workspace" None
      (match delivery.continuation_channel with
       | Keeper_continuation_channel.Slack { direct_messages_team_id; _ } ->
         direct_messages_team_id
       | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
       | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
       | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
       | Keeper_continuation_channel.Unrouted _ -> fail "not a Slack answer")
  | [] -> fail "expected a turn"
;;

let one_channel_read_per_reaction () =
  Rig.with_rig @@ fun rig ->
  let submit ~channel ~conversation ~channel_id ~event_ts =
    react ~channel rig (reaction ~conversation ~channel_id ~event_ts ())
  in
  let calls = ref [] in
  let read ~channel_id =
    calls := channel_id :: !calls;
    Ok (channel_info ~channel_id ~is_im:false ~name:"updates" ())
  in
  let channel_id = "C0UPDATES" in
  check string "Slack supplies both type and name" "durable"
    (submit ~channel:read ~channel_id ~conversation:None ~event_ts:"1710000001.000100");
  check (option string) "the turn carries the returned channel name" (Some "updates") (last_channel_name rig);
  check string "the next reaction names its kind" "durable"
    (submit ~channel:read ~channel_id ~conversation:(Some Gw.Private_channel)
       ~event_ts:"1710000002.000100");
  check (option string) "the next turn has the saved label" (Some "updates") (last_channel_name rig);
  check (list string) "one request across both turns" [ channel_id ] !calls;
  let denied ~channel_id:_ = Error "missing_scope" in
  let channel_id = "C0UNNAMED" in
  check string "a label alone is optional" "durable"
    (submit ~channel:denied ~channel_id ~conversation:(Some Gw.Public_channel)
       ~event_ts:"1710000003.000100");
  check (option string) "no label" None (last_channel_name rig);
  check string "an unread kind cannot be guessed" "retryable"
    (submit ~channel:denied ~channel_id ~conversation:None ~event_ts:"1710000004.000100");
  let wrong ~channel_id:_ = Ok (channel_info ~channel_id:"D0OTHER" ~is_im:true ()) in
  check string "a different channel cannot identify the DM" "retryable"
    (submit ~channel:wrong ~channel_id ~conversation:None ~event_ts:"1710000005.000100");
  check int "only the three admitted turns ran" 3 !(rig.turns);
  let pending = ref false in
  let slow ~channel_id:_ =
    pending := true;
    Eio.Fiber.await_cancel ()
  in
  check string "only the label missed the shared deadline" "durable"
    (submit ~channel:slow ~channel_id ~conversation:(Some Gw.Group_direct_message)
       ~event_ts:"1710000006.000100");
  check bool "the lookup was attempted" true !pending;
  check (option string) "the ID still suffices" None (last_channel_name rig);
  check int "one additional turn" 4 !(rig.turns)
;;

let each_reaction_is_its_own_turn_and_a_resent_one_is_not () =
  Rig.with_rig @@ fun rig ->
  let thread (delivery : Gate_keeper_backend.connector_delivery) =
    match delivery.continuation_channel with
    | Keeper_continuation_channel.Slack { thread_ts; _ } -> thread_ts
    | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
    | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
    | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
    | Keeper_continuation_channel.Unrouted _ -> fail "not a Slack answer"
  in
  let asked event =
    check string "accepted" "durable" (react rig event);
    match !(rig.asked) with
    | { Rig.operation_id; delivery; _ } :: _ -> operation_id, thread delivery
    | [] -> fail "expected a turn"
  in
  let first = asked (reaction ()) in
  (* The message moved to another thread before Slack sent the event again:
     the event sent again is the first row's turn, answered where it was. *)
  let moved = { reply with message = { reply.message with thread_ts = Some "1710000099.000100" } } in
  check string "the event sent again is accepted" "durable"
    (react ~read:(fun () -> Ok (page [ moved ])) rig (reaction ()));
  (match !(rig.asked) with
   | { Rig.operation_id; delivery; _ } :: _ ->
     check (pair string (option string)) "the same operation and thread" first
       (operation_id, thread delivery)
   | [] -> fail "expected a turn");
  let others =
    List.map
      (fun event -> fst (asked event))
      [ reaction ~emoji:"wave::skin-tone-2" (); reaction ~event_ts:"1710000009.000100" () ]
  in
  let by_someone_else =
    Server_slack_reaction_turn.operation_id
      { channel_id = Rig.channel; message_ts; user_id = "U0MEMBER1"; emoji = "+1"
      ; event_ts = "1710000001.000100" }
  in
  let ids = fst first :: by_someone_else :: others in
  check int "another person, another emoji, and the same one put on again" 4
    (List.length (List.sort_uniq String.compare ids));
  List.iter
    (fun id ->
       match Keeper_chat_operation.Operation_id.of_string id with
       | Ok (_ : Keeper_chat_operation.Operation_id.t) -> ()
       | Error detail -> fail detail)
    ids
;;

let register (rig : Rig.t) app_id =
  ignore (Rig.F.register_slack_owner rig.fixture ~keeper:Rig.keeper
      ~owner:rig.fixture.admin_user_id ~team:Rig.team ~user:"U0ADMIN1" ~app_id)
;;

(* Follow the gateway's own delivery through the durable source codec. No
   fixture attaches an owner registration after the gateway admits a turn. *)
let queued_turns_keep_the_gateway_registration () =
  Rig.with_rig @@ fun rig ->
  let module Payload = Keeper_chat_operation_payload in
  let module Access = Slack_sender_access in
  let keeper = Rig.keeper and user_id = "U0ADMIN1" in
  let channel = Channel_gate_slack_state.channel and channel_workspace_id = Rig.team in
  let get = function Ok value -> value | Error detail -> fail detail in
  let submit message =
    let previous = !(rig.turns) in
    check string "gateway accepted" "durable" (Rig.receipt_label (rig.submit message));
    rig.drain ();
    check int "one new turn" (previous + 1) !(rig.turns);
    let delivery = match !(rig.asked) with
      | { Rig.delivery; _ } :: _ -> delivery
      | [] -> fail "missing gateway delivery"
    in
    let submitted_by =
      Gate_keeper_backend.agent_name_for_channel_actor ~channel ~channel_workspace_id
        ~channel_user_id:user_id
    in
    let source = get (Payload.source_to_json ~submitted_by ~thread_id:(Ag_ui.keeper_thread_id keeper)
      ~continuation_channel:delivery.continuation_channel ~surface:delivery.surface
      ~channel ~channel_user_id:user_id ~channel_user_name:(Rig.display_name user_id)
      ~channel_workspace_id ~conversation_id:delivery.conversation_id
      ~external_message_id:delivery.external_message_id ~workspace_id:delivery.workspace_id
      ~extra_mentions:[] ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append)
    in
    let source = get (Payload.with_connector_attachments ~source delivery.attachments) in
    let stored = Yojson.Safe.to_string source in
    fun () -> (get (Payload.source_of_json (Yojson.Safe.from_string stored))).continuation_channel
  in
  let room = submit (Rig.message ~user_id ~ts:"1710010001.000001" ()) in
  let direct ts = submit (Rig.message ~user_id ~ts ~thread_ts:None ~channel_id:"D0ADMIN1"
    ~conversation:(Some Gw.Direct_message) ()) in
  let dm = direct "1710010001.000002" in
  let inspect ~current ~private_room restore =
    let route = restore () in
    let environment = Runtime_account_access.Multi_account_zone rig.fixture.zone in
    let post permit = permit environment ~keeper ~app_workspace:(Some Rig.team) route in
    let expected =
      if current then Slack_turn_admission_laws.Allowed rig.fixture.admin_user_id
      else Slack_turn_admission_laws.Refused
    in
    check bool "turn starts only for the original owner" true
      (Keeper_chat_writer.for_queued_turn ~clock:rig.clock ~keeper_name:keeper route = Ok expected);
    check bool "answer" current (post Access.may_post_reply);
    check bool "approval only in a current DM" (current && private_room) (post Access.may_post_approval)
  in
  let original ~current =
    inspect ~current ~private_room:false room;
    inspect ~current ~private_room:true dm
  in
  let rechecking ~replace ~expected =
    let keeper_name = keeper in
    let bot, bot_token = Option.get (Slack_apps.open_keeper_bot ~keeper_name) in
    Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Bot_checked { bot_token; bot });
    Eio.Switch.run @@ fun sw ->
    let restored = dm () in
    let writer = Eio.Fiber.fork_promise ~sw (fun () ->
        Keeper_chat_writer.for_queued_turn ~clock:rig.clock ~keeper_name restored) in
    Eio.Fiber.yield ();
    check bool "do not reject a queued request before hello" false
      (Eio.Promise.is_resolved writer);
    check bool "interactive access never waits for this socket" true
      (Keeper_chat_writer.of_route ~keeper_name (Some restored) = Slack_turn_admission_laws.Refused);
    replace ();
    (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
     | Ok () -> ()
     | Error _ -> fail "could not verify the original app");
    check bool "check the original admission after hello" true
      (Eio.Promise.await_exn writer = Ok expected)
  in
  original ~current:true;
  register rig "AOWN";
  original ~current:true;
  rechecking ~replace:Fun.id ~expected:(Slack_turn_admission_laws.Allowed rig.fixture.admin_user_id);
  rechecking ~replace:(fun () -> register rig "AREPLACEMENT"; register rig "AOWN")
    ~expected:Slack_turn_admission_laws.Refused;
  original ~current:false;
  inspect ~current:true ~private_room:true (direct "1710010001.000003")
;;

let a_registration_change_during_the_read_drops_the_reaction () =
  Rig.with_rig @@ fun rig ->
  let channel_id = "C0CHANGED" in
  let channel ~channel_id = Ok (channel_info ~channel_id ~is_im:false ~name:"old-room" ()) in
  let book = Keeper_slack_channel_names.open_app ~keeper_name:Rig.keeper ~team_id:Rig.team in
  Fun.protect ~finally:(fun () -> Keeper_slack_channel_names.close book) @@ fun () ->
  let read () =
    register rig "AREPLACEMENT";
    register rig "AOWN";
    Ok (page [ reply ])
  in
  check string "the admission expired while Slack was answering" "sender_not_allowed"
    (react ~channel ~read rig (reaction ~channel_id ~conversation:None ()));
  check (pair int int) "no observation or wake" (0, 0) (rig.kept ());
  check (option string) "no name on disk" None (rig.remembered "U0ADMIN1");
  check (option string) "no channel label in the app" None
    (Keeper_slack_channel_names.lookup book ~channel_id);
  check (option string) "no channel label in the workspace" None
    (Keeper_connector_names.recall_slack_channel ~base_dir:(Env_config_core.base_path ())
       ~team_id:(Some Rig.team) ~channel_id);
  check int "no turn" 0 !(rig.turns)
;;

let past_registrations_cannot_reopen_messages_or_threads () =
  Rig.with_rig @@ fun rig ->
  let user_id = "U0ADMIN1" in
  let register = register rig in
  let registration () =
    Authz_record.Hash.to_hex (Rig.F.slack_owner_link rig.fixture ~keeper:Rig.keeper)
  in
  let first = registration () in
  let submit event = Rig.receipt_label (rig.submit event) in
  let message = Rig.message ~user_id ~ts:"1710010000.000001" () in
  let reply ts = Rig.message ~thread_ts:(Some root_ts) ~mentions_bot:false ~user_id ~ts () in
  let thread ts = Rig.receipt_label (rig.thread (reply ts)) in
  let ambient = Rig.message ~user_id ~ts:"1710010000.000004" ~mentions_bot:false () in
  check string "trigger" "durable" (submit message);
  check string "reaction" "durable" (react rig (reaction ()));
  check string "current registration joined" "durable" (thread "1710010000.000002");
  check string "ambient receipt" "durable" (Rig.receipt_label (rig.ambient ambient));
  List.iter (fun { Rig.delivery; _ } ->
    let route = delivery.continuation_channel in
    (match route with
     | Keeper_continuation_channel.Slack { registration; _ } ->
       check bool "registered delivery" true (registration = Some first)
     | _ -> fail "expected a Slack route");
    let public = Keeper_continuation_channel.public_yojson route |> Yojson.Safe.to_string in
    check bool "diagnostics omit the registration" false (String_util.contains_substring public first))
    !(rig.asked);
  register "AOWN";
  check bool "reconnecting the same app keeps its registration" true (String.equal first (registration ()));
  check string "a retry within the registration still uses the original" "durable" (submit message);
  let count = !(rig.turns) and kept = rig.kept () in
  register "AREPLACEMENT";
  register "AOWN";
  check bool "the restored app has a new registration" false (String.equal first (registration ()));
  check string "trigger retry" "sender_not_allowed" (submit message);
  check string "policy change cannot reopen the trigger" "sender_not_allowed"
    (Rig.receipt_label (rig.ambient message));
  check string "ambient retry" "sender_not_allowed" (Rig.receipt_label (rig.ambient ambient));
  check string "reaction retry" "sender_not_allowed" (react rig (reaction ()));
  check (pair int int) "no new attention or wake" kept (rig.kept ());
  check string "a fresh message on the old thread is ambient" "durable" (thread "1710010000.000003");
  check int "neither stale input nor an old join starts a turn" count !(rig.turns);
  check string "a new mention works" "durable"
    (submit (Rig.message ~user_id ~ts:"1710010000.000005" ()));
  check int "one new turn" (count + 1) !(rig.turns)
;;

let only_a_person_the_keeper_answers_opens_a_turn () =
  Rig.with_rig @@ fun rig ->
  let dropped what label event =
    check string what label (react ~read:not_read rig event)
  in
  dropped "a bot" "bot_echo" (reaction ~user_id:Rig.robot ());
  dropped "a reactor of no known workspace" "sender_unjudged"
    (reaction ~user_id:Rig.of_no_workspace ());
  dropped "an unlinked person" "sender_not_linked" (reaction ~user_id:"U0STRANGER" ());
  dropped "a linked person who may not talk" "sender_not_allowed"
    (reaction ~user_id:"U0MEMBER1" ());
  check int "no turn" 0 (List.length !(rig.asked));
  check (pair int int) "nothing is kept" (0, 0) (rig.kept ());
  check (list string) "nobody is told" [] !(rig.ephemerals);
  check (option string) "no name on disk" None (rig.remembered "U0STRANGER")
;;

(* A guest can open a turn with a message. A reaction cannot open one. *)
let a_guest_s_reaction_is_not_taken () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig Slack_guest_gateway_cases.guest_subject in
  check string "turned away" "sender_not_linked"
    (react ~read:not_read rig (reaction ~user_id:Slack_guest_gateway_cases.guest ()));
  check int "no turn" 0 (List.length !(rig.asked));
  check (pair int int) "nothing is kept" (0, 0) (rig.kept ())
;;

let a_message_slack_does_not_give_opens_no_turn () =
  Rig.with_rig @@ fun rig ->
  check string "a failed read is sent again" "retryable"
    (react ~read:(fun () -> Error "ratelimited") rig (reaction ()));
  check string "so is one that takes too long for the ACK" "retryable"
    (react ~read:Eio.Fiber.await_cancel rig (reaction ()));
  check string "no such message any more" "observational"
    (react ~read:(fun () -> Ok (page [])) rig (reaction ()));
  check int "no turn" 0 (List.length !(rig.asked));
  check (pair int int) "nothing is kept" (0, 0) (rig.kept ())
;;

let the_profile_has_to_name_the_reactor () =
  let wrong = ref true in
  let profile_id requested = if !wrong then "U0MEMBER1" else requested in
  Rig.with_rig ~profile_id @@ fun rig ->
  let user_id = "U0ADMIN1" in
  let event = reaction ~user_id () in
  check string "another account on the same team cannot establish the reactor" "sender_unjudged"
    (react ~read:(fun () -> fail "an unidentified reactor read the thread") rig event);
  check (pair int int) "no attention or wake" (0, 0) (rig.kept ());
  check (option string) "no borrowed name" None (rig.remembered user_id);
  wrong := false;
  check string "a fresh reaction checks the corrected account immediately" "durable"
    (react rig (reaction ~user_id ~event_ts:"1710000002.000100" ()));
  check int "one admitted turn" 1 !(rig.turns);
  check (list string) "one mismatched and one corrected profile, no third lookup for the label"
    [user_id; user_id] !(rig.looked_up);
  check (option string) "the reactor's own name" (Some (Rig.display_name user_id))
    (rig.remembered user_id)
;;

let cases =
  [ test_case "asked in the message's thread" `Quick the_keeper_is_asked_in_the_message_s_thread
  ; test_case "joins the thread, from the log" `Quick
      (a_reply_after_the_turn_needs_no_mention ~asked_before:false)
  ; test_case "joins the thread, from the table" `Quick
      (a_reply_after_the_turn_needs_no_mention ~asked_before:true)
  ; test_case "a direct message" `Quick a_reaction_in_a_direct_message_finds_its_keeper
  ; test_case "one channel read supplies the reaction and its label" `Quick
      one_channel_read_per_reaction
  ; test_case "one turn per reaction" `Quick each_reaction_is_its_own_turn_and_a_resent_one_is_not
  ; test_case "the gateway registration reaches queued turns, answers and approvals" `Quick
      queued_turns_keep_the_gateway_registration
  ; test_case "a Slack app replacement never restores a prior admission" `Quick
      past_registrations_cannot_reopen_messages_or_threads
  ; test_case "replacement while reading the reaction target" `Quick
      a_registration_change_during_the_read_drops_the_reaction
  ; test_case "only a person the Keeper answers" `Quick only_a_person_the_keeper_answers_opens_a_turn
  ; test_case "the returned account must be the reactor" `Quick the_profile_has_to_name_the_reactor
  ; test_case "a guest" `Quick a_guest_s_reaction_is_not_taken
  ; test_case "a message Slack does not give" `Quick a_message_slack_does_not_give_opens_no_turn
  ]
;;
