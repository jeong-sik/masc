open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

module KET = Masc.Keeper_tool_dispatch_runtime

module Workspace = Masc.Workspace

let test_surface_read_rejects_duplicate_dispatch_fields () =
  with_exec_fixture
    "keeper_tool_dispatch_runtime_surface_read_rejects_duplicates"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let run input =
        execute_call_on_full_surface
          ~config
          ~meta
          ~publication_recovery
          ~ctx_work
          ~name:"keeper_surface_read"
          ~input
          ()
      in
      let duplicate_mode =
        run
          (`Assoc
             [ "surface", `String "discord"
             ; "mode", `String "channel"
             ; "mode", `String "local" ])
      in
      let duplicate_channel =
        run
          (`Assoc
             [ "surface", `String "discord"
             ; "mode", `String "channel"
             ; "channel_id", `String "123"
             ; "channel_id", `String "456" ])
      in
      check bool "duplicate fields produce validation output" true
        (String_util.contains_substring duplicate_mode.raw_output "error_code");
      check string "duplicate mode is named"
        "keeper_surface_read arguments contains duplicate field \"mode\""
        Yojson.Safe.Util.(member "message" (parse_json duplicate_mode.raw_output) |> to_string);
      check bool "duplicate channel produces validation output" true
        (String_util.contains_substring duplicate_channel.raw_output "error_code");
      check string "duplicate channel is not silently selected"
        "keeper_surface_read arguments contains duplicate field \"channel_id\""
        Yojson.Safe.Util.(member "message" (parse_json duplicate_channel.raw_output) |> to_string);
      (* A refusal is a failed call, not a completed one carrying error text,
         and a field the caller can correct is a policy rejection. *)
      let failure_class (result : KET.executed_tool_result) =
        match result.disposition with
        | Tool_result.Failed class_ -> Some (Tool_result.tool_failure_class_to_string class_)
        | Tool_result.Completed () | Tool_result.Deferred () -> None
      in
      check (option string) "a duplicate field is the caller's to fix"
        (Some "policy_rejection") (failure_class duplicate_mode);
      check (option string) "a blank lane label is the caller's to fix"
        (Some "policy_rejection") (failure_class (run (`Assoc [ "surface", `String " " ]))))

(* The Discord bindings file of the workspace at [base_path], its folder made. *)
let discord_bindings_file ~base_path =
  let dir = Common.connector_state_dir_of_base ~base_path Common.Connector_discord in
  mkdir_p dir;
  Filename.concat dir Common.connector_bindings_filename
;;

let test_discord_read_follows_the_recipient () =
  let module Channel = Masc.Keeper_surface_channel in
  let module State = Channel_gate_discord_state in
  let module Binding = Channel_gate_discord_binding in
  with_exec_fixture "discord_current_reader" @@ fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
  let base_path = config.Workspace.base_path and token = "fixture-bot" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Masc_test_deps.with_process_env "DISCORD_BOT_TOKEN" (Some token) @@ fun () ->
  let path = discord_bindings_file ~base_path in
  let row target keeper_name = { Binding.target; keeper_name; stance = Binding.default_stance } in
  let guild_id = "6001" and parent = "6002" and thread_id = "6003" in
  let assign more =
    write_file path (Yojson.Safe.to_string
      (Binding.encode (row (Binding.Server guild_id) meta.name :: more)))
  in
  let route = Result.get_ok (Keeper_continuation_channel.discord ~guild_id:(Some guild_id)
      ~channel_id:thread_id ~parent_channel_id:None ~thread_id:None
      ~reply_to_message_id:"6004" ~user_id:"6005" ()) in
  assign [];
  Fun.protect ~finally:(fun () -> State.unregister_thread ~thread_id) @@ fun () ->
  State.register_channel_guild ~channel_id:parent ~guild_id |> Result.get_ok;
  State.register_thread ~thread_id ~parent_channel_id:parent;
  let select continuation_channel id =
    Channel.discord_read ~base_path ~meta ~continuation_channel ~requested:(Some id) in
  let target = Result.get_ok (select (Some route) thread_id) in
  let read = Channel.checked_discord_read target ~token in
  check bool "a parent learned after ingress is eligible" true
    (read (fun () -> Ok 42) = Ok 42);
  let other = row (Binding.Channel parent) "different-reader" in
  let revoked = read (fun () -> assign [other]; Ok 43) in
  check bool "reassignment during a call withholds its result" true
    (revoked = Error Discord_rest_client.Delivery_withdrawn);
  let rejected = function
    | Error (Channel.Invalid_channel_request _) -> true
    | Ok _ | Error _ -> false
  in
  check bool "explicit channel binding takes precedence over the server" true
    (rejected (select None parent) && rejected (select (Some route) thread_id));
  assign [other; row (Binding.Channel thread_id) meta.name];
  check bool "explicit thread binding takes precedence over its parent" true
    (Result.is_ok (select (Some route) thread_id));
  check bool "an installation change suppresses the request" true
    (Channel.checked_discord_read target ~token:"old" (fun () -> fail "retired bot used")
     = Error Discord_rest_client.Delivery_withdrawn);
  let failed = read (fun () -> write_file path "{"; Ok 44) in
  check bool "a broken binding file is distinct from a withdrawal" true
    (failed = Error Discord_rest_client.Delivery_unverified)
;;

let test_discord_surface_read_remains_available_during_inbox_failure () =
  with_exec_fixture
    "keeper_discord_surface_read_inbox_failure"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let module Inbox = Masc.Keeper_discord_passive_inbox in
      let base_path = config.Workspace.base_path in
      let channel_id = "300000000000000001" in
      let guild_id = Some "100" in
      let bindings_path = discord_bindings_file ~base_path in
      write_file bindings_path
        (Channel_gate_discord_binding.encode
           [ { target = Channel channel_id
             ; keeper_name = meta.name
             ; stance = Channel_gate_discord_binding.default_stance
             } ]
         |> Yojson.Safe.to_string);
      let conversation_id = Masc.Keeper_discord_conversation.id ~guild_id ~channel_id in
      let surface =
        Masc.Surface_ref.Discord
          { guild_id; channel_id; channel_name = None; parent_channel_id = None; thread_id = None }
      in
      let retain message_id content =
        Inbox.retain ~base_path ~keeper_name:meta.name ~current_owner:(fun () -> true)
          ~attention:{ author_is_user_message = true; prepare = (fun ~redact:_ message ~refresh:_ -> Ok message)
                     ; reauthorize = (fun () -> Ok ()); confirm = (fun () -> Ok ()) }
          ~conversation_id ~message_id ~surface ~author_id:"500000000000000005"
          ~display_name:None ~content
      in
      let handled () =
        let result =
          Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
            ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
            ~args:(`Assoc [ "surface", `String "discord"; "mode", `String "local" ])
        in
        (match result.disposition with
         | Tool_result.Completed () -> ()
         | Tool_result.Failed _ | Tool_result.Deferred () -> fail result.raw_output);
        parse_json result.raw_output
      in
      let contents response =
        let open Yojson.Safe.Util in
        response |> member "messages" |> to_list
        |> List.map (fun row -> row |> member "content" |> to_string)
      in
      (match retain "101" "already committed" with Ok _ -> () | Error detail -> fail detail);
      (match Inbox.replay ~base_path ~keeper_name:meta.name ~scope:All with
       | Ok () -> ()
       | Error detail -> fail detail);
      let path = Inbox.For_testing.path ~base_path in
      let saved = path ^ ".saved" in
      Unix.rename path saved;
      Unix.mkdir path 0o700;
      Fun.protect ~finally:(fun () -> Unix.rmdir path; Unix.rename saved path) (fun () ->
        check bool "blocked SQLite preserves the admission for replay" true
          (Result.is_error (retain "102" "original waiting payload"));
        let response = handled () in
        check (list string) "the real tool still reads committed history" ["already committed"]
          (contents response);
        (match Yojson.Safe.Util.member "passive_replay_error" response with
         | `String _ -> ()
         | _ -> fail "expected an inbox warning"));
      let response = handled () in
      check (list string) "the recovered payload appears once"
        ["already committed"; "original waiting payload"] (contents response);
      check bool "recovery clears the warning" true
        (Yojson.Safe.Util.member "passive_replay_error" response = `Null))
;;

let test_discord_surface_read_rest_failure_causes () =
  let module Rest = Discord_rest_client in
  let check_failure label error expected_code expected_class =
    let result = Masc.Keeper_surface_call.discord_rest_error error in
    let code =
      Yojson.Safe.Util.(member "error_code" (parse_json result.raw_output) |> to_string)
    in
    check string (label ^ " code") expected_code code;
    match result.disposition with
    | Tool_result.Failed class_ ->
      check string (label ^ " class") expected_class
        (Tool_result.tool_failure_class_to_string class_)
    | Tool_result.Completed () | Tool_result.Deferred () ->
      fail (label ^ " unexpectedly completed")
  in
  let http code = Rest.Http_status { request_id = "test"; code; body_bytes = 0 } in
  let api http_status =
    Rest.Discord_api { request_id = "test"; http_status; code = 0 }
  in
  List.iter
    (fun (label, error, code, class_) -> check_failure label error code class_)
    [ "network", Rest.Network "dns", "external_service_unavailable", "dependency_unavailable"
    ; "HTTP invalid form", http 400, "validation_error", "policy_rejection"
    ; "HTTP auth", http 401, "auth_required", "policy_rejection"
    ; "API permission", api 403, "permission_denied", "policy_rejection"
    ; "HTTP missing", http 404, "not_found", "policy_rejection"
    ; "API conflict", api 409, "conflict", "workflow_rejection"
    ; "API rate limit", api 429, "rate_limited", "dependency_unavailable"
    ; "HTTP gateway timeout", http 504, "timeout", "dependency_unavailable"
    ; "API outage", api 503, "external_service_unavailable", "dependency_unavailable"
    ; ( "unusable response"
      , Rest.Other { request_id = "test"; reason = "body"; body_bytes = 0 }
      , "internal_error"
      , "runtime_failure" )
    ]

let test_discord_server_lists_join_ids_and_names () =
  let view = Masc.Keeper_surface_discord_read.For_testing.discord_live_read_view in
  let check_view mode data expected =
    match view ~mode (Yojson.Safe.from_string data) with
    | Ok actual ->
      check string mode (Yojson.Safe.to_string (Yojson.Safe.from_string expected))
        (Yojson.Safe.to_string actual)
    | Error message -> fail (mode ^ ": " ^ message)
  in
  check_view "emojis"
    {|[{"id":"11","name":"blob","animated":false,"available":true,"roles":[],"managed":false}]|}
    {|[{"id":"11","name":"blob","animated":false,"available":true}]|};
  check_view "roles"
    {|[{"id":"22","name":"ops","permissions":"8","mentionable":true,"managed":false}]|}
    {|[{"id":"22","name":"ops","mentionable":true,"managed":false}]|};
  check_view "channels"
    {|[{"id":"33","name":"design","type":0,"parent_id":"30","permission_overwrites":[]}]|}
    {|[{"id":"33","name":"design","type":0,"parent_id":"30"}]|};
  match view ~mode:"emojis" (Yojson.Safe.from_string {|[{"name":"no-id"}]|}) with
  | Error _ -> ()
  | Ok _ -> fail "a list item without an id is not a server list"

let test_discord_history_reads_the_visible_body () =
  let view = Masc.Keeper_surface_discord_read.For_testing.discord_live_read_view in
  let data = Yojson.Safe.from_string {|[{
    "id":"101","channel_id":"1","author":{"id":"2","username":"reader"},"flags":32768,
    "attachments":[],"components":[
      {"type":10,"content":"read this"},
      {"type":12,"items":[{"description":"receipt","media":{"attachment_id":"201",
        "url":"https://cdn.discordapp.com/attachments/1/201/order.png?private=signature"}}]},
      {"type":13,"spoiler":true,"file":{"attachment_id":"202","url":"private"}},
      {"type":1,"components":[{"type":2,"custom_id":"private","label":"private"}]}],
    "message_snapshots":[{"message":{"content":"private"}}],
    "referenced_message":{"id":"100","content":"quoted","attachments":[
      {"id":"203","filename":"private","url":"private","flags":8},
      {"id":"204","filename":"https://private","url":"private","size":8}]}}]|} in
  match view ~mode:"messages" data with
  | Error message -> fail message
  | Ok (`List [row]) ->
    let open Yojson.Safe.Util in
    let files message = member "attachments" message |> to_list in
    let ids message = List.map (fun f -> member "id" f |> to_string) (files message) in
    check (list string) "gallery upload only" ["201"] (ids row);
    check string "name from the validated CDN path" "order.png"
      (member "filename" (List.hd (files row)) |> to_string);
    let quoted = member "referenced_message" row in
    check (list string) "covered upload excluded from the quote" ["204"] (ids quoted);
    check string "unusable display name falls back to id" "204"
      (member "filename" (List.hd (files quoted)) |> to_string);
    check bool "component text and description available" true
      (String.ends_with ~suffix:"receipt" (member "content" row |> to_string));
    check bool "hidden items disclosed only as notices" true
      (member "notices" row <> `Null && member "notices" quoted <> `Null);
    let serialized = Yojson.Safe.to_string row in
    check bool "no callbacks, hidden names, snapshots or signed parameters" false
      (String_util.contains_substring serialized "private")
  | Ok _ -> fail "expected one Discord message"
;;

(* A live Discord read hands over who wrote what it shows. A preview under an
   account's message, a counted reaction and a forwarded copy come without a
   writer, and so does whatever a server list names. *)
let test_discord_live_read_names_its_writers () =
  let module L = Outside_text_laws in
  let check_writers label mode data expected =
    match
      Masc.Keeper_surface_discord_read.For_testing.discord_live_read_writers ~mode
        (Yojson.Safe.from_string data)
    with
    | Ok writers -> check bool label true (writers = expected)
    | Error message -> fail (label ^ ": " ^ message)
  in
  check_writers "each message names its author" "messages"
    {|[{"id":"1","author":{"id":"11"},"content":"a","embeds":[],"reactions":[]},
       {"id":"2","author":{"id":"12","bot":true},"content":"b","embeds":[{"type":"rich"}]},
       {"id":"3","author":{"id":"13"},"webhook_id":"13","content":"c"}]|}
    [ L.Discord_account "11"; L.Bot_app "12"; L.Bot_app "13" ];
  check_writers "a quoted message names its own author" "messages"
    {|[{"id":"4","author":{"id":"12","bot":true},"content":"b",
        "referenced_message":{"id":"1","author":{"id":"11"},"content":"a"}}]|}
    [ L.Bot_app "12"; L.Discord_account "11" ];
  check_writers "what comes without a writer is anyone's" "messages"
    {|[{"id":"5","author":{"id":"11"},"embeds":[{"type":"article"}]},
       {"id":"6","author":{"id":"12","bot":true},"reactions":[{"count":2}]},
       {"id":"7","author":{"id":"14"},"message_snapshots":[{"message":{"content":"a"}}]},
       {"id":"8","content":"no author"}]|}
    [ L.Discord_account "11"
    ; L.Unknown_writer
    ; L.Bot_app "12"
    ; L.Unknown_writer
    ; L.Discord_account "14"
    ; L.Unknown_writer
    ; L.Unknown_writer
    ];
  check_writers "each member is an account" "members"
    {|[{"user":{"id":"11"},"nick":"n"},{"user":{"id":"12","bot":true}}]|}
    [ L.Discord_account "11"; L.Bot_app "12" ];
  check_writers "one member is an account" "member" {|{"user":{"id":"11"}}|}
    [ L.Discord_account "11" ];
  check_writers "a channel does not say who named it" "channel" {|{"id":"33","name":"a"}|}
    [ L.Unknown_writer ]

let test_discord_surface_read_channel_selection_causes () =
  with_exec_fixture
    "keeper_surface_read_channel_selection_causes"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let path = discord_bindings_file ~base_path:config.base_path in
      let run fields =
        Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
          ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
          ~args:(`Assoc (("surface", `String "discord") :: ("mode", `String "channel") :: fields))
      in
      let check_failure label fields expected_code expected_class =
        let result = run fields in
        let code =
          Yojson.Safe.Util.(member "error_code" (parse_json result.raw_output) |> to_string)
        in
        check string (label ^ " code") expected_code code;
        match result.disposition with
        | Tool_result.Failed class_ ->
          check string (label ^ " class") expected_class
            (Tool_result.tool_failure_class_to_string class_)
        | Tool_result.Completed () | Tool_result.Deferred () ->
          fail (label ^ " unexpectedly completed")
      in
      check_failure "no binding" [] "precondition_failed" "workflow_rejection";
      write_file path
        (Yojson.Safe.to_string
           (Channel_gate_discord_binding.encode
              (List.map
                 (fun channel_id ->
                    { Channel_gate_discord_binding.target = Channel channel_id
                    ; keeper_name = "keeper-exec-tools"
                    ; stance = Channel_gate_discord_binding.default_stance
                    })
                 [ "123"; "456" ])));
      check_failure "ambiguous binding" [] "validation_error" "policy_rejection";
      check_failure "foreign channel" [ "channel_id", `String "999" ]
        "validation_error" "policy_rejection";
      check_failure "wrong channel type" [ "channel_id", `Int 123 ]
        "validation_error" "policy_rejection";
      write_file path "{";
      check_failure "unreadable binding" [] "internal_error" "runtime_failure")

(* keeper_surface_read mode=thread, surface=slack. Everything below is refused
   before a channel is chosen, a token is read or Slack is called, so no
   binding store, token file or network is involved. *)
let test_slack_thread_read_refuses_bad_input_before_any_io () =
  with_exec_fixture
    "keeper_surface_read_slack_thread_validation"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let run ?(mode = "thread") fields =
        Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
          ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
          ~args:(`Assoc (("mode", `String mode) :: fields))
      in
      let check_refused ?mode label fields =
        let result = run ?mode fields in
        let code =
          Yojson.Safe.Util.(member "error_code" (parse_json result.raw_output) |> to_string)
        in
        check string (label ^ " code") "validation_error" code;
        match result.disposition with
        | Tool_result.Failed class_ ->
          check string (label ^ " class") "policy_rejection"
            (Tool_result.tool_failure_class_to_string class_)
        | Tool_result.Completed () | Tool_result.Deferred () ->
          fail (label ^ " unexpectedly completed")
      in
      let slack = "surface", `String "slack" in
      let ts = "thread_ts", `String "1700000000.000100" in
      check_refused "wrong surface" [ "surface", `String "discord"; ts ];
      check_refused "no surface" [ ts ];
      check_refused "no thread_ts" [ slack ];
      check_refused "thread_ts not a string" [ slack; "thread_ts", `Int 1 ];
      check_refused "thread_ts not a ts" [ slack; "thread_ts", `String "yesterday" ];
      check_refused "empty cursor" [ slack; ts; "cursor", `String "" ];
      let refuses = check_refused ~mode:"file" in
      let fields = [slack; "channel_id", `String "C1"; "message_id", `String "1700000000.000101"] in
      let id = "file_id", `String "F1" in
      refuses "missing file" (ts :: fields);
      refuses "missing root" (id :: fields);
      refuses "file URL is not an ID" (("file_id", `String "https://example.invalid/") :: ts :: fields);
      refuses "no extra fetch target" (("url", `String "private") :: id :: ts :: fields);
      refuses "poster flag is boolean" (("video_poster", `String "true") :: id :: ts :: fields);
      refuses "poster flag is not nullable" (("video_poster", `Null) :: id :: ts :: fields);
      check_refused ~mode:"local" "poster requires a file" [slack; "video_poster", `Bool true];
      refuses "ambiguous ID" (id :: id :: ts :: fields);
      refuses "cannot name a future root"
        (("thread_ts", `String "1700000002.000100") :: id :: fields);
      let discord = ["surface", `String "discord"; "channel_id", `String "1";
                     "message_id", `String "2"] in
      refuses "Slack ID on Discord" (id :: discord);
      refuses "Discord snowflake overflow" (("file_id", `String "18446744073709551616") :: discord);
      refuses "Slack thread on Discord" (ts :: ("file_id", `String "3") :: discord))

(* mode=emojis is served by the surface it names. Both are refused before a
   binding store, a token or the network is asked. *)
let test_emoji_read_goes_to_the_surface_it_names () =
  with_exec_fixture
    "keeper_surface_read_emojis_by_surface"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let refusal surface =
        let result =
          Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
            ~continuation_channel:None ~config ~meta ~principal:Outside_text_laws.Nobody
            ~args:
              (`Assoc [ "mode", `String "emojis"; "surface", `String surface; "query", `Int 1 ])
        in
        Yojson.Safe.Util.(member "message" (parse_json result.raw_output) |> to_string)
      in
      check string "slack reads the query" "query must be a string" (refusal "slack");
      check string "a surface without emojis"
        "mode='emojis' requires surface='slack' or surface='discord'" (refusal "dashboard"))

(* mode=messages is served by the surface it names, as mode=emojis is: a
   Slack channel's read refuses its own bad input, and a surface with no
   channel to read is refused. Neither asks a binding store, a token or the
   network. *)
let test_messages_read_goes_to_the_surface_it_names () =
  with_exec_fixture
    "keeper_surface_read_messages_by_surface"
    (fun ~config ~meta ~publication_recovery:_ ~ctx_work:_ ->
      let refusal fields =
        let result =
          Masc.Keeper_surface_read_tool.handle_surface_read_with_outcome
            ~continuation_channel:None ~config ~meta
            ~principal:Outside_text_laws.Nobody
            ~args:(`Assoc (("mode", `String "messages") :: fields))
        in
        Yojson.Safe.Util.(member "message" (parse_json result.raw_output) |> to_string)
      in
      check string "slack reads the cursor"
        "cursor must not be empty; leave it out to read the first page"
        (refusal [ "surface", `String "slack"; "cursor", `String "" ]);
      check string "slack reads the limit" "limit must be an integer"
        (refusal [ "surface", `String "slack"; "limit", `String "20" ]);
      check string "a surface without channels"
        "mode='messages' requires surface='slack' or surface='discord'"
        (refusal [ "surface", `String "dashboard" ]))

let test_slack_thread_read_rest_errors_map_to_codes () =
  let module Rest = Slack_rest_client in
  List.iter
    (fun (label, error, expected) ->
      check string label expected
        (Tool_args.error_code_to_string
           (Masc.Keeper_slack_thread_read.error_code_of_rest_error error)))
    [ ( "network"
      , Rest.Network
          (Masc_http_client.Request_failed
             (Masc_http_client.Pool.Exchange_failed "dns"))
      , "external_service_unavailable" )
    ; "HTTP 429", Rest.Http_status { code = 429; body = "" }, "rate_limited"
    ; "HTTP 500", Rest.Http_status { code = 500; body = "" }, "external_service_unavailable"
    ; "access withdrawn", Rest.Delivery_withdrawn, "precondition_failed"
    ; "Slack refusal", Rest.refusal_of_code "not_in_channel", "precondition_failed"
    ; "unusable response", Rest.Other "body", "internal_error"
    ]

let test_invalid_surface_post_input_stays_correction_capable () =
  with_exec_fixture
    ~bind_eio_context:true
    "surface_post_invalid_input"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let surface_post = terminal_surface_post bundle.tools in
       (match
          Agent_core.Tool.execute
            surface_post
            (`Assoc
               [ "surface", `String "dashboard"
               ; "content", `String ""
               ])
        with
        | Error _ -> ()
        | Ok _ -> fail "handler-level invalid terminal input unexpectedly succeeded");
       (match bundle.terminal_effect_state () with
        | Masc.Keeper_tools_agent_core.Terminal_effect_open -> ()
        | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
          fail "invalid terminal input unexpectedly deferred a tool result"
        | Masc.Keeper_tools_agent_core.External_effect_deferred ->
          fail "invalid terminal input unexpectedly deferred an external effect"
        | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
          fail "invalid terminal input completed the terminal effect"
        | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
          fail "invalid terminal input poisoned the terminal effect");
       (match
          Agent_core.Tool.execute
            surface_post
            (`Assoc
               [ "surface", `String "dashboard"
               ; "content", `String "corrected terminal delivery"
               ])
        with
        | Ok _ -> ()
        | Error error ->
          failf "corrected terminal input failed: %s" error.Agent_core.Types.message);
       (match bundle.terminal_effect_state () with
        | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ -> ()
        | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
          fail "corrected terminal input left the terminal effect open"
        | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
          fail "corrected terminal input unexpectedly deferred a tool result"
        | Masc.Keeper_tools_agent_core.External_effect_deferred ->
          fail "corrected terminal input unexpectedly deferred an external effect"
        | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ ->
          fail "corrected terminal input failed the terminal effect");
       let chat_path =
         Filename.concat
           (Filename.concat
              (Common.masc_dir_from_base_path ~base_path:config.base_path)
              "keeper_chat")
           (meta.name ^ ".jsonl")
       in
       Unix.unlink chat_path;
       Unix.mkdir chat_path 0o755;
       (match
          Agent_core.Tool.execute
            surface_post
            (`Assoc
               [ "surface", `String "dashboard"
               ; "content", `String "later terminal failure"
               ])
        with
        | Error _ -> ()
        | Ok _ -> fail "forced later terminal failure unexpectedly succeeded");
       match bundle.terminal_effect_state () with
       | Masc.Keeper_tools_agent_core.Terminal_effect_failed _ -> ()
       | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
         fail "later failure reopened the completed terminal effect"
       | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
         fail "later failure unexpectedly became a generic defer"
       | Masc.Keeper_tools_agent_core.External_effect_deferred ->
         fail "later failure unexpectedly became an external defer"
        | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
         fail "later failure was hidden by the completed terminal effect")
;;

let test_surface_post_append_failure_does_not_complete_terminal_effect () =
  with_exec_fixture
    ~bind_eio_context:true
    "surface_post_append_failure"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
       let chat_path =
         Filename.concat
           (Filename.concat
              (Common.masc_dir_from_base_path ~base_path:config.base_path)
              "keeper_chat")
           (meta.name ^ ".jsonl")
       in
       mkdir_p (Filename.dirname chat_path);
       Unix.mkdir chat_path 0o755;
       let bundle =
         Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
           ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
           ~config
           ~meta
           ~publication_recovery
           ~ctx_snapshot:ctx_work
           ()
       in
       let surface_post =
         match find_tool_by_name bundle.tools "keeper_surface_post" with
         | Some tool -> tool
         | None -> fail "keeper_surface_post missing from Keeper tool bundle"
       in
       let chat_broadcast_count = ref 0 in
       let subscriber_id = "surface-post-append-failure" in
       Masc.Sse.subscribe_external ~may_read:(fun _ -> true)
         ~id:subscriber_id
         ~callback:(fun (ev : Masc.Sse.external_event) ->
            let event = ev.Masc.Sse.ext_frame in
           if String_util.contains_substring event "\"type\":\"keeper_chat_appended\""
           then incr chat_broadcast_count)
         ();
       Fun.protect
         ~finally:(fun () -> Masc.Sse.unsubscribe_external subscriber_id)
         (fun () ->
            let result =
              Agent_core.Tool.execute
                surface_post
                (`Assoc
                   [ "surface", `String "dashboard"
                   ; "content", `String "must remain undelivered"
                   ])
            in
            (match result with
             | Error error ->
               check bool
                 "append failure is an Agent Core runtime error"
                 true
                 (error.Agent_core.Types.error_class
                  = Some Agent_core.Types.Unknown);
               let error_detail =
                 Yojson.Safe.Util.
                   (parse_json error.Agent_core.Types.message
                    |> member "error"
                    |> to_string)
               in
               check bool
                 "raw append failure retains the exact full chat target"
                 true
                 (String_util.contains_substring error_detail chat_path);
               (* The diagnostic above keeps the coordinate, so the redaction
                  that guards what leaves the workspace has to still bite on an
                  absolute path token: that is the half this change must not
                  weaken. *)
               check bool
                 "an absolute server path token is still redacted"
                 true
                 (String_util.contains_substring
                    (Keeper_request_failure.sanitize_person_text
                       ("durable append failed argument=\"" ^ chat_path ^ "\""))
                    "[REDACTED_PATH]")
             | Ok _ -> fail "durable dashboard append failure became Completed");
            check int
              "failed append emits no keeper chat broadcast"
              0
              !chat_broadcast_count;
            let terminal_state = bundle.terminal_effect_state () in
            (match terminal_state with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool
                 "terminal failure retains the runtime failure class"
                 true
                 (failure.failure_class = Tool_result.Runtime_failure);
               check bool
                 "terminal failure retains unknown effect outcome"
                 true
                 (failure.effect_disposition
                  = Tool_result.Effect_outcome_unknown);
               check bool
                 "terminal failure retains the exact full chat target"
                 true
                 (match failure.detail with
                  | Keeper_terminal_effect_detail.Tool_failed { message; _ } ->
                    String_util.contains_substring message chat_path
                  | _ -> false)
             | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
               fail "failed surface delivery left the terminal effect open"
             | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
               fail "failed surface delivery became a generic defer"
             | Masc.Keeper_tools_agent_core.External_effect_deferred ->
               fail "failed surface delivery became an external defer"
       | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
               fail "failed surface delivery set terminal completion");
            let first_terminal_failure =
              match terminal_state with
              | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure -> failure
              | Masc.Keeper_tools_agent_core.Terminal_effect_open
              | Masc.Keeper_tools_agent_core.Deferred_tool_result
              | Masc.Keeper_tools_agent_core.External_effect_deferred
             | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
                fail "failed surface delivery lost its terminal failure"
            in
            Unix.rmdir chat_path;
            (match
               Agent_core.Tool.execute
                 surface_post
                 (`Assoc
                    [ "surface", `String "dashboard"
                    ; "content", `String "later successful delivery"
                    ])
             with
             | Ok _ -> ()
             | Error error ->
               failf
                 "later successful terminal call failed: %s"
                 error.Agent_core.Types.message);
            (match bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool
                 "first terminal failure is not overwritten"
                 true
                 (failure = first_terminal_failure)
             | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
               fail "later success reopened the failed terminal effect"
             | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
               fail "later success changed failure into a generic defer"
             | Masc.Keeper_tools_agent_core.External_effect_deferred ->
               fail "later success changed failure into an external defer"
             | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
               fail "later success overwrote the failed terminal effect");
            Unix.unlink chat_path;
            Unix.mkdir chat_path 0o755;
            let runtime_bundle =
              Masc.Keeper_tools_agent_core_bundle.For_testing.make_tool_bundle
                ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
                ~config
                ~meta
                ~publication_recovery
                ~ctx_snapshot:ctx_work
                ()
            in
            let broadcasts_before_runtime_failure = !chat_broadcast_count in
            let runtime_error, provider_call_count =
              with_openai_tool_call_server
                ~tool_name:"keeper_surface_post"
                ~tool_input:
                  (`Assoc
                     [ "surface", `String "dashboard"
                     ; "content", `String "must remain undelivered"
                     ])
              @@ fun ~sw ~net ~base_url ->
              let provider_cfg =
                Llm_provider.Provider_config.make
                  ~kind:Llm_provider.Provider_config.OpenAI_compat
                  ~model_id:"surface-post-failure-model"
                  ~base_url
                  ~api_key:"test-key"
                  ~request_path:"/chat/completions"
                  ~tool_stream:false
                  ()
              in
              let runtime_config =
                Runtime_agent.default_config ~media_store:(Agent_core.History.Memory_store.create ())
                  ~name:"surface-post-failure-runtime"
                  ~provider_cfg
                  ~system_prompt:"Deliver the requested dashboard reply."
                  ~tools:runtime_bundle.tools
              in
              match
                Runtime_agent.run_blocks
                  ~sw
                  ~net
                  ~config:runtime_config
                  ~cooperative_yield_probe:(fun _boundary ->
                    Masc.Keeper_agent_run.terminal_effect_boundary_decision
                      (runtime_bundle.terminal_effect_state ()))
                  ~execution_capture:(Runtime_agent.execution_capture runtime_config)
                  [ Agent_core.Types.Text "deliver the dashboard reply" ]
                |> Result.map_error Runtime_agent.run_failure_error
              with
              | Error error -> error
              | Ok _ -> fail "terminal failure reached ordinary provider completion"
            in
            check int
              "terminal failure makes exactly one provider call"
              1
              provider_call_count;
            (match
               Keeper_internal_error.classify_masc_internal_error runtime_error
             with
             | Some
                 (Keeper_internal_error.Terminal_effect_failed
                    { failure_class = Tool_result.Runtime_failure
                    ; effect_disposition = Tool_result.Effect_outcome_unknown
                    ; detail =
                        Keeper_terminal_effect_detail.Agent_core_terminal_effect { detail }
                    }) ->
               (* The provider loop fails the terminal tool inside Agent Core
                  before the boundary probe runs, so the runtime error carries
                  Agent Core's detail rather than the bundle's own. *)
               check bool
                 "Runtime_agent error retains the exact full chat target"
                 true
                 (String_util.contains_substring detail chat_path)
             | Some other ->
               failf
                 "Runtime_agent returned %s instead of an Agent Core terminal effect failure"
                 (match Keeper_internal_error.summary_of_masc_internal_error other with
                  | Some summary -> summary
                  | None -> Keeper_internal_error.kind_of_masc_internal_error other)
             | None -> fail "Runtime_agent flattened the typed terminal failure");
            (* The run's error keeps Agent Core's effect disposition and takes
               the bundle's class and detail, which name the tool's own
               failure rather than its result text. *)
            (match
               Keeper_internal_error.classify_masc_internal_error
                 (Masc.Keeper_agent_run.terminal_effect_failure_error
                    runtime_error
                    (runtime_bundle.terminal_effect_state ()))
             with
             | Some
                 (Keeper_internal_error.Terminal_effect_failed
                    { failure_class = Tool_result.Runtime_failure
                    ; effect_disposition = Tool_result.Effect_outcome_unknown
                    ; detail = Keeper_terminal_effect_detail.Tool_failed { message; _ }
                    }) ->
               check bool
                 "the run error's typed detail retains the exact full chat target"
                 true
                 (String_util.contains_substring message chat_path)
             | Some other ->
               failf
                 "the run error became %s instead of the bundle's typed terminal failure"
                 (match Keeper_internal_error.summary_of_masc_internal_error other with
                  | Some summary -> summary
                  | None -> Keeper_internal_error.kind_of_masc_internal_error other)
             | None -> fail "the run error lost its terminal failure");
            (match runtime_bundle.terminal_effect_state () with
             | Masc.Keeper_tools_agent_core.Terminal_effect_failed failure ->
               check bool
                 "runtime terminal state retains Runtime_failure"
                 true
                 (failure.failure_class = Tool_result.Runtime_failure);
               check bool
                 "runtime terminal state retains unknown effect outcome"
                 true
                 (failure.effect_disposition
                  = Tool_result.Effect_outcome_unknown);
               check bool
                 "runtime terminal state retains the exact full chat target"
                 true
                 (match failure.detail with
                  | Keeper_terminal_effect_detail.Tool_failed { message; _ } ->
                    String_util.contains_substring message chat_path
                  | _ -> false)
             | Masc.Keeper_tools_agent_core.Terminal_effect_open ->
               fail "runtime terminal failure was not recorded"
             | Masc.Keeper_tools_agent_core.Deferred_tool_result ->
               fail "runtime terminal failure became a generic defer"
             | Masc.Keeper_tools_agent_core.External_effect_deferred ->
               fail "runtime terminal failure became an external defer"
             | Masc.Keeper_tools_agent_core.Terminal_effect_completed _ ->
               fail "runtime terminal failure became completion");
            check int
              "runtime failure emits no keeper chat broadcast"
              broadcasts_before_runtime_failure
              !chat_broadcast_count;
            let exact_route =
              Keeper_runtime_failure_route.route_of_error
                ~boundary:Keeper_runtime_failure_route.Agent_core_execution
                runtime_error
            in
             (match exact_route with
             | Keeper_runtime_failure_route.Exhausted_visible_alive
                 { terminal =
                     Keeper_runtime_failure_route.Terminal_effect_runtime_failure } ->
               ()
             | _ -> fail "typed terminal failure did not reach its exact route");
            let transient_terminal_error =
              Keeper_internal_error.core_error_of_masc_internal_error
                (Keeper_internal_error.Terminal_effect_failed
                   { failure_class = Tool_result.Dependency_unavailable
                   ; effect_disposition = Tool_result.Effect_outcome_unknown
                   ; detail =
                       Keeper_terminal_effect_detail.Tool_failed
                         { internal_tool_name = "keeper_surface_post"
                         ; message = "unknown transient terminal effect"
                         }
                   })
            in
            (match
               Keeper_runtime_failure_route.route_of_error
                 ~boundary:Keeper_runtime_failure_route.Agent_core_execution
                 transient_terminal_error
             with
             | Keeper_runtime_failure_route.Exhausted_visible_alive
                 { terminal =
                     Keeper_runtime_failure_route.Terminal_effect_dependency_unavailable } ->
               ()
             | Keeper_runtime_failure_route.Retry_after_observed _ ->
               fail "unknown transient terminal effect was requeued"
             | _ -> fail "unknown transient terminal effect lost its exact route");
            (* A settlement assertion used to close this case: a failed
               terminal delivery must not Ack the source lease. #25969 replaced
               claim/settle with peek/ack, so nothing computes a settlement and
               "do not acknowledge" is expressed by not calling [ack_pending].
               The exact-route assertions above still cover the classification
               this case exists for. See #25980. *)
            ()))
;;

let suites =
  [ ( "surface reads and posts"
    , [ test_case "surface Read rejects duplicate dispatch fields" `Quick
        test_surface_read_rejects_duplicate_dispatch_fields
      ; test_case "Discord local read survives inbox failure" `Quick
        test_discord_surface_read_remains_available_during_inbox_failure
      ; test_case "Discord surface Read preserves REST failure causes" `Quick
        test_discord_surface_read_rest_failure_causes
      ; test_case "Discord live reads use the current recipient" `Quick
        test_discord_read_follows_the_recipient
      ; test_case "Discord surface Read selects typed channel causes" `Quick
        test_discord_surface_read_channel_selection_causes
      ; test_case "Slack thread Read refuses bad input before any I/O" `Quick
        test_slack_thread_read_refuses_bad_input_before_any_io
      ; test_case "emoji Read goes to the surface it names" `Quick
        test_emoji_read_goes_to_the_surface_it_names
      ; test_case "messages are read from the surface they name" `Quick
        test_messages_read_goes_to_the_surface_it_names
      ; test_case "Slack thread Read maps REST errors to tool error codes" `Quick
        test_slack_thread_read_rest_errors_map_to_codes
      ; test_case "Discord server lists join ids and names" `Quick
        test_discord_server_lists_join_ids_and_names
      ; test_case "Discord live messages and quotes share visibility" `Quick
        test_discord_history_reads_the_visible_body
      ; test_case "a live Discord read names its writers" `Quick
        test_discord_live_read_names_its_writers
      ; test_case "invalid surface input stays correction-capable" `Quick
        test_invalid_surface_post_input_stays_correction_capable
      ; test_case "surface append failure is not terminal completion" `Quick
        test_surface_post_append_failure_does_not_complete_terminal_effect
      ] )
  ]
