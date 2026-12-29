open Alcotest
open Test_keeper_surface_post_fixture

module SP = Masc.Keeper_surface_post

(* ── thread_ts / blocks tool args ───────────────────────────────── *)

let block ?(block_type = "section") () =
  `Assoc [ ("type", `String block_type)
         ; ("text", `Assoc ["type", `String "plain_text"; "text", `String "t"]) ]

let test_thread_ts_args_decode () =
  check (result (option string) string) "absent decodes to None" (Ok None)
    (SP.thread_ts_of_args ~surface:"slack" (`Assoc []));
  check (result (option string) string) "value decodes trimmed"
    (Ok (Some "1755134336.123456"))
    (SP.thread_ts_of_args ~surface:"slack"
       (`Assoc [ ("thread_ts", `String " 1755134336.123456 ") ]));
  (match
     SP.thread_ts_of_args ~surface:"slack"
       (`Assoc [ ("thread_ts", `String "  ") ])
   with
   | Error _ -> ()
   | Ok _ -> fail "blank thread_ts was accepted");
  (match
     SP.thread_ts_of_args ~surface:"discord"
       (`Assoc [ ("thread_ts", `String "1755134336.123456") ])
   with
   | Error _ -> ()
   | Ok _ -> fail "thread_ts on a non-Slack surface was accepted");
  match
    SP.thread_ts_of_args ~surface:"slack" (`Assoc [ ("thread_ts", `Int 3) ])
  with
  | Error _ -> ()
  | Ok _ -> fail "non-string thread_ts was accepted"

let test_reply_to_message_id_args_decode () =
  let decode ?(surface = "discord") value =
    SP.reply_to_message_id_of_args ~surface (`Assoc [ "reply_to_message_id", value ])
  in
  check (result (option string) string) "a message id"
    (Ok (Some "400000000000000001")) (decode (`String "400000000000000001"));
  check (result (option string) string) "absent" (Ok None)
    (SP.reply_to_message_id_of_args ~surface:"discord" (`Assoc []));
  List.iter
    (fun (label, outcome) ->
       match outcome with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was accepted"))
    [ "a Slack reply", decode ~surface:"slack" (`String "400000000000000001")
    ; "a non-numeric id", decode (`String "message-1")
    ; "a number", decode (`Int 4)
    ]

let test_reaction_args_and_approved_input () =
  let module Reaction = Masc.Keeper_surface_reaction in
  let message = "message_id", `String "400000000000000001" in
  let request fields =
    Reaction.request_of_args (`Assoc (("surface", `String "discord") :: fields))
  in
  (match request [ message; "emoji", `String "<:ship_it:500000000000000005>" ] with
   | Ok (Reaction.Discord_request { channel_id = None; emoji; _ }) ->
     check string "server emoji" "ship_it:500000000000000005"
       (Discord_rest_client.reaction_emoji_to_string emoji)
   | Ok _ | Error _ -> fail "expected a server emoji request");
  List.iter
    (fun (label, fields) ->
       match request fields with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was accepted"))
    [ "a shortcode", [ message; "emoji", `String ":thumbsup:" ]
    ; "a word", [ message; "emoji", `String "thumbsup" ]
    ; "a Korean word", [ message; "emoji", `String "좋아요" ]
    ; "two emoji", [ message; "emoji", `String "👍 👀" ]
    ; "adjacent emoji", [ message; "emoji", `String "👍👀" ]
    ; "a dangling joiner", [ message; "emoji", `String "👩\u{200d}" ]
    ; "a partial flag", [ message; "emoji", `String "🇰" ]
    ; "a missing tag end", [ message; "emoji", `String "🏴\u{e0067}" ]
    ; "tags on an ordinary icon", [ message; "emoji", `String "🖇\u{e0067}\u{e007f}" ]
    ; "a joiner before a flag", [ message; "emoji", `String "👍\u{200d}🇰🇷" ]
    ; "a misplaced skin tone", [ message; "emoji", `String "🍏🏿" ]
    ; "a number without a keycap", [ message; "emoji", `String "1" ]
    ; "a noncanonical custom ID", [ message; "emoji", `String "wave:0042" ]
    ; "no emoji", [ message ]
    ; "a number", [ message; "emoji", `Int 4 ]
    ; "a non-numeric message", [ "message_id", `String "message-1"; "emoji", `String "👍" ]
    ];
  let fields ?(connector = "discord") ?(emoji = "👍") () =
    [ "connector", `String connector
    ; "channel_id", `String "300000000000000003"
    ; "message_id", `String "400000000000000001"
    ; "emoji", `String emoji
    ]
  in
  List.iter
    (fun emoji ->
      match Reaction.of_gate_input (`Assoc (fields ~emoji ())) with
      | Ok reaction ->
        let wire = Reaction.gate_input reaction in
        check string "one approved emoji" emoji Yojson.Safe.Util.(wire |> member "emoji" |> to_string)
      | Error detail -> fail detail)
    [ "❤️"; "🇰🇷"; "1️⃣"; "👩🏾‍💻"; "👨‍👩‍👧‍👦"; "🏴\u{e0067}\u{e0062}\u{e0065}\u{e006e}\u{e0067}\u{e007f}" ];
  let approved = `Assoc (fields ()) in
  (match Reaction.of_gate_input approved with
   | Ok reaction ->
     check string "approved input round trip" (Yojson.Safe.to_string approved)
       (Yojson.Safe.to_string (Reaction.gate_input reaction))
   | Error detail -> fail detail);
  List.iter
    (fun (label, input) ->
       match Reaction.of_gate_input (`Assoc input) with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was replayed"))
    [ "an extra field", ("note", `String "x") :: fields ()
    ; "two adjacent reactions", fields ~emoji:"👍👀" ()
    ; "a non-canonical emoji", fields ~emoji:"<:ship_it:500000000000000005>" ()
    ; "another connector", fields ~connector:"telegram" ()
    ];
  check bool "the host replays an approved reaction" true
    (Masc.Keeper_gate.replayable_operation Masc.Keeper_gate.connector_reaction_gate_operation
     = Some Masc.Keeper_gate.Replay_connector_reaction)

let test_thread_args_and_approved_input () =
  let module Thread = Masc.Keeper_surface_thread in
  let message = "message_id", `String "400000000000000001" in
  let request fields = Thread.request_of_args (`Assoc fields) in
  (match request [ message; "name", `String "  설계 논의 " ] with
   | Ok { Thread.channel_id = None; name; _ } ->
     check string "trimmed name" "설계 논의"
       (Discord_rest_client.thread_name_to_string name)
   | Ok _ | Error _ -> fail "expected a thread request");
  List.iter
    (fun (label, fields) ->
       match request fields with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was accepted"))
    [ "no name", [ message ]
    ; "a blank name", [ message; "name", `String "   " ]
    ; "a long name", [ message; "name", `String (String.make 101 'a') ]
    ; "a non-numeric message", [ "message_id", `String "m-1"; "name", `String "x" ]
    ];
  let fields ?(connector = "discord") ?(name = "설계") () =
    [ "connector", `String connector
    ; "channel_id", `String "300000000000000003"
    ; "message_id", `String "400000000000000001"
    ; "name", `String name
    ]
  in
  let approved = `Assoc (fields ()) in
  (match Thread.of_gate_input approved with
   | Ok thread ->
     check string "approved input round trip" (Yojson.Safe.to_string approved)
       (Yojson.Safe.to_string (Thread.gate_input thread))
   | Error detail -> fail detail);
  List.iter
    (fun (label, input) ->
       match Thread.of_gate_input (`Assoc input) with
       | Error _ -> ()
       | Ok _ -> fail (label ^ " was replayed"))
    [ "an extra field", ("note", `String "x") :: fields ()
    ; "an untrimmed name", fields ~name:" 설계" ()
    ; "another connector", fields ~connector:"slack" ()
    ];
  check bool "the host replays an approved thread" true
    (Masc.Keeper_gate.replayable_operation Masc.Keeper_gate.connector_thread_gate_operation
     = Some Masc.Keeper_gate.Replay_connector_thread)

(* A binding covers its channel's threads, so a post can address a thread the
   Keeper just started; a thread of another channel stays refused. *)
let test_a_bound_channels_thread_takes_a_post () =
  let resolve parent =
    resolve ~surface:"discord" ~channel_id:(Some "900")
      ~discord_thread_parent:(fun channel_id ->
        if String.equal channel_id "900" then parent else None)
      ~bound_discord_channels:[ "100" ] ()
  in
  (match resolve (Some "100") with
   | Ok (SP.To_discord { channel_id }) -> check string "the thread" "900" channel_id
   | Ok _ | Error _ -> fail "a thread of the bound channel was refused");
  (match resolve (Some "200") with
   | Error _ -> ()
   | Ok _ -> fail "a thread of another channel was accepted");
  match resolve None with
  | Error _ -> ()
  | Ok _ -> fail "an unknown channel was accepted"

(* Two channels are bound, so a reaction without channel_id resolves only
   through the conversation in hand: a thread under a bound channel. The gate
   is Manual, so an accepted reaction waits there instead of reaching Discord. *)
let test_reaction_channel_comes_from_the_conversation () =
  let base_path = Filename.temp_dir "surface-react-" "" in
  let bindings = discord_bindings_file ~base_path in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "reaction-test"));
       Fs_compat.save_file bindings
         (discord_channel_bindings_json
            [ "123456789012345678", "alice"; "223456789012345678", "alice" ]);
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       (match Masc.Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match Masc.Keeper_approval_queue.install_persistence ~base_path with
        | Ok (_ : Masc.Keeper_approval_queue_result.install_report) -> ()
        | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let react ?continuation_channel fields =
         Masc.Keeper_surface_react_tool.handle_surface_react_with_outcome ~config ~meta
           ?continuation_channel
           ~args:
             (`Assoc
                ([ "surface", `String "discord"
                 ; "message_id", `String "400000000000000001"
                 ; "emoji", `String "👀"
                 ]
                 @ fields))
           ()
       in
       let refused label ~reason (result : Masc.Keeper_tool_execution.t) =
         (match result.disposition, result.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            failf "%s: not refused before any effect: %s" label result.raw_output);
         check bool (label ^ ": refused by that check") true
           (Astring.String.is_infix ~affix:reason result.raw_output)
       in
       let waits label (result : Masc.Keeper_tool_execution.t) =
         match result.disposition with
         | Tool_result.Deferred () -> ()
         | Tool_result.Completed () | Tool_result.Failed _ ->
           failf "%s did not wait at the gate: %s" label result.raw_output
       in
       refused "no conversation" ~reason:"channel_id is required" (react []);
       refused "an unbound channel" ~reason:"is not bound to keeper"
         (react [ "channel_id", `String "999999999999999999" ]);
       let thread =
         Keeper_continuation_channel.discord
           ~guild_id:(Some "523456789012345678")
           ~channel_id:"323456789012345678"
           ~parent_channel_id:(Some "123456789012345678")
           ~thread_id:(Some "323456789012345678")
           ~user_id:"623456789012345678"
           ()
         |> Result.get_ok
       in
       (* The approval queue holds the channel that was chosen, so a reaction
          in a thread that pinned its parent would show here. *)
       let pending () =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok entries -> entries
       in
       let queued_channel entry =
         Yojson.Safe.Util.(entry |> member "input" |> member "channel_id" |> to_string)
       in
       let queued_channels () =
         List.map queued_channel (pending ()) |> List.sort String.compare
       in
       waits "a reaction in the conversation's thread"
         (react ~continuation_channel:thread []);
       check (list string) "the thread is the queued channel" [ "323456789012345678" ]
         (queued_channels ());
       waits "a reaction in a bound channel"
         (react [ "channel_id", `String "223456789012345678" ]);
       check (list string) "each reaction keeps its own channel"
         [ "223456789012345678"; "323456789012345678" ]
         (queued_channels ());
       (* A thread starts from a message in a bound channel, never inside the
          thread the conversation is in. *)
       let start ?continuation_channel fields =
         Masc.Keeper_surface_thread_tool.handle_surface_start_thread_with_outcome ~config
           ~meta ~release_post:no_answer_cable ?continuation_channel
           ~args:
             (`Assoc
                ([ "message_id", `String "400000000000000001"
                 ; "name", `String "설계 논의"
                 ]
                 @ fields))
           ()
       in
       refused "a thread inside the conversation's thread"
         ~reason:"cannot start inside a thread"
         (start ~continuation_channel:thread []);
       waits "a thread in a bound channel"
         (start [ "channel_id", `String "223456789012345678" ]);
       (* A thread the gateway registered under a bound channel takes a post,
          and no thread starts inside it. *)
       let registered = "723456789012345678" in
       let before_registration =
         Keeper_continuation_channel.discord
           ~guild_id:(Some "523456789012345678") ~channel_id:registered
           ~parent_channel_id:None ~thread_id:None ~user_id:"623456789012345678" ()
         |> Result.get_ok
       in
       Channel_gate_discord_state.register_thread ~thread_id:registered
         ~parent_channel_id:"223456789012345678";
       Fun.protect
         ~finally:(fun () ->
           Channel_gate_discord_state.unregister_thread ~thread_id:registered)
         (fun () ->
            waits "a reaction in the newly registered thread"
              (react ~continuation_channel:before_registration []);
            let entry = List.find (fun entry -> queued_channel entry = registered) (pending ()) in
            let route = Yojson.Safe.Util.member "continuation_channel" entry
                        |> Keeper_continuation_channel.of_yojson |> Result.get_ok in
            check bool "the approval keeps the learned parent" true
              (route = Keeper_continuation_channel.discord_thread_parent before_registration
                         ~parent_channel_id:"223456789012345678");
            waits "a post into a registered thread"
              (Masc.Keeper_surface_post_tool.surface_post_with_outcome ~config
                 ~meta ~release_post:no_answer_cable
                 ~args:
                   (`Assoc
                      [ "surface", `String "discord"
                      ; "channel_id", `String registered
                      ; "content", `String "새 thread 첫 글"
                      ])
                 ());
            refused "a thread inside a registered thread"
              ~reason:"cannot start inside a thread"
              (start [ "channel_id", `String registered ]));
       let thread_summaries =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok entries ->
           List.filter_map
             (fun entry ->
                Yojson.Safe.Util.(
                  entry |> member "input" |> member "name" |> to_string_option))
             entries
       in
       check (list string) "the queued thread keeps its name" [ "설계 논의" ]
         thread_summaries;
       (* The binding is read again when an approved reaction runs. *)
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let approved_reaction channel_id =
         match
           Masc.Keeper_surface_reaction.of_gate_input
             (`Assoc
                [ "connector", `String "discord"
                ; "channel_id", `String channel_id
                ; "message_id", `String "400000000000000001"
                ; "emoji", `String "👀"
                ])
         with
         | Ok reaction -> reaction
         | Error detail -> fail detail
       in
       let module State = Channel_gate_discord_state in
       let module Rest = Discord_rest_client in
       State.register_thread ~thread_id:registered ~parent_channel_id:"223456789012345678";
       Fun.protect ~finally:(fun () -> State.unregister_thread ~thread_id:registered) (fun () ->
         let attempts = ref 0 in
         let discord_react ~authorize ~channel_id ~message_id:_ ~emoji:_ =
           check string "the reaction goes to the thread" registered (Rest.snowflake_to_string channel_id);
           Rest.with_rate_limit_wait ~authorize ~clock:(Eio.Stdenv.clock env) (fun () ->
             incr attempts;
             (* Both parents belong to alice. A retry must still keep the first one. *)
             State.register_thread ~thread_id:registered ~parent_channel_id:"123456789012345678";
             Error (Rest.Rate_limited { request_id = "first"; retry_after_sec = 0. }))
           |> Result.map_error (fun error -> State.Rest_error error)
         in
         let replay =
           Masc.Keeper_surface_react_tool.replay_connector_reaction_with_sender
             ~config ~meta ~continuation_channel:before_registration ~discord_react
             (approved_reaction registered)
         in
         check int "the learned parent authorizes only the first attempt" 1 !attempts;
         (match replay.disposition, replay.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            fail "the conflicting parent did not withdraw the retry before sending"));
       let approved = approved_reaction "123456789012345678" in
       Fs_compat.save_file bindings
         (discord_channel_bindings_json [ "223456789012345678", "alice" ]);
       refused "a channel unbound since approval" ~reason:"is not bound to keeper"
         (Masc.Keeper_surface_react_tool.replay_connector_reaction_with_outcome
            ~config ~meta approved);
       let approved_thread =
         match
           Masc.Keeper_surface_thread.of_gate_input
             (`Assoc
                [ "connector", `String "discord"
                ; "channel_id", `String "123456789012345678"
                ; "message_id", `String "400000000000000001"
                ; "name", `String "설계"
                ])
         with
         | Ok thread -> thread
         | Error detail -> fail detail
       in
       check string "the approval line shows the name as written"
         "discord 123456789012345678 start thread \"설계\" from message 400000000000000001"
         (Masc.Keeper_surface_thread.call_summary approved_thread);
       refused "a thread channel unbound since approval" ~reason:"is not bound to keeper"
         (Masc.Keeper_surface_thread_tool.replay_connector_thread_with_outcome
            ~config ~meta ~release_post:no_answer_cable approved_thread))

(* reactions.add through the Keeper's own app (RFC
   a-keeper-has-its-own-slack-app §3.6): a Slack reaction reaches any channel
   or DM id the app belongs to, and Slack enforces membership. The gate is
   Manual, so an accepted reaction waits there and names exactly the channel,
   message and emoji Slack will receive. *)
let test_slack_reaction_goes_through_the_keepers_own_app () =
  let base_path = Filename.temp_dir "surface-react-slack-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "reaction-test"));
       let meta =
         match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "alice" ]) with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       (match Masc.Keeper_meta_store.replace_snapshot config meta with
        | Ok () -> ()
        | Error detail -> fail detail);
       (match Masc.Keeper_approval_queue.install_persistence ~base_path with
        | Ok (_ : Masc.Keeper_approval_queue_result.install_report) -> ()
        | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ "alice", Slack_apps.Starting { bot_token = "own-alice" } ];
       let bot : Slack_app.bot_identity =
         { bot_user_id = "UOWNBOT1"; team_id = "T123"; bot_app_id = "AOWNAPP1"; bot_name = None; team_name = None }
       in
       (match Slack_apps.claim_keeper_hello ~keeper_name:"alice" ~bot ~app_id:(Some bot.bot_app_id) with
        | Ok () -> ()
        | Error (_ : Slack_app.identity_rejection) -> fail "the hello did not open alice's app");
       let dm_turn =
         match
           Keeper_continuation_channel.slack_direct_message ~sender_team_id:None
             ~direct_messages_team_id:"T123" ~team_id:(Some "T123") ~channel_id:"D777"
             ~thread_ts:None ~user_id:"U1"
         with
         | Ok channel -> channel
         | Error detail -> fail detail
       in
       let react ?continuation_channel ?(surface = "slack") fields =
         Masc.Keeper_surface_react_tool.handle_surface_react_with_outcome ~config ~meta
           ?continuation_channel
           ~args:
             (`Assoc
                ([ "surface", `String surface
                 ; "message_id", `String "1712345678.000100"
                 ; "emoji", `String ":thumbsup:"
                 ]
                 @ fields))
           ()
       in
       let refused label ~reason (result : Masc.Keeper_tool_execution.t) =
         (match result.disposition, result.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            failf "%s: not refused before any effect: %s" label result.raw_output);
         check bool (label ^ ": refused by that check") true
           (Astring.String.is_infix ~affix:reason result.raw_output)
       in
       let waits label (result : Masc.Keeper_tool_execution.t) =
         match result.disposition with
         | Tool_result.Deferred () -> ()
         | Tool_result.Completed () | Tool_result.Failed _ ->
           failf "%s did not wait at the gate: %s" label result.raw_output
       in
       let queued () =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok entries ->
           List.sort String.compare
             (List.map
                (fun entry -> Yojson.Safe.to_string (Yojson.Safe.Util.member "input" entry))
                entries)
       in
       let input channel_id =
         Yojson.Safe.to_string
           (`Assoc
              [ "connector", `String "slack"
              ; "channel_id", `String channel_id
              ; "message_id", `String "1712345678.000100"
              ; "emoji", `String "thumbsup"
              ])
       in
       waits "a reaction in the DM this turn came from" (react ~continuation_channel:dm_turn []);
       check (list string) "the DM, the ts and the emoji name wait for approval"
         [ input "D777" ] (queued ());
       waits "a channel the app is in" (react [ "channel_id", `String "C123" ]);
       check (list string) "each reaction keeps its own channel"
         [ input "C123"; input "D777" ] (queued ());
       refused "a channel name" ~reason:"is not a Slack channel or DM id"
         (react [ "channel_id", `String "#general" ]);
       refused "no channel and no conversation" ~reason:"channel_id is required"
         (react []);
       refused "a surface without reactions" ~reason:"takes no reaction"
         (react ~surface:"telegram" []);
       (* The app is read again when an approved reaction runs. *)
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let approved =
         match Masc.Keeper_surface_reaction.of_gate_input (Yojson.Safe.from_string (input "D777")) with
         | Ok reaction -> reaction
         | Error detail -> fail detail
       in
       (* The app is live, but this DM has no verified sender team. Both
          approved operations reach the transport's pre-send check. *)
       let withdrawn label (result : Masc.Keeper_tool_execution.t) =
         match result.disposition, result.failure_effect_disposition with
         | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
         | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
           failf "%s was not recorded as unsent: %s" label result.raw_output
       in
       withdrawn "reaction"
         (Masc.Keeper_surface_react_tool.replay_connector_reaction_with_outcome
            ~config ~meta ~continuation_channel:dm_turn approved);
       withdrawn "session close"
         (Masc.Keeper_surface_slack_session_tool.replay_connector_slack_session_with_outcome
            ~config ~meta ~release_post:no_answer_cable ~continuation_channel:dm_turn
            { channel_id = "D777"; thread_ts = "1712345678.000100"; action = Close });
       Slack_apps.set_keeper_apps ~folder_problems:[] [];
       refused "an approved reaction of a Keeper whose app is gone"
         ~reason:"no Slack app of its own"
         (Masc.Keeper_surface_react_tool.replay_connector_reaction_with_outcome ~config ~meta
            ~continuation_channel:dm_turn approved))

let test_approved_components () =
  let module Replay = Masc.Keeper_connector_post_replay in
  let links = Yojson.Safe.from_string
    {|{"type":1,"components":[
       {"type":2,"style":5,"emoji":{"name":"👩🏾‍💻","id":null},"url":"https://example.org/team"},
       {"type":25,"groups":[{"components":[
         {"type":26,"style":3,"label":"출시","emoji":{"id":"42","name":"ship_it","animated":true},
          "url":"https://example.org/release"}]}]}]}|}
  in
  let components text = `List [ Discord_components.display text; links ] in
  let content = "요약" in
  let fields = [ "components", components "비공개" ] in
  let decode ?(surface = "discord") ?(question = false)
      ?(files = SP.Text_only) ?(redact = Fun.id) fields =
    Replay.discord_document_of_args ~surface ~content ~question ~mention_user_ids:[]
      ~files ~redact (`Assoc fields)
  in
  let refuse label result = check bool label true (Result.is_error result) in
  refuse "Slack uses blocks" (decode ~surface:"slack" fields);
  refuse "host controls cannot be overridden" (decode ~question:true fields);
  refuse "no voice components" (decode ~files:(SP.Voice_message (digest 'a')) fields);
  refuse "no duplicate input" (decode (fields @ fields));
  refuse "only MASC sets flags" (decode [ "flags", `Int 0 ]);
  refuse "redaction cannot invalidate layout" (decode ~redact:(fun _ -> `List []) fields);
  let document = match decode ~redact:(fun _ -> components "공개") fields with
    | Ok (Some document) -> document
    | Ok None -> fail "lost the presentation"
    | Error detail -> fail detail
  in
  let input = Replay.connector_post_gate_input ~connector:"discord" ~channel_id:"42"
    ~content ~mention_user_ids:[] ~document () in
  check bool "only the redacted component goes for approval" true
    (Yojson.Safe.Util.member "components" input = components "공개");
  let decode = Replay.connector_post_replay_of_gate_input in
  (match decode input with
   | Ok (Replay.Replay_discord_post { document = Some from_gate; _ }) ->
     check string "same body" "요약\n\n공개" (Discord_document.text from_gate);
     let wire =
       match Discord_document.fields from_gate ~uploads:[] with
       | Ok fields -> `Assoc fields
       | Error detail -> fail detail
     in
     let open Yojson.Safe.Util in
     let controls = wire |> member "components" |> index 2 |> member "components" in
     let button = controls |> index 0 in
     let item = controls |> index 1 |> member "groups" |> index 0 |> member "components" |> index 0 in
     check string "button emoji" "👩🏾‍💻" (button |> member "emoji" |> member "name" |> to_string);
     check string "link destination" "https://example.org/team" (button |> member "url" |> to_string);
     check string "menu emoji ID" "42" (item |> member "emoji" |> member "id" |> to_string);
     check bool "animated menu icon" true (item |> member "emoji" |> member "animated" |> to_bool)
   | Ok _ -> fail "approved input lost the document"
   | Error detail -> fail detail);
  let changed value =
    `Assoc (("components", value) :: List.remove_assoc "components" (Yojson.Safe.Util.to_assoc input))
  in
  let control = Yojson.Safe.from_string
    {|[{"type":1,"components":[{"type":2,"style":1,"label":"click","custom_id":"submit"}]}]|} in
  refuse "approved controls still need a host question" (decode (changed control));
  let hidden_control = Yojson.Safe.from_string
    {|[{"type":1,"components":[{"type":2,"style":5,"url":"https://example.org/",
       "emoji":{"name":"🎉","custom_id":"submit"}}]}]|} in
  refuse "no callbacks inside an approved emoji" (decode (changed hidden_control));
  refuse "file must be approved" (decode (changed (`List [Discord_components.file ~url:"attachment://a"])))
;;

(* The approved input is what the replay sends after approval: the files a
   post names survive it in order, a voice message stays a voice message, and
   a text-only post's input has no file keys at all. *)
let test_approved_discord_input_carries_reply () =
  let input =
    Masc.Keeper_connector_post_replay.connector_post_gate_input
      ~connector:"discord" ~channel_id:"123" ~content:"네"
      ~mention_user_ids:[] ~reply_to_message_id:"400000000000000001" ()
  in
  match Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input input with
  | Ok
      (Masc.Keeper_connector_post_replay.Replay_discord_post { reply_to_message_id; _ })
    ->
    check (option string) "the approved reply target is replayed"
      (Some "400000000000000001") reply_to_message_id
  | Ok _ -> fail "a Discord post decoded as another connector"
  | Error detail -> fail detail

(* Exercise the examples the built-in Skill actually ships, through the
   same Markdown parser, post validation and approval replay as a Keeper. *)
let test_shipped_slack_block_examples () =
  let module Replay = Masc.Keeper_connector_post_replay in
  let guide =
    match Embedded_skills.read "slack-keeper/references/blocks.md" with
    | Some text -> text
    | None -> fail "the shipped Slack Skill has no block guide"
  in
  let examples =
    Masc.Keeper_chat_blocks.parse_text_to_blocks guide
    |> List.filter_map (function
      | Masc.Keeper_chat_blocks.Code { cap = Some "json"; source = Some body; _ } -> Some body
      | _ -> None)
  in
  if examples = [] then fail "the Slack Skill gave no usable JSON examples";
  List.iteri (fun i example ->
    let expect = function
      | Ok result -> result
      | Error detail -> failf "Slack example %d: %s" (i + 1) detail
    in
    let blocks = expect (posted_blocks (Yojson.Safe.from_string example |> Yojson.Safe.Util.to_list)) in
    let mention_user_ids = expect (SP.slack_mention_targets ~mention_user_ids:[] blocks) in
    let approved = Replay.connector_post_gate_input ~connector:"slack" ~channel_id:"CDOCS"
        ~content:"Example" ~mention_user_ids ~blocks () in
    match expect (Replay.connector_post_replay_of_gate_input approved) with
    | Replay.Replay_slack_post post ->
      check bool "a reader can see the approved content" true
        (post.blocks = blocks && String.trim (Slack_block_text.document post.blocks) <> "")
    | _ -> fail "a Slack example replayed on another service") examples
;;

let test_blocks_args_decode () =
  check bool "absent decodes to None" true
    (SP.blocks_of_args ~surface:"slack" (`Assoc []) = Ok None);
  (match
     SP.blocks_of_args ~surface:"slack"
       (`Assoc [ ("blocks", `List [ block () ]) ])
   with
   | Ok (Some [ _ ]) -> ()
   | Ok _ | Error _ -> fail "one valid block was rejected");
  (match
     SP.blocks_of_args ~surface:"discord"
       (`Assoc [ ("blocks", `List [ block () ]) ])
   with
   | Error _ -> ()
   | Ok _ -> fail "blocks on a non-Slack surface were accepted");
  (match
     SP.blocks_of_args ~surface:"slack" (`Assoc [ ("blocks", `List []) ])
   with
   | Error _ -> ()
   | Ok _ -> fail "empty blocks array was accepted");
  (match posted_blocks [ `String "not-a-block" ] with
   | Error _ -> ()
   | Ok _ -> fail "non-object block was accepted");
  (match posted_blocks [ `Assoc [ ("text", `String "x") ] ] with
   | Error _ -> ()
   | Ok _ -> fail "block without a type member was accepted");
  match posted_blocks (List.init (SP.max_rich_blocks + 1) (fun _ -> block ())) with
  | Error _ -> ()
  | Ok _ -> fail "more than max_rich_blocks blocks were accepted"

(* A template becomes blocks where [blocks] is read, so masking, the limits and
   the approval that follow see one shape. *)
let test_template_args_become_blocks () =
  let decode ?(surface = "slack") fields = SP.blocks_of_args ~surface (`Assoc fields) in
  let template id = "template", `String id in
  let values fields =
    "values", `Assoc (List.map (fun (name, text) -> name, `String text) fields)
  in
  let whole = values [ "title", "배포 끝"; "detail", "샌드박스 2에 올렸어요" ] in
  (match decode [ template "notification"; whole ] with
   | Ok (Some blocks) ->
     check (list string) "the optional footer that was left out has no block"
       [ "header"; "section" ]
       (List.map (fun block -> Yojson.Safe.Util.(to_string (member "type" block))) blocks)
   | Ok None -> fail "the template was not read"
   | Error message -> fail message);
  List.iter
    (fun (label, decoded) -> check bool label true (Result.is_error decoded))
    [ "a missing value", decode [ template "notification"; values [ "title", "배포 끝" ] ]
    ; "an unknown template", decode [ template "no_such"; whole ]
    ; "a template without values", decode [ template "notification" ]
    ; "values without a template", decode [ whole ]
    ; ( "a template beside blocks"
      , decode [ template "notification"; whole; "blocks", `List [ block () ] ] )
    ; ( "a template outside Slack"
      , decode ~surface:"discord" [ template "notification"; whole ] )
    ]

(* A question button under words the Keeper chose would record an answer to a
   question its reader never saw. *)
let test_nested_block_limits_and_replay () =
  let module R = Masc.Keeper_connector_post_replay in
  let direct = posted_blocks in
  let replay ?ask_id ?(mention_user_ids = []) ?(content = "분기 매출") blocks =
    R.connector_post_gate_input ~connector:"slack" ~channel_id:"CFILES" ~content
      ~mention_user_ids ?ask_id ~blocks ()
    |> R.connector_post_replay_of_gate_input in
  let container children =
    `Assoc ["type", `String "container";
            "title", `Assoc ["type", `String "plain_text"; "text", `String "결과"];
            "child_blocks", `List children] in
  let divider = block ~block_type:"divider" () in
  let rich = Yojson.Safe.from_string {|{"type":"rich_text","elements":[
    {"type":"rich_text_section","elements":[{"type":"user","user_id":"U1"},
     {"type":"text","text":"example <@U3>"},{"type":"usergroup","usergroup_id":"S1"}]}]}|} in
  let calls = [container [rich; Yojson.Safe.from_string {|{"type":"section","text":
     {"type":"mrkdwn","text":"<@U1> linked <@W2>"}}|}]] in
  let targets = SP.slack_mention_targets ~mention_user_ids:["U1"] calls in
  check (result (list string) string) "one recipient set for approval"
    (Ok ["S1"; "U1"; "W2"]) targets;
  check bool "approved recipients must include every called account" true
    (Result.is_error (replay ~mention_user_ids:["U1"] calls));
  check bool "exact recipients replay" true
    (Result.is_ok (replay ~mention_user_ids:(Result.get_ok targets) calls));
  let content = "check <!subteam^S1|@dev> with <@W2>" in
  check bool "replay checks the fallback even without a block recipient" true
    (Result.is_error (replay ~content ~mention_user_ids:["W2"] [divider]));
  check bool "a complete prose roster can replay" true
    (Result.is_ok (replay ~content ~mention_user_ids:["S1"; "W2"] [divider]));
  let members = List.init SP.max_user_mentions (fun i -> "U" ^ string_of_int (100 + i)) in
  check bool "the recipient cap spans content and blocks" true
    (Result.is_error (SP.slack_mention_targets ~mention_user_ids:members calls));
  let full = List.init (SP.max_rich_blocks - 2) (fun _ -> divider) @ [container [divider]] in
  let over = divider :: full in
  let same name expected blocks =
    check bool (name ^ " direct") expected (Result.is_ok (direct blocks));
    check bool (name ^ " approval replay") expected (Result.is_ok (replay blocks)) in
  let element kind fields = `Assoc (("type", `String kind) :: fields) in
  let panel controls = [element "context_actions" ["elements", `List controls]] in
  let label text = element "plain_text" ["text", `String text] in
  let choice text = `Assoc ["text", label text; "value", `String "<@U9>"] in
  let feedback = element "feedback_buttons"
      ["positive_button", choice "Helpful"; "negative_button", choice "Unhelpful";
       "disabled", `Bool true; "disabled_reason", label "Voting closed"] in
  let icon = element "icon_button"
      ["icon", `String "trash"; "text", label "Remove"; "value", `String "not for readers";
       "visible_to_user_ids", `List [`String "U1"]] in
  let pair = panel [feedback; icon] in
  same "only the two documented context controls" true pair;
  check string "keep the control labels without callback data" "Helpful\n\nUnhelpful\n\nRemove"
    (Slack_block_text.document pair);
  same "a missing feedback choice" false
    (panel [element "feedback_buttons" ["positive_button", choice "Yes"]]);
  same "only a trash icon is supported" false
    (panel [element "icon_button" ["icon", `String "other"; "text", label "Other"]]);
  same "the context panel holds five controls" true (panel (List.init 5 (fun _ -> icon)));
  same "the sixth control is refused" false (panel (List.init 6 (fun _ -> icon)));
  let misplaced = panel [icon; element "button" ["text", label "Open"]] in
  same "a normal button cannot be a context control" false misplaced;
  (match direct misplaced with
   | Error reason ->
     check bool "the repair points at the element" true
       (String_util.contains_substring reason "blocks[0].elements[1].type")
   | Ok _ -> fail "a normal button reached context_actions");
  same "a feedback control belongs under context_actions" false
    [element "actions" ["elements", `List [feedback]]];
  let input widget = [element "input" ["label", label "Date"; "element", widget]] in
  same "an input label with a date picker" true (input (element "datepicker" []));
  same "file input requires a modal" false (input (element "file_input" []));
  let action widget = [element "actions" ["elements", `List [widget]]] in
  let accessory widget = [element "section" ["text", label "Review"; "accessory", widget]] in
  let menu_text = element "mrkdwn" ["text", `String "*Launch*"] in
  let offered text = `Assoc ["text", text; "value", `String "launch"] in
  let choices count = `List (List.init count (fun i ->
    let value = Int.to_string (succ i) in `Assoc ["text", label value; "value", `String value])) in
  let menu = element "static_select" ["options", choices 2] in
  List.iter (fun place ->
    same "the three interactive slots accept a menu" true (place menu);
    same "reject a control unknown to Block Kit" false (place (element "surprise" [])))
    [input; action; accessory];
  same "a menu cannot omit its options" false (action (element "multi_static_select" []));
  let group = `Assoc ["label", label "Plan"; "options", choices 2] in
  let grouped = ["option_groups", `List [group]] in
  same "a group supplies its own choices" true (action (element "multi_static_select" grouped));
  same "a static menu cannot contain groups and plain options" false
    (action (element "static_select" (("options", choices 2) :: grouped)));
  same "the maximum static menu" true (action (element "static_select" ["options", choices 100]));
  same "oversized static menu" false (action (element "static_select" ["options", choices 101]));
  let styled = ["options", `List [offered menu_text]] in
  same "radio labels accept mrkdwn" true (input (element "radio_buttons" styled));
  same "select labels are plain" false (input (element "static_select" styled));
  same "checkbox limit" false (accessory (element "checkboxes" ["options", choices 11]));
  same "overflow accepts five" true (accessory (element "overflow" ["options", choices 5]));
  same "overflow limit" false (action (element "overflow" ["options", choices 6]));
  same "overflow does not collect input" false (input (element "overflow" ["options", choices 2]));
  let linked = ["options", `List [`Assoc ["text", label "Docs"; "value", `String "a";
                                          "url", `String "https://example.org/docs"]]] in
  same "only overflow options can open a link" true (action (element "overflow" linked));
  same "an input choice cannot open a link" false (input (element "radio_buttons" linked));
  let plain = element "plain_text_input" [] in
  same "plain text belongs to input" true (input plain);
  same "plain text cannot be a section accessory" false (accessory plain);
  same "plain text is not an action" false (action plain);
  same "a number states whether decimals are permitted" false (input (element "number_input" []));
  same "an integer input" true (input (element "number_input" ["is_decimal_allowed", `Bool false]));
  same "datetime picker in actions" true (action (element "datetimepicker" []));
  same "datetime picker outside actions or input" false (accessory (element "datetimepicker" []));
  same "a rich text field has a named action and typed initial content" true
    (input (element "rich_text_input" ["action_id", `String "note"; "initial_value", rich]));
  same "malformed rich text field" false
    (input (element "rich_text_input" ["action_id", `String "note"; "initial_value", label "note"]));
  let workflow url =
    element "workflow_button" ["text", label "Open"; "action_id", `String "launch-flow";
      "workflow", `Assoc ["trigger", `Assoc ["url", `String url]]] in
  same "workflow uses a link trigger" true
    (accessory (workflow "https://slack.com/shortcuts/Ft123/example"));
  same "an invalid trigger" false (action (workflow "local"));
  same "a workflow button is not an input" false
    (input (workflow "https://slack.com/shortcuts/Ft123/example"));
  same "an input label cannot be mrkdwn" false
    [element "input" ["label", element "mrkdwn" ["text", `String "Date"];
                      "element", element "datepicker" []]];
  same "exact fit" true full;
  same "nested overflow" false over;
  let layout fallback =
    [`Assoc ["type", `String "layout"; "label", `String "results"; "fallback", fallback;
             "rows", `List [`Assoc ["items", `List [`Assoc ["block", divider]]]]]] in
  same "stable fallback" true (layout (`List [divider]));
  same "malformed fallback" false (layout (`String "summary"));
  same "unsupported fallback" false (layout (`List [container [divider]]));
  same "invalid container title" false
    [`Assoc ["type", `String "container"; "title", `Assoc ["type", `String "mrkdwn"; "text", `String "title"];
             "child_blocks", `List [divider]]];
  let controls id =
    let button = `Assoc ["type", `String "button"; "action_id", `String id;
                         "text", `Assoc ["type", `String "plain_text"; "text", `String "Go"]] in
    [container [`Assoc ["type", `String "actions"; "elements", `List [button]]]] in
  let ask_id = "ask0123456789abcdef" in
  let question = controls (Slack_ask_choice.action_id 1) in
  check bool "no custom question" true (Result.is_error (direct question));
  check bool "no custom question on replay" true (Result.is_error (replay question));
  List.iter (fun id ->
    let blocks = controls id in
    check bool "native control is reserved" true (Result.is_error (direct blocks));
    check bool "replay cannot introduce a native control" true (Result.is_error (replay blocks));
    check bool "an ask cannot become a tool approval" true (Result.is_error (replay ~ask_id blocks)))
    [Slack_feedback.action_id; Slack_tool_approval.approve_action_id; Slack_tool_approval.deny_action_id]

let test_blocks_args_refuse_question_buttons () =
  let button action_id =
    `Assoc
      [ "type", `String "button"
      ; "action_id", `String action_id
      ; "text", `Assoc [ "type", `String "plain_text"; "text", `String "yes" ]
      ] in
  let section_with_accessory accessory =
    `Assoc
      [ "type", `String "section"
      ; "text", `Assoc [ "type", `String "mrkdwn"; "text", `String "Meet at three?" ]
      ; "accessory", accessory
      ] in
  let actions elements =
    `Assoc [ "type", `String "actions"; "elements", `List elements ] in
  let decode = posted_blocks in
  let reserved = Slack_ask_choice.action_id in
  List.iter
    (fun (place, blocks) ->
       match decode blocks with
       | Error message ->
         check bool (place ^ ": the refusal names the block and the tool to use") true
           (String_util.contains_substring message "blocks[1]"
            && String_util.contains_substring message "masc_ask")
       | Ok _ -> fail (place ^ ": a question button was accepted"))
    [ "in an actions block", [ block (); actions [ button "open_link"; button (reserved 2) ] ]
    ; "as a section accessory", [ block (); section_with_accessory (button (reserved 1)) ]
    ; ( "under a repeated key"
      , [ block ()
        ; `Assoc
            [ "type", `String "actions"
            ; "elements", `List []
            ; "elements", `List [ button (reserved Slack_ask_choice.max_choices) ]
            ] ] )
    ];
  match decode [ actions [ button "open_link" ]; section_with_accessory (button "masc_ask") ] with
  | Ok [ _; _ ] -> ()
  | Ok _ | Error _ -> fail "a button of the Keeper's own was refused"

let test_question_button_positions_round_trip () =
  let position = option int in
  List.iter
    (fun n ->
       check position (string_of_int n) (Some n)
         (Slack_ask_choice.position_of_action_id (Slack_ask_choice.action_id n)))
    (List.init Slack_ask_choice.max_choices succ);
  List.iter
    (fun text -> check position text None (Slack_ask_choice.position_of_action_id text))
    [ ""; "masc_ask_choice"; "masc_ask_choice:"; "masc_ask_choice:0"; "masc_ask_choice:01"
    ; "masc_ask_choice:0x1"; "masc_ask_choice:1 "
    ; Slack_ask_choice.action_id (Slack_ask_choice.max_choices + 1)
    ]

let suites =
  [ ( "thread and blocks args"
    , [ test_case "thread_ts decode closes its domain" `Quick
            test_thread_ts_args_decode
      ; test_case "the shipped Slack examples survive approval" `Quick
        test_shipped_slack_block_examples
      ; test_case "blocks decode closes its domain" `Quick
            test_blocks_args_decode
      ; test_case "a template becomes blocks or is refused" `Quick
            test_template_args_become_blocks
      ; test_case "nested blocks and reserved controls on replay" `Quick
            test_nested_block_limits_and_replay
      ; test_case "blocks cannot carry question buttons" `Quick
            test_blocks_args_refuse_question_buttons
      ; test_case "question button positions round trip" `Quick
            test_question_button_positions_round_trip
      ; test_case "reply_to_message_id decode closes its domain" `Quick
            test_reply_to_message_id_args_decode
      ; test_case "reaction arguments and approved input" `Quick
            test_reaction_args_and_approved_input
      ; test_case "thread args and approved input" `Quick
            test_thread_args_and_approved_input
      ; test_case "a bound channel's thread takes a post" `Quick
            test_a_bound_channels_thread_takes_a_post
      ; test_case "a reaction channel comes from the conversation" `Quick
            test_reaction_channel_comes_from_the_conversation
      ; test_case "a Slack reaction goes through the Keeper's own app" `Quick
            test_slack_reaction_goes_through_the_keepers_own_app
      ; test_case "approved Discord input carries a reply target" `Quick
            test_approved_discord_input_carries_reply
      ; test_case "Discord presentation cannot issue decisions on replay" `Quick
            test_approved_components
      ; test_case "Discord presentation approval, replay and activity" `Quick
            (staged_post ~rich:true)
      ] )
  ]
