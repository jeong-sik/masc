(* Unit tests for [Keeper_continuation_channel].

   Covers the closed-variant contract:
     - codec round-trips for every constructor,
     - fail-closed parsing (unknown kind / missing or malformed field -> Error),
     - the routing helpers (is_routable, kind_label, same_route,
       same_conversation). *)

open Keeper_continuation_channel

let dashboard_channel thread_id = dashboard ~thread_id |> Result.get_ok

let discord_channel ~guild_id ~channel_id ~parent_channel_id ~thread_id
      ?reply_to_message_id ~user_id () =
  discord
    ~guild_id
    ~channel_id
    ~parent_channel_id
    ~thread_id
    ?reply_to_message_id
    ~user_id
    ()
  |> Result.get_ok
;;

let slack_channel ~team_id ~channel_id ~thread_ts ~user_id =
  slack ~sender_team_id:None ~team_id ~channel_id ~thread_ts ~user_id |> Result.get_ok
;;

let imessage_channel ~chat_identifier ~chat_guid ~user_id =
  imessage ~chat_identifier ~chat_guid ~user_id |> Result.get_ok
;;

let gate_channel ~channel ~workspace_id ~conversation_id ~user_id =
  gate ~channel ~workspace_id ~conversation_id ~user_id |> Result.get_ok
;;

let roundtrip ch =
  match of_yojson (to_yojson ch) with
  | Ok ch' -> assert (ch' = ch)
  | Error e -> failwith ("continuation_channel roundtrip failed: " ^ e)

let test_codec_roundtrip () =
  roundtrip (dashboard_channel "thread-42");
  roundtrip
    (discord_channel
       ~guild_id:(Some "G1")
       ~channel_id:"C123"
       ~parent_channel_id:(Some "P1")
       ~thread_id:(Some "T1")
       ~reply_to_message_id:"M1"
       ~user_id:"U9"
       ());
  roundtrip
    (slack_channel
       ~team_id:(Some "TEAM1")
       ~channel_id:"general"
       ~thread_ts:(Some "1710000000.000001")
       ~user_id:"U1");
  (* The writer's own workspace, another than the app's in Slack Connect. *)
  roundtrip
    (slack
       ~sender_team_id:(Some "TEAM2")
       ~team_id:(Some "TEAM1")
       ~channel_id:"general"
       ~thread_ts:None
       ~user_id:"U1"
     |> Result.get_ok);
  roundtrip (unrouted "connector not captured at submission")

(* RFC slack-reaches-a-keeper-only-through-its-own-app §6: a DM the Keeper's
   own app received is stored with its workspace in
   [direct_messages_team_id]. A continuation stored in that shape reads back
   as the same DM, and writing it again keeps the field. *)
let test_persisted_own_app_direct_message_decodes () =
  let persisted =
    `Assoc
      [ ("kind", `String "slack")
      ; ("channel_id", `String "D0ALPHA1")
      ; ("user_id", `String "U1")
      ; ("team_id", `String "T1")
      ; ("thread_ts", `String "1765960000.000100")
      ; ("direct_messages_team_id", `String "T1")
      ]
  in
  let expected =
    slack_direct_message ~sender_team_id:None ~direct_messages_team_id:"T1"
      ~team_id:(Some "T1") ~channel_id:"D0ALPHA1"
      ~thread_ts:(Some "1765960000.000100") ~user_id:"U1"
    |> Result.get_ok
  in
  (match of_yojson persisted with
   | Ok decoded -> assert (decoded = expected)
   | Error e -> failwith ("a stored own-app DM continuation did not decode: " ^ e));
  assert (to_yojson expected = persisted);
  roundtrip expected

let expect_error label json =
  match of_yojson json with
  | Error _ -> ()
  | Ok _ -> failwith ("expected Error for " ^ label)

let test_slack_registration () =
  let first = String.make 64 'a' and next = String.make 64 '1' in
  let bind route id = with_slack_registration route id |> Result.get_ok in
  let wake channel : Keeper_event_queue.stimulus =
    { post_id = "question"; urgency = Low; arrived_at = 0.
    ; payload = Ask_answered { ask_id = "question"; channel } }
  in
  let separate a b =
    assert (not (same_record a b));
    assert (not (same_route a b));
    assert (not (same_conversation a b));
    assert (not (Keeper_event_queue.stimulus_identity_equal (wake a) (wake b)))
  in
  let check_route route =
    let legacy = to_yojson route in
    let registered = bind route first in
    let restored = of_yojson (to_yojson registered) |> Result.get_ok in
    let queued = Keeper_event_queue.stimulus_to_yojson (wake registered) in
    assert (Keeper_event_queue.stimulus_of_yojson queued = Ok (wake registered));
    assert (registered = restored);
    assert (same_record restored registered);
    assert (same_route restored (bind registered first));
    assert (same_conversation restored registered);
    assert (Keeper_event_queue.stimulus_identity_equal (wake restored) (wake registered));
    assert (Result.is_error (with_slack_registration restored next));
    separate restored (bind route next);
    separate restored (of_yojson legacy |> Result.get_ok);
    assert (public_yojson restored = legacy);
    let embedded channel =
      `Assoc [ "registration", `String "unrelated"; "body", `Assoc [ "channel", channel ] ]
    in
    assert (public_yojson_at [ "body"; "channel" ] (embedded (to_yojson registered))
            = embedded legacy);
    assert (describe restored = describe route)
  in
  let channel = slack_channel ~team_id:(Some "T1") ~channel_id:"C1" ~thread_ts:None ~user_id:"U" in
  check_route channel;
  check_route (slack_direct_message ~sender_team_id:(Some "T1") ~direct_messages_team_id:"T1"
      ~team_id:(Some "T1") ~channel_id:"D1" ~thread_ts:None ~user_id:"U" |> Result.get_ok);
  assert (Result.is_error (with_slack_registration (dashboard_channel "thread") first));
  let stored value =
    `Assoc [ "kind", `String "slack"; "channel_id", `String "C1"; "user_id", `String "U"
           ; "team_id", `String "T1"; "registration", value ]
  in
  assert (of_yojson (stored `Null) = Ok channel);
  assert (of_yojson (stored (`String first)) = Ok (bind channel first));
  expect_error "numeric Slack registration" (stored (`Int 42));
  expect_error "duplicate Slack registration"
    (`Assoc [ "kind", `String "slack"; "channel_id", `String "C1"; "user_id", `String "U"
            ; "registration", `String first; "registration", `String next ]);
  List.iter (fun value ->
    assert (Result.is_error (with_slack_registration channel value));
    expect_error "noncanonical Slack registration" (stored (`String value)))
    [ ""; String.make 63 'a'; first ^ "a"; String.make 64 'F'; String.make 64 'z'
    ; " " ^ first; first ^ "\n" ]
;;

let test_unknown_kind_is_error () =
  expect_error "unknown kind"
    (`Assoc [ ("kind", `String "webhook"); ("url", `String "https://x") ])

let test_missing_field_is_error () =
  (* dashboard requires thread_id *)
  expect_error "missing thread_id" (`Assoc [ ("kind", `String "dashboard") ]);
  expect_error
    "blank thread_id"
    (`Assoc [ "kind", `String "dashboard"; "thread_id", `String "  " ]);
  (* discord requires user_id *)
  expect_error "missing discord user_id"
    (`Assoc [ ("kind", `String "discord"); ("channel_id", `String "C") ])

let test_smart_constructors_reject_blank_coordinates () =
  (* [keeper] refuses a blank name and nothing else. Callers lean on that:
     keeper_tool_surface_ops.delegate_continuation_channel rules out the blank
     name up front and then treats an [Error] here as unreachable, so if this
     constructor ever grew a second refusal that caller would raise on it. *)
  assert (Result.is_error (keeper ~keeper_name:" "));
  assert (Result.is_error (keeper ~keeper_name:""));
  assert (Result.is_ok (keeper ~keeper_name:"a"));
  assert (Result.is_ok (keeper ~keeper_name:" padded name "));
  assert (Result.is_error (dashboard ~thread_id:" "));
  assert (
    Result.is_error
      (discord
         ~guild_id:None
         ~channel_id:"C"
         ~parent_channel_id:None
         ~thread_id:None
         ~user_id:""
         ()));
  assert (
    Result.is_error
      (slack
         ~sender_team_id:None
         ~team_id:(Some " ")
         ~channel_id:"C"
         ~thread_ts:None
         ~user_id:"U"));
  assert (
    Result.is_error
      (slack
         ~sender_team_id:(Some " ")
         ~team_id:None
         ~channel_id:"C"
         ~thread_ts:None
         ~user_id:"U"))

let test_duplicate_and_unknown_fields_are_errors () =
  expect_error
    "duplicate kind"
    (`Assoc
       [ "kind", `String "dashboard"
       ; "kind", `String "dashboard"
       ; "thread_id", `String "T"
       ]);
  expect_error
    "unknown dashboard field"
    (`Assoc
       [ "kind", `String "dashboard"
       ; "thread_id", `String "T"
       ; "channel_id", `String "C"
       ])

let test_optional_route_coordinates_are_strict () =
  List.iter
    (fun (label, json) -> expect_error label json)
    [ ( "discord guild_id wrong type"
      , `Assoc
          [ "kind", `String "discord"
          ; "channel_id", `String "C"
          ; "user_id", `String "U"
          ; "guild_id", `Int 1
          ] )
    ; ( "discord guild_id blank"
      , `Assoc
          [ "kind", `String "discord"
          ; "channel_id", `String "C"
          ; "user_id", `String "U"
          ; "guild_id", `String ""
          ] )
    ; ( "discord parent_channel_id wrong type"
      , `Assoc
          [ "kind", `String "discord"
          ; "channel_id", `String "C"
          ; "user_id", `String "U"
          ; "parent_channel_id", `Bool true
          ] )
    ; ( "discord thread_id wrong type"
      , `Assoc
          [ "kind", `String "discord"
          ; "channel_id", `String "C"
          ; "user_id", `String "U"
          ; "thread_id", `List []
          ] )
    ; ( "slack team_id wrong type"
      , `Assoc
          [ "kind", `String "slack"
          ; "channel_id", `String "C"
          ; "user_id", `String "U"
          ; "team_id", `Assoc []
          ] )
    ; ( "slack thread_ts wrong type"
      , `Assoc
          [ "kind", `String "slack"
          ; "channel_id", `String "C"
          ; "user_id", `String "U"
          ; "thread_ts", `Float 1.0
          ] )
    ; ( "slack thread_ts blank"
      , `Assoc
          [ "kind", `String "slack"
          ; "channel_id", `String "C"
          ; "user_id", `String "U"
          ; "thread_ts", `String " "
          ] )
    ]

let test_missing_kind_is_error () =
  expect_error "missing kind" (`Assoc [ ("thread_id", `String "t") ])

let test_non_object_is_error () =
  expect_error "non-object string" (`String "nope");
  expect_error "non-object list" (`List [ `String "a" ])

let test_is_routable () =
  assert (is_routable (dashboard_channel "t"));
  assert (
    is_routable
      (discord_channel
         ~guild_id:None
         ~channel_id:"c"
         ~parent_channel_id:None
         ~thread_id:None
         ~user_id:"u"
         ()));
  assert (
    is_routable
      (slack_channel ~team_id:None ~channel_id:"c" ~thread_ts:None ~user_id:"u"));
  assert (not (is_routable (unrouted "x")))

let test_kind_label () =
  assert (String.equal (kind_label (dashboard_channel "t")) "dashboard");
  assert (
    String.equal
      (kind_label
         (discord_channel
            ~guild_id:None
            ~channel_id:"c"
            ~parent_channel_id:None
            ~thread_id:None
            ~user_id:"u"
            ()))
      "discord");
  assert (
    String.equal
      (kind_label
         (slack_channel ~team_id:None ~channel_id:"c" ~thread_ts:None ~user_id:"u"))
      "slack");
  assert (String.equal (kind_label (unrouted "x")) "unrouted")

let test_same_route () =
  (* same destination *)
  assert (same_route (dashboard_channel "t1") (dashboard_channel "t1"));
  assert (
    same_route
      (discord_channel
         ~guild_id:(Some "g")
         ~channel_id:"c"
         ~parent_channel_id:(Some "p")
         ~thread_id:(Some "t")
         ~user_id:"u"
         ())
      (discord_channel
         ~guild_id:(Some "g")
         ~channel_id:"c"
         ~parent_channel_id:(Some "p")
         ~thread_id:(Some "t")
         ~user_id:"u"
         ()));
  (* differing coordinate -> different route *)
  assert (not (same_route (dashboard_channel "t1") (dashboard_channel "t2")));
  assert (
    not
      (same_route
         (discord_channel
            ~guild_id:(Some "g")
            ~channel_id:"c"
            ~parent_channel_id:(Some "p")
            ~thread_id:(Some "t")
            ~user_id:"u"
            ())
         (discord_channel
            ~guild_id:(Some "g")
            ~channel_id:"c"
            ~parent_channel_id:(Some "p")
            ~thread_id:(Some "t2")
            ~user_id:"u"
            ())));
  assert (
    not
      (same_route
         (discord_channel
            ~guild_id:(Some "g")
            ~channel_id:"c"
            ~parent_channel_id:(Some "p")
            ~thread_id:(Some "t")
            ~reply_to_message_id:"message-1"
            ~user_id:"u"
            ())
         (discord_channel
            ~guild_id:(Some "g")
            ~channel_id:"c"
            ~parent_channel_id:(Some "p")
            ~thread_id:(Some "t")
            ~reply_to_message_id:"message-2"
            ~user_id:"u"
            ())));
  (* different constructor -> different route *)
  assert (
    not
      (same_route
         (dashboard_channel "t")
         (slack_channel ~team_id:None ~channel_id:"c" ~thread_ts:None ~user_id:"u")));
  let missing = unrouted "no connector" in
  let restored = of_yojson (to_yojson missing) |> Result.get_ok in
  assert (same_record missing restored);
  assert (not (same_record missing (unrouted "redacted")));
  assert (not (same_record missing (dashboard_channel "t1")));
  (* Even the same durable request has no destination to share. *)
  assert (not (same_route missing restored))

(* [same_conversation] batches pending Connector_attention
   stimuli by "same channel/thread location", deliberately looser than
   [same_route] (which requires the full per-message coordinate, including
   [reply_to_message_id]/[thread_ts], to match). *)
let test_same_conversation () =
  (* same location, differing per-message coordinates -> same conversation
     (this is the entire point: two pending ambient messages never share a
     [reply_to_message_id], so [same_route] alone could never batch them). *)
  assert (
    same_conversation
      (discord_channel
         ~guild_id:(Some "g")
         ~channel_id:"c"
         ~parent_channel_id:(Some "p")
         ~thread_id:(Some "t")
         ~reply_to_message_id:"message-1"
         ~user_id:"user-a"
         ())
      (discord_channel
         ~guild_id:(Some "g")
         ~channel_id:"c"
         ~parent_channel_id:None
         ~thread_id:None
         ~reply_to_message_id:"message-2"
         ~user_id:"user-b"
         ()));
  (* P2-3: Discord channel ids are Discord-global-unique snowflakes, so
     [guild_id] is redundant with [channel_id], not an additional
     precision — None vs Some for the same [channel_id] must still be the
     same conversation. *)
  assert (
    same_conversation
      (discord_channel
         ~guild_id:None
         ~channel_id:"c"
         ~parent_channel_id:None
         ~thread_id:None
         ~user_id:"user-a"
         ())
      (discord_channel
         ~guild_id:(Some "some-guild")
         ~channel_id:"c"
         ~parent_channel_id:None
         ~thread_id:None
         ~user_id:"user-b"
         ()));
  (* different channel -> different conversation *)
  assert (
    not
      (same_conversation
         (discord_channel
            ~guild_id:(Some "g")
            ~channel_id:"c1"
            ~parent_channel_id:None
            ~thread_id:None
            ~user_id:"u"
            ())
         (discord_channel
            ~guild_id:(Some "g")
            ~channel_id:"c2"
            ~parent_channel_id:None
            ~thread_id:None
            ~user_id:"u"
            ())));
  let at ?(team_id = Some "team-1") ?(thread_ts = Some "1.000001") user_id =
    slack_channel ~team_id ~channel_id:"general" ~thread_ts ~user_id
  in
  let root = at "user-a" in
  assert (same_conversation root (at "user-b"));
  assert (same_conversation (at ~thread_ts:None "a") (at ~thread_ts:None "b"));
  let dm =
    slack_direct_message ~sender_team_id:None ~direct_messages_team_id:"team-1"
      ~team_id:(Some "team-1") ~channel_id:"general" ~thread_ts:(Some "1.000001")
      ~user_id:"user-a"
    |> Result.get_ok
  in
  List.iter (fun other ->
    assert (not (same_conversation root other));
    assert (not (same_conversation other root)))
    [ at ~thread_ts:(Some "2.000002") "user-a"
    ; at ~thread_ts:None "user-a"
    ; at ~team_id:None "user-a"
    ; at ~team_id:(Some "team-2") "user-a"
    ; dm ];
  assert (
    not
      (same_conversation
         (slack_channel
            ~team_id:(Some "team-1")
            ~channel_id:"general"
            ~thread_ts:None
            ~user_id:"u")
         (slack_channel
            ~team_id:(Some "team-1")
            ~channel_id:"random"
            ~thread_ts:None
            ~user_id:"u")));
  (* Dashboard: thread_id is the whole coordinate, no per-message field to
     strip. *)
  assert (same_conversation (dashboard_channel "t1") (dashboard_channel "t1"));
  assert (not (same_conversation (dashboard_channel "t1") (dashboard_channel "t2")));
  (* different constructor -> never the same conversation *)
  assert (
    not
      (same_conversation
         (dashboard_channel "t")
         (slack_channel ~team_id:None ~channel_id:"c" ~thread_ts:None ~user_id:"u")));
  (* two Unrouted values never share a conversation, matching [same_route] *)
  assert (not (same_conversation (unrouted "a") (unrouted "a")))

let test_discord_thread_parent_preserves_thread_target () =
  let channel =
    discord_channel
      ~guild_id:(Some "G1")
      ~channel_id:"T1"
      ~parent_channel_id:None
      ~thread_id:None
      ~user_id:"U1"
      ()
  in
  match discord_thread_parent channel ~parent_channel_id:"P1" with
  | Discord
      { channel_id
      ; parent_channel_id
      ; thread_id
      ; reply_to_message_id
      ; guild_id
      ; user_id
      } ->
    assert (channel_id = "T1");
    assert (parent_channel_id = Some "P1");
    assert (thread_id = Some "T1");
    assert (reply_to_message_id = None);
    assert (guild_id = Some "G1");
    assert (user_id = "U1")
  | Dashboard _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _ ->
    failwith "Discord thread parent changed connector kind"

(* iMessage (#24497). Before this constructor existed an iMessage-originated
   keeper resumed as [Unrouted] and its reply was dropped instead of returning
   to the conversation that asked. *)
let test_imessage_roundtrip_and_contract () =
  let with_guid =
    imessage_channel ~chat_identifier:"+821012345678"
      ~chat_guid:(Some "iMessage;-;+821012345678") ~user_id:"+821012345678"
  in
  let without_guid =
    imessage_channel ~chat_identifier:"friend@example.com" ~chat_guid:None
      ~user_id:"friend@example.com"
  in
  roundtrip with_guid;
  roundtrip without_guid;
  assert (kind_label with_guid = "imessage");
  assert (is_routable with_guid);
  (* The conversation is the chat identifier, so two different people writing
     into the same group chat share one conversation and batch together, while
     the same person in two chats does not. *)
  let other_sender =
    imessage_channel ~chat_identifier:"+821012345678" ~chat_guid:None
      ~user_id:"+821099999999"
  in
  assert (same_conversation with_guid other_sender);
  assert (not (same_conversation with_guid without_guid));
  (* [same_route] is stricter: it compares every coordinate. *)
  assert (same_route with_guid with_guid);
  assert (not (same_route with_guid other_sender));
  (* A blank chat identifier has no keeper to belong to, so it is refused
     rather than accepted and dropped later. *)
  assert (
    Result.is_error
      (imessage ~chat_identifier:"  " ~chat_guid:None ~user_id:"u"));
  assert (
    Result.is_error
      (imessage ~chat_identifier:"c" ~chat_guid:None ~user_id:""));
  (* A present but blank optional coordinate is a malformed value, not an
     absent one. *)
  assert (
    Result.is_error
      (imessage ~chat_identifier:"c" ~chat_guid:(Some " ") ~user_id:"u"))
;;

let test_gate_roundtrip_and_contract () =
  let with_workspace =
    gate_channel
      ~channel:"webhook"
      ~workspace_id:(Some "workspace-1")
      ~conversation_id:(Some "gate:webhook:workspace:workspace-1")
      ~user_id:"user-1"
  in
  let dm_like =
    gate_channel
      ~channel:"cli"
      ~workspace_id:None
      ~conversation_id:None
      ~user_id:"user-1"
  in
  let dm_other =
    gate_channel
      ~channel:"cli"
      ~workspace_id:None
      ~conversation_id:None
      ~user_id:"user-2"
  in
  roundtrip with_workspace;
  roundtrip dm_like;
  assert (kind_label with_workspace = "gate");
  assert (is_routable with_workspace);
  assert (same_route with_workspace with_workspace);
  assert (not (same_route dm_like dm_other));
  assert (same_conversation dm_like dm_like);
  assert (not (same_conversation dm_like dm_other));
  let workspace_other_user =
    gate_channel
      ~channel:"webhook"
      ~workspace_id:(Some "workspace-1")
      ~conversation_id:(Some "gate:webhook:workspace:workspace-1")
      ~user_id:"user-2"
  in
  assert (same_conversation with_workspace workspace_other_user);
  assert (
    Result.is_error
      (gate ~channel:" " ~workspace_id:None ~conversation_id:None ~user_id:"u"));
  assert (
    Result.is_error
      (gate ~channel:"webhook" ~workspace_id:None ~conversation_id:None ~user_id:" "));
  assert (
    Result.is_error
      (gate
         ~channel:"webhook"
         ~workspace_id:(Some " ")
         ~conversation_id:None
         ~user_id:"u"))
;;

let () =
  test_codec_roundtrip ();
  test_slack_registration ();
  test_persisted_own_app_direct_message_decodes ();
  test_imessage_roundtrip_and_contract ();
  test_gate_roundtrip_and_contract ();
  test_unknown_kind_is_error ();
  test_missing_field_is_error ();
  test_smart_constructors_reject_blank_coordinates ();
  test_duplicate_and_unknown_fields_are_errors ();
  test_optional_route_coordinates_are_strict ();
  test_missing_kind_is_error ();
  test_non_object_is_error ();
  test_is_routable ();
  test_kind_label ();
  test_same_route ();
  test_same_conversation ();
  test_discord_thread_parent_preserves_thread_target ();
  print_endline "Keeper_continuation_channel: all tests passed"
