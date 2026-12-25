(* RFC a-keeper-uses-slack-to-the-full §3.2 (E1): a Slack message's
   reactions follow its chat operation's state. *)

open Alcotest
module Reactions = Server_slack_turn_reactions
module Op = Keeper_chat_operation

let mark =
  testable
    (fun fmt mark ->
       Format.pp_print_string fmt
         (match mark with
          | Reactions.Received -> "Received"
          | Reactions.Working -> "Working"
          | Reactions.Answered -> "Answered"
          | Reactions.Failed -> "Failed"
          | Reactions.Stopped -> "Stopped"))
    ( = )

let failed kind =
  Op.Failed { completed_at = 0.; failure = { kind; detail = "test"; issue = None; outcome_ref = None } }

let test_each_state_has_its_mark () =
  check mark "queued" Reactions.Received (Reactions.mark_of_state Op.Queued);
  check mark "running" Reactions.Working
    (Reactions.mark_of_state (Op.Running { started_at = 0. }));
  check mark "succeeded" Reactions.Answered
    (Reactions.mark_of_state (Op.Succeeded { completed_at = 0.; outcome_ref = "turn" }));
  check mark "taken off the queue" Reactions.Stopped
    (Reactions.mark_of_state (Op.Cancelled { completed_at = 0. }));
  check mark "the stop button" Reactions.Stopped
    (Reactions.mark_of_state (failed Op.Turn_cancelled));
  List.iter
    (fun kind ->
       check mark (Op.failure_kind_to_string kind) Reactions.Failed
         (Reactions.mark_of_state (failed kind)))
    (List.filter (fun kind -> kind <> Op.Turn_cancelled) Op.all_failure_kinds)

let test_every_mark_is_a_slack_emoji_name () =
  List.iter
    (fun m ->
       match Reactions.reaction m with
       | Ok _ -> ()
       | Error detail -> fail detail)
    Reactions.[ Received; Working; Answered; Failed; Stopped ]

let test_an_end_takes_off_received_and_working () =
  check (list mark) "running takes off received" [ Reactions.Received ]
    (Reactions.superseded Reactions.Working);
  check (list mark) "back in the queue takes off working" [ Reactions.Working ]
    (Reactions.superseded Reactions.Received);
  List.iter
    (fun m ->
       check (list mark) "an end takes off both" [ Reactions.Received; Reactions.Working ]
         (Reactions.superseded m))
    Reactions.[ Answered; Failed; Stopped ]

let row id state : Op.t =
  { operation_id =
      (match Op.Operation_id.of_string id with
       | Ok id -> id
       | Error detail -> fail detail)
  ; batch_membership = None
  ; admission_digest = Agent_core_sha256.digest_string "admission"
  ; execution_digest = Agent_core_sha256.digest_string "execution"
  ; sequence = 0L
  ; source = `Null
  ; input = None
  ; state
  ; created_at = 0.
  }

let marks batch = List.map snd (Reactions.marks_of_batch batch)

(* A claim moves only the head to Running; the members' messages are in the
   same turn, so they show it running too. *)
let test_a_running_batch_shows_every_member_working () =
  check (list mark) "head running, members queued" Reactions.[ Working; Working; Working ]
    (marks [ row "head" (Op.Running { started_at = 0. }); row "m1" Op.Queued; row "m2" Op.Queued ]);
  check (list mark) "nothing running yet" Reactions.[ Received; Received ]
    (marks [ row "head" Op.Queued; row "m1" Op.Queued ]);
  check (list mark) "the store copied the head's end onto the members"
    Reactions.[ Answered; Answered ]
    (marks
       [ row "head" (Op.Succeeded { completed_at = 0.; outcome_ref = "turn" })
       ; row "m1" (Op.Succeeded { completed_at = 0.; outcome_ref = "turn" })
       ])

let slack_source ~direct ~external_message_id =
  let thread_ts = "1712345678.000001" in
  let channel_id = if direct then "D777" else "C777" in
  let make =
    if direct then Keeper_continuation_channel.slack_direct_message ~direct_messages_team_id:"T123"
    else Keeper_continuation_channel.slack
  in
  Result.bind
    (make ~sender_team_id:(Some "T123") ~team_id:(Some "T123")
       ~channel_id ~thread_ts:(Some thread_ts) ~user_id:"U1")
    (fun continuation_channel ->
       Masc.Keeper_chat_operation_payload.source_to_json ~submitted_by:"slack-user"
         ~thread_id:"keeper:haneul" ~continuation_channel
         ~surface:
           (Masc.Surface_ref.Slack
              { team_id = Some "T123"
              ; channel_id
              ; channel_name = None
              ; thread_ts = Some thread_ts
              })
         ~channel:"slack" ~channel_user_id:"U1" ~channel_user_name:"민수"
         ~channel_workspace_id:"T123" ~conversation_id:None ~external_message_id
         ~workspace_id:(Some "T123") ~extra_mentions:[] ~sender_keeper:None
         ~user_row_origin:Masc.Keeper_chat_store.Needs_append)

let test_notice_recipient () =
  let notice direct =
    match slack_source ~direct ~external_message_id:(Some "1712345678.000100") with
    | Error detail -> fail detail
    | Ok source ->
      match Reactions.conversation_of_source source with
      | None -> fail "missing conversation"
      | Some conversation ->
        check (option string) "keep the original thread" (Some "1712345678.000001")
          conversation.thread_ts;
        conversation.audience
  in
  check bool "direct notices stay in the DM" true (notice true = Reactions.Direct_message);
  check bool "a shared thread addresses only the requester" true
    (notice false = Reactions.Ephemeral "U1")

let test_root_notice () =
  let root = "1712345678.000001" in
  let notice ~direct =
    match slack_source ~direct ~external_message_id:(Some root) with
    | Error detail -> fail detail
    | Ok source ->
      match Reactions.conversation_of_source source, Reactions.target_of_source source with
      | Some conversation, Some target ->
        check bool "delivery still checks the original route" true
          (Keeper_continuation_channel.same_route conversation.route target.route);
        check string "marks still identify the message" root target.message_ts;
        conversation
      | _ -> fail "missing Slack root"
  in
  let shared = notice ~direct:false in
  check bool "the channel notice is private" true (shared.audience = Reactions.Ephemeral "U1");
  check (option string) "an initial post does not require a thread" None shared.thread_ts;
  let dm = notice ~direct:true in
  check bool "a one-to-one DM can open a thread" true (dm.audience = Reactions.Direct_message);
  check (option string) "reply to the original DM" (Some root) dm.thread_ts

let test_a_slack_source_names_its_message () =
  (match slack_source ~direct:true ~external_message_id:(Some "1712345678.000100") with
   | Error detail -> fail detail
   | Ok source ->
     (match Reactions.target_of_source source with
      | Some { Reactions.channel_id; message_ts; route } ->
        check bool "speaker retained until dispatch" true
          (match route with
           | Keeper_continuation_channel.Slack { user_id; _ } -> String.equal user_id "U1"
           | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
             false);
        check string "channel" "D777" channel_id;
        check string "the message's ts" "1712345678.000100" message_ts
      | None -> fail "a Slack source with its ts has a target"));
  (match slack_source ~direct:true ~external_message_id:None with
   | Error detail -> fail detail
   | Ok source ->
     check bool "no ts, no message to mark" true
       (Option.is_none (Reactions.target_of_source source)));
  check bool "a source that does not decode is not Slack" true
    (Option.is_none (Reactions.target_of_source (`Assoc [ "channel", `String "slack" ])))

let () =
  run "Server_slack_turn_reactions"
    [ ( "marks"
      , [ test_case "each state has its mark" `Quick test_each_state_has_its_mark
        ; test_case "every mark is a Slack emoji name" `Quick
            test_every_mark_is_a_slack_emoji_name
        ; test_case "an end takes off received and working" `Quick
            test_an_end_takes_off_received_and_working
        ; test_case "a running batch shows every member working" `Quick
            test_a_running_batch_shows_every_member_working
        ] )
    ; ( "target"
      , [ test_case "a Slack source names its message" `Quick
            test_a_slack_source_names_its_message
        ; test_case "a notice goes only to the original writer" `Quick test_notice_recipient
        ; test_case "a root notice does not require an active thread" `Quick test_root_notice
        ] )
    ]
