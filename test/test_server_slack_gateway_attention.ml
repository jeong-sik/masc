(* Slack gateway external-attention round trips.

   Pins the durable producer the Slack gateway's triggered and ambient lanes
   share ({!Server_slack_original_messages.record_external_attention ~bot_mention:false})
   and the reply-time resolution ({!mark_attention_resolved}): a recorded
   Slack event is pending with its typed surface/urgency, a duplicate wire
   delivery dedups to the same event identity, and a sent reply retires the
   event from the pending projection. *)

open Alcotest
module A = Masc.Keeper_external_attention

let temp_base_path prefix =
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let with_temp_base name f =
  let base_path = temp_base_path name in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_path with _ -> ())
    (fun () -> f base_path)

let pending ~base_path ~keeper_name =
  A.load_events ~base_path ~keeper_name
  |> List.filter_map (function A.Recorded item -> Some item)

let record ~base_path ?(thread_ts = None)
    ?(user_name = Some "user-one") ?(channel_name = None) ~ts ~route ~urgency ()
  =
  let content = "hello keeper" in
  Server_slack_original_messages.record_external_attention ~bot_mention:false
    ~app:{ keeper_name = "alpha"; team_id = "T1"; bot_token = "xoxb-test" }
    ~admission:
      { conversation = None; registration = None; is_app_mention = false; sender_team_id = None
      ; viewing_context = None }
    ~base_dir:base_path ~channel_id:"C1" ~channel_name ~thread_ts ~ts
    ~user_id:"U1" ~user_name
    ~reading:
      { Server_slack_names.authored_text = content; written_text = content; content; has_secondary_content = false; named_mentions = [] }
    ~files:[]
    ~mentions_bot:(urgency = A.Mention) ~route ~urgency
  |> Result.map (fun item -> item.A.event_id)

let test_triggered_record_is_pending_with_slack_surface () =
  with_temp_base "slack-attention-triggered" @@ fun base_path ->
  match record ~base_path ~ts:"1700000000.000100" ~route:"triggered"
          ~urgency:A.Mention () with
  | Error detail -> fail detail
  | Ok event_id -> (
    match pending ~base_path ~keeper_name:"alpha" with
    | [ item ] ->
      check string "event id" event_id item.A.event_id;
      check string "urgency" "mention" (A.urgency_to_string item.A.urgency);
      check string "conversation" "slack:channel:C1"
        item.A.conversation.A.conversation_id;
      (match item.A.conversation.A.surface with
       | A.Slack { team_id; channel_id; thread_ts } ->
         check (option string) "team" (Some "T1") team_id;
         check string "channel" "C1" channel_id;
         check (option string) "thread" None thread_ts
       | _ -> fail "expected Slack surface")
    | items ->
      failf "expected exactly one pending item, got %d" (List.length items))

(* Slack sometimes sends a message with no [user_name]. The gateway used to
   put [user_id] in its place and wrap that back into [Some], so the stored row
   said the person is called [U09L0RHPW7P] and the chat pane drew an id where a
   name goes. One person's 24 messages arrived named half the time.

   [display_name] is [string option]: absence already has a place to live. *)
let test_a_missing_author_name_stays_missing () =
  with_temp_base "slack-attention-unnamed" @@ fun base_path ->
  match
    record ~base_path ~user_name:None ~ts:"1700000000.000700"
      ~route:"triggered" ~urgency:A.Mention ()
  with
  | Error detail -> fail detail
  | Ok _ -> (
    match pending ~base_path ~keeper_name:"alpha" with
    | [] -> fail "no pending item"
    | item :: _ ->
      check (option string) "the id is not offered as a name" None
        item.A.actor.A.display_name;
      (* The id is still carried: an author nobody named is still a particular
         author, and two of them in a channel are two people. *)
      check (option string) "and the author is still identified" (Some "U1")
        item.A.actor.A.actor_id)

let test_ambient_record_uses_ambient_urgency () =
  with_temp_base "slack-attention-ambient" @@ fun base_path ->
  match record ~base_path ~ts:"1700000000.000200" ~route:"ambient"
          ~urgency:A.Ambient () with
  | Error detail -> fail detail
  | Ok _ -> (
    match pending ~base_path ~keeper_name:"alpha" with
    | [ item ] ->
      check string "urgency" "ambient" (A.urgency_to_string item.A.urgency)
    | items ->
      failf "expected exactly one pending item, got %d" (List.length items))

let test_duplicate_wire_delivery_keeps_one_pending () =
  with_temp_base "slack-attention-dedupe" @@ fun base_path ->
  let first =
    record ~base_path ~ts:"1700000000.000300" ~route:"triggered"
      ~urgency:A.Mention ()
  in
  let second =
    record ~base_path ~ts:"1700000000.000300" ~route:"triggered"
      ~urgency:A.Mention ()
  in
  check (result string string) "same event id" first second;
  check int "one pending" 1 (List.length (pending ~base_path ~keeper_name:"alpha"));
  let module Activity = Masc.External_activity in
  let readers = Option.to_list (Activity.keeper "alpha") in
  match Activity.page ~base_path ~readers ~before:None with
  | Ok page ->
      let open Yojson.Safe.Util in
      let entries = page |> member "entries" |> to_list in
      check int "one incoming message" 1 (List.length entries);
      check string "Slack service" "slack" (List.hd entries |> member "service" |> to_string);
      check string "workspace" "T1" (List.hd entries |> member "tenant_id" |> to_string);
      check string "receipt" "message" (List.hd entries |> member "kind" |> to_string)
  | Error _ -> fail "Slack activity unavailable"

(* Inbound identity rendering (issue #28376): the lane-shared mapping
   resolves the author label and never touches [user_id] or [ts] (identity
   keys). Mentions are rendered after the channel binding (#28401). *)
let test_resolve_event_identity_maps_author_names () =
  let directory =
    Slack_user_directory.create
      ~success_ttl_sec:3600.0 ~failure_ttl_sec:300.0
      ~fetch:(fun ~user_id ->
        if String.equal user_id "U09L0RHPW7P" then
          Ok
            { Slack_rest_client.user_id
            ; name = Some "vincent"
            ; real_name = None
            ; display_name = Some "Vincent"
            ; team_id = None
            ; is_bot = Some false
            }
        else Error (Slack_rest_client.refusal_of_code "user_not_found"))
      ~now:(fun () -> 0.0)
      ()
  in
  let event =
    Slack_gateway_state.Message_create
      { channel_id = "C1"
      ; thread_ts = None
      ; user_id = "U09L0RHPW7P"
      ; user_name = None
      ; text = "<@U09L0RHPW7P> 확인"
      ; blocks = Slack_block_text.none
      ; ts = "1786524720.554309"
      ; parent_user_id = None
      ; mentioned_user_ids = [ "U09L0RHPW7P" ]
      ; mentions_bot = true
      ; bot_id = None
      ; files = []; conversation = None; team_id = None; sender_team_id = None; context_entities = []
      }
  in
  (match Server_slack_names.resolve_event_identity ~user_directory:directory event with
   | Slack_gateway_state.Message_create { user_id; user_name; ts; _ } ->
     check string "identity key untouched" "U09L0RHPW7P" user_id;
     check string "dedup key untouched" "1786524720.554309" ts;
     check (option string) "author label resolved" (Some "Vincent") user_name
   | _ -> fail "message event mapped to another variant");
  (match Server_slack_names.resolve_event_identity event with
   | Slack_gateway_state.Message_create { user_name; _ } ->
     check (option string) "no directory keeps the raw absence" None user_name
   | _ -> fail "message event mapped to another variant");
  with_temp_base "slack-connect-names" (fun base_dir ->
    let observe sender_team_id user_name =
      let incoming = match event with
        | Slack_gateway_state.Message_create m ->
          Slack_gateway_state.Message_create { m with team_id = Some "TLOCAL"; sender_team_id; user_name }
        | _ -> fail "not a message" in
      match Server_slack_names.remember_resolved_names ~base_dir incoming with
      | Slack_gateway_state.Message_create m ->
        check (option string) "rendering keeps the actual writer team" sender_team_id m.sender_team_id;
        m.user_name
      | _ -> fail "the event kind changed"
    in
    let local = Some "TLOCAL" and remote = Some "TREMOTE" in
    check (option string) "local name" (Some "local") (observe local (Some "local"));
    check (option string) "no guess from installation" None (observe remote None);
    check (option string) "name from Slack Connect" (Some "remote") (observe remote (Some "remote"));
    check (option string) "local fallback" (Some "local") (observe local None);
    check (option string) "remote fallback" (Some "remote") (observe remote None);
    check (option string) "unknown team" None (observe None None));
  (* A channel's first mention names its writer too. *)
  let mention =
    Slack_gateway_state.App_mention
      { conversation = None; channel_id = "C1"
      ; thread_ts = None
      ; user_id = "U09L0RHPW7P"
      ; user_name = None
      ; text = "<@UBOT> 확인"
      ; blocks = Slack_block_text.none
      ; ts = "1786524720.554310"
      ; bot_id = None
      ; files = []
      ; team_id = None
      ; sender_team_id = None
      }
  in
  match Server_slack_names.resolve_event_identity ~user_directory:directory mention with
  | Slack_gateway_state.App_mention { user_id; user_name; _ } ->
    check string "mention identity key untouched" "U09L0RHPW7P" user_id;
    check (option string) "mention author label resolved" (Some "Vincent") user_name
  | _ -> fail "mention event mapped to another variant"

let () =
  run "Server_slack_gateway_attention"
    [ "attention"
      , [ test_case "triggered record pending with slack surface" `Quick
            test_triggered_record_is_pending_with_slack_surface
        ; test_case "ambient record uses ambient urgency" `Quick
            test_ambient_record_uses_ambient_urgency
        ; test_case "a missing author name stays missing" `Quick
            test_a_missing_author_name_stays_missing
        ; test_case "duplicate wire delivery keeps one pending" `Quick
            test_duplicate_wire_delivery_keeps_one_pending
        ; test_case "inbound identity mapping" `Quick
            test_resolve_event_identity_maps_author_names
        ]
    ]
