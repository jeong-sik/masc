open Alcotest
open Test_discord_gateway_state_fixture

module S = Discord_gateway_state

let has_emit_event effects =
  List.exists (function S.Emit_event _ -> true | _ -> false) effects

let has_emit_ambient effects =
  List.exists (function S.Emit_ambient _ -> true | _ -> false) effects

let test_policy_mention_only_message_with_mention_passes () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M1" ~channel_id:"C1" ~author_id:"U1" ~content:"hi <@BOT>"
      ~mention_ids:[ "BOT" ] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Emit_event produced for mention_only + mentioned message"
    true (has_emit_event effects)

let test_policy_mention_only_message_without_mention_filtered () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M2" ~channel_id:"C1" ~author_id:"U1" ~content:"just chatting"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Emit_event suppressed for mention_only + non-mention"
    false (has_emit_event effects)

(* Under every trigger policy a reaction someone else put on a message is
   delivered for record-only handling. It never starts a turn. *)
let check_reaction_is_record_only ~policy ~user_id =
  let m = connected_with_policy ~policy ~bot_user_id:"BOT" in
  let payload =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"M1" ~user_id ~emoji_name:"👍" ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload ~seq:5))
  in
  check bool "no turn-starting event" false (has_emit_event effects);
  check bool "one record-only event" true (has_emit_ambient effects)

let test_policy_mention_only_reaction_is_record_only () =
  check_reaction_is_record_only ~policy:S.Mention_only ~user_id:"U1"

let test_policy_user_only_message_matching_author_passes () =
  let m =
    connected_with_policy
      ~policy:(S.User_only "101") ~bot_user_id:"BOT"
  in
  let payload =
    message_create_payload
      ~id:"M3" ~channel_id:"C1" ~author_id:"101" ~content:"hello"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Emit_event produced when author matches user_only id"
    true (has_emit_event effects)

let test_policy_user_only_message_other_author_filtered () =
  let m =
    connected_with_policy
      ~policy:(S.User_only "101") ~bot_user_id:"BOT"
  in
  let payload =
    message_create_payload
      ~id:"M4" ~channel_id:"C1" ~author_id:"STRANGER" ~content:"hello"
      ~mention_ids:[ "BOT" ] (* mention shouldn't help user_only path *)
      ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool
    "Emit_event suppressed when author doesn't match user_only \
     (mention bypass not applied)"
    false (has_emit_event effects)

let test_policy_user_only_reaction_is_record_only () =
  check_reaction_is_record_only ~policy:(S.User_only "101") ~user_id:"101"

let test_policy_all_emits_messages_and_reactions () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let msg =
    message_create_payload
      ~id:"M5" ~channel_id:"C1" ~author_id:"ANYONE" ~content:"."
      ~mention_ids:[] ()
  in
  let _, msg_effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload:msg ~seq:5))
  in
  check bool "Emit_event for any message under All" true
    (has_emit_event msg_effects);
  let react =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"M5" ~user_id:"ANYONE" ~emoji_name:"🎉"
      ()
  in
  let _, react_effects =
    S.step m ~now_mono:4.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload:react
            ~seq:6))
  in
  check bool "a reaction starts no turn even under All" false
    (has_emit_event react_effects);
  check bool "it is delivered for record-only handling" true
    (has_emit_ambient react_effects)

(* ---------------------------------------------------------------- *)
(* Ambient lane recording. A message that fails the                 *)
(* trigger policy (and is not the bot's own echo) is delivered as   *)
(* Emit_ambient: record-only, never a turn. Policy decides exactly  *)
(* one thing — whether a turn starts.                               *)
(* ---------------------------------------------------------------- *)

let step_message m ~author_id ?(content = "ambient text") ?(mention_ids = []) () =
  let payload =
    message_create_payload
      ~id:"AMB" ~channel_id:"C1" ~author_id ~content
      ~mention_ids ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:9))
  in
  effects

let test_ambient_mention_only_plain_message () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let effects = step_message m ~author_id:"U1" () in
  check bool "no turn for non-mention" false (has_emit_event effects);
  check bool "ambient delivery for non-mention" true
    (has_emit_ambient effects)

let test_typed_and_structured_mentions_agree () =
  let check_event content mention_ids expected =
    let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"123" in
    let effects = step_message m ~author_id:"456" ~content ~mention_ids () in
    check (pair bool bool) content (expected, not expected)
      (has_emit_event effects, has_emit_ambient effects)
  in
  List.iter (fun content ->
    check_event content [] false;
    check_event content ["1234"] false;
    check_event content ["123"] true)
    ["hello <@123>"; "hello <@!123>"];
  List.iter (fun content -> check_event content ["123"] false)
    ["hello <@1234>"; "hello <@&123>"; "hello"]

(* A message in a channel that is not a thread, replying to an earlier one
   with no typed mention. Says whether it started a turn and whether it was
   delivered as ambient. *)
let reply_effects ?(policy = S.Mention_only) ?(message_type = 19)
      ?(referenced_author = Some "BOT") ?(mention_ids = [ "BOT" ]) ?author_bot
      () =
  let m = connected_with_policy ~policy ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"REPLY1"
      ~channel_id:"C1"
      ~author_id:"U1"
      ~content:"reply without visible mention"
      ~message_type
      ~mention_ids
      ~message_reference_channel_id:"C1"
      ~message_reference_message_id:"BOTMSG"
      ?referenced_message_author_id:referenced_author
      ?author_bot
      ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:9))
  in
  has_emit_event effects, has_emit_ambient effects

let test_reply_ping_to_the_bot_starts_a_turn () =
  let outcome = check (pair bool bool) in
  outcome "mention_only" (true, false) (reply_effects ());
  outcome "mention_or_thread outside a thread" (true, false)
    (reply_effects ~policy:S.Mention_or_thread ())

let test_other_replies_are_ambient () =
  let outcome = check (pair bool bool) in
  outcome "the ping is off" (false, true) (reply_effects ~mention_ids:[] ());
  outcome "a reply to someone else's message" (false, true)
    (reply_effects ~referenced_author:(Some "OTHER") ());
  outcome "the replied-to message was not sent" (false, true)
    (reply_effects ~referenced_author:None ());
  outcome "not a reply" (false, true) (reply_effects ~message_type:0 ());
  outcome "a bot replying" (false, true) (reply_effects ~author_bot:true ())

let test_ambient_absent_when_policy_passes () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let effects =
    step_message m ~author_id:"U1" ~content:"<@BOT> ambient text"
      ~mention_ids:[ "BOT" ] ()
  in
  check bool "turn for mention" true (has_emit_event effects);
  check bool "no double delivery when policy passes" false
    (has_emit_ambient effects)

let test_ambient_user_only_other_author () =
  let m =
    connected_with_policy ~policy:(S.User_only "101") ~bot_user_id:"BOT"
  in
  let effects = step_message m ~author_id:"STRANGER" () in
  check bool "no turn for other author" false (has_emit_event effects);
  check bool "ambient delivery for other author" true
    (has_emit_ambient effects)

let test_ambient_never_for_self () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let effects = step_message m ~author_id:"BOT" () in
  check bool "self echo never a turn" false (has_emit_event effects);
  check bool "self echo never ambient (outbound persisted at send)"
    false (has_emit_ambient effects)

(* ---------------------------------------------------------------- *)
(* self-skip guard. Bot-authored events *)
(* are suppressed regardless of trigger policy so a misconfigured   *)
(* User_only:<bot_id> or All policy can't loop the bot into itself. *)
(* ---------------------------------------------------------------- *)

let test_self_message_suppressed_under_all_policy () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"SELF1" ~channel_id:"C1" ~author_id:"BOT" ~content:"echo"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:7))
  in
  check bool
    "bot's own message suppressed even under All policy"
    false (has_emit_event effects)

let test_self_message_suppressed_when_user_only_targets_bot_id () =
  (* Operator footgun: pasted bot's own id as the user_only target.
     Without the self-skip guard this would loop. *)
  let m =
    connected_with_policy
      ~policy:(S.User_only "102") ~bot_user_id:"102"
  in
  let payload =
    message_create_payload
      ~id:"SELF2" ~channel_id:"C1" ~author_id:"102" ~content:"loop?"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:8))
  in
  check bool
    "self-message suppressed even when User_only id collides with bot_user_id"
    false (has_emit_event effects)

let test_self_reaction_suppressed_under_all_policy () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let payload =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"SELF1" ~user_id:"BOT" ~emoji_name:"✅"
      ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload ~seq:9))
  in
  check bool
    "bot's own reaction suppressed even under All policy"
    false (has_emit_event effects);
  check bool "and it is not recorded" false (has_emit_ambient effects)

let test_non_self_message_still_emitted_under_all () =
  (* Regression guard: self-skip must not break the non-self path. *)
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"OTHER1" ~channel_id:"C1" ~author_id:"VINCENT" ~content:"hi"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:10))
  in
  check bool
    "non-self message still emits under All policy"
    true (has_emit_event effects)

(* ---------------------------------------------------------------- *)
(* #28609 — before READY the bot's identity is unknown, so the      *)
(* self-echo guard cannot judge. Messages and reactions wait for    *)
(* READY and are routed then, in arrival order, with the identity.  *)
(* ---------------------------------------------------------------- *)

let identifying_with_policy ~policy =
  let config : S.config =
    { token = "test-token"
    ; intents = [ S.Guilds; S.Guild_messages ]
    ; bot_user_id = None
    ; trigger_policy = policy
    }
  in
  let m = S.create ~config in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  m

let step_ready m ~bot_user_id =
  S.step m ~now_mono:4.0
    (S.Frame_received
       (ready_frame
          ~session_id:"sess-1"
          ~resume_url:"wss://resume.discord.gg/"
          ~user_id:bot_user_id))

let emitted_message_ids effects =
  List.filter_map
    (function
      | S.Emit_event (S.Message_create { message_id; _ }) -> Some message_id
      | _ -> None)
    effects

let test_pre_ready_self_echo_never_recorded () =
  let m = identifying_with_policy ~policy:S.All in
  let payload =
    message_create_payload
      ~id:"ECHO1" ~channel_id:"C1" ~author_id:"BOT" ~content:"my own reply"
      ~mention_ids:[] ()
  in
  let m, before =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:2))
  in
  check bool "no turn before READY" false (has_emit_event before);
  check bool "no ambient record before READY" false (has_emit_ambient before);
  let _, after = step_ready m ~bot_user_id:"BOT" in
  check bool "READY still emitted" true
    (has_emit_ready ~session_id:"sess-1" after);
  check (list string) "the echo is not a turn once the bot is known" []
    (emitted_message_ids after);
  check bool "the echo is not recorded as someone else's conversation" false
    (has_emit_ambient after)

let test_pre_ready_user_message_routed_after_ready () =
  let m = identifying_with_policy ~policy:S.Mention_only in
  let step_msg m ~id ~content ~mention_ids ~seq =
    let payload =
      message_create_payload
        ~id ~channel_id:"C1" ~author_id:"U1" ~content ~mention_ids ()
    in
    let m, effects =
      S.step m ~now_mono:2.0
        (S.Frame_received
           (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq))
    in
    check bool (id ^ " waits for READY") false
      (has_emit_event effects || has_emit_ambient effects);
    m
  in
  let m =
    step_msg m ~id:"ASK1" ~content:"<@BOT> first" ~mention_ids:[ "BOT" ] ~seq:2
  in
  let m =
    step_msg m ~id:"ASK2" ~content:"<@BOT> second" ~mention_ids:[ "BOT" ]
      ~seq:3
  in
  let m = step_msg m ~id:"CHAT1" ~content:"chatter" ~mention_ids:[] ~seq:4 in
  let m, after = step_ready m ~bot_user_id:"BOT" in
  (match after with
   | S.Emit_event (S.Ready _) :: _ -> ()
   | _ -> fail "READY must be surfaced before the deferred messages");
  check (list string)
    "mentions judged with the known identity, in arrival order"
    [ "ASK1"; "ASK2" ] (emitted_message_ids after);
  check bool "the non-mention is still recorded as ambient" true
    (has_emit_ambient after);
  let _, later = step_ready m ~bot_user_id:"BOT" in
  check (list string) "deferred messages are routed once, not again" []
    (emitted_message_ids later)

let test_pre_ready_self_reaction_suppressed () =
  let m = identifying_with_policy ~policy:S.All in
  let payload =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"M1" ~user_id:"BOT" ~emoji_name:"\u{2705}" ()
  in
  let m, before =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload ~seq:2))
  in
  check bool "no reaction event before READY" false (has_emit_event before);
  let _, after = step_ready m ~bot_user_id:"BOT" in
  check bool "the bot's own reaction stays suppressed after READY" false
    (List.exists
       (function
         | S.Emit_event (S.Reaction_add _) | S.Emit_ambient (S.Reaction_add _) -> true
         | _ -> false)
       after)

(* ---------------------------------------------------------------- *)
(* F940 — bot/webhook suppression. Another bot or a webhook must not *)
(* start a turn under the ambient policies (loop prevention), even   *)
(* when it @mentions the bot or posts in a tracked thread. It is     *)
(* still delivered as ambient (record-only). [User_only id] is an    *)
(* explicit per-snowflake opt-in and is honored.                     *)
(* ---------------------------------------------------------------- *)

let track_thread m ~thread_id ~parent_id ~seq =
  let frame : S.frame =
    { op = S.Op_dispatch
    ; s = Some seq
    ; t = Some "THREAD_CREATE"
    ; d =
        `Assoc
          [ ("id", `String thread_id)
          ; ("parent_id", `String parent_id)
          ; ("type", `Int 11)
          ]
    }
  in
  let m', _ = S.step m ~now_mono:2.5 (S.Frame_received frame) in
  m'

let test_decode_sets_author_is_bot_from_bot_flag () =
  let payload =
    message_create_payload
      ~id:"B1" ~channel_id:"C1" ~author_id:"OTHERBOT" ~content:"hi"
      ~mention_ids:[] ~author_bot:true ()
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { author_is_bot = true; _ }) -> ()
  | Ok _ -> fail "author.bot=true should set author_is_bot=true"
  | Error msg -> fail msg

let test_decode_sets_author_is_bot_from_webhook_id () =
  let payload =
    message_create_payload
      ~id:"W1" ~channel_id:"C1" ~author_id:"HOOK" ~content:"hi"
      ~mention_ids:[] ~webhook_id:"123456" ()
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { author_is_bot = true; _ }) -> ()
  | Ok _ -> fail "webhook_id present should set author_is_bot=true"
  | Error msg -> fail msg

let test_decode_human_author_is_not_bot () =
  let payload =
    message_create_payload
      ~id:"H1" ~channel_id:"C1" ~author_id:"VINCENT" ~content:"hi"
      ~mention_ids:[] ()
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { author_is_bot = false; _ }) -> ()
  | Ok _ -> fail "plain author should have author_is_bot=false"
  | Error msg -> fail msg

let test_forwarded_message_has_no_user_account_evidence () =
  let check_authorship name expected message_type fields =
    let payload =
      `Assoc
        ([ "id", `String "100"; "channel_id", `String "200"; "type", `Int message_type
         ; "author", `Assoc [ "id", `String "900000000000000001" ]
         ] @ fields)
    in
    match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok (S.Message_create { author_is_user_message; _ }) ->
      check bool name expected author_is_user_message
    | Ok _ -> fail "expected a message event"
    | Error msg -> fail msg
  in
  let reference kind =
    "message_reference", `Assoc [ "type", `Int kind; "message_id", `String "123" ]
  in
  let snapshot = "message_snapshots", `List [ `Assoc [ "message", `Assoc [] ] ] in
  check_authorship "reply proves the author of the reply" true 19 [ reference 0 ];
  check_authorship "forward reference with a snapshot" false 0 [ reference 1; snapshot ];
  check_authorship "forward reference without a snapshot" false 0 [ reference 1 ];
  check_authorship "snapshot without a reference" false 0 [ snapshot ]

let test_bot_mention_suppressed_under_mention_only () =
  (* The reply-loop scenario: another bot @mentions our bot. Without
     suppression explicit_mentions_bot=true would start a turn. *)
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"BL1" ~channel_id:"C1" ~author_id:"OTHERBOT"
      ~content:"<@BOT> are you there" ~mention_ids:[ "BOT" ]
      ~author_bot:true ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
  in
  check bool "bot mention does not start a turn" false (has_emit_event effects);
  check bool "bot mention still recorded as ambient" true
    (has_emit_ambient effects)

let test_webhook_mention_suppressed_under_mention_only () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"WH1" ~channel_id:"C1" ~author_id:"HOOK"
      ~content:"<@BOT> alert" ~mention_ids:[ "BOT" ]
      ~webhook_id:"999" ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:12))
  in
  check bool "webhook mention does not start a turn" false
    (has_emit_event effects);
  check bool "webhook mention still recorded as ambient" true
    (has_emit_ambient effects)

let test_human_mention_still_passes_under_mention_only () =
  (* Regression guard: bot suppression must not block real users. *)
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"HM1" ~channel_id:"C1" ~author_id:"VINCENT"
      ~content:"<@BOT> hello" ~mention_ids:[ "BOT" ] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:13))
  in
  check bool "human mention starts a turn" true (has_emit_event effects)

let test_bot_in_thread_suppressed_under_mention_or_thread () =
  (* The audit's specific case: a bot posts in a tracked thread under
     Mention_or_thread. is_thread=true, but author_is_bot must veto. *)
  let m =
    connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT"
  in
  let m = track_thread m ~thread_id:"T1" ~parent_id:"C1" ~seq:4 in
  let payload =
    message_create_payload
      ~id:"BT1" ~channel_id:"T1" ~author_id:"OTHERBOT"
      ~content:"thread chatter" ~mention_ids:[] ~author_bot:true ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:14))
  in
  check bool "bot in thread does not start a turn" false
    (has_emit_event effects);
  check bool "bot in thread still recorded as ambient" true
    (has_emit_ambient effects)

let test_human_in_thread_still_passes_under_mention_or_thread () =
  let m =
    connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT"
  in
  let m = track_thread m ~thread_id:"T1" ~parent_id:"C1" ~seq:4 in
  let payload =
    message_create_payload
      ~id:"HT1" ~channel_id:"T1" ~author_id:"VINCENT"
      ~content:"thread question" ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:15))
  in
  check bool "human in thread starts a turn" true (has_emit_event effects)

let test_bot_passes_when_user_only_targets_it () =
  (* Explicit per-snowflake opt-in: operator points User_only at a
     webhook/bot id on purpose. That intent is honored. *)
  let m =
    connected_with_policy ~policy:(S.User_only "103") ~bot_user_id:"BOT"
  in
  let payload =
    message_create_payload
      ~id:"UO1" ~channel_id:"C1" ~author_id:"103"
      ~content:"alert" ~mention_ids:[] ~author_bot:true ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:16))
  in
  check bool "explicit User_only opt-in honored for a bot author" true
    (has_emit_event effects)

(* ---------------------------------------------------------------- *)
(* Thread tracking + Mention_or_thread policy                      *)
(* ---------------------------------------------------------------- *)

let thread_create_frame ~thread_id ~parent_id ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some "THREAD_CREATE"
  ; d =
      `Assoc
        [ ("id", `String thread_id)
        ; ("parent_id", `String parent_id)
        ; ("type", `Int 11)
        ]
  }

let has_emit_thread_tracked ~thread_id ~parent_channel_id effects =
  List.exists
    (function
      | S.Emit_event
          (S.Thread_tracked
            { thread_id = tid; parent_channel_id = pid }) ->
        String.equal tid thread_id && String.equal pid parent_channel_id
      | _ -> false)
    effects

(* Step-level: THREAD_CREATE populates thread_parents and emits event *)
let test_step_thread_create_updates_registry () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let m', effects =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  check bool "Emit_event Thread_tracked emitted" true
    (has_emit_thread_tracked ~thread_id:"THR1" ~parent_channel_id:"CH1" effects);
  (* Verify thread_parents was updated: a message in THR1 should now
     pass Mention_or_thread policy without mention. *)
  let payload =
    message_create_payload
      ~id:"M_T1" ~channel_id:"THR1" ~author_id:"U1" ~content:"thread msg"
      ~mention_ids:[] ()
  in
  let _, effects2 =
    S.step m' ~now_mono:6.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
  in
  check bool "Mention_or_thread: message in known thread passes" true
    (has_emit_event effects2)

let test_step_guild_create_bulk_tracks_threads () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let m', effects =
    S.step m ~now_mono:5.0
      (S.Frame_received
         (guild_create_frame_with_threads
            ~threads:[ ("T1", "C1"); ("T2", "C2"); ("T3", "C1") ]
            ~seq:10))
  in
  check bool "Emit_event Threads_bulk_tracked emitted" true
    (has_emit_threads_bulk_tracked effects);
  (* Messages in all three threads should now pass policy *)
  let test_thread m channel_id =
    let payload =
      message_create_payload
        ~id:"M" ~channel_id ~author_id:"U1" ~content:"hi"
        ~mention_ids:[] ()
    in
    let _, eff =
      S.step m ~now_mono:6.0
        (S.Frame_received
           (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
    in
    has_emit_event eff
  in
  check bool "T1 (parent C1) passes" true (test_thread m' "T1");
  check bool "T2 (parent C2) passes" true (test_thread m' "T2");
  check bool "T3 (parent C1) passes" true (test_thread m' "T3")

(* Mention_or_thread: regular channel still requires mention *)
let test_policy_mention_or_thread_regular_channel_requires_mention () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M1" ~channel_id:"REGULAR" ~author_id:"U1" ~content:"no mention"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Mention_or_thread: regular channel without mention => suppressed"
    false (has_emit_event effects);
  check bool "Mention_or_thread: regular channel without mention => ambient"
    true (has_emit_ambient effects)

let test_policy_mention_or_thread_regular_channel_with_mention_passes () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M2" ~channel_id:"REGULAR" ~author_id:"U1" ~content:"<@BOT> hi"
      ~mention_ids:[ "BOT" ] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Mention_or_thread: regular channel with mention => passes"
    true (has_emit_event effects)

let test_policy_mention_or_thread_unknown_thread_still_requires_mention () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* No THREAD_CREATE dispatched — "UNKNOWN_THR" is not in thread_parents *)
  let payload =
    message_create_payload
      ~id:"M3" ~channel_id:"UNKNOWN_THR" ~author_id:"U1" ~content:"hi"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Mention_or_thread: unknown thread => suppressed (no mention)"
    false (has_emit_event effects)

let test_policy_mention_or_thread_reaction_is_record_only () =
  check_reaction_is_record_only ~policy:S.Mention_or_thread ~user_id:"U1"

(* Regression: Mention_only ignores is_thread entirely *)
let test_policy_mention_only_ignores_thread () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  (* Register thread *)
  let m', _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Thread_parents has THR1, but Mention_only ignores is_thread *)
  let payload =
    message_create_payload
      ~id:"M4" ~channel_id:"THR1" ~author_id:"U1" ~content:"thread msg"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m' ~now_mono:6.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
  in
  check bool "Mention_only: thread message without mention => suppressed"
    false (has_emit_event effects)

(* Thread tracking survives reconnect *)
let test_thread_registry_survives_reconnect () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* Register thread *)
  let m, _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Reconnect cycle *)
  let m, _ =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "blip" })
  in
  let m, _ = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  let m, _ =
    S.step m ~now_mono:13.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let resumed : S.frame =
    { op = S.Op_dispatch; s = Some 99; t = Some "RESUMED"; d = `Assoc [] }
  in
  let m, _ = S.step m ~now_mono:14.0 (S.Frame_received resumed) in
  (* Thread should still be tracked after reconnect *)
  let payload =
    message_create_payload
      ~id:"M5" ~channel_id:"THR1" ~author_id:"U1" ~content:"after reconnect"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:15.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:100))
  in
  check bool "thread_parents survives reconnect cycle" true
    (has_emit_event effects)

(* ── Thread removal lifecycle ─────────────────────────────────────── *)

let thread_delete_frame ~thread_id ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some "THREAD_DELETE"
  ; d =
      `Assoc
        [ ("id", `String thread_id)
        ; ("guild_id", `String "G1")
        ; ("parent_id", `String "CH1")
        ; ("type", `Int 11)
        ]
  }

let thread_update_archived_frame ~thread_id ~parent_id ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some "THREAD_UPDATE"
  ; d =
      `Assoc
        [ ("id", `String thread_id)
        ; ("parent_id", `String parent_id)
        ; ("type", `Int 11)
        ; ("thread_metadata", `Assoc [ ("archived", `Bool true) ])
        ]
  }

let has_emit_thread_removed ~thread_id effects =
  List.exists
    (function
      | S.Emit_event (S.Thread_removed { thread_id = tid }) ->
          String.equal tid thread_id
      | _ -> false)
    effects

(* Step: THREAD_DELETE removes from thread_parents *)
let test_step_thread_delete_removes_from_registry () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* Register thread *)
  let m, _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Verify thread is tracked *)
  let payload1 =
    message_create_payload
      ~id:"M1" ~channel_id:"THR1" ~author_id:"U1" ~content:"in thread"
      ~mention_ids:[] ()
  in
  let _, effects1 =
    S.step m ~now_mono:6.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload:payload1 ~seq:11))
  in
  check bool "before delete: thread message passes policy" true
    (has_emit_event effects1);
  (* Delete thread *)
  let m, effects2 =
    S.step m ~now_mono:7.0
      (S.Frame_received (thread_delete_frame ~thread_id:"THR1" ~seq:12))
  in
  check bool "Thread_removed emitted" true
    (has_emit_thread_removed ~thread_id:"THR1" effects2);
  (* Verify thread is no longer tracked *)
  let payload3 =
    message_create_payload
      ~id:"M3" ~channel_id:"THR1" ~author_id:"U1" ~content:"after delete"
      ~mention_ids:[] ()
  in
  let _, effects3 =
    S.step m ~now_mono:8.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload:payload3 ~seq:13))
  in
  check bool "after delete: thread message suppressed (no longer tracked)" true
    (not (has_emit_event effects3))

(* Step: THREAD_UPDATE archived=true removes from thread_parents *)
let test_step_thread_update_archived_removes_from_registry () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* Register thread *)
  let m, _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Archive the thread *)
  let m, effects =
    S.step m ~now_mono:6.0
      (S.Frame_received
         (thread_update_archived_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:11))
  in
  check bool "Thread_removed emitted on archive" true
    (has_emit_thread_removed ~thread_id:"THR1" effects);
  (* Verify thread is no longer tracked *)
  let payload =
    message_create_payload
      ~id:"M2" ~channel_id:"THR1" ~author_id:"U1" ~content:"in archived"
      ~mention_ids:[] ()
  in
  let _, effects2 =
    S.step m ~now_mono:7.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:12))
  in
  check bool "after archive: thread message suppressed" true
    (not (has_emit_event effects2))

(* Step: deleting a non-existent thread is a no-op *)
let test_step_thread_delete_unknown_is_noop () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let _, effects =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_delete_frame ~thread_id:"NEVER_EXISTED" ~seq:10))
  in
  check bool "Thread_removed emitted for unknown thread" true
    (has_emit_thread_removed ~thread_id:"NEVER_EXISTED" effects)

let suites =
  [ ( "trigger_policy filter"
    , [ test_case "mention_only + mentioned message => Emit_event" `Quick
            test_policy_mention_only_message_with_mention_passes
      ; test_case "mention_only + plain message => suppressed" `Quick
            test_policy_mention_only_message_without_mention_filtered
      ; test_case "mention_only + reaction => record-only" `Quick
            test_policy_mention_only_reaction_is_record_only
      ; test_case "user_only id + matching author => Emit_event" `Quick
            test_policy_user_only_message_matching_author_passes
      ; test_case
            "user_only id + other author + mention => suppressed (no \
             bypass)"
            `Quick test_policy_user_only_message_other_author_filtered
      ; test_case
            "user_only id + matching reactor => record-only"
            `Quick test_policy_user_only_reaction_is_record_only
      ; test_case "all => a message starts a turn, a reaction is record-only"
            `Quick test_policy_all_emits_messages_and_reactions
      ] )
  ; ( "ambient lane (RFC-0226)"
    , [ test_case "mention_only + plain message => Emit_ambient" `Quick
            test_ambient_mention_only_plain_message
      ; test_case "a user token and a structured mention must agree" `Quick
            test_typed_and_structured_mentions_agree
      ; test_case "a reply that pings the bot => Emit_event" `Quick
            test_reply_ping_to_the_bot_starts_a_turn
      ; test_case "other replies => Emit_ambient" `Quick
            test_other_replies_are_ambient
      ; test_case "policy pass => Emit_event only, no ambient" `Quick
            test_ambient_absent_when_policy_passes
      ; test_case "user_only + other author => Emit_ambient" `Quick
            test_ambient_user_only_other_author
      ; test_case "self echo => neither event nor ambient" `Quick
            test_ambient_never_for_self
      ] )
  ; ( "self-skip guard"
    , [ test_case "self message suppressed under All" `Quick
            test_self_message_suppressed_under_all_policy
      ; test_case "self message suppressed when User_only id == bot id"
            `Quick
            test_self_message_suppressed_when_user_only_targets_bot_id
      ; test_case "self reaction suppressed under All" `Quick
            test_self_reaction_suppressed_under_all_policy
      ; test_case "non-self message still emits under All (regression)"
            `Quick test_non_self_message_still_emitted_under_all
      ] )
  ; ( "before READY (#28609)"
    , [ test_case "self echo before READY is never recorded" `Quick
            test_pre_ready_self_echo_never_recorded
      ; test_case "user messages before READY are routed after it" `Quick
            test_pre_ready_user_message_routed_after_ready
      ; test_case "self reaction before READY stays suppressed" `Quick
            test_pre_ready_self_reaction_suppressed
      ] )
  ; ( "bot and webhook suppression"
    , [ test_case "decode: author.bot=true => author_is_bot" `Quick
            test_decode_sets_author_is_bot_from_bot_flag
      ; test_case "decode: webhook_id present => author_is_bot" `Quick
            test_decode_sets_author_is_bot_from_webhook_id
      ; test_case "decode: plain author => not bot" `Quick
            test_decode_human_author_is_not_bot
      ; test_case "forwarded content carries no user account evidence" `Quick
            test_forwarded_message_has_no_user_account_evidence
      ; test_case "bot mention suppressed under Mention_only" `Quick
            test_bot_mention_suppressed_under_mention_only
      ; test_case "webhook mention suppressed under Mention_only" `Quick
            test_webhook_mention_suppressed_under_mention_only
      ; test_case "human mention still passes (regression)" `Quick
            test_human_mention_still_passes_under_mention_only
      ; test_case "bot in thread suppressed under Mention_or_thread" `Quick
            test_bot_in_thread_suppressed_under_mention_or_thread
      ; test_case "human in thread still passes (regression)" `Quick
            test_human_in_thread_still_passes_under_mention_or_thread
      ; test_case "User_only opt-in honored for bot author" `Quick
            test_bot_passes_when_user_only_targets_it
      ] )
  ; ( "thread tracking"
    , [ test_case
            "THREAD_CREATE dispatch updates thread_parents + emits event"
            `Quick test_step_thread_create_updates_registry
      ; test_case
            "GUILD_CREATE bulk tracks all threads"
            `Quick test_step_guild_create_bulk_tracks_threads
      ; test_case
            "Mention_or_thread: regular channel without mention => suppressed"
            `Quick test_policy_mention_or_thread_regular_channel_requires_mention
      ; test_case
            "Mention_or_thread: regular channel with mention => passes"
            `Quick test_policy_mention_or_thread_regular_channel_with_mention_passes
      ; test_case
            "Mention_or_thread: unknown thread => suppressed"
            `Quick test_policy_mention_or_thread_unknown_thread_still_requires_mention
      ; test_case
            "Mention_or_thread: reaction is record-only"
            `Quick test_policy_mention_or_thread_reaction_is_record_only
      ; test_case
            "Mention_only: ignores is_thread (no auto-respond in threads)"
            `Quick test_policy_mention_only_ignores_thread
      ; test_case
            "thread_parents survives reconnect cycle"
            `Quick test_thread_registry_survives_reconnect
      ; test_case
            "THREAD_DELETE removes from thread_parents"
            `Quick test_step_thread_delete_removes_from_registry
      ; test_case
            "THREAD_UPDATE archived=true removes from thread_parents"
            `Quick test_step_thread_update_archived_removes_from_registry
      ; test_case
            "THREAD_DELETE for unknown thread is a no-op"
            `Quick test_step_thread_delete_unknown_is_noop
      ] )
  ]
