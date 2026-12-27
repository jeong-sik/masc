open Alcotest

let json_string json = Yojson.Safe.to_string json

let contains haystack needle =
  let hlen = String.length haystack in
  let nlen = String.length needle in
  let rec scan i =
    if i + nlen > hlen then false
    else if String.sub haystack i nlen = needle then true
    else scan (i + 1)
  in
  scan 0

(* RFC a-keeper-uses-slack-to-the-full §3.6 R2: a chart fence is drawn by
   Slack after the text, not shown as JSON. *)
let sales_chart_fence =
  "```chart\n{\"type\":\"bar\",\"title\":\"Sales\",\"labels\":[\"Q1\",\"Q2\"],\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n```"

let feedback_keeper = "slack-keeper"

let answer_turn = Ids.Turn_ref.make ~trace_id:"slack-reply" ~absolute_turn:1

let reply_details ?(turn_outcome = Masc.Keeper_turn_outcome.Visible_reply) ?terminal_stream_scope reply =
  Masc.Keeper_chat_events.Reply_details
    { reply; turn_outcome; turn_ref = answer_turn; terminal_stream_scope }

(* One turn against a mock Slack. [begin_post] plays the authorization and
   rate-limit stages of a message, a stream start or a stop. *)
let run_turn ~keeper_name ?(mentionable = []) ?extra_mentionable ~events
    ?stream_transport ?(begin_post = fun signal -> signal Slack_rest_client.In_flight)
    ~send_plain ~send_blocks ?post_approval ?update_approval ?approval_registry
    ?approval_channel_id ?approval_registration ?set_activity_status ?session_turn ?now
    ?base_path ?upload_files ?file_snapshot ?base_url ?release_reply ?on_upload
    ?on_visible_reply ?on_send_result () =
  let approval_context =
    Option.map
      (fun channel_id ->
        { Masc.Keeper_chat_slack_approval.channel_id
        ; thread_ts = None
        ; registration = approval_registration
        })
      approval_channel_id
  in
  let stream_transport =
    Option.map
      (fun (transport : Masc.Keeper_chat_slack_stream.stream_transport) ~on_post
           ~on_stop_post ->
        { transport with
          start_stream =
            (fun ~chunks ->
              begin_post on_post;
              transport.start_stream ~chunks)
        ; stop_stream =
            (fun ~wait ~ts ~chunks ~blocks ~session_status ->
              begin_post on_stop_post;
              transport.stop_stream ~wait ~ts ~chunks ~blocks ~session_status)
        })
      stream_transport
  in
  let approval_pending =
    match approval_registry with
    | None -> fun ~tool_call_id:_ ~approval_id:_ -> true
    | Some registry ->
      Masc.Keeper_chat_slack_approval.approval_pending registry ~base_path ~keeper_name
  in
  let prepare_media =
    Option.map
      (fun snapshot ~base_path:_ ~keeper_name:_ ->
        Masc.Keeper_chat_reply_media.For_testing.prepare_with_snapshot ~snapshot)
      file_snapshot
  in
  Masc.Keeper_chat_slack_turn.run ?prepare_media ~keeper_name ~mentionable
    ?extra_mentionable ~events ?stream_transport ~approval_pending
    ~send_plain:(fun ~on_post ~content ->
      begin_post on_post;
      send_plain ~content)
    ~send_blocks:(fun ~on_post ~content ~blocks ->
      begin_post on_post;
      send_blocks ~content ~blocks)
    ~post_approval:(fun ~pending -> if pending () then post_approval else None)
    ?update_approval ?approval_context ?set_activity_status ?session_turn ?now ?base_path
    ?upload_files ?base_url ?release_reply ?on_upload ?on_visible_reply ?on_send_result ()

let run_adapter ?release_reply ?post_approval ?on_visible_reply ?stream_transport ?set_activity_status
    ?session_turn ?now ?mentionable ?extra_mentionable events ~send_plain ~send_blocks =
  Eio_main.run @@ fun _env ->
  let stream = Masc.Keeper_chat_events.create () in
  List.iter (Masc.Keeper_chat_events.publish stream) events;
  (* The turn closes its bus when it returns; the adapter reads to that close. *)
  Masc.Keeper_chat_events.close stream;
  let outcomes = ref [] in
  run_turn ~keeper_name:feedback_keeper ?mentionable ?extra_mentionable ~events:stream ~send_plain ~send_blocks
    ?stream_transport ?set_activity_status ?session_turn ?now
    ?release_reply ?post_approval ?on_visible_reply
    ~on_send_result:(fun result -> outcomes := result :: !outcomes)
    ();
  List.rev !outcomes

let session_status_name = function
  | Masc.Keeper_chat_slack_post.Session_processing -> "processing"
  | Masc.Keeper_chat_slack_post.Session_active -> "active"
  | Masc.Keeper_chat_slack_post.Session_suspended -> "suspended"
  | Masc.Keeper_chat_slack_post.Session_closed -> "closed"

(* #57193 and RFC a-slack-app-is-one-keepers-agent §3.4: the channel keeps
   the turn's answer, and the turn's tool calls show as task cards on one
   stream message. These runs use the tags the stream bridge gives one
   runtime attempt: each provider response is its own scope, and a tool call
   starts inside the response that asked for it. *)
let said scope text =
  Masc.Keeper_chat_events.Text_delta
    { text
    ; response =
        Masc.Keeper_chat_events.Observed_response
          { response_generation = 1; response_scope = scope }
    }

let tool_occurrence scope : Masc.Keeper_chat_events.tool_stream_occurrence =
  { stream_scope = scope; provider_message_id = None; block_index = 1 }

let tool_started scope name =
  Masc.Keeper_chat_events.Tool_call_start
    { occurrence = tool_occurrence scope
    ; tool_call_id = Some (name ^ "-call")
    ; tool_call_name = name
    }

let tool_ended scope name =
  Masc.Keeper_chat_events.Tool_call_end
    { occurrence = tool_occurrence scope; tool_call_id = Some (name ^ "-call") }

let tool_result ?is_error scope name =
  Masc.Keeper_chat_events.Tool_result_ready
    { occurrence = tool_occurrence scope
    ; tool_call_id = Some (name ^ "-call")
    ; execution_id = Ids.Execution_id.of_string (name ^ "-exec")
    ; is_error
    }

let tool_call ?is_error scope name =
  [ tool_started scope name; tool_ended scope name; tool_result ?is_error scope name ]

let run_finished = Masc.Keeper_chat_events.Run_finished { run_id = "run-answer" }

let effect_completed =
  Masc.Keeper_chat_events.External_effect_completed
    { target =
        Masc.Keeper_surface_post.Delivered_to_slack
          { channel_id = "C-effect"; thread_ts = None }
    }

let link_block =
  Masc.Keeper_chat_events.Link_block
    { url = "https://example.com"; title = "example"; description = None
    ; image = None }

let task_status_name = function
  | Slack_chat_stream.Task_in_progress -> "in_progress"
  | Slack_chat_stream.Task_complete -> "complete"
  | Slack_chat_stream.Task_error -> "error"

let chunk_line = function
  | Slack_chat_stream.Markdown_text text -> "text " ^ text
  | Slack_chat_stream.Task_update { id; title; status } ->
    Printf.sprintf "card %s %s %s" id title (task_status_name status)
  | Slack_chat_stream.Plan_update { title } -> "plan " ^ title

let chunks_line chunks = String.concat " | " (List.map chunk_line chunks)

let stop_line ~wait ~ts ~chunks ~blocks ~session_status =
  Printf.sprintf "stop %s %s%s: %s%s" ts (session_status_name session_status)
    (match (wait : Slack_chat_stream.rate_limit_wait) with
     | Slack_chat_stream.Wait_once -> ""
     | Slack_chat_stream.Return_at_once -> " (no wait)")
    (chunks_line chunks)
    (match blocks with
     | [] -> ""
     | _ :: _ -> Printf.sprintf " +%d blocks" (List.length blocks))

(* Every Slack call of one run, in order. The nth stream started is ["s<n>"].
   [start], [append] and [stop] answer for Slack, so a case can refuse a
   call; a refused call is listed too. [settles] is the one settlement the
   run is expected to make. *)
let stream_calls_of_run
    ?(start = fun ~chunks:_ -> Ok ())
    ?(append = fun ~ts:_ -> Ok ())
    ?(stop = fun ~ts:_ ~chunks:_ ~blocks:_ -> Ok ())
    ?(delete = fun ~ts:_ -> Ok ())
    ?(plain_result = Ok ()) ?(blocks_result = Ok ()) ?(on_blocks = fun _ -> ())
    ?(settles = Ok ()) ?on_visible_reply ?post_approval ?set_activity_status ?session_turn ?now ?mentionable ?extra_mentionable events =
  let calls = ref [] in
  let note call = calls := call :: !calls in
  let started = ref 0 in
  let outcomes =
    run_adapter ?on_visible_reply ?post_approval ?set_activity_status ?session_turn ?now ?mentionable ?extra_mentionable
      ~stream_transport:
        { Masc.Keeper_chat_slack_stream.start_stream =
            (fun ~chunks ->
              note ("start: " ^ chunks_line chunks);
              match start ~chunks with
              | Error error -> Error error
              | Ok () ->
                incr started;
                Ok (Printf.sprintf "s%d" !started))
        ; append_stream =
            (fun ~ts ~chunks ->
              note (Printf.sprintf "append %s: %s" ts (chunks_line chunks));
              append ~ts)
        ; stop_stream =
            (fun ~wait ~ts ~chunks ~blocks ~session_status ->
              note (stop_line ~wait ~ts ~chunks ~blocks ~session_status);
              stop ~ts ~chunks ~blocks)
        ; delete_stream =
            (fun ~ts ->
              note ("delete: " ^ ts);
              delete ~ts)
        }
      (Masc.Keeper_chat_events.Run_started
         { run_id = "run-answer"; thread_id = "thread-answer" }
       :: events)
      ~send_plain:(fun ~content ->
        note ("send: " ^ content);
        plain_result)
      ~send_blocks:(fun ~content ~blocks ->
        on_blocks blocks;
        note ("send blocks: " ^ content);
        blocks_result)
  in
  check bool "the run settles once" true (outcomes = [ settles ]);
  List.rev !calls

let table_of_values values =
  String.concat "\n" ("| 코드 |" :: "| --- |" :: List.map (fun s -> "| " ^ s ^ " |") values)

let preview_clock () =
  let step = Env_config_runtime.Transport.connector_preview_interval_sec () +. 1. in
  let tick = ref 0. in
  fun () -> tick := !tick +. step; !tick
;;

let interrupt_reply ?answer run expected =
  let receipts = ref [] in
  let pending, mark = Eio.Promise.create () in
  let notify () = Eio.Promise.resolve mark () in
  let on_visible_reply ~answer r =
    Eio.Fiber.check ();
    receipts := (answer, r) :: !receipts
  in
  (match Eio.Switch.run (fun sw ->
       Eio.Fiber.fork ~sw (fun () ->
         ignore (run ~notify ~on_visible_reply);
         fail "the adapter missed the interruption point");
       Eio.Promise.await pending;
       Eio.Switch.fail sw Exit) with
   | () -> fail "the interrupted turn returned"
   | exception Exit -> ());
  check bool "one protected receipt for the interrupted reply" true
    (!receipts = [answer, expected])

let interrupt_post stage ~notify on_post =
  let module R = Slack_rest_client in
  let cancel () =
    notify ();
    Eio.Fiber.await_cancel ()
  in
  let retry = ref false in
  let authorize () =
    if (if !retry then `Reauthorize else `Authorize) = stage then cancel ();
    true
  in
  let sleep _ = if stage = `Wait then cancel (); retry := true in
  let pause : R.pause = { now = (fun () -> 0.); sleep } in
  let post ~timeout_sec:_ =
    if !retry then cancel ();
    Ok ({ status = 429; headers = [ "Retry-After", "1" ]; body = "{}" }
        : Masc_http_client.response)
  in
  ignore (R.resend_after_rate_limit ~on_post ~authorize
    ~wait:R.Wait_once ~pause:(Some pause) ~timeout_sec:5. post);
  fail "expected interruption before an answer"

(* Slack ends a stream 10 minutes after it starts. The cards still open go on
   in a new stream message, and so does a card the refused call closed. *)
let ended_after_one_append () =
  let appends = ref 0 in
  fun ~ts ->
    if String.equal ts "s1" then begin
      incr appends;
      if !appends > 1 then Error Slack_chat_stream.Not_in_streaming_state else Ok ()
    end
    else Ok ()

let session_token = "fixture-session-bot"

let session_channel = "DSESSION"

let session_root = "1712345678.000500"

let install_session_app ~team_id ~bot_app_id =
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ feedback_keeper, Slack_apps.Starting { bot_token = session_token } ];
  let bot =
    { Slack_app.bot_user_id = "USESSION"; team_id; bot_app_id
    ; bot_name = None; team_name = None }
  in
  match Slack_apps.claim_keeper_hello ~keeper_name:feedback_keeper ~bot ~app_id:(Some bot_app_id) with
  | Ok () -> ()
  | Error _ -> fail "test app was not verified"

let watch_session ?(thread_ts = session_root) run =
  Slack_session_turn.with_turn ~keeper_name:feedback_keeper ~token:session_token
    ~channel_id:session_channel ~thread_ts:(Some thread_ts) (function
      | None -> fail "missing verified thread"
      | Some turn -> run turn)

let with_session_app run =
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Slack_apps.set_connection ~keeper_name:feedback_keeper Slack_gateway_state.Disconnected)
    (fun () ->
      install_session_app ~team_id:"TSESSION" ~bot_app_id:"ASESSION";
      watch_session run)

let close_session send =
  Slack_session_turn.close ~keeper_name:feedback_keeper ~token:session_token
    ~channel_id:session_channel ~thread_ts:session_root send
  |> function
  | Ok () -> ()
  | Error error -> fail (Format.asprintf "%a" Slack_chat_stream.pp_error error)

(* Of the files a tool call named, what the model made goes with the reply; a
   capture and the asker's own upload stay behind. *)
let accept_files record ~on_sharing files =
  on_sharing Slack_rest_client.In_flight;
  Ok (List.mapi (fun i (spec : Slack_rest_client.upload_file_spec) ->
    record spec;
    Printf.sprintf "F%d" (i + 1)) files)

(* A Keeper's files with one picture its model made, and the event a turn that
   made it leaves. *)
let with_made_picture f =
  let base_path = Filename.temp_dir "keeper-chat-slack-release-" "" in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base_path;
      Fs_compat.clear_fs ())
    (fun () ->
       match
         Attachment_store.put ~declared_mime:"image/png" ~filename:"made.png"
           ~origin:Attachment_store.Model_generated ~created_by:feedback_keeper
           ~retention:Attachment_store.Durable
           (Attachment_store.create ~base_path)
           ~bytes:
             (Base64.decode_exn
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII=")
       with
       | Error error -> fail (Attachment_store.put_error_to_string error)
       | Ok (meta : Attachment_store.meta) ->
         f ~base_path
           (Masc.Keeper_chat_events.Attachment_emitted
              { attachment_id = meta.sha256
              ; role = Masc.Keeper_chat_events.Attachment_tool None
              ; tool_call_id = Some "tc-1"
              ; caption = None
              }))
