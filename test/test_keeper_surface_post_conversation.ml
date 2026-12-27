open Alcotest
open Test_keeper_surface_post_fixture

module Store = Masc.Keeper_chat_store
module SP = Masc.Keeper_surface_post

(* A text a tool puts into the conversation the turn answers is one of the
   Keeper's answers: one its answer cable holds is not sent. A text to another
   channel answers nobody there, so no cable is asked. *)
let test_a_text_here_waits_for_its_answer_cable () =
  let module Discord = Channel_gate_discord_state in
  let module Replay = Masc.Keeper_connector_post_replay in
  let module Session = Masc.Keeper_surface_slack_session in
  let base_path = Filename.temp_dir "post-release-" "" in
  let keeper_name = "answerer" in
  let parent = "123456789012345678" and thread = "223456789012345678" in
  let sibling = "523456789012345678" in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect ~finally:(fun () ->
    List.iter (fun thread_id -> Discord.unregister_thread ~thread_id) [ thread; sibling ];
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Fs_compat.remove_tree base_path) @@ fun () ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Masc.Workspace.default_config base_path in
  ignore (Masc.Workspace.init config ~agent_name:(Some "post-release"));
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "always_allow", `Bool true]) |> Result.get_ok in
  List.iter (fun thread_id -> Discord.register_thread ~thread_id ~parent_channel_id:parent)
    [ thread; sibling ];
  let bot : Slack_app.bot_identity =
    { bot_user_id = "UANSWERER"; team_id = "THERE"; bot_app_id = "AANSWERER"
    ; bot_name = None; team_name = None } in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [keeper_name, Slack_apps.Starting { bot_token = "local" }];
  Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) |> Result.get_ok;
  let in_discord = Keeper_continuation_channel.discord ~guild_id:(Some "423456789012345678")
      ~channel_id:thread ~parent_channel_id:(Some parent) ~thread_id:(Some thread)
      ~user_id:"100001" () |> Result.get_ok in
  let in_slack = Keeper_continuation_channel.slack ~sender_team_id:(Some bot.team_id)
      ~team_id:(Some bot.team_id) ~channel_id:"CHERE" ~thread_ts:(Some "1700000000.000100")
      ~user_id:"U1" |> Result.get_ok in
  let blocked = Error "its review blocked it" in
  let replay_of input = match Replay.connector_post_replay_of_gate_input input with
    | Ok replay -> replay | Error detail -> fail detail in
  (* The approved input of a Slack text carries the blocks it is sent as. *)
  let text connector channel_id =
    let content = "the answer" in
    let blocks =
      if String.equal connector "slack"
      then Some (Masc.Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids:[] content)
      else None in
    Replay.connector_post_gate_input ~connector ~channel_id ~content ~mention_user_ids:[]
      ?blocks ()
    |> replay_of
  in
  (* The channels the text went to, and how often the cable was asked. *)
  let post ~cable here replay =
    let sent = ref [] and asked = ref 0 in
    let result = Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders ~config ~meta
        ~continuation_channel:here
        ~release_post:(fun route ~draft ->
          incr asked;
          check bool "asked for the conversation in hand" true (route = here);
          check bool "the draft holds the text" true
            (Astring.String.is_infix ~affix:"the answer" draft);
          cable)
        ~discord_send:(fun ~channel_id ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
            ~attachments:_ ~on_posted:_ ~on_file_post:_ ->
          sent := channel_id :: !sent;
          Ok "1700")
        ~slack_send:(fun ~thread_ts:_ ~channel ~content:_ ~blocks:_ ~mention_user_ids:_ ->
          sent := channel :: !sent;
          Ok None)
        replay in
    result, !sent, !asked
  in
  let title action =
    let sent = ref false in
    let result = Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec ~config ~meta
        ~continuation_channel:in_slack
        ~release_post:(fun _ ~draft:_ -> blocked)
        ~exec:(fun ~token:_ (_ : Session.session_control) ->
          sent := true;
          Ok ())
        { Session.channel_id = "CHERE"; thread_ts = "1700000000.000100"; action } in
    result, !sent
  in
  let held where (result : Masc.Keeper_tool_execution.t) =
    check bool (where ^ ": nothing was sent, and the turn goes on") true
      (result.disposition = Tool_result.Failed Tool_result.Policy_rejection
       && result.failure_effect_disposition = Tool_result.Proven_pre_effect);
    check bool (where ^ ": the Keeper reads why") true
      (Astring.String.is_infix ~affix:"its review blocked it" result.raw_output)
  in
  let waits (where, here, channel_id, replay) =
    let result, sent, asked = post ~cable:blocked here replay in
    check (pair (list string) int) (where ^ ", held") ([], 1) (sent, asked);
    held where result;
    let (_ : Masc.Keeper_tool_execution.t), sent, asked = post ~cable:(Ok ()) here replay in
    check (pair (list string) int) (where ^ ", released") ([ channel_id ], 1) (sent, asked)
  in
  List.iter waits
    [ "a Discord thread", in_discord, thread, text "discord" thread
    ; "the channel the thread hangs from", in_discord, parent, text "discord" parent
    ; "another thread of that channel", in_discord, sibling, text "discord" sibling
    ; "a Slack conversation", in_slack, "CHERE", text "slack" "CHERE"
    ];
  List.iter
    (fun (where, connector, channel_id, here) ->
      let (_ : Masc.Keeper_tool_execution.t), sent, asked =
        post ~cable:blocked here (text connector channel_id) in
      check (pair (list string) int) where ([ channel_id ], 0) (sent, asked))
    [ "another Discord channel", "discord", "323456789012345678", in_discord
    ; "another Slack channel", "slack", "CELSEWHERE", in_slack
    ];
  let renamed, sent = title (Session.Rename { title = "the answer" }) in
  check bool "a title the cable holds is not written" false sent;
  held "a title" renamed;
  let (_ : Masc.Keeper_tool_execution.t), sent = title Session.Close in
  check bool "closing writes no text, so no cable is asked" true sent;
  (* The gateway forgets an archived thread and knows none after a restart.
     The turn's own thread is still the one its route names. *)
  Discord.unregister_thread ~thread_id:thread;
  let question =
    let module Ask = Masc.Keeper_ask in
    let ask_id = "ask0123456789abcdef" in
    let choice = Ask.choice ~choice_id:"go" ~label:"Go" () |> Result.get_ok in
    let ask =
      let question = Ask.question ~question_id:"q1" ~header:"Check" ~prompt:"Is this the answer?"
          ~choices:[ choice ] ~mode:Ask.Single ~free_text:Ask.Choices_only |> Result.get_ok in
      Ask.ask ~ask_id ~keeper_name ~questions:[ question ] ~continuation:in_discord
        ~discord_origin:(Masc.Discord_ask_origin.Triggered_by "100001") ~asked_at:1000.0 ()
      |> Result.get_ok
    in
    Masc.Keeper_ask_store.record_ask ~base_path ask |> Result.get_ok;
    Fs_compat.save_file (discord_bindings_file ~base_path)
      (discord_channel_bindings_json [ parent, keeper_name ]);
    Replay.discord_ask_post_gate_input ~ask_id ~channel_id:thread
      ~content:(Masc.Keeper_ask_prompt.fallback ask) ()
    |> replay_of
  in
  List.iter waits
    [ "a thread the gateway does not know", in_discord, thread, text "discord" thread
    ; "a question in such a thread", in_discord, thread, question
    ]
;;

(* A turn can be stopped while its post is on the way. A send that returned
   stays in the Keeper's conversation and the timeline, and one that was cut
   off is shown as unconfirmed instead of left out. *)
let test_a_stopped_post_leaves_its_trace () =
  let base_path = Filename.temp_dir "surface-post-stopped-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "stopped-post-test"));
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc [ "name", `String "replay-keeper"; "always_allow", `Bool true ])
         with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       let continuation_channel =
         Keeper_continuation_channel.discord ~guild_id:(Some "guild-42")
           ~channel_id:"discord-channel-5" ~parent_channel_id:None ~thread_id:None
           ~user_id:"100001" ()
         |> Result.get_ok
       in
       let content = "회의록을 올렸어요" in
       let replay ~content discord_files =
         let module Replay = Masc.Keeper_connector_post_replay in
         let input = Replay.connector_post_gate_input ~connector:"discord"
             ~channel_id:"discord-channel-5" ~content ~mention_user_ids:[] ~discord_files () in
         match Replay.connector_post_replay_of_gate_input input with
         | Ok post -> post
         | Error detail -> fail detail
       in
       let stopped_while_sending ?(parts = []) replay answer =
         match
           Eio.Cancel.sub (fun turn ->
             Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
               ~config ~meta ~continuation_channel
               ~discord_send:
                 (fun ~channel_id:_ ~content:_ ~reply_to_message_id:_ ~mention_user_ids:_
                      ~attachments:_ ~on_posted ~on_file_post ->
                    List.iter on_posted parts;
                    answer ~on_file_post ~cancel:(fun () -> Eio.Cancel.cancel turn Stdlib.Exit))
               replay)
         with
         | _ -> ()
         | exception Eio.Cancel.Cancelled _ -> ()
       in
       let posts () =
         let open Yojson.Safe.Util in
         let readers = Option.to_list (Masc.External_activity.keeper meta.name) in
         match Masc.External_activity.page ~base_path ~readers ~before:None with
         | Error _ -> fail "could not read posted activity"
         | Ok page ->
           Masc.External_activity_message.enrich_page ~base_path page
           |> member "entries" |> to_list
           |> List.map (fun row ->
                ( row |> member "state" |> to_string
                , match member "message" row with
                  | `Assoc _ as message -> message |> member "text" |> to_string_option
                  | _ -> None ))
           |> List.sort compare
       in
       let conversation () =
         Store.load ~base_dir:base_path ~keeper_name:meta.name
         |> List.map (fun (row : Store.chat_message) -> row.content)
       in
       let posted = list (pair string (option string)) in
       let interrupt ~on_file_post:_ ~cancel =
         cancel ();
         Eio.Fiber.check ();
         fail "cancelled transport continued"
       in
       let text = replay ~content SP.Text_only in
       stopped_while_sending text interrupt;
       check posted "a send cut off is unconfirmed" [ "unconfirmed", None ] (posts ());
       check (list string) "no one knows it was said" [] (conversation ());
       stopped_while_sending text (fun ~on_file_post:_ ~cancel -> cancel (); Ok "discord-msg-2");
       check posted "a message that went out shows what it said"
         [ "confirmed", Some content; "unconfirmed", None ]
         (posts ());
       check (list string) "and the Keeper remembers saying it" [ content ] (conversation ());
       stopped_while_sending ~parts:[ "회의록"; "1장" ] text interrupt;
       check posted "a long message stopped halfway shows the parts that arrived"
         [ "confirmed", Some content; "unconfirmed", None; "unconfirmed", Some "회의록\n1장" ]
         (posts ());
       check (list string) "and the Keeper remembers those parts"
         [ content; "회의록\n1장" ] (conversation ());
       let files =
         match Attachment_store.put ~declared_mime:"image/png" ~filename:"minutes.png"
             ~origin:Model_generated ~created_by:meta.name ~retention:Durable
             (Attachment_store.create ~base_path) ~bytes:tiny_png with
         | Ok attachment -> SP.Files (attachment.sha256, [])
         | Error error -> fail (Attachment_store.put_error_to_string error)
       in
       let module Rest = Discord_rest_client in
       let file = replay ~content files in
       let prefix = String.make Rest.message_content_limit 'a' in
       let long_post = replay ~content:(prefix ^ content) files in
       let receipt ~post_state ~expected =
         assert_post_group ~base_path ~keeper:meta.name ~service:"discord"
           ~post_state ~expected ~count:1 []
       in
       let during_wait ~on_file_post ~cancel =
         let request () =
           on_file_post Connector_laws.Share_unknown;
           let response = Error (Rest.Rate_limited { request_id = "t"; retry_after_sec = 1. }) in
           on_file_post (Rest.post_status response);
           cancel ();
           response
         in
         match Rest.with_rate_limit_wait ~clock:(Eio.Stdenv.clock env) request with
         | Ok _ | Error _ -> fail "the retry wait did not propagate cancellation"
       in
       stopped_while_sending long_post interrupt;
       receipt ~post_state:"unconfirmed" ~expected:"not_sent";
       stopped_while_sending file during_wait;
       receipt ~post_state:"not_sent" ~expected:"not_sent";
       stopped_while_sending file (fun ~on_file_post ~cancel ->
         on_file_post Connector_laws.Share_unknown;
         interrupt ~on_file_post ~cancel);
       receipt ~post_state:"unconfirmed" ~expected:"unconfirmed";
       stopped_while_sending ~parts:[prefix] long_post during_wait;
       receipt ~post_state:"unconfirmed" ~expected:"not_sent";
       check (list string) "only the confirmed text prefix was added"
         [content; "회의록\n1장"; prefix] (conversation ()))

(* masc's question post (RFC a-keeper-asks-in-discord-and-edits-its-own-post
   D2). Its approved input reads back only in its own form, and goes out once
   to the channel that asked, as a reply naming no one. A Keeper cannot write
   that form through its own arguments. *)
let test_a_question_post_is_masc_s_own () =
  let module R = Masc.Keeper_connector_post_replay in
  let ask_id = "ask0123456789abcdef" and channel_id = "123456789012345678" in
  let reply = "400000000000000001" and heading = "질문이 있습니다. 대시보드에서 답변해 주세요." in
  let context = "```chart\n{\"title\":\"추이\",\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n```" in
  let content =
    String.concat "\n\n"
      [ heading; context; "**진행**"; "진행할까요?"; "- 진행"; "**공유**"; "공유할까요?"; "- 공유" ]
  in
  let input =
    R.discord_ask_post_gate_input ~ask_id ~channel_id ~content ~reply_to_message_id:reply ()
  in
  let replay =
    match R.connector_post_replay_of_gate_input input with
    | Ok (R.Replay_discord_ask_post question as replay) ->
      check string "the question it shows" ask_id question.ask_id;
      check string "the channel that asked" channel_id question.channel_id;
      check string "the text as approved" content question.content;
      check (option string) "the message it answers" (Some reply) question.reply_to_message_id;
      replay
    | Ok (R.Replay_native_post _ | R.Replay_discord_post _ | R.Replay_slack_post _) ->
      fail "a question post read back as a Keeper's post"
    | Error detail -> fail detail
  in
  check (option string) "the approval says which question it posts"
    (Some
       (Printf.sprintf "discord %s reply to %s: %s (question %s)" channel_id reply heading ask_id))
    (R.connector_post_call_summary replay);
  let changed name value =
    match input with
    | `Assoc fields ->
      `Assoc
        (if List.mem_assoc name fields
         then List.map (fun (key, old) -> key, if String.equal key name then value else old) fields
         else fields @ [ name, value ])
    | _ -> fail "the question post input is not an object"
  in
  List.iter
    (fun (label, input) ->
       match R.connector_post_replay_of_gate_input input with
       | Error (_ : string) -> ()
       | Ok (_ : R.connector_post_replay) -> fail (label ^ " was read back"))
    [ "a question post with a file", changed "attachment_ids" (`List [ `String ("att_" ^ String.make 64 'a') ])
    ; "a question post naming someone", changed "mention_user_ids" (`List [ `String "100001" ])
    ; "a question post with no question", changed R.ask_id_field (`String " ")
    ];
  let base_path = Filename.temp_dir "surface-question-post-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "question-post-test"));
       let meta =
         match
           Masc_test_deps.meta_of_json_fixture
             (`Assoc [ "name", `String "replay-keeper"; "always_allow", `Bool true ])
         with
         | Ok meta -> meta
         | Error detail -> fail detail
       in
       let continuation_channel =
         Keeper_continuation_channel.discord ~guild_id:(Some "guild-42") ~channel_id
           ~parent_channel_id:None ~thread_id:None ~reply_to_message_id:reply ~user_id:"100001" ()
         |> Result.get_ok
       in
       Fs_compat.save_file (discord_bindings_file ~base_path)
         (discord_channel_bindings_json [ channel_id, meta.name ]);
       (* The approved post goes out only while its question is open. *)
       let question question_id label prompt =
         match Masc.Keeper_ask.choice ~choice_id:"go" ~label () with
         | Error _ -> fail "the choice fixture was refused"
         | Ok choice ->
           (match
              Masc.Keeper_ask.question ~question_id ~header:label ~prompt
                ~choices:[ choice ] ~mode:Masc.Keeper_ask.Single
                ~free_text:Masc.Keeper_ask.Choices_only
            with
            | Ok question -> question
            | Error _ -> fail "the question fixture was refused")
       in
       (match
          Masc.Keeper_ask.ask ~ask_id ~keeper_name:meta.name ~context
            ~questions:[ question "q1" "진행" "진행할까요?"; question "q2" "공유" "공유할까요?" ]
            ~continuation:continuation_channel
            ~discord_origin:(Masc.Discord_ask_origin.Triggered_by "100001") ~asked_at:1000.0 ()
        with
        | Error err -> fail (Masc.Keeper_ask.invalid_ask_to_string err)
        | Ok ask ->
          (match Masc.Keeper_ask_store.record_ask ~base_path ask with
           | Ok () -> ()
           | Error detail -> fail detail));
       let sent = ref [] in
       let replay_post () =
         Masc.Keeper_surface_post_send.For_testing.replay_connector_post_with_senders
           ~config ~meta ~continuation_channel
           ~discord_send:
             (fun ~channel_id ~content ~reply_to_message_id ~mention_user_ids ~attachments
                  ~on_posted:(_ : string -> unit) ~on_file_post:_ ->
                sent :=
                  (channel_id, content, reply_to_message_id, mention_user_ids, Option.is_some attachments)
                  :: !sent;
                Ok "discord-question-1")
           replay
       in
       Fs_compat.save_file (discord_bindings_file ~base_path)
         (discord_channel_bindings_json [ channel_id, "other-keeper" ]);
       let result = replay_post () in
       check bool "a held post cannot follow a reassigned binding" true
         (match result.disposition with Tool_result.Failed _ -> !sent = [] | _ -> false);
       Fs_compat.save_file (discord_bindings_file ~base_path)
         (discord_channel_bindings_json [ channel_id, meta.name ]);
       let result = replay_post () in
       (match result.disposition with
        | Tool_result.Completed () -> ()
        | Tool_result.Deferred () | Tool_result.Failed _ ->
          failf "the approved question post did not go out: %s" result.raw_output);
       check
         (list (pair (pair string string) (pair (option string) (pair (list string) bool))))
         "one post, to that channel, as a reply naming no one, with no file"
         [ (channel_id, content), (Some reply, ([], false)) ]
         (List.map
            (fun (channel, text, reply, mentions, files) -> (channel, text), (reply, (mentions, files)))
            !sent);
       (match
          Masc.Keeper_ask_store.withdraw ~base_path ~keeper_name:meta.name ~ask_id
            ~reason:"answered elsewhere" ~now:1001.0
        with
        | Ok () -> ()
        | Error failure -> fail (Masc.Keeper_ask_store.withdraw_failure_to_string failure));
       let late = replay_post () in
       (match late.disposition, late.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "an approval after the question closed still posted: %s" late.raw_output);
       check int "a question no longer open is not posted again" 1 (List.length !sent);
       let refused =
         Masc.Keeper_surface_post_tool.surface_post_with_outcome ~config ~meta
           ~release_post:no_answer_cable ~continuation_channel
           ~args:
             (`Assoc
                [ "surface", `String "discord"
                ; "content", `String content
                ; R.ask_id_field, `String ask_id
                ])
           ()
       in
       (match refused.disposition, refused.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "a Keeper's post carrying the question field was not refused: %s"
            refused.raw_output);
       check bool "and the refusal names the field" true
         (Astring.String.is_infix ~affix:R.ask_id_field refused.raw_output);
       check int "nothing more went out" 1 (List.length !sent))

(* ── keeper_surface_slack_session ─────────────────────────────────── *)

module SS = Masc.Keeper_surface_slack_session

let test_slack_session_args_and_gate_input () =
  check bool "connector_slack_session is registered as replayable" true
    (Masc.Keeper_gate.replayable_operation
       Masc.Keeper_gate.connector_slack_session_gate_operation
     = Some Masc.Keeper_gate.Replay_connector_slack_session);
  (match
     SS.request_of_args
       (`Assoc
          [ "action", `String "rename"
          ; "title", `String "  배포   점검\n요약  "
          ; "channel_id", `String " D777 "
          ; "thread_ts", `String " 1712345678.000100 "
          ])
   with
   | Ok { channel_id; thread_ts; action = SS.Rename { title } } ->
     check (option string) "channel_id trimmed" (Some "D777") channel_id;
     check (option string) "thread_ts trimmed" (Some "1712345678.000100") thread_ts;
     check string "title whitespace is collapsed" "배포 점검 요약" title
   | Ok { action = SS.Close; _ } -> fail "expected normalized Rename request"
   | Error detail -> failf "valid rename rejected: %s" detail);
  (match SS.request_of_args (`Assoc [ "action", `String "close" ]) with
   | Ok { channel_id; thread_ts; action = SS.Close } ->
     check (option string) "close default channel_id" None channel_id;
     check (option string) "close default thread_ts" None thread_ts
   | Ok { action = SS.Rename _; _ } -> fail "expected Close request"
   | Error detail -> failf "valid close rejected: %s" detail);
  let refused label json =
    match SS.request_of_args json with
    | Error (_ : string) -> ()
    | Ok _ -> fail (label ^ " was accepted")
  in
  let title = String.concat "" (List.init 200 (fun _ -> "감")) in
  check (result string string) "Slack's full rename limit is accepted"
    (Ok title) (SS.normalize_title title);
  refused "non-object args" (`String "close");
  refused "missing action" (`Assoc []);
  refused "unknown action" (`Assoc [ "action", `String "archive" ]);
  refused "rename missing title" (`Assoc [ "action", `String "rename" ]);
  refused "rename blank title" (`Assoc [ "action", `String "rename"; "title", `String "   \t\n  " ]);
  refused "rename control char title"
    (`Assoc [ "action", `String "rename"; "title", `String "bad\x07title" ]);
  refused "rename overlong title"
    (`Assoc
       [ "action", `String "rename"
       ; "title", `String (String.make (Slack_limits.session_title_chars + 1) 'a')
       ]);
  refused "close with title"
    (`Assoc [ "action", `String "close"; "title", `String "unexpected" ]);
  refused "unknown key"
    (`Assoc [ "action", `String "close"; "extra", `String "nope" ]);
  refused "duplicate key"
    (`Assoc [ "action", `String "close"; "action", `String "close" ]);
  let rename_control : SS.session_control =
    { channel_id = "D777"
    ; thread_ts = "1712345678.000100"
    ; action = SS.Rename { title = "배포 점검" }
    }
  in
  let close_control : SS.session_control =
    { channel_id = "C123"
    ; thread_ts = "1712345678.000200"
    ; action = SS.Close
    }
  in
  check bool "rename gate_input roundtrips" true
    (SS.of_gate_input (SS.gate_input rename_control) = Ok rename_control);
  check bool "close gate_input roundtrips" true
    (SS.of_gate_input (SS.gate_input close_control) = Ok close_control);
  check string "rename call_summary keeps UTF-8 title readable"
    "slack D777 thread 1712345678.000100 rename session to \"배포 점검\""
    (SS.call_summary rename_control);
  check string "close call_summary"
    "slack C123 thread 1712345678.000200 close session"
    (SS.call_summary close_control);
  let open Yojson.Safe.Util in
  let rename_res = Yojson.Safe.from_string (SS.result_json rename_control) in
  check string "rename result action" "rename" (rename_res |> member "action" |> to_string);
  check string "rename result title" "배포 점검" (rename_res |> member "title" |> to_string);
  let close_res = Yojson.Safe.from_string (SS.result_json close_control) in
  check string "close result action" "close" (close_res |> member "action" |> to_string);
  check string "close result status" "closed" (close_res |> member "status" |> to_string);
  let gate_refused label json =
    match SS.of_gate_input json with
    | Error (_ : string) -> ()
    | Ok _ -> fail (label ^ " decoded as approved gate input")
  in
  gate_refused "wrong connector"
    (`Assoc
       [ "connector", `String "discord"
       ; "action", `String "close"
       ; "channel_id", `String "C123"
       ; "thread_ts", `String "1712345678.000200"
       ]);
  gate_refused "extra field on close"
    (`Assoc
       [ "connector", `String "slack"
       ; "action", `String "close"
       ; "channel_id", `String "C123"
       ; "thread_ts", `String "1712345678.000200"
       ; "title", `String "widened"
       ]);
  gate_refused "non-canonical title on rename"
    (`Assoc
       [ "connector", `String "slack"
       ; "action", `String "rename"
       ; "channel_id", `String "D777"
       ; "thread_ts", `String "1712345678.000100"
       ; "title", `String "  untrimmed  "
       ])
;;

let test_slack_session_own_app_routing_and_exec () =
  let base_path = Filename.temp_dir "surface-slack-session-own-app-" "" in
  Masc_test_deps.with_workspace base_path
  @@ fun () ->
  Eio_main.run @@ fun env ->
  Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ "alice", Slack_apps.Starting { bot_token = "xoxb-alice-own" } ];
  (match
     Slack_apps.claim_keeper_hello ~keeper_name:"alice"
       ~bot:{ Slack_app.bot_user_id = "UALICE"; team_id = "T999"; bot_app_id = "A999"; bot_name = None; team_name = None }
       ~app_id:(Some "A999")
   with
   | Ok () -> ()
   | Error _ -> fail "expected own-app hello claim to succeed");
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name:"alice" Slack_gateway_state.Disconnected;
      Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
       let config = Masc.Workspace.default_config base_path in
       ignore (Masc.Workspace.init config ~agent_name:(Some "slack-own-app-session-test"));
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
       let call fields =
         Masc.Keeper_surface_slack_session_tool.handle_surface_slack_session_with_outcome
           ~config ~meta ~release_post:no_answer_cable ~args:(`Assoc fields) ()
       in
       let dm_rename =
         call
           [ "action", `String "rename"
           ; "title", `String "Own app session"
           ; "channel_id", `String "D888"
           ; "thread_ts", `String "1712345678.000500"
           ]
       in
       (match dm_rename.disposition with
        | Tool_result.Deferred () -> ()
        | Tool_result.Completed () | Tool_result.Failed _ ->
          failf "own-app valid DM id should reach gate: %s" dm_rename.raw_output);
       let bad_channel =
         call
           [ "action", `String "close"
           ; "channel_id", `String "#general"
           ; "thread_ts", `String "1712345678.000500"
           ]
       in
       (match bad_channel.disposition, bad_channel.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "own-app channel name should be refused: %s" bad_channel.raw_output);
       (match Masc.Keeper_gate_mode.set config ~actor:"operator" Masc.Keeper_gate_mode.Always_allow with
        | Ok (_ : Masc.Keeper_gate_mode.change) -> ()
        | Error detail -> fail detail);
       let seen_tokens = ref [] in
       let rename_control : SS.session_control =
         { channel_id = "C999"
         ; thread_ts = "1712345678.000500"
         ; action = SS.Rename { title = "Own app session" }
         }
       in
       let ok_res =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token _control ->
             seen_tokens := token :: !seen_tokens;
             Ok ())
           rename_control
       in
       (match ok_res.disposition with
        | Tool_result.Completed () -> ()
        | Tool_result.Deferred () | Tool_result.Failed _ ->
          failf "own-app rename replay failed: %s" ok_res.raw_output);
       check (list string) "own-app uses its own bot token" [ "xoxb-alice-own" ]
         !seen_tokens;
       Slack_session_turn.with_turn ~keeper_name:"alice" ~token:"xoxb-alice-own"
         ~channel_id:"D888" ~thread_ts:(Some "1712345678.000500")
       @@ fun turn ->
       check bool "adapter attached to own app" true (Option.is_some turn);
       let stop_status () =
         let sent = ref None in
         let _ =
           Slack_session_turn.stop turn ~requested:Session_active (fun ~status ->
             sent := Some status;
             Ok ())
         in
         Option.map Slack_chat_stream.session_status_wire !sent
       in
       let rejected_close : SS.session_control =
         { channel_id = "D888"; thread_ts = "1712345678.000500"; action = SS.Close }
       in
       let err_res =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token:_ _control ->
             Error (Slack_chat_stream.Rejected { error = "channel_not_found"; messages = [] }))
           rejected_close
       in
       (match err_res.disposition, err_res.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Proven_pre_effect -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "Slack Rejected must fail as Proven_pre_effect: %s" err_res.raw_output);
       let uncertain =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token:_ _control ->
             Error (Slack_chat_stream.Transport (Slack_rest_client.Http_status { code = 503; body = "" })))
           rejected_close
       in
       (match uncertain.disposition, uncertain.failure_effect_disposition with
        | Tool_result.Failed _, Tool_result.Effect_outcome_unknown -> ()
        | (Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _), _ ->
          failf "a 503 leaves the close uncertain: %s" uncertain.raw_output);
       check (option string) "failed close leaves status alone" (Some "active")
         (stop_status ());
       let closed_res =
         Masc.Keeper_surface_slack_session_tool.For_testing.replay_connector_slack_session_with_exec
           ~config ~meta
           ~exec:(fun ~token _control ->
             seen_tokens := token :: !seen_tokens;
             Ok ())
           rejected_close
       in
       (match closed_res.disposition with
        | Tool_result.Completed () -> ()
        | Tool_result.Deferred () | Tool_result.Failed _ ->
          failf "own-app close replay failed: %s" closed_res.raw_output);
       check (list string) "the close also uses the app's own token"
         [ "xoxb-alice-own"; "xoxb-alice-own" ] !seen_tokens;
       check (option string) "a sent close marks the session closed for the turn adapter"
         (Some "closed") (stop_status ()))
;;

let suites =
  [ ( "a post into the conversation in hand"
    , [ test_case "a text into the conversation in hand waits for its answer cable" `Quick
            test_a_text_here_waits_for_its_answer_cable
      ; test_case "a stopped post leaves its trace" `Quick
            test_a_stopped_post_leaves_its_trace
      ; test_case "a question post is masc's own" `Quick
            test_a_question_post_is_masc_s_own
      ] )
  ; ( "slack session control"
    , [ test_case "args and gate input roundtrip and validation" `Quick
            test_slack_session_args_and_gate_input
      ; test_case "own-app routing, own token execution and rejected error disposition" `Quick
            test_slack_session_own_app_routing_and_exec
      ] )
  ]
