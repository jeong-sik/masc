(* A Keeper's Slack guests at the gateway (RFC
   connector-requests-and-human-approval §3.1), against a real zone
   ({!Slack_sender_gate_rig}): a guest's message is a turn of the Keeper's
   chat queue as the owner's is, the turn start judges the guest the gate
   admitted, no fork takes a guest's message, and a thread a guest called is
   joined only for the same invitation. *)

open Alcotest
open Masc
module Rig = Slack_sender_gate_rig
module Gw = Slack_gateway_state

let guest = "U0GUEST1"

let ok_or_fail = function
  | Ok value -> value
  | Error (_ : Authz_id.error) -> fail "not a Slack id"
;;

let guest_subject =
  Authz_slack_guest_event.Person
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string Rig.team)
    ; slack_user_id = ok_or_fail (Authz_types.Slack_user_id.of_string guest)
    }
;;

let channel_subject ~team ~channel_id =
  Authz_slack_guest_event.Channel
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string team)
    ; channel_id = ok_or_fail (Authz_types.Slack_channel_id.of_string channel_id)
    }
;;

let slack_route (asked : Rig.asked) =
  match asked.delivery.continuation_channel with
  | Keeper_continuation_channel.Slack { channel_id; thread_ts; user_id; _ } ->
    channel_id, thread_ts, user_id
  | Keeper_continuation_channel.Dashboard _ | Keeper_continuation_channel.Discord _
  | Keeper_continuation_channel.Telegram _ | Keeper_continuation_channel.Imessage _
  | Keeper_continuation_channel.Gate _ | Keeper_continuation_channel.Keeper _
  | Keeper_continuation_channel.Unrouted _ -> fail "not a Slack turn"
;;

(* Who wrote a queued turn, where, and what. Oldest first. *)
let turns (rig : Rig.t) =
  List.rev_map
    (fun (asked : Rig.asked) ->
      let channel_id, (_ : string option), user_id = slack_route asked in
      String.concat " | " [ channel_id; user_id; asked.content ])
    !(rig.asked)
;;

let writer_label = function
  | Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t) -> "allowed"
  | Slack_turn_admission_laws.Guest -> "guest"
  | Slack_turn_admission_laws.Refused -> "refused"
  | Slack_turn_admission_laws.Zone_unreadable -> "zone unreadable"
  | Slack_turn_admission_laws.Links_off -> "links off"
  | Slack_turn_admission_laws.No_environment -> "no environment"
  | Slack_turn_admission_laws.Not_slack -> "not slack"
;;

(* What the turn start judges each queued turn's writer to be, from the
   continuation the gateway wrote. Oldest first. *)
let judged_at_turn_start (rig : Rig.t) =
  List.rev_map
    (fun (asked : Rig.asked) ->
      writer_label
        (Keeper_chat_writer.of_route ~keeper_name:Rig.keeper
           (Some asked.delivery.continuation_channel)))
    !(rig.asked)
;;

let offered_to_a_fork (rig : Rig.t) =
  List.rev_map
    (fun (asked : Rig.asked) -> Option.is_some asked.delivery.fork_candidate)
    !(rig.asked)
;;

(* A guest writes to the Keeper's own app in a direct message: the message
   is a turn of the Keeper's chat queue, kept in its attention record, with
   no directory lookup, receipt reaction or persisted display name. *)
let a_guest_s_direct_message_is_a_turn () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let dm =
    Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some Gw.Direct_message)
      ~team_id:(Some Rig.team) ~mentions_bot:false ~user_id:guest ~ts:"1710000000.000201" ()
  in
  check string "acknowledged once queued" "durable" (Rig.receipt_label (rig.own_app dm));
  rig.drain ();
  check (list string) "one turn" [ "D0GUEST | U0GUEST1 | wake the keeper" ] (turns rig);
  check (list string) "a guest at the turn start" [ "guest" ] (judged_at_turn_start rig);
  check int "its attention row is kept" 1 (fst (rig.kept ()));
  check int "no receipt reaction" 0 !(rig.marked);
  check (list string) "no lookup" [] !(rig.looked_up);
  check (option string) "no name on disk" None (rig.remembered guest);
  check (list string) "no notice" [] !(rig.ephemerals)
;;

(* The app's Messages tab is a direct message at the gate and in
   the continuation. The turn start finds there the person's grant the gate
   admitted by, so the writer stays a guest, and a reply in a thread of the
   tab is a turn of the thread the first one joined. *)
let the_messages_tab_is_a_guest_s_turn () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000701" in
  let in_tab ~thread_ts ~ts =
    let submit = if Option.is_some thread_ts then rig.own_app_thread else rig.own_app in
    Rig.receipt_label
      (submit
         (Rig.message ~channel_id:"D0HOME" ~thread_ts ~conversation:(Some Gw.App_home_messages)
            ~team_id:(Some Rig.team) ~mentions_bot:(Option.is_none thread_ts) ~user_id:guest ~ts ()))
  in
  check string "a message" "durable" (in_tab ~thread_ts:None ~ts:root);
  check string "a reply in its thread" "durable"
    (in_tab ~thread_ts:(Some root) ~ts:"1710000000.000702");
  rig.drain ();
  check int "two turns" 2 (List.length !(rig.asked));
  check (list string) "both guests at the turn start" [ "guest"; "guest" ] (judged_at_turn_start rig)
;;

(* Slack sends a [message] and an [app_mention] for one mention: both name
   one operation, as the owner's do. *)
let both_events_of_a_guest_s_mention_are_one_operation () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let ts = "1710000000.000203" in
  check string "the message" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:guest ~ts ())));
  check string "its app_mention" "durable"
    (Rig.receipt_label
       (rig.submit
          (Gw.App_mention
             { channel_id = Rig.channel; thread_ts = None; user_id = guest; user_name = None
             ; text = "wake the keeper"; blocks = Slack_block_text.none; ts; bot_id = None; files = []
             ; team_id = Some Rig.team
             ; sender_team_id = Some Rig.team })));
  rig.drain ();
  check int "one operation" 1
    (List.length
       (List.sort_uniq String.compare
          (List.map (fun (asked : Rig.asked) -> asked.operation_id) !(rig.asked))))
;;

let channel_membership_never_admits () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) =
    Rig.grant_guest ~draw:"grant-channel" rig
      (channel_subject ~team:Rig.team ~channel_id:Rig.channel)
  in
  let (_ : string) =
    Rig.grant_guest ~draw:"grant-dm" rig (channel_subject ~team:Rig.team ~channel_id:"D0GUEST")
  in
  let stranger = "U0STRANGER" in
  check string "a mention in the channel" "sender_not_linked"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:stranger ~ts:"1710000000.001001" ())));
  let to_app conversation ~ts =
    Rig.receipt_label
      (rig.own_app
         (Rig.message ~channel_id:"D0GUEST" ~thread_ts:None ~conversation:(Some conversation)
            ~team_id:(Some Rig.team) ~mentions_bot:false ~user_id:stranger ~ts ()))
  in
  check string "a direct message" "sender_not_linked"
    (to_app Gw.Direct_message ~ts:"1710000000.001002");
  check string "the Messages tab" "sender_not_linked"
    (to_app Gw.App_home_messages ~ts:"1710000000.001003");
  rig.drain ();
  check int "no turns" 0 !(rig.turns)
;;

(* A busy Keeper may hand a channel message to a fork. A guest's waits for
   the Keeper's turn: a fork walk carries no writer, and would answer the
   guest as the owner. *)
let no_fork_takes_a_guest_s_message () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let in_channel ~user_id ~ts =
    Rig.receipt_label
      (rig.with_bot
         (Rig.message ~thread_ts:None ~conversation:(Some Gw.Public_channel)
            ~team_id:(Some Rig.team) ~user_id ~ts ()))
  in
  check string "the owner" "durable" (in_channel ~user_id:"U0ADMIN1" ~ts:"1710000000.001201");
  check string "a guest" "durable" (in_channel ~user_id:guest ~ts:"1710000000.001202");
  rig.drain ();
  check (list bool) "only the owner's is offered to a fork" [ true; false ] (offered_to_a_fork rig)
;;

(* A reply in [root]'s thread that mentions nobody. *)
let reply (rig : Rig.t) ?(text = "and one more thing") ~root ~user_id ~ts () =
  Rig.receipt_label
    (rig.thread (Rig.message ~thread_ts:(Some root) ~mentions_bot:false ~text ~user_id ~ts ()))
;;

(* A thread joined by an invitation remains ambient to other writers,
   including the owner until the owner explicitly calls the Keeper. *)
let a_thread_a_guest_called_is_joined () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000301" in
  check string "the call" "durable"
    (Rig.receipt_label (rig.submit (Rig.message ~thread_ts:None ~user_id:guest ~ts:root ())));
  check string "the guest's reply" "durable" (reply rig ~root ~user_id:guest ~ts:"1710000000.000302" ());
  check string "the owner's reply" "durable"
    (reply rig ~root ~user_id:"U0ADMIN1" ~ts:"1710000000.000303" ());
  check string "an unlinked bystander" "sender_not_linked"
    (reply rig ~root ~user_id:"U0STRANGER" ~ts:"1710000000.000304" ());
  check string "a reply where nobody called" "sender_not_linked"
    (reply rig ~root:"1710000000.000400" ~user_id:guest ~ts:"1710000000.000401" ());
  rig.drain ();
  check (list (option string)) "two turns in the thread"
    [ Some root; Some root ]
    (List.rev_map
       (fun (asked : Rig.asked) ->
         let (_ : string), thread_ts, (_ : string) = slack_route asked in
         thread_ts)
       !(rig.asked));
  check (list string) "the writers at the turn start" [ "guest"; "guest" ]
    (judged_at_turn_start rig);
  check (list string) "ambient bystanders receive no notice" [] !(rig.ephemerals)
;;

let a_new_grant_does_not_inherit_a_join () =
  Rig.with_rig @@ fun rig ->
  let first = Rig.grant_guest rig guest_subject in
  let root = "1710000000.000501" in
  let mention ~user_id ~ts =
    Rig.receipt_label (rig.submit (Rig.message ~thread_ts:(Some root) ~user_id ~ts ()))
  in
  check string "the original call" "durable" (mention ~user_id:guest ~ts:"1710000000.000502");
  let visitor = "U0GUEST2" in
  let subject = Authz_slack_guest_event.Person
    { team_id = ok_or_fail (Authz_types.Slack_team_id.of_string Rig.team)
    ; slack_user_id = ok_or_fail (Authz_types.Slack_user_id.of_string visitor) }
  in
  ignore (Rig.grant_guest ~draw:"grant-visitor" rig subject);
  check string "another guest joins independently" "sender_not_linked"
    (reply rig ~root ~user_id:visitor ~ts:"1710000000.000503" ());
  Authz_slack_guest.revoke rig.fixture.zone ~author:rig.fixture.admin_user_id
    (ok_or_fail (Authz_types.Slack_guest_grant_id.of_string first)) |> Result.get_ok;
  ignore (Rig.grant_guest ~draw:"grant-again" rig guest_subject);
  check string "a replay cannot transfer the original call to the new invitation"
    "sender_not_allowed" (mention ~user_id:guest ~ts:"1710000000.000502");
  check string "the same account has a different grant" "sender_not_linked"
    (reply rig ~root ~user_id:guest ~ts:"1710000000.000504" ());
  check string "the new grant calls explicitly" "durable"
    (mention ~user_id:guest ~ts:"1710000000.000505");
  check string "and can follow up" "durable"
    (reply rig ~root ~user_id:guest ~ts:"1710000000.000506" ());
  rig.drain ();
  check (list string) "only the replacement's turns are still authorized"
    [ "refused"; "guest"; "guest" ] (judged_at_turn_start rig)
;;

(* A guest calls the Keeper by a mention: a channel message that mentions
   no bot goes to the ambient lane, which takes no guest, and nothing of it
   is kept. *)
let a_guest_s_unmentioned_channel_message_is_not_kept () =
  Rig.with_rig @@ fun rig ->
  let (_ : string) = Rig.grant_guest rig guest_subject in
  check string "turned away" "sender_not_linked"
    (Rig.receipt_label
       (rig.ambient
          (Rig.message ~thread_ts:None ~mentions_bot:false ~user_id:guest ~ts:"1710000000.001301" ())));
  rig.drain ();
  check int "no turn" 0 !(rig.turns);
  check (pair int int) "nothing kept" (0, 0) (rig.kept ());
  check (list string) "nobody is told" [] !(rig.ephemerals)
;;

let cases =
  [ test_case "a direct message" `Quick a_guest_s_direct_message_is_a_turn
  ; test_case "the Messages tab" `Quick the_messages_tab_is_a_guest_s_turn
  ; test_case "one operation per mention" `Quick both_events_of_a_guest_s_mention_are_one_operation
  ; test_case "a channel cannot admit a guest" `Quick channel_membership_never_admits
  ; test_case "thread membership belongs to the current grant" `Quick a_new_grant_does_not_inherit_a_join
  ; test_case "no fork" `Quick no_fork_takes_a_guest_s_message
  ; test_case "a thread the guest called" `Quick a_thread_a_guest_called_is_joined
  ; test_case "an unmentioned channel message" `Quick a_guest_s_unmentioned_channel_message_is_not_kept
  ]
;;
