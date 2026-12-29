open Alcotest
open Test_keeper_surface_post_fixture

module Store = Masc.Keeper_chat_store
module SP = Masc.Keeper_surface_post
module Uploads = Masc.Keeper_post_uploads

(* ── append_assistant_message_result ────────────────────────────── *)

let with_temp_base_dir f =
  let dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "surface-post-%d" (Unix.getpid ()))
  in
  let masc = Filename.concat dir ".masc" in
  let keeper_chat = Filename.concat masc "keeper_chat" in
  List.iter
    (fun d -> if not (Sys.file_exists d) then Unix.mkdir d 0o755)
    [ dir; masc; keeper_chat ];
  Fun.protect
    ~finally:(fun () ->
      Array.iter
        (fun f -> try Sys.remove (Filename.concat keeper_chat f) with _ -> ())
        (try Sys.readdir keeper_chat with Sys_error _ -> [||]))
    (fun () -> f dir)

let test_assistant_message_persists_with_typed_surface () =
  with_temp_base_dir (fun base_dir ->
      Store.append_assistant_message_result ~base_dir ~keeper_name:"post-keeper"
        ~content:"keeper-initiated hello"
        ~surface:
          (Masc.Surface_ref.Discord
             {
               guild_id = None;
               channel_id = "chan-1";
               channel_name = None;
               parent_channel_id = None;
               thread_id = None;
             })
        () |> Result.get_ok |> ignore;
      let messages = Store.load ~base_dir ~keeper_name:"post-keeper" in
      check int "one line" 1 (List.length messages);
      let m = List.hd messages in
      check string "role" "assistant" (Store.Role.to_label m.Store.role);
      check string "content" "keeper-initiated hello" m.Store.content;
      check (option string)
        "surface-derived label"
        (Some "discord")
        (Option.map Masc.Surface_ref.lane_label m.Store.surface);
      check bool "no speaker on keeper output" true (m.Store.speaker = None))

let test_replay_connector_post_preserves_discord_and_slack_coordinates () =
  let base_path = Filename.temp_dir "surface-post-replay-coords-" "" in
  (* The cleanup calls [Channel_gate_discord_state.unregister_thread], which
     takes an [Eio.Mutex] (`use_rw`), so it must run while the Eio loop below is
     still alive. A [Fun.protect] outside [Eio_main.run] runs its [finally] once
     the loop has ended, and then the mutex raises
     `Fun.Finally_raised: Stdlib.Effect.Unhandled(Eio__core__Cancel.Get_context)`
     instead of the test's own result. *)
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () ->
      Channel_gate_discord_state.unregister_thread ~thread_id:"discord-thread-9";
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "replay-coords-test"));
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc
                [ "name", `String "replay-keeper"
                ; "always_allow", `Bool true
                ])
         with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       let discord_cont =
         Keeper_continuation_channel.discord
           ~guild_id:(Some "guild-42")
           ~channel_id:"discord-thread-9"
           ~parent_channel_id:(Some "discord-parent-3")
           ~thread_id:(Some "discord-thread-9")
           ~user_id:"100001"
           ()
         |> Result.get_ok
       in
       let discord_replay =
         Masc.Keeper_connector_post_replay.Replay_discord_post
           { input =
               `Assoc
                 [ "connector", `String "discord"
                 ; "channel_id", `String "discord-thread-9"
                 ; "content", `String "reply in discord thread"
                 ; "mention_user_ids", `List []
                 ]
           ; channel_id = "discord-thread-9"
           ; content = "reply in discord thread"
           ; mention_user_ids = []
           ; document = None
           ; files = SP.Text_only
           ; approved = Uploads.positional
           ; reply_to_message_id = None
           }
       in
       let discord_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments ~on_posted:_ ~on_file_post:_ ->
             check bool "text-only post sends no files" true (Option.is_none attachments);
             Ok "discord-msg-1")
           discord_replay
       in
       check bool "Discord replay completed" true
         (discord_result.disposition = Tool_result.Completed ());
       (* A post naming stored files sends their bytes under their stored
          names, in order; a post naming a missing file sends nothing. *)
       let store = Attachment_store.create ~base_path in
       let stored ~filename ~declared_mime bytes =
         match
           Attachment_store.put ~declared_mime ~filename
             ~origin:Attachment_store.Model_generated ~created_by:"replay-keeper"
             ~retention:Attachment_store.Durable store ~bytes
         with
         | Ok (meta : Attachment_store.meta) -> meta.sha256
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let png = stored ~filename:"cat.png" ~declared_mime:"image/png" tiny_png in
       let midi =
         stored ~filename:"riff.mid" ~declared_mime:"audio/midi" tiny_midi
       in
       let file_content =
         "악보와 그림이에요\n\n```chart\n{\"title\":\"속도\",\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n```"
       in
       let file_replay ?approved ?(content = "악보와 그림이에요") files =
         let input =
           Masc.Keeper_connector_post_replay.connector_post_gate_input
             ~connector:"discord" ~channel_id:"discord-thread-9"
             ~content ~mention_user_ids:[]
             ~reply_to_message_id:"400000000000000001"
             ~discord_files:files ?approved ()
         in
         match Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input input with
         | Ok replay -> replay
         | Error detail -> fail detail
       in
       let approved = Uploads.capture ~base_path ~redact:Fun.id [png; midi]
         |> Result.get_ok in
       let sent_names = ref None and chart_bytes = ref None in
       let file_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id ~mention_user_ids:_
               ~attachments ~on_posted:_ ~on_file_post ->
             check (option string) "the reply target reaches the send"
               (Some "400000000000000001") reply_to_message_id;
             (match attachments with
              | Some (Channel_gate_discord_state.Uploads (first, ([ _; chart ] as rest))) ->
                chart_bytes := Some (Discord_rest_client.upload_byte_size chart);
                sent_names :=
                  Some (List.map Discord_rest_client.upload_filename (first :: rest))
              | Some (Channel_gate_discord_state.Uploads _) ->
                fail "expected two stored files and a generated chart"
              | Some (Channel_gate_discord_state.Voice _) ->
                fail "a file post was sent as a voice message"
              | None -> fail "a file post was sent without its files");
             discord_file_sent ~on_file_post "2177")
           (file_replay ~approved ~content:file_content (SP.Files (png, [ midi ])))
       in
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~expected:"confirmed" ~count:3 ["2177"];
       check bool "file post completed" true
         (file_result.disposition = Tool_result.Completed ());
       check (option (list string)) "stored files sent by name, in order"
         (Some [ "cat.png"; "riff.mid"; "chart-1.png" ]) !sent_names;
       (* The conversation row keeps what went out beside the text, so the
          activity timeline can list the files with the post. *)
       let post_blocks =
         match
           Masc.Keeper_chat_store.load_all_result ~base_dir:base_path
             ~keeper_name:"replay-keeper"
         with
         | Error _ -> fail "the conversation is unreadable"
         | Ok rows ->
           (match
              List.find_opt (fun (row : Masc.Keeper_chat_store.chat_message) ->
                String.equal row.content file_content) rows
            with
            | Some row -> Option.value row.blocks ~default:[]
            | None -> fail "the post row is missing")
       in
       check bool "the post keeps its text ahead of the files" true
         (match post_blocks with Masc.Keeper_chat_blocks.Text _ :: _ -> true | _ -> false);
       let recorded =
         List.filter_map (fun block ->
           match block with
           | Masc.Keeper_chat_blocks.Attach attach ->
             Some (attach.name, attach.mime_type, attach.size_bytes, attach.src)
           | _ -> None)
           post_blocks
       in
       check (list (pair (pair string (option string)) (pair (option int) (option string))))
         "the post row lists the sent files"
         [ (("cat.png", Some "image/png"), (Some (String.length tiny_png), Some Attachment_store.(url_of_id (id_of_sha256 png))))
         ; (("riff.mid", Some "audio/midi"), (Some (String.length tiny_midi), Some Attachment_store.(url_of_id (id_of_sha256 midi))))
         ; (("chart-1.png", Some "image/png"), (!chart_bytes, None))
         ]
         (List.map (fun (name, mime, size, src) -> ((name, mime), (size, src))) recorded);
       (* A voice message that fails after its text: the text is in the
          channel, so the Keeper is told its id and the conversation records
          it. The seam stands in for Discord once the clip is made, and making
          a clip needs ffmpeg, which the runner lacks; the answer to this
          error does not depend on which attachments the seam is handed. *)
       let half_sent =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted ~on_file_post ->
             on_posted content;
             on_file_post Connector_laws.Share_unknown;
             let error = Discord_rest_client.Other
                 { request_id = ""; reason = "voice refused"; body_bytes = 0 } in
             on_file_post (Discord_rest_client.post_status (Error error));
             Error
               (Channel_gate_discord_state.Voice_failed_after_text
                  { text_message_id = "discord-text-7"
                  ; error = Channel_gate_discord_state.Rest_error error
                  }))
           (file_replay (SP.Files (png, [])))
       in
       (match half_sent.disposition, half_sent.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Effect_outcome_unknown -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          fail "a voice message that failed after its text is a partial post");
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~expected:"unconfirmed" ~count:1 [];
       check bool "the Keeper is told the text's id" true
         (Astring.String.is_infix ~affix:"discord-text-7" half_sent.raw_output);
       let first_chunk_only =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted ~on_file_post:_ ->
             on_posted "first";
             Error
               (Channel_gate_discord_state.Send_failed
                  (Channel_gate_discord_state.Partially_posted
                     { posted = "discord-chunk-1", []
                     ; error = Discord_rest_client.Network "timed out"
                     })))
           (file_replay (SP.Files (png, [])))
       in
       (match first_chunk_only.disposition, first_chunk_only.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Effect_outcome_unknown -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          fail "a post whose later chunk failed is not reported as applied");
       check bool "the Keeper is told which chunk is in the channel" true
         (Astring.String.is_infix ~affix:"discord-chunk-1" first_chunk_only.raw_output);
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~post_state:"unconfirmed" ~expected:"not_sent" ~count:1 [];
       let missing_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted:_ ~on_file_post:_ ->
             fail "a post naming a missing file reached Discord")
           (file_replay (SP.Files (png, [ digest 'a' ])))
       in
       let failed_before_effect (result : Masc.Keeper_tool_execution.t) =
         match result.disposition with
         | Tool_result.Failed _ ->
           result.failure_effect_disposition = Tool_result.Proven_pre_effect
         | Tool_result.Completed () | Tool_result.Deferred () -> false
       in
       check bool "missing file fails before any effect" true
         (failed_before_effect missing_result);
       (* MIDI is notes, not sound: a voice message naming it stops before
          ffmpeg runs or anything is sent. *)
       let midi_voice_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:discord_cont
           ~discord_send:(fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
               ~attachments:_ ~on_posted:_ ~on_file_post:_ ->
             fail "a MIDI voice message reached Discord")
           (file_replay (SP.Voice_message midi))
       in
       check bool "MIDI voice message fails before any effect" true
         (failed_before_effect midi_voice_result);
       assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
         ~expected:"not_sent" ~count:1 [];
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ meta.name, Slack_apps.Starting { bot_token = "own-replay" } ];
       (let bot : Slack_app.bot_identity =
          { bot_user_id = "UREPLAYBOT"; team_id = "T-SLACK-99"; bot_app_id = "AREPLAY1"
          ; bot_name = None; team_name = None }
        in
        match
          Slack_apps.claim_keeper_hello ~keeper_name:meta.name ~bot ~app_id:(Some bot.bot_app_id)
        with
        | Ok () -> ()
        | Error (_ : Slack_app.identity_rejection) -> fail "the hello did not open the app");
       let slack_cont =
         Keeper_continuation_channel.slack ~sender_team_id:None
           ~team_id:(Some "T-SLACK-77")
           ~channel_id:"CSLACK1"
           ~thread_ts:(Some "1700000000.000100")
           ~user_id:"U123ABC"
         |> Result.get_ok
       in
       let slack_replay =
         Masc.Keeper_connector_post_replay.Replay_slack_post
           { input =
               `Assoc
                 [ "connector", `String "slack"
                 ; "channel_id", `String "CSLACK1"
                 ; "thread_ts", `String "1700000000.000100"
                 ; "content", `String "reply in slack thread"
                 ; "blocks", `List []
                 ; "mention_user_ids", `List []
                 ]
           ; ask_id = None
           ; channel_id = "CSLACK1"
           ; thread_ts = Some "1700000000.000100"
           ; content = "reply in slack thread"
           ; blocks = []
           ; mention_user_ids = []
           ; files = SP.Slack_text_only
           ; approved = Uploads.positional
           }
       in
       let slack_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~continuation_channel:slack_cont
           ~slack_send:
             (fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
               Ok None)
           slack_replay
       in
       check bool "Slack replay completed" true
         (slack_result.disposition = Tool_result.Completed ());
       (* RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.1: the
          Keeper's tool result carries Slack's sentence, and only a refusal
          Slack says applied nothing is correctable in the same turn. The body
          is Slack's answer to an [alert] block, measured 2026-12-14. *)
       let refused_slack_post answer =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel:slack_cont
           ~slack_send:(fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
             match Gate_rest_json.parse ~context:"test" answer with
             | Ok json -> Error (Slack_rest_client.refusal_of_answer json)
             | Error message -> Alcotest.fail message)
           slack_replay
       in
       let sentence =
         "[ERROR] Block type is not supported in this container [json-pointer:/blocks/0]"
       in
       let invalid_blocks =
         refused_slack_post
           (Printf.sprintf
              {|{"ok":false,"error":"invalid_blocks","response_metadata":{"messages":[%S]}}|}
              sentence)
       in
       check bool "an invalid_blocks refusal fails before any effect" true
         (failed_before_effect invalid_blocks);
       check bool "the Keeper reads which block Slack refused" true
         (Astring.String.is_infix ~affix:sentence invalid_blocks.raw_output);
       let fatal = refused_slack_post {|{"ok":false,"error":"fatal_error"}|} in
       check bool "fatal_error may have posted, so its outcome is unknown" true
         (match fatal.disposition with
          | Tool_result.Failed _ ->
            fatal.failure_effect_disposition = Tool_result.Effect_outcome_unknown
          | Tool_result.Completed () | Tool_result.Deferred () -> false);
       let no_code = refused_slack_post {|{"ok":false}|} in
       check bool "an answer without Slack's code is no refusal, so its outcome is unknown"
         true
         (no_code.failure_effect_disposition = Tool_result.Effect_outcome_unknown);
       let module Activity = Masc.External_activity in
       let readers = Option.to_list (Activity.keeper meta.name) in
       (match Activity.page ~base_path ~readers ~before:None with
        | Error _ -> fail "could not read posted activity"
        | Ok page ->
            let open Yojson.Safe.Util in
            let tenants = page |> member "entries" |> to_list
              |> List.map (fun row -> row |> member "tenant_id" |> to_string_option)
              |> List.sort_uniq (Option.compare String.compare) in
            check (list (option string)) "posts retain the workspace in their continuation"
              [Some "T-SLACK-77"; Some "guild-42"] tenants);
       match Store.load ~base_dir:base_path ~keeper_name:meta.name with
       (* The text post, the file post, the text of the half-sent voice post,
          the chunk of the partly posted message and the Slack post each persist
          a row; the refused posts persist none. *)
       | [ discord_row; file_row; half_sent_row; first_chunk_row; slack_row ] ->
         check string "the partly posted message's row carries only that chunk"
           "first" first_chunk_row.content;
         check string "the file post's row keeps its source" file_content
           file_row.content;
         check string "the half-sent post's row carries the text in the channel"
           "악보와 그림이에요" half_sent_row.content;
         check (option string) "the half-sent post stays in the Discord conversation"
           (Some "discord:guild-42:channel:discord-thread-9")
           half_sent_row.conversation_id;
         check (option string) "the file post stays in the Discord conversation"
           (Some "discord:guild-42:channel:discord-thread-9")
           file_row.conversation_id;
         check (option string) "Discord conversation_id preserved"
           (Some "discord:guild-42:channel:discord-thread-9")
           discord_row.conversation_id;
         (match discord_row.surface with
          | Some
              (Masc.Surface_ref.Discord
                 { guild_id
                 ; channel_id
                 ; channel_name = _
                 ; parent_channel_id
                 ; thread_id
                 }) ->
            check (option string) "Discord guild_id" (Some "guild-42") guild_id;
            check string "Discord channel_id" "discord-thread-9" channel_id;
            check (option string) "Discord parent_channel_id"
              (Some "discord-parent-3") parent_channel_id;
            check (option string) "Discord thread_id"
              (Some "discord-thread-9") thread_id
          | _ -> fail "expected Discord surface on persisted row");
         check (option string) "Slack conversation_id preserved"
           (Some "slack:channel:CSLACK1")
           slack_row.conversation_id;
         check (option string) "acceptance without a message id never borrows the thread id"
           None slack_row.external_message_id;
         (match slack_row.surface with
          | Some
              (Masc.Surface_ref.Slack
                 { team_id; channel_id; channel_name = _; thread_ts }) ->
            check (option string) "Slack team_id" (Some "T-SLACK-77") team_id;
            check string "Slack channel_id" "CSLACK1" channel_id;
            check (option string) "Slack thread_ts"
              (Some "1700000000.000100") thread_ts
          | _ -> fail "expected Slack surface on persisted row")
       | rows ->
         failf "expected 5 persisted assistant rows, got %d" (List.length rows))

let test_registered_post_context () =
  let module Discord = Channel_gate_discord_state in
  let module Replay = Masc.Keeper_connector_post_replay in
  let module Attention = Masc.Keeper_external_attention in
  let module Activity = Masc.External_activity in
  let base_path = Filename.temp_dir "post-context-" "" in
  let keeper_name = "reporter" in
  let parent = "123456789012345678" and thread = "223456789012345678" in
  let unknown = "323456789012345678" and guild = "423456789012345678" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect ~finally:(fun () ->
    Discord.unregister_thread ~thread_id:thread;
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Fs_compat.remove_tree base_path) @@ fun () ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some "post-context"));
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "always_allow", `Bool true]) |> Result.get_ok in
  Fs_compat.save_file (discord_bindings_file ~base_path)
    (discord_channel_bindings_json [parent, keeper_name; unknown, keeper_name]);
  Discord.register_channel_guild ~channel_id:parent ~guild_id:guild |> Result.get_ok;
  Discord.register_thread ~thread_id:thread ~parent_channel_id:parent;
  let origin = Keeper_continuation_channel.discord ~guild_id:(Some "other")
      ~channel_id:"source" ~parent_channel_id:(Some "elsewhere") ~thread_id:(Some "source")
      ~user_id:"100001" () |> Result.get_ok in
  let post connector channel_id content ?continuation_channel ?discord_send ?slack_send ?blocks () =
    let input = Replay.connector_post_gate_input ~connector ~channel_id ~content ~mention_user_ids:[] ?blocks () in
    let replay = match Replay.connector_post_replay_of_gate_input input with
      | Ok value -> value | Error detail -> fail detail in
    let result = Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
        ~config ~meta ?continuation_channel ?discord_send ?slack_send replay in
    check bool content true (result.disposition = Tool_result.Completed ()) in
  let discord_send ~channel_id ~content:_ ~reply_to_message_id ~mention_user_ids:_ ~attachments:_
      ~on_posted:_ ~on_file_post:_ =
    check (option string) "no reply address from the source" None reply_to_message_id;
    Ok ("sent-" ^ channel_id) in
  let receive source_label conversation_id surface message_id content_preview =
    let item : Attention.item =
      { event_id = message_id; dedupe_key = message_id; keeper_name; source_label
      ; conversation = { conversation_id; surface }
      ; external_message = Some { surface; message_id; reply_to_message_id = None }
      ; actor = { actor_id = Some "U1"; display_name = None; authority = Store.External; account = None }
      ; urgency = Mention; content_preview; content_ref = None; received_at = 1.
      ; metadata = []; attachments = None } in
    (match Attention.record_original ~base_path item with
     | Ok (`Recorded _) -> ()
     | Ok (`Duplicate _) -> fail (content_preview ^ ": duplicate")
     | Error detail -> fail (content_preview ^ ": " ^ detail)) in
  let discord_surface channel_id parent_channel_id =
    Masc.Surface_ref.Discord { guild_id = Some guild; channel_id; channel_name = None
      ; parent_channel_id; thread_id = Option.map (fun _ -> channel_id) parent_channel_id } in
  let discord_id channel_id = Masc.Keeper_discord_conversation.id ~guild_id:(Some guild) ~channel_id in
  post "discord" parent "parent" ~continuation_channel:origin ~discord_send ();
  receive "discord" (discord_id parent) (discord_surface parent None) "msg-one" "parent answer";
  post "discord" thread "thread" ~discord_send ();
  receive "discord" (discord_id thread) (discord_surface thread (Some parent)) "msg-two" "thread answer";
  (* A previous post cannot supply the missing guild or convert an unknown
     channel into a direct message. *)
  Store.append_assistant_message_result ~base_dir:base_path ~keeper_name ~content:"old channel"
    ~surface:(discord_surface unknown (Some parent)) ~conversation_id:(discord_id unknown) () |> Result.get_ok |> ignore;
  post "discord" unknown "unknown" ~continuation_channel:origin ~discord_send ();
  let bot : Slack_app.bot_identity =
    { bot_user_id = "UREPORTER"; team_id = "TNEW"; bot_app_id = "AREPORTER"
    ; bot_name = None; team_name = None } in
  Slack_apps.set_keeper_apps ~folder_problems:[] [keeper_name, Slack_apps.Starting { bot_token = "local" }];
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) |> Result.get_ok;
  let slack_surface team_id thread_ts =
    Masc.Surface_ref.Slack { team_id = Some team_id; channel_id = "CTARGET"; thread_ts; channel_name = None } in
  Store.append_assistant_message_result ~base_dir:base_path ~keeper_name ~content:"old workspace"
    ~surface:(slack_surface "TOLD" None) ~conversation_id:"old" () |> Result.get_ok |> ignore;
  let continuation_channel =
    Keeper_continuation_channel.slack ~sender_team_id:(Some bot.team_id) ~team_id:(Some bot.team_id)
      ~channel_id:"CSOURCE" ~thread_ts:(Some "1600000000.000200") ~user_id:"U1" |> Result.get_ok in
  let root = "1700000000.000100" in
  let blocks = Masc.Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] "report" in
  post "slack" "CTARGET" "report" ~continuation_channel ~blocks
    ~slack_send:(fun ~thread_ts ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
      check (option string) "new root" None thread_ts;
      Ok (Some root)) ();
  receive "slack" "slack:channel:CTARGET" (slack_surface bot.team_id (Some root))
    "1700000000.000200" "report answer";
  let history = Store.load ~base_dir:base_path ~keeper_name in
  let conversation text =
    let row = List.find (fun (row : Store.chat_message) -> String.equal row.content text) history in
    row.conversation_id in
  check (list (option string)) "conversation ids use the current destination"
    [Some (discord_id parent); Some (discord_id thread); None; Some "slack:channel:CTARGET"]
    (List.map conversation ["parent"; "thread"; "unknown"; "report"]);
  let readers = Option.to_list (Activity.keeper keeper_name) in
  let open Yojson.Safe.Util in
  let rows = Activity.page ~base_path ~readers ~before:None |> Result.get_ok
    |> Masc.External_activity_message.enrich_page ~base_path |> member "entries" |> to_list in
  let entry text =
    match List.find_opt (fun row -> member "text" (member "message" row) = `String text) rows with
    | Some row -> row
    | None -> failf "missing activity for %s" text in
  let context text = entry text |> member "message" |> member "context" in
  let group tenant text =
    let answer = text ^ " answer" in
    let key text = entry text |> member "tenant_id" |> to_string, context text |> member "id" |> to_string in
    let writer text = entry text |> member "message" |> member "writer" |> to_string in
    check string "received at the target" tenant (fst (key answer));
    check (pair string string) "writers" ("keeper", "sender") (writer text, writer answer);
    check (pair string string) text (key answer) (key text) in
  group guild "parent";
  group guild "thread";
  group bot.team_id "report";
  check bool "a thread stays apart from the parent" true (context "thread" <> context "parent");
  check bool "an unknown channel stays ungrouped" true
    (member "tenant_id" (entry "unknown") = `Null && context "unknown" = `Null)
;;

(* A Keeper can queue a post to any valid Slack channel id while its own app
   is open, but Replay_slack_post re-validates the target after approval: a
   Keeper whose app is gone or not verified when the replay runs fails closed
   as Proven_pre_effect without invoking Slack HTTP. *)
let check_slack_post_receipts ~base_path ~config ~meta =
  let module Replay = Masc.Keeper_connector_post_replay in
  let module Keeper_chat_slack_blocks = Masc.Keeper_chat_slack_blocks in
  let post ?thread_ts ?blocks ~ts content =
    let blocks = match blocks with
      | Some blocks -> blocks
      | None -> Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] content in
    let input = Replay.connector_post_gate_input ~connector:"slack" ~channel_id:"COTHER99"
        ~content ~mention_user_ids:[] ?thread_ts ~blocks () in
    let replay = match Replay.connector_post_replay_of_gate_input input with
      | Ok replay -> replay
      | Error detail -> fail detail in
    let result =
      Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
        ~config ~meta ~slack_send:(fun ~thread_ts:address ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
          check (option string) "sent to the requested thread" thread_ts address;
          Ok (Some ts)) replay in
    check bool "Slack accepted the post" true (result.disposition = Tool_result.Completed ()) in
  let first = "1700000000.000100" and second = "1700000000.000200" in
  let section = Yojson.Safe.from_string
    {|{"type":"section","text":{"type":"plain_text","text":"A & B <report>"}}|} in
  let picture = "![Report](https://example.org/report.png)" in
  post ~ts:first ~blocks:[section] "notification";
  post ~ts:second picture;
  post ~ts:"1700000000.000300" ~thread_ts:first "first reply";
  post ~ts:"1700000000.000400" ~thread_ts:second "second reply";
  let keeper_name = meta.name in
  let posted_id text =
    let row =
      Store.load ~base_dir:base_path ~keeper_name
      |> List.find (fun (r : Store.chat_message) -> String.equal r.content text)
    in
    row.external_message_id
  in
  check (option string) "a new post carries the id Slack returned"
    (Some first) (posted_id "notification");
  check (option string) "a reply carries its own id, distinct from its root"
    (Some "1700000000.000300") (posted_id "first reply");
  let channel_id = "COTHER99" and thread_ts = Some first and team_id = Some "T123" in
  let here =
    Keeper_continuation_channel.slack ~sender_team_id:None ~team_id ~channel_id
      ~thread_ts ~user_id:"U123ABC" |> Result.get_ok
  in
  let reaction message_ts =
    Masc.Keeper_tool_effect.slack_reaction_effect ~base_path ~keeper_name
      ~continuation:(Some here) ~channel_id ~message_ts
  in
  check bool "an outbound receipt alone does not establish a local reaction target"
    true (reaction "1700000000.000300" = Outside_text_laws.Posts_elsewhere);
  Store.append_user_message ~base_dir:base_path ~keeper_name ~content:"an incoming reply"
    ~surface:(Masc.Surface_ref.Slack { team_id; channel_id; channel_name = None; thread_ts })
    ~external_message_id:"1700000000.000500" ();
  check bool "an incoming reply in this thread still establishes a local target"
    true (reaction "1700000000.000500" = Outside_text_laws.Answers_here);
  let open Yojson.Safe.Util in
  let readers = Option.to_list (Masc.External_activity.keeper meta.name) in
  let rows = match Masc.External_activity.page ~base_path ~readers ~before:None with
    | Error _ -> fail "could not read Slack activity"
    | Ok page -> Masc.External_activity_message.enrich_page ~base_path page
                 |> member "entries" |> to_list |> List.map (member "message") in
  let message text =
    match List.find_opt (fun row -> member "text" row = `String text) rows with
    | Some row -> row
    | None -> failf "missing Slack receipt for %s" text in
  let context text = message text |> member "context" |> member "id" |> to_string in
  check string "first reply stays with the first root" (context "notification") (context "first reply");
  check string "second reply stays with the second root" (context picture) (context "second reply");
  check bool "two posts open different threads" false (context "notification" = context picture);
  check bool "plain messages keep their preview" true (member "blocks" (message "first reply") = `Null);
  check string "the visible section survives its notification fallback"
    "A &amp; B &lt;report&gt;"
    (message "notification" |> member "blocks" |> index 0 |> member "text" |> to_string);
  check (list string) "Slack and Markdown share one image" ["https://example.org/report.png"]
    (message picture |> member "blocks" |> to_list |> List.map (fun block -> member "url" block |> to_string))

let test_slack_post_replay_revalidates_route_after_approval () =
  let base_path = Filename.temp_dir "surface-post-slack-replay-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name:"alice" Slack_gateway_state.Disconnected;
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "slack-replay-test"));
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
        | Error error ->
          fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Manual with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       (* Start with alice on an open own app so queuing an arbitrary channel id passes. *)
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ "alice", Slack_apps.Starting { bot_token = "own-alice" } ];
       let bot : Slack_app.bot_identity =
         { bot_user_id = "UOWNBOT1"; team_id = "T123"; bot_app_id = "AOWNAPP1"; bot_name = None; team_name = None }
       in
       (match
          Slack_apps.claim_keeper_hello ~keeper_name:"alice" ~bot
            ~app_id:(Some bot.bot_app_id)
        with
        | Ok () -> ()
        | Error _ -> fail "claim_keeper_hello for alice failed");
       (* One Markdown block and a picture per paragraph exceed Slack's
          limit. The gate must pin exactly the list the live sender uses. *)
       let module Keeper_chat_slack_blocks = Masc.Keeper_chat_slack_blocks in
       let content =
         List.init SP.max_rich_blocks (fun i -> Printf.sprintf "![plot](https://example.org/%d.png)" i)
         |> String.concat "\n\n"
       in
       let generated = Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] content in
       check bool "explicit blocks cannot use the generated-content allowance" true
         (Result.is_error (posted_blocks generated));
       let expected =
         Masc.Keeper_chat_slack_post.build_message_body ~channel:"COTHER99" ~content ~blocks:generated ()
         |> Yojson.Safe.from_string |> Yojson.Safe.Util.member "blocks" |> Yojson.Safe.Util.to_list
       in
       let post content =
         Masc.Keeper_surface_post_tool.surface_post_with_outcome
           ~config
           ~meta
           ~release_post:no_answer_cable
           ~args:
             (`Assoc
                [ "surface", `String "slack"
                ; "channel_id", `String "COTHER99"
                ; "content", `String content
                ])
           ()
       in
       (* The end of a text over one message would be missing on Slack while the
          Keeper hears that it was posted. The one queued entry below is the
          other post. *)
       let too_long = post (String.make (Slack_limits.markdown_text_chars + 1) 'a') in
       check bool "a post over one message is refused before the gate" true
         (match too_long.disposition, too_long.failure_effect_disposition with
          | Tool_result.Failed Tool_result.Policy_rejection, Tool_result.Proven_pre_effect -> true
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ -> false);
       check bool "the refusal names the limit" true
         (Astring.String.is_infix ~affix:(string_of_int Slack_limits.markdown_text_chars)
            too_long.raw_output);
       let queued_result = post content in
       (match queued_result.disposition with
        | Tool_result.Deferred () -> ()
        | Tool_result.Completed () | Tool_result.Failed _ ->
          failf "own-app post did not wait at the gate: %s" queued_result.raw_output);
       let replay =
         match
           Masc.Keeper_approval_queue.list_pending_dashboard_json_for_workspace
             ~base_path:config.base_path
         with
         | Error error ->
           fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
         | Ok [ entry ] ->
           (match
              Masc.Keeper_connector_post_replay.connector_post_replay_of_gate_input
                (Yojson.Safe.Util.member "input" entry)
            with
            | Ok replay -> replay
            | Error detail -> fail detail)
         | Ok entries ->
           failf "expected exactly 1 queued entry, got %d" (List.length entries)
       in
       (* Operator approves; switch gate to Always_allow to exercise replay execution. *)
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       (* While alice's own app is still open, replay to COTHER99 is allowed. *)
       let sent_while_own_app = ref false in
       let own_app_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~slack_send:
             (fun ~thread_ts:_ ~channel ~content:_ ~blocks ~mention_user_ids:_ ->
               check string "own-app replay targets COTHER99" "COTHER99" channel;
               check bool "replay preserves the wire blocks and omission notice" true
                 (List.equal Yojson.Safe.equal expected blocks);
               sent_while_own_app := true;
               Ok None)
           replay
       in
       check bool "own-app replay completed" true
         (own_app_result.disposition = Tool_result.Completed ());
       check bool "own-app replay invoked sender" true !sent_while_own_app;
       let expected_chat = Keeper_chat_slack_blocks.posted_document expected |> Masc.Keeper_chat_blocks.parse_text_to_blocks in
       check bool "history matches the approved document" true
         (Store.load ~base_dir:base_path ~keeper_name:meta.name
          |> List.exists (fun (row : Store.chat_message) ->
            String.equal row.content content && row.blocks = Some expected_chat));
       check_slack_post_receipts ~base_path ~config ~meta;
       (* Before replay, alice's app file is gone. Replaying COTHER99 must
          fail closed before any Slack HTTP call. *)
       Slack_apps.set_keeper_apps ~folder_problems:[] [];
       let refused_pre_effect label ~reason (result : Masc.Keeper_tool_execution.t) =
         (match result.disposition, result.failure_effect_disposition with
          | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
          | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
            failf "%s: not refused before effect: %s" label result.raw_output);
         check bool (label ^ ": explains refusal") true
           (Astring.String.is_infix ~affix:reason result.raw_output)
       in
       let sent_after_switch = ref false in
       let switched_sender_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~slack_send:
             (fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
               sent_after_switch := true;
               Ok None)
           replay
       in
       check bool "replay without an app does not send" false !sent_after_switch;
       refused_pre_effect
         "replay to COTHER99 without an app (with sender)"
         ~reason:"no Slack app of its own"
         switched_sender_result;
       (* The production path (no ~slack_send override) also refuses before
          touching Slack HTTP. *)
       let switched_prod_result =
         Masc.Keeper_surface_post_send.replay_connector_post_with_outcome
           ~config
           ~meta
           ~release_post:no_answer_cable
           replay
       in
       refused_pre_effect
         "replay to COTHER99 without an app (production path)"
         ~reason:"no Slack app of its own"
         switched_prod_result;
       (* An unreachable own app (Verifying) also fails closed before any send. *)
       Slack_apps.set_keeper_apps ~folder_problems:[]
         [ "alice", Slack_apps.Starting { bot_token = "own-alice" } ];
       let sent_while_verifying = ref false in
       let verifying_result =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config
           ~meta
           ~slack_send:
             (fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
               sent_while_verifying := true;
               Ok None)
           replay
       in
       check bool "Verifying own-app replay does not send" false !sent_while_verifying;
       refused_pre_effect
         "An unreachable own app (Verifying) replay"
         ~reason:"not verified yet"
         verifying_result)

let suites =
  [ ( "assistant append"
    , [ test_case "persists assistant line with typed surface" `Quick
            test_assistant_message_persists_with_typed_surface
      ; test_case "replay preserves Discord/Slack surface and conversation metadata" `Quick
            test_replay_connector_post_preserves_discord_and_slack_coordinates
      ; test_case "explicit posts group with messages at their registered destination" `Quick
            test_registered_post_context
      ; test_case "Slack post replay revalidates route after approval" `Quick
            test_slack_post_replay_revalidates_route_after_approval
      ] )
  ]
