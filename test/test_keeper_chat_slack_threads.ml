open Alcotest
open Test_keeper_chat_slack_fixture

module S = Masc.Keeper_chat_slack.For_testing

let test_message_body_preserves_reply_thread () =
  let body =
    Masc.Keeper_chat_slack.For_testing.build_message_body
      ~channel:"C-thread" ~content:"deferred reply" ~blocks:[]
      ~thread_ts:"1710000000.123456" ()
    |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  check string "channel retained" "C-thread" (body |> member "channel" |> to_string);
  check string "reply thread retained" "1710000000.123456"
    (body |> member "thread_ts" |> to_string);
  check bool "links are not unfurled" false
    (body |> member "unfurl_links" |> to_bool);
  check bool "media is not unfurled" false
    (body |> member "unfurl_media" |> to_bool)

let test_reload_during_session_registration () =
  let module Events = Masc.Keeper_chat_events in
  Eio_main.run @@ fun env ->
  with_session_app @@ fun _ ->
  let keeper_name = feedback_keeper in
  let run answer =
    let bot, token =
      match Slack_apps.open_keeper_bot ~keeper_name with
      | Some app -> app
      | None -> fail "missing app before reload"
    in
    Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Bot_checked { bot_token = token; bot });
    let events = Events.create () in
    let attempts = ref 0 and outcomes = ref [] in
    (* Observe the real adapter at the authorization boundary without HTTP. *)
    let authorize () = incr attempts; false in
    Eio.Fiber.both
      (fun () ->
        Masc.Keeper_chat_slack.adapter_loop ~release_reply:None ~authorize ~clock:(Eio.Stdenv.clock env)
          ~keeper_name ~token ~channel:session_channel ~thread_ts:session_root
          ~recipient:Slack_chat_stream.Direct_message ~mentionable:[] ~events
          ~on_send_result:(fun result -> outcomes := result :: !outcomes) ())
      (fun () ->
        (* The adapter missed registration while Verifying and now awaits events. *)
        (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
         | Ok () -> ()
         | Error _ -> fail "same-token hello failed");
        close_session (fun () -> Ok ());
        Events.publish events (Events.Run_started { run_id = "run-answer"; thread_id = "thread" });
        List.iter (Events.publish events) (tool_call 0 "Read" @ answer @ [ run_finished ]);
        Events.close events);
    !attempts, !outcomes
  in
  check bool "no status or task card writes after hello" true
    (run [] = (0, [ Ok () ]));
  check bool "only the ordinary reply still requests authorization" true
    (run [ reply_details "Done." ] = (1, [ Error Slack_rest_client.Delivery_withdrawn ]))

(* The app's settings are saved again while a turn owes its answer. The
   answer waits for the app's hello, and another token does not carry it. *)
let test_an_answer_waits_while_its_app_is_verified () =
  let module Events = Masc.Keeper_chat_events in
  Eio_main.run @@ fun env ->
  with_session_app @@ fun _ ->
  let keeper_name = feedback_keeper in
  let bot, token =
    match Slack_apps.open_keeper_bot ~keeper_name with
    | Some app -> app
    | None -> fail "missing app before reload"
  in
  let run ~saved_token =
    let events = Events.create () in
    let asked = ref 0 and outcomes = ref [] in
    let authorize () = incr asked; false in
    let verify bot_token =
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Bot_checked { bot_token; bot })
    in
    verify token;
    List.iter (Events.publish events)
      [ Events.Run_started { run_id = "run-answer"; thread_id = "thread" }
      ; reply_details "Done."; run_finished ];
    Events.close events;
    Eio.Fiber.both
      (fun () ->
        Masc.Keeper_chat_slack.adapter_loop ~release_reply:None ~authorize ~clock:(Eio.Stdenv.clock env)
          ~keeper_name ~token ~channel:session_channel ~mentionable:[] ~events
          ~on_send_result:(fun result -> outcomes := result :: !outcomes) ())
      (fun () ->
        check bool "the adapter has read the terminal event" true
          (Option.is_none (Events.take_nonblocking events));
        check int "no access is read before the hello" 0 !asked;
        check bool "the answer is still owed" true (!outcomes = []);
        verify saved_token;
        match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
        | Ok () -> ()
        | Error _ -> fail "hello failed");
    check bool "the answer settles once" true
      (!outcomes = [ Error Slack_rest_client.Delivery_withdrawn ]);
    !asked
  in
  check int "the same app reads the access as it now is" 1 (run ~saved_token:token);
  check int "another token sends nothing" 0 (run ~saved_token:"rotated-fixture-token")

let test_tool_made_files_go_with_the_reply () =
  let tiny_png =
    Base64.decode_exn
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII="
  in
  let base_path = Filename.temp_dir "keeper-chat-slack-tool-files-" "" in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base_path;
      Fs_compat.clear_fs ())
    (fun () ->
       let store = Attachment_store.create ~base_path in
       let stored ~filename ~origin bytes =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename ~origin
             ~created_by:feedback_keeper ~retention:Attachment_store.Durable store ~bytes
         with
         | Ok (meta : Attachment_store.meta) -> meta
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       let generated = stored ~filename:"generated-0.png" ~origin:Attachment_store.Model_generated tiny_png in
       let capture =
         stored ~filename:"screen.png" ~origin:Attachment_store.Tool_capture (tiny_png ^ "capture")
       in
       let uploaded = stored ~filename:"mine.png" ~origin:Attachment_store.Model_generated (tiny_png ^ "asker") in
       let uploads = ref [] in
       let stream = Masc.Keeper_chat_events.create () in
       let attachment role (meta : Attachment_store.meta) =
         Masc.Keeper_chat_events.Attachment_emitted
           { attachment_id = meta.id; role; tool_call_id = Some "tc-1"; caption = None }
       in
       List.iter (Masc.Keeper_chat_events.publish stream)
         [ Masc.Keeper_chat_events.Run_started { run_id = "r1"; thread_id = "t1" }
         ; attachment Masc.Keeper_chat_events.Attachment_tool generated
         ; attachment Masc.Keeper_chat_events.Attachment_tool capture
         ; attachment Masc.Keeper_chat_events.Attachment_user uploaded
         ; reply_details "Here is the picture."
         ; Masc.Keeper_chat_events.Run_finished { run_id = "r1" }
         ];
       Masc.Keeper_chat_events.close stream;
       let outcomes = ref [] in
       S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
         ~send_plain:(fun ~content:_ -> Ok ())
         ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
         ~base_path
         ~upload_files:(accept_files (fun file -> uploads := file.filename :: !uploads))
         ~on_send_result:(fun r -> outcomes := r :: !outcomes)
         ();
       check bool "turn settled Ok" true (!outcomes = [ Ok () ]);
       check (list string) "only the file the model made goes with the reply"
         [ "generated-0.png" ] (List.rev !uploads))

let with_generated_image run =
  let tiny_png =
    Base64.decode_exn
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII="
  in
  let base_path = Filename.temp_dir "keeper-chat-slack-media-" "" in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base_path;
      Fs_compat.clear_fs ())
    (fun () ->
       let store = Attachment_store.create ~base_path in
       let meta =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"chart.png"
             ~origin:Attachment_store.Model_generated ~created_by:"keeper"
             ~retention:Attachment_store.Durable store ~bytes:tiny_png
         with
         | Ok meta -> meta
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       run ~base_path ~store ~tiny_png meta)

let test_cancelled_file_notice_keeps_the_answer_receipt () =
  let module E = Masc.Keeper_chat_events in
  let module R = Slack_rest_client in
  with_generated_image @@ fun ~base_path ~store:_ ~tiny_png:_ (meta : Attachment_store.meta) ->
  let run ?(stream = false) text =
    let pages = ref [] and suffix_sent = ref false in
    let transport =
      { S.start_stream = (fun ~chunks:_ -> Ok "preview")
      ; append_stream = (fun ~ts:_ ~chunks:_ -> Ok ())
      ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks ~blocks:_ ~session_status:_ ->
          suffix_sent := chunks <> []; Ok ())
      ; delete_stream = (fun ~ts:_ -> fail "the answer was accepted")
      }
    in
    let stream_transport = if stream then Some transport else None in
    let prefix = if stream then [said 0 "First. "] else [] in
    interrupt_reply ~answer:answer_turn (fun ~notify ~on_visible_reply ->
      let events = E.create () in
      List.iter (E.publish events)
        ([ E.Run_started { run_id = "run-answer"; thread_id = "thread" }
         ; E.Attachment_emitted
             { attachment_id = meta.id; role = Attachment_assistant
             ; tool_call_id = None; caption = None } ]
         @ prefix @ [reply_details ~terminal_stream_scope:0 text; run_finished]);
      E.close events;
      S.adapter_loop ~keeper_name:feedback_keeper ~events ~base_path ?stream_transport
        ~upload_files:(fun ~on_sharing:_ _ -> Error (R.Staging_failed R.Delivery_withdrawn))
        ~send_blocks:(fun ~content ~blocks:_ -> pages := content :: !pages; Ok ())
        ~send_plain:(fun ~content:_ ->
          if stream then check bool "the final suffix was accepted" true !suffix_sent
          else check string "every page was accepted" text (String.concat "" (List.rev !pages));
          notify ();
          Eio.Fiber.await_cancel ())
        ~on_visible_reply ()) (Ok ())
  in
  run "Answer.";
  run (String.make (Slack_limits.markdown_text_chars + 1) 'a');
  run ~stream:true "First. Last."

let test_supplementary_file_before_refused_text () =
  let module E = Masc.Keeper_chat_events in
  let module R = Slack_rest_client in
  with_generated_image @@ fun ~base_path ~store:_ ~tiny_png:_ (meta : Attachment_store.meta) ->
  let refusal = R.refusal_of_code "invalid_blocks" in
  let run ~upload_files ~status expected =
    let events = E.create () in
    List.iter (E.publish events)
      [ E.Run_started { run_id = "run-answer"; thread_id = "thread" }
      ; E.Attachment_emitted
          { attachment_id = meta.id; role = Attachment_assistant
          ; tool_call_id = None; caption = None }
      ; reply_details "Here is the chart."
      ; run_finished ];
    E.close events;
    let reports = ref [] and receipts = ref [] and outcomes = ref [] in
    let posts = ref 0 in
    S.adapter_loop ~keeper_name:feedback_keeper ~events ~base_path ~upload_files
      ~on_upload:(fun (report : Masc.Connector_upload.t) ->
        reports := (report.required, report.status) :: !reports)
      ~send_plain:(fun ~content:_ -> fail "unexpected plain send")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        incr posts;
        check bool "supplementary file settled before the text post" true
          (!reports = [false, status]);
        Error refusal)
      ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
      ~on_send_result:(fun result -> outcomes := result :: !outcomes)
      ();
    check int "one text post, no preview" 1 !posts;
    check bool "text refusal survives file settlement" true (!outcomes = [Error refusal]);
    check bool "no answer reference, retain conversation visibility" true
      (!receipts = [None, Error expected])
  in
  run ~upload_files:(fun ~on_sharing:_ _ -> Error (R.Staging_failed R.Delivery_withdrawn))
    ~status:Connector_laws.Unshared Connector_laws.Nothing_visible;
  run ~upload_files:(fun ~on_sharing _ ->
      on_sharing R.In_flight;
      Error (R.Sharing_failed (R.Other "share response lost")))
    ~status:Connector_laws.Share_unknown Connector_laws.Possibly_visible;
  run ~upload_files:(accept_files ignore)
    ~status:(Connector_laws.Shared (Some ["F1"])) Connector_laws.Possibly_visible

let test_the_notice_of_missing_files () =
  let module L = Masc.Keeper_chat_left_out in
  let sent = L.files L.empty (Connector_laws.Shared ()) ~count:4 in
  check (option string) "shared files need no notice" None (L.notice sent);
  let lost = L.files sent Connector_laws.Unshared ~count:2 in
  let unclear = L.files lost Connector_laws.Share_unknown ~count:1 in
  check (option string) "distinguish a refused batch, an unknown share and an unread file"
    (Some ("파일 2개를 올리지 못했습니다.\n파일 1개가 올라갔는지 확인하지 못했습니다."
           ^ "\n파일 1개를 읽지 못해 올리지 못했습니다."))
    (L.notice (L.unread unclear))

let test_local_media_delivery () =
  with_generated_image (fun ~base_path ~store ~tiny_png (meta : Attachment_store.meta) ->
       let audio_dir =
         Filename.concat
           (Common.masc_dir_from_base_path ~base_path)
           Voice_bridge_core.audio_dirname
       in
       Fs_compat.mkdir_p audio_dir;
       let audio_bytes = "ID3\x03\x00\x00\x00\x00\x00\x00test-mp3" in
       let voice_token = Voice_bridge_core.fresh_audio_token () in
       let audio_file = Filename.concat audio_dir (voice_token ^ ".mp3") in
       Fs_compat.save_file audio_file audio_bytes;
       let run_with ?base_url ?on_upload ?on_visible_reply ?stream_transport
           ?(send_plain = fun ~content:_ -> Ok ()) ~upload_files events =
         let sent_blocks = ref [] in
         let outcomes = ref [] in
         let stream = Masc.Keeper_chat_events.create () in
         List.iter (Masc.Keeper_chat_events.publish stream) events;
         Masc.Keeper_chat_events.close stream;
         S.adapter_loop ~keeper_name:feedback_keeper ~events:stream ~send_plain
           ~send_blocks:(fun ~content:_ ~blocks ->
             sent_blocks := blocks @ !sent_blocks;
             Ok ())
           ~base_path ~upload_files ?stream_transport ?base_url ?on_upload ?on_visible_reply
           ~on_send_result:(fun r -> outcomes := r :: !outcomes)
           ();
         (!sent_blocks, List.rev !outcomes)
       in
       (* 1. Local Image_block, Audio_block, Agent_core_media_delta + duplicate
          Attachment_emitted upload directly; Attachment_user is never re-uploaded. *)
       let module E = Masc.Keeper_chat_events in
       let module Outcome = Masc.Keeper_turn_outcome in
       let started = E.Run_started { run_id = "run-answer"; thread_id = "thread" } in
       let media_only = reply_details ~turn_outcome:Outcome.No_visible_reply "" in
       let made attachment_id =
         E.Attachment_emitted
           { attachment_id; role = Attachment_tool; tool_call_id = Some "speak"; caption = None }
       in
       let value = "orchard-fixture" in
       check (result unit string) "keeper-specific masking" (Ok ())
         (Masc.Keeper_secret_projection.set_env_entry ~base_path ~keeper_name:feedback_keeper
            ~scope:Keeper_secret ~name:"REPORT_CODE" ~value);
       let document ?filename bytes =
         match Attachment_store.put ~declared_mime:"text/plain" ?filename
             ~origin:Attachment_store.Model_generated ~created_by:"keeper"
             ~retention:Attachment_store.Durable store ~bytes with
         | Ok meta -> meta.id
         | Error failure -> fail (Attachment_store.put_error_to_string failure)
       in
       let named = document ~filename:("chart-" ^ value ^ ".txt") "one" in
       let unnamed = document "two" in
       let sent = ref [] in
       let _, results =
         run_with
           ~upload_files:(accept_files (fun file ->
             sent := (file.filename, file.title, file.bytes) :: !sent))
           [started; made named; made unnamed
           ; E.Attachment_emitted
               { attachment_id = named; role = Attachment_assistant
               ; tool_call_id = None; caption = Some ("Report " ^ value) }
           ; media_only; run_finished]
       in
       check bool "generated documents sent" true (results = [Ok ()]);
       check (list (triple string (option string) string))
         "mask both labels after deduplication, keep bytes and name missing files by position"
         [ "chart-[REDACTED].txt", Some "Report [REDACTED]", "one"; "file-2.txt", None, "two" ]
         (List.rev !sent);
       let module R = Slack_rest_client in
       let limit = R.max_files_per_upload in
       let names = List.init (2 * limit + 1) (fun i -> Printf.sprintf "report-%d.txt" i) in
       let media = List.map (fun filename -> made (document ~filename filename)) names in
       let check_grouped ?fail_at ~expected events =
         let groups = ref [] and receipts = ref [] in
         let upload_files ~on_sharing files =
           groups := List.map (fun (file : R.upload_file_spec) -> file.filename) files :: !groups;
           match fail_at with
           | Some (index, failure) when index = List.length !groups -> Error failure
           | Some _ | None -> accept_files ignore ~on_sharing files
         in
         let reports = ref [] in
         let _, results = run_with ~upload_files
             ~on_upload:(fun report -> reports := report :: !reports)
             ~on_visible_reply:(fun ~answer:_ r -> receipts := r :: !receipts) events in
         let module U = Masc.Connector_upload in
         check int "one observation per group" (List.length !groups) (List.length !reports);
         List.iteri (fun i (report : U.t) ->
           check bool "media-only group is required" true report.required;
           let count = List.length (List.nth (List.rev !groups) i) in
           let expected = match fail_at with
             | Some (n, R.Staging_failed _) when n = i + 1 -> Connector_laws.Unshared
             | Some (n, R.Sharing_failed _) when n = i + 1 -> Share_unknown
             | Some _ | None ->
               Shared (Some (List.init count (fun i -> Printf.sprintf "F%d" (i + 1))))
           in
           check int "receipt covers exactly that group" count report.count;
           check bool "confirmed file ids only" true (report.status = expected))
           (List.rev !reports);
         check bool "one aggregate receipt" true (!receipts = [expected]);
         check bool "one send result" true
           (match results, fail_at with
            | [Ok ()], None -> true
            | [Error err], Some (_, (R.Staging_failed expected | Sharing_failed expected)) ->
              err = expected
            | _ -> false);
         List.rev !groups
       in
       let grouped_events = started :: media @ media @ [media_only; run_finished] in
       let cancel_preparation ~required =
         let groups = ref [] and replies = ref [] in
         let events = E.create () in
         let prefix, body =
           if required then [made (String.make 64 'f')], media_only
           else [], reply_details "Here."
         in
         List.iter (E.publish events)
           (started :: prefix @ media @ media @ [body; run_finished]);
         E.close events;
         (match Eio.Switch.run (fun sw ->
            (* Cancel immediately before the worker takes the filename
               snapshot. A media-only turn has no mentions, so use its
               first unread attachment's separate receipt instead. *)
            let cancel () = Eio.Switch.fail sw Exit in
            S.adapter_loop ~keeper_name:feedback_keeper ~events ~base_path
              ~extra_mentionable:(fun () -> cancel (); [])
              ~upload_files:(fun ~on_sharing:_ _ -> fail "cancelled upload")
              ~send_plain:(fun ~content:_ -> fail "cancelled notice")
              ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "cancelled reply")
              ~on_upload:(fun (group : Masc.Connector_upload.t) ->
                Eio.Fiber.check ();
                check bool "required depends on the reply" required group.required;
                check bool "cancelled before dispatch" true (group.status = Connector_laws.Unshared);
                if required && !groups = [] then cancel ();
                groups := group.count :: !groups)
              ~on_visible_reply:(fun ~answer result ->
                Eio.Fiber.check ();
                replies := (answer, result) :: !replies) ()) with
          | () -> fail "cancellation did not propagate"
          | exception Exit -> ());
         let expected = [limit; limit; 1] in
         check (list int) "one receipt per unshared group without replaying a refusal"
           (if required then 1 :: expected else expected) (List.rev !groups);
         check bool "one interrupted reply without an answer reference" true
           (!replies = [None, Error Connector_laws.Nothing_visible])
       in
       cancel_preparation ~required:false;
       cancel_preparation ~required:true;
       let full = check_grouped ~expected:(Ok ()) grouped_events in
       check (list int) "split at per-request bound" [limit; limit; 1] (List.map List.length full);
       check (list string) "first appearances in reply order" names (List.concat full);
       let lost = R.Other "interrupted" in
       let incomplete =
         check_grouped ~fail_at:(2, R.Sharing_failed lost)
           ~expected:(Error Connector_laws.Possibly_visible) grouped_events
       in
       check (list (list string)) "do not resend neighbours or discard later files" full incomplete;
       let one_group = [started; made named; media_only; run_finished] in
       ignore (check_grouped ~fail_at:(1, R.Staging_failed lost)
                 ~expected:(Error Connector_laws.Nothing_visible) one_group : string list list);
       ignore (check_grouped ~fail_at:(1, R.Sharing_failed lost)
                 ~expected:(Error Connector_laws.Possibly_visible) one_group : string list list);
       let cancel_at ?stream_transport ?(events = grouped_events) ~batch ~signals expected =
         let attempts = ref 0 and groups = ref [] in
         let on_upload (report : Masc.Connector_upload.t) =
           Eio.Fiber.check ();
           groups := report.status :: !groups
         in
         interrupt_reply (fun ~notify ~on_visible_reply ->
           let upload_files ~on_sharing files =
             incr attempts;
             if !attempts < batch then accept_files ignore ~on_sharing files
             else (
               List.iter on_sharing signals;
               notify ();
               Eio.Fiber.await_cancel ())
           in
           run_with ?stream_transport ~upload_files ~on_upload ~on_visible_reply events) (Error expected);
         check int "no subsequent attempt" batch !attempts;
         let groups = List.rev !groups in
         let pending = match List.rev signals with
           | Slack_rest_client.In_flight :: _ -> Connector_laws.Share_unknown
           | Rejected_429 :: _ | [] -> Unshared in
         check bool "interrupted group" true (List.nth groups (batch - 1) = pending);
         check bool "unattempted groups not shared" true
           (List.for_all ((=) Connector_laws.Unshared) (List.drop batch groups));
         check bool "completed groups remain confirmed" true
           (List.for_all (function Connector_laws.Shared (Some _) -> true | _ -> false)
              (List.take (batch - 1) groups))
       in
       cancel_at ~batch:1 ~signals:[] Connector_laws.Nothing_visible;
       cancel_at ~batch:1 ~signals:[In_flight] Connector_laws.Possibly_visible;
       cancel_at ~batch:1 ~signals:[In_flight; Rejected_429] Connector_laws.Nothing_visible;
       cancel_at ~batch:2 ~signals:[] Connector_laws.Possibly_visible;
       cancel_at ~batch:2 ~signals:[In_flight; Rejected_429] Connector_laws.Possibly_visible;
       let transport ?(start = Ok "s1") ?(append = fun ~ts:_ ~chunks:_ -> Ok ())
           ?(stop = fun () -> Ok ()) ?(delete = fun () -> Ok ()) () =
         { S.start_stream = (fun ~chunks:_ -> start)
         ; append_stream = append
         ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ -> stop ())
         ; delete_stream = (fun ~ts:_ -> delete ())
         }
       in
       let cancel_with_preview ?start ?append ?(scope = 0) ?(signals = []) preview answer expected =
         let events =
           started :: preview @ [made named; reply_details ~terminal_stream_scope:scope answer; run_finished]
         in
         cancel_at ~stream_transport:(transport ?start ?append ()) ~events ~batch:1 ~signals expected
       in
       let done_text = [said 0 "Done. "] in
       let uncertain = Error (Slack_chat_stream.Transport lost) in
       cancel_with_preview done_text "Done." Connector_laws.Possibly_visible;
       cancel_with_preview ~start:uncertain done_text "Done." Connector_laws.Possibly_visible;
       cancel_with_preview ~signals:[In_flight; Rejected_429] done_text "Done. More follows."
         Connector_laws.Possibly_visible;
       cancel_with_preview done_text "Different." Connector_laws.Nothing_visible;
       cancel_with_preview ~scope:1 done_text "Done." Connector_laws.Nothing_visible;
       cancel_with_preview ~start:uncertain ~scope:1 done_text "Done." Connector_laws.Possibly_visible;
       cancel_with_preview ~start:uncertain ~scope:1 done_text "Done. More follows."
         Connector_laws.Nothing_visible;
       cancel_with_preview (tool_call 0 "Read") "Done." Connector_laws.Nothing_visible;
       let attempted = ref 0 in
       let append ~ts:_ ~chunks =
         if List.exists (function
           | Slack_chat_stream.Markdown_text _ -> true
           | Task_update _ | Plan_update _ -> false) chunks
         then (incr attempted; uncertain)
         else Ok ()
       in
       let appended = tool_call 0 "Read" @ [said 1 "Done. "] in
       cancel_with_preview ~append ~scope:1 appended "Done." Connector_laws.Possibly_visible;
       cancel_with_preview ~append ~scope:2 appended "Done." Connector_laws.Possibly_visible;
       cancel_with_preview ~append ~scope:1 appended "Another." Connector_laws.Nothing_visible;
       check int "each unacknowledged append was attempted" 3 !attempted;
       let cancel_cleanup point ~fail_first expected =
         let attempts = ref 0 in
         interrupt_reply (fun ~notify ~on_visible_reply ->
           let pause () = notify (); Eio.Fiber.await_cancel () in
           let stream_transport = transport
               ~stop:(fun () -> if point = `Stop then pause () else Ok ())
               ~delete:(fun () -> if point = `Delete then pause () else Ok ()) () in
           let upload_files ~on_sharing files =
             incr attempts;
             if fail_first && !attempts = 1 then Error (R.Staging_failed lost)
             else accept_files ignore ~on_sharing files
           in
           run_with ~stream_transport ~upload_files ~on_visible_reply
             (started :: tool_call 0 "Read" @ media @ [media_only; run_finished])) expected;
         check int "all file groups attempted before cleanup" (List.length full) !attempts
       in
       cancel_cleanup `Stop ~fail_first:false (Ok ());
       cancel_cleanup `Delete ~fail_first:false (Ok ());
       cancel_cleanup `Stop ~fail_first:true (Error Connector_laws.Possibly_visible);
       let no_upload ~on_sharing:_ _ = fail "unexpected upload" in
       let base_url = "https://masc.example.com" in
       let uploads = ref [] in
       let local_url = Attachment_store.url_of_id meta.id in
       let blocks, outcomes =
         run_with
           ~upload_files:(accept_files (fun file ->
             uploads := (file.filename, file.content_type, String.length file.bytes) :: !uploads))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r1"; thread_id = "t1" }
           ; Masc.Keeper_chat_events.Image_block
               { url = local_url; caption = Some "Chart" }
           ; Masc.Keeper_chat_events.Agent_core_media_delta
               { index = 0
               ; media_type = "image/png"
               ; source_type = Agent_core.Types.Base64_kind
               ; media_ref = local_url
               ; response = { response_generation = 0; response_scope = 0 }
               }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = meta.id
               ; role = Masc.Keeper_chat_events.Attachment_assistant
               ; tool_call_id = None
               ; caption = Some "dup"
               }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = meta.id
               ; role = Masc.Keeper_chat_events.Attachment_user
               ; tool_call_id = None
               ; caption = None
               }
           ; Masc.Keeper_chat_events.Audio_block
               { token = voice_token
               ; mime = "audio/mpeg"
               ; message_text = "Spoken reply"
               ; duration_sec = Some 1.2
               }
           ; reply_details "Here are your files."
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r1" }
           ]
       in
       check bool "turn settled Ok" true (outcomes = [ Ok () ]);
       check (list (triple string string int))
         "local image deduped once and local audio uploaded"
         [ ("chart.png", "image/png", String.length tiny_png)
         ; ("voice.mp3", "audio/mpeg", String.length audio_bytes)
         ]
         (List.rev !uploads);
       check bool "no fallback image URL block emitted when upload succeeded" false
         (List.exists (fun b -> contains (json_string b) "\"type\":\"image\"") blocks);
       (* The voice tool emits an attachment, independent of Audio_block. *)
       let spoken =
         Masc.Keeper_tool_voice_runtime.For_testing.with_clip_attachment
           ~base_dir:base_path ~keeper:feedback_keeper ~audio_file []
       in
       let clip = Yojson.Safe.Util.(spoken |> member "attachment_id" |> to_string) in
       (match Attachment_store.get_meta store ~id:clip with
        | Ok (Some stored) ->
          check (option string) "attachment metadata omits the playback token"
            (Some "voice.mp3") stored.filename
        | Ok None -> fail "voice tool did not persist its clip"
        | Error detail -> fail (Attachment_store.get_error_to_string detail));
       let sent = ref [] in
       let _, spoken_outcomes =
         run_with ~base_url
           ~upload_files:(accept_files (fun file ->
             sent := (file.filename, file.content_type, file.bytes) :: !sent))
           [ started; made clip
           ; E.Audio_block
               { token = voice_token; mime = "audio/mpeg"; message_text = "voice"; duration_sec = None }
           ; media_only; run_finished ]
       in
       check bool "voice-only delivery succeeds" true (spoken_outcomes = [Ok ()]);
       check (list (triple string string string)) "one recording, one upload without the playback token"
         ["voice.mp3", "audio/mpeg", audio_bytes] !sent;
       (* A share can have reached Slack even when its response was lost.
          Neither kind of failure permits advertising a private local URL. *)
       let refusal = Slack_rest_client.refusal_of_code "missing_scope" in
       let unanswered = Slack_rest_client.Network
           (Masc_http_client.Request_failed
              (Masc_http_client.Pool.Exchange_failed "connection reset")) in
       let untold ~content:_ = Error (Slack_rest_client.Other "notice refused") in
       List.iter (fun (failure, told, notice) ->
         let attempted = ref [] and notices = ref [] in
         let blocks, results =
           run_with ~base_url
             ~send_plain:(fun ~content ->
               notices := content :: !notices;
               if told then Ok () else untold ~content)
             ~upload_files:(fun ~on_sharing:_ files ->
               attempted := List.map (fun (file : Slack_rest_client.upload_file_spec) ->
                 file.filename) files :: !attempted;
               Error (Slack_rest_client.Sharing_failed failure))
             [ started
             ; E.Image_block { url = base_url ^ local_url; caption = Some "Chart" }
             ; E.Audio_block
                 { token = voice_token; mime = "audio/mpeg"; message_text = "Spoken reply"
                 ; duration_sec = None }
             ; reply_details ("![chart](" ^ base_url ^ local_url ^ ")")
             ; run_finished ]
         in
         check (list string) "the channel sees only the count and result" [notice] !notices;
         check bool "a missing file that nobody was told of fails the delivery" true
           (results = [if told then Ok () else Error failure]);
         check (list (list string)) "one share attempt" [["chart.png"; "voice.mp3"]] (List.rev !attempted);
         check bool "no private image block or public playback token" false
           (List.exists (fun block ->
              let json = json_string block in
              contains json "\"image_url\"" || contains json voice_token) blocks))
         (List.concat_map (fun (failure, notice) -> [failure, true, notice; failure, false, notice])
            [ refusal, "파일 2개를 올리지 못했습니다."
            ; unanswered, "파일 2개가 올라갔는지 확인하지 못했습니다." ]);
       let rel_fallback_blocks, rel_fallback_outcomes =
         run_with ~send_plain:untold
           ~upload_files:(fun ~on_sharing:_ _ ->
             Error Slack_rest_client.(Sharing_failed (refusal_of_code "missing_scope")))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r2b"; thread_id = "t2b" }
           ; Masc.Keeper_chat_events.Image_block
               { url = local_url; caption = Some "Relative only" }
           ; reply_details "Text still sends without relative image block."
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r2b" }
           ]
       in
       check bool "successful text cannot hide a missing upload without a fallback" true
         (rel_fallback_outcomes = [ Error (Slack_rest_client.refusal_of_code "missing_scope") ]);
       check bool "relative image_url is never emitted as a Block Kit image" false
         (List.exists (fun b -> contains (json_string b) "\"type\":\"image\"")
            rel_fallback_blocks);
       let _media_only_blocks, media_only_outcomes =
         run_with
           ~upload_files:(fun ~on_sharing:_ _ ->
             Error Slack_rest_client.(Sharing_failed (refusal_of_code "missing_scope")))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r2c"; thread_id = "t2c" }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = meta.id
               ; role = Masc.Keeper_chat_events.Attachment_assistant
               ; tool_call_id = None
               ; caption = None
               }
           ; media_only
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r2c" }
           ]
       in
       check bool "media-only upload failure is not masked as Ok" true
         (media_only_outcomes
          = [ Error (Slack_rest_client.refusal_of_code "missing_scope") ]);
       (* 3. External URL (including matching path on a foreign host) stays a URL
          block without reading the local attachment store or calling upload_files,
          and audio traversal tokens never resolve outside the audio directory. *)
       let ext_uploads = ref 0 and ext_notices = ref [] in
       let ext_blocks, ext_outcomes =
         run_with ~base_url:"https://masc.example.com"
           ~send_plain:(fun ~content -> ext_notices := content :: !ext_notices; Ok ())
           ~upload_files:(accept_files (fun _ -> incr ext_uploads))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r3"; thread_id = "t3" }
           ; Masc.Keeper_chat_events.Image_block
               { url = "https://example.com/remote.png"; caption = None }
           ; Masc.Keeper_chat_events.Image_block
               { url = "https://evil.example" ^ local_url; caption = None }
           ; Masc.Keeper_chat_events.Image_block
               { url = local_url ^ "/extra"; caption = None }
           ; Masc.Keeper_chat_events.Audio_block
               { token = "../audio/voice_tok"
               ; mime = "audio/mpeg"
               ; message_text = "Traversal probe"
               ; duration_sec = None
               }
           ; reply_details "Remote image."
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r3" }
           ]
       in
       check bool "the answer arrived without its malformed clip" true (ext_outcomes = [Ok ()]);
       check (list string) "the channel hears of the clip"
         ["파일 1개를 읽지 못해 올리지 못했습니다."] !ext_notices;
       check int "external URLs and traversal tokens never call upload_files" 0
         !ext_uploads;
       check bool "external image stays URL block" true
         (List.exists
            (fun b -> contains (json_string b) "https://example.com/remote.png")
            ext_blocks);
       check bool "foreign-origin attachment URL stays URL block" true
         (List.exists
            (fun b -> contains (json_string b) ("https://evil.example" ^ local_url))
            ext_blocks);
       (* Attachment_emitted and Image_block name one file, even on failure. *)
       let merged_titles = ref [] in
       let merged_blocks, merged_outcomes =
         run_with ~base_url:"https://masc.example.com" ~send_plain:untold
           ~upload_files:(fun ~on_sharing:_ files ->
             List.iter (fun (file : Slack_rest_client.upload_file_spec) ->
               merged_titles := file.title :: !merged_titles) files;
             Error Slack_rest_client.(Sharing_failed (refusal_of_code "missing_scope")))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r4"; thread_id = "t4" }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = meta.id
               ; role = Masc.Keeper_chat_events.Attachment_assistant
               ; tool_call_id = None
               ; caption = None
               }
           ; Masc.Keeper_chat_events.Image_block
               { url = local_url; caption = Some "Merged caption" }
           ; reply_details "Merged image."
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r4" }
           ]
       in
       check bool "a later image block preserves the original upload error" true
         (merged_outcomes = [ Error refusal ]);
       check (list (option string)) "title merged from later Image_block"
         [ Some "Merged caption" ] !merged_titles;
       check bool "a duplicate reference cannot post the local URL" false
         (List.exists (fun block -> contains (json_string block) local_url) merged_blocks);
       (* 5. Another keeper's ephemeral Model_generated attachment is denied by
          can_keeper_read and never uploaded or leaked as a fallback block. *)
       let other_png = tiny_png ^ "other-keeper-bytes" in
       let other_meta =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"secret.png"
             ~origin:Attachment_store.Model_generated ~created_by:"other-keeper"
             ~retention:(Attachment_store.Ephemeral { keeper = "other-keeper" })
             store ~bytes:other_png
         with
         | Ok m -> m
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       let other_url = Attachment_store.url_of_id other_meta.id in
       let other_uploads = ref 0 in
       let other_blocks, other_outcomes =
         run_with ~base_url:"https://masc.example.com"
           ~upload_files:(accept_files (fun _ -> incr other_uploads))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r5"; thread_id = "t5" }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = other_meta.id
               ; role = Masc.Keeper_chat_events.Attachment_assistant
               ; tool_call_id = None
               ; caption = None
               }
           ; Masc.Keeper_chat_events.Image_block
               { url = other_url; caption = Some "Other keeper secret" }
           ; reply_details "Denied cross-keeper upload."
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r5" }
           ]
       in
       check bool "cross-keeper turn settled Ok" true
         (other_outcomes = [ Ok () ]);
       check int "other keeper ephemeral attachment is never uploaded" 0
         !other_uploads;
       check bool "denied cross-keeper local attachment does not leak as image block"
         false
         (List.exists (fun b -> contains (json_string b) "\"type\":\"image\"")
            other_blocks);
       (* 6. Tool captures (named by a tool call or by the model),
          and Connector_inbound images stay behind an explicit post. *)
       let tool_capture_meta =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"browser.png"
             ~origin:Attachment_store.Tool_capture ~created_by:feedback_keeper
             ~retention:(Attachment_store.Ephemeral { keeper = feedback_keeper })
             store ~bytes:(tiny_png ^ "tool-capture")
         with
         | Ok m -> m
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       let inbound_meta =
         match
           Attachment_store.put ~declared_mime:"image/png" ~filename:"inbound.png"
             ~origin:Attachment_store.Connector_inbound ~created_by:"U123"
             ~retention:Attachment_store.Durable store ~bytes:(tiny_png ^ "inbound")
         with
         | Ok m -> m
         | Error err -> fail (Attachment_store.put_error_to_string err)
       in
       let blocked_uploads = ref 0 in
       let blocked_blocks, blocked_outcomes =
         run_with ~base_url:"https://masc.example.com"
           ~upload_files:(accept_files (fun _ -> incr blocked_uploads))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r6"; thread_id = "t6" }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = tool_capture_meta.id
               ; role = Masc.Keeper_chat_events.Attachment_tool
               ; tool_call_id = Some "tc-1"
               ; caption = None
               }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = tool_capture_meta.id
               ; role = Masc.Keeper_chat_events.Attachment_assistant
               ; tool_call_id = None
               ; caption = None
               }
           ; Masc.Keeper_chat_events.Attachment_emitted
               { attachment_id = inbound_meta.id
               ; role = Masc.Keeper_chat_events.Attachment_assistant
               ; tool_call_id = None
               ; caption = None
               }
           ; Masc.Keeper_chat_events.Image_block
               { url = Attachment_store.url_of_id tool_capture_meta.id
               ; caption = Some "Private capture"
               }
           ; reply_details "Blocked implicit uploads."
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r6" }
           ]
       in
       check bool "blocked implicit upload turn settled Ok" true
         (blocked_outcomes = [ Ok () ]);
       check int "tool captures and inbound images never upload" 0
         !blocked_uploads;
       check bool "denied tool capture never leaks as fallback image block" false
         (List.exists (fun b -> contains (json_string b) "\"type\":\"image\"")
            blocked_blocks);
       (* 7. Loopback localhost base_url matches self-origin attachment URLs. *)
       let localhost_uploads = ref 0 in
       let _localhost_blocks, localhost_outcomes =
         run_with ~base_url:"http://localhost:8935"
           ~upload_files:(accept_files (fun _ -> incr localhost_uploads))
           [ Masc.Keeper_chat_events.Run_started { run_id = "r7"; thread_id = "t7" }
           ; Masc.Keeper_chat_events.Image_block
               { url = "http://localhost:8935" ^ local_url; caption = Some "Local" }
           ; reply_details "Localhost self-origin."
           ; Masc.Keeper_chat_events.Run_finished { run_id = "r7" }
           ]
       in
       check bool "localhost self-origin turn settled Ok" true
         (localhost_outcomes = [ Ok () ]);
       check int "localhost self-origin attachment uploads natively" 1
         !localhost_uploads;
       let delta = E.Agent_core_media_delta
           { index = 0; media_type = "image/png"; source_type = Agent_core.Types.Base64_kind
           ; media_ref = local_url; response = { response_generation = 0; response_scope = 0 } } in
       let held = [started; made meta.id; delta; link_block] in
       let control ?(upload_files = no_upload) tail =
         let blocks, outcomes = run_with ~base_url ~upload_files
             (held @ tail @ [run_finished]) in
         check bool "control turn settles once" true (outcomes = [Ok ()]);
         blocks
       in
       List.iter (fun tail ->
         check int "an abandoned or externally delivered attempt publishes no blocks"
           0 (List.length (control tail)))
         [ []; [reply_details ~turn_outcome:Outcome.Input_restart ""]
         ; [reply_details ~turn_outcome:Outcome.Terminal_effect_settled ""; effect_completed] ];
       List.iter (fun receipt ->
         let uploads = ref 0 in
         let blocks = control ~upload_files:(accept_files (fun _ -> incr uploads))
             (reply_details ~turn_outcome:Outcome.Continuation_checkpoint "" :: receipt) in
         check int "a checkpoint uploads its image once" 1 !uploads;
         check int "the link and the status" 2 (List.length blocks);
         check int "the link once" 1
           (List.length (List.filter (fun block ->
              contains (json_string block) "https://example.com") blocks));
         let blocks = control
             (reply_details ~turn_outcome:Outcome.Awaiting_gate_approval "" :: receipt) in
         check int "a recorded approval releases no media" 1 (List.length blocks);
         let wire = json_string (List.hd blocks) in
         check bool "the status explains that approval cannot send these files" true
           (contains wire "작업을 승인해도 파일은 자동으로 전송되지 않습니다.");
         List.iter (fun private_value -> check bool "no file references on the approval" false
             (contains wire private_value)) [meta.id; "chart.png"; "https://example.com"])
         [ []; [effect_completed] ];
       let restart = E.Agent_core_runtime_attempt_started { runtime_id = None; attempt_index = Some 1 } in
       let status = control [restart; reply_details ~turn_outcome:Outcome.Awaiting_gate_approval ""] in
       check int "one status after a new attempt" 1 (List.length status);
       check bool "an earlier attempt's files are not missing from this one" false
         (contains (json_string (List.hd status)) "첨부 파일");
       (match Attachment_store.delete_unreferenced store ~sha256:meta.sha256 with
        | Ok true -> ()
        | Ok false -> fail "missing chart fixture"
        | Error detail -> fail detail);
       let check_wait id expected =
         let waiting = reply_details ~turn_outcome:Outcome.Awaiting_gate_approval "" in
         let blocks, outcomes =
           run_with ~upload_files:no_upload [started; made id; waiting; run_finished]
         in
         check bool "approval sends only its status" true
           (outcomes = [Ok ()] && List.length blocks = 1);
         let wire = json_string (List.hd blocks) in
         check bool "explain missing files but keep intentional exclusions silent"
           expected (contains wire "작업을 승인해도 파일은 자동으로 전송되지 않습니다.");
         check bool "no file identity on the status" false (contains wire id)
       in
       check_wait meta.id true;
       check_wait tool_capture_meta.id false;
       let cancel_after_refusal ?upload_files file ~required expected =
         let reports = ref [] in
         interrupt_reply (fun ~notify ~on_visible_reply ->
           let pause () =
             check bool "one unshared file before interruption" true
               (!reports = [Masc.Connector_upload.refused Slack ~required]);
             notify ();
             Eio.Fiber.await_cancel ()
           in
           let stream_transport, body =
             if required then
               Some (transport ~delete:pause ()), tool_call 0 "Read" @ [file; media_only]
             else None, [file; reply_details "Here."]
           in
           let events = E.create () in
           List.iter (E.publish events) (started :: body @ [run_finished]);
           E.close events;
           S.adapter_loop ~keeper_name:feedback_keeper ~events ~base_path
             ?stream_transport ?upload_files
             ~on_upload:(fun report -> reports := report :: !reports)
             ~send_plain:(fun ~content:_ -> fail "unexpected plain send")
             ~send_blocks:(fun ~content:_ ~blocks:_ ->
               if required then fail "unexpected post during cleanup" else pause ())
             ~on_visible_reply ())
           (Error expected)
       in
       cancel_after_refusal ~upload_files:no_upload (made meta.id) ~required:false
         Connector_laws.Possibly_visible;
       cancel_after_refusal ~upload_files:no_upload (made meta.id) ~required:true
         Connector_laws.Nothing_visible;
       cancel_after_refusal (made named) ~required:true Connector_laws.Nothing_visible;
       (* A later post after file settlement uses the REST client's own
          transitions, including the interval before retry authorization. *)
       let cancel_terminal ?stream_transport ?(preview = []) ?(ready = fun () -> true)
           ?(attachment = Some meta.id) ?(on_terminal_post = fun () -> ())
           ?set_activity_status stage expected =
         let reports = ref [] and cancelled = ref false in
         interrupt_reply (fun ~notify ~on_visible_reply ->
           let begin_post on_post =
             let preview_post = !reports = [] && Option.is_some attachment in
             let on_post state =
               if not preview_post && state = R.In_flight then on_terminal_post ();
               on_post state
             in
             if preview_post || !cancelled || not (ready ()) then on_post R.In_flight
             else (
               cancelled := true;
               interrupt_post stage ~notify on_post)
           in
           let events = E.create () in
           let files = Option.to_list (Option.map made attachment) in
           List.iter (E.publish events)
             (started :: preview @ files @
               [reply_details ~terminal_stream_scope:0 "Done. More follows."; run_finished]);
           E.close events;
           S.adapter_loop ~keeper_name:feedback_keeper ~events ~base_path ?stream_transport
             ~upload_files:(accept_files ignore) ~begin_post ?set_activity_status
             ~on_upload:(fun report -> reports := report :: !reports)
             ~send_plain:(fun ~content:_ -> fail "unexpected plain post")
             ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected completed post")
             ~on_visible_reply ())
           (Error expected);
         check int "file count before message cancellation"
           (if Option.is_some attachment then 1 else 0) (List.length !reports)
       in
       List.iter (fun stage ->
         cancel_terminal ~attachment:None stage Connector_laws.Nothing_visible;
         cancel_terminal stage Connector_laws.Nothing_visible;
         cancel_terminal ~stream_transport:(transport ()) stage Connector_laws.Nothing_visible)
         [`Authorize; `Wait; `Reauthorize];
       cancel_terminal `Retry Connector_laws.Possibly_visible;
       cancel_terminal ~attachment:None `Retry Connector_laws.Possibly_visible;
       cancel_terminal ~attachment:(Some named) `Wait Connector_laws.Possibly_visible;
       let stop_posts = ref 0 and statuses = ref [] in
       cancel_terminal ~stream_transport:(transport ()) ~preview:done_text
         ~on_terminal_post:(fun () -> incr stop_posts)
         ~set_activity_status:(fun ~status -> statuses := status :: !statuses; Ok ())
         `Wait Connector_laws.Possibly_visible;
       check int "cleanup respects the pending stopStream Retry-After" 1 !stop_posts;
       check (list string) "the session can still leave processing"
         ["processing"; "active"] (List.rev_map session_status_name !statuses);
       let after_delete result expected =
         let deleted = ref false in
         let delete () = deleted := true; result in
         let stop () = Error (Slack_chat_stream.Rejected
             { error = "invalid_blocks"; messages = [] }) in
         cancel_terminal ~stream_transport:(transport ~delete ~stop ())
           ~preview:done_text ~ready:(fun () -> !deleted) `Wait expected
       in
       after_delete (Ok ()) Connector_laws.Nothing_visible;
       after_delete (Error lost) Connector_laws.Possibly_visible;
       let withheld = ref [] in
       interrupt_reply (fun ~notify ~on_visible_reply ->
         let events = E.create () in
         List.iter (E.publish events)
           [ started
           ; E.Tool_approval_requested
               { tool_call_id = "tc"; approval_id = "ap-upload"; tool_call_name = "keeper_shell"
               ; args = "{}"; question = "Allow?"; because = "policy" }
           ; made named; media_only; run_finished ];
         E.close events;
         S.adapter_loop ~keeper_name:feedback_keeper ~events ~base_path ~upload_files:no_upload
           ~send_plain:(fun ~content:_ -> fail "unexpected text")
           ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected post")
           ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ -> Ok "1700000201.000003")
           ~update_approval:(fun ~ts:_ ~content:_ ~blocks:_ -> notify (); Eio.Fiber.await_cancel ())
           ~on_upload:(fun group -> withheld := group :: !withheld)
           ~on_visible_reply ())
         (Error Connector_laws.Nothing_visible);
       check bool "a prepared file was not shared during approval cleanup" true
         (!withheld = [Masc.Connector_upload.refused Slack ~required:true]);
       let missing_voice = E.Audio_block
           { token = Voice_bridge_core.fresh_audio_token (); mime = "audio/mpeg"
           ; message_text = "not stored"; duration_sec = None } in
       let groups = ref [] in
       let on_upload (report : Masc.Connector_upload.t) =
         groups := (report.required, report.count, report.status) :: !groups in
       let image = E.Image_block { url = base_url ^ local_url; caption = None } in
       ignore (run_with ~base_url ~upload_files:no_upload ~on_upload
         [started; made meta.id; delta; image; missing_voice; missing_voice;
          reply_details "Here."; run_finished]);
       check bool "two missing supplementary files despite five events" true
         (!groups = [false, 1, Connector_laws.Unshared; false, 1, Unshared]);
       List.iter (fun event ->
         List.iter (fun (details, body) ->
           let receipts = ref [] and notices = ref [] in
           let blocks, outcomes =
             run_with ~base_url ~upload_files:no_upload
               ~send_plain:(fun ~content -> notices := content :: !notices; Ok ())
               ~on_visible_reply:(fun ~answer result ->
                 receipts := (Option.is_some answer, Result.is_ok result) :: !receipts)
               [started; event; details; run_finished]
           in
           check (list string) "the channel hears of the file"
             ["파일 1개를 읽지 못해 올리지 못했습니다."] !notices;
           check bool "a file that is gone fails only a reply of files" true
             (match outcomes with
              | [Error (Slack_rest_client.Other _)] -> not body
              | [Ok ()] -> body
              | _ -> false);
           check (list (pair bool bool)) "only a delivered body has an answer receipt"
             [body, body] !receipts;
           check bool "no broken local URLs" false
             (List.exists (fun block -> contains (json_string block) "/api/v1/") blocks))
           [media_only, false; reply_details "Here.", true])
         [made meta.id; delta; missing_voice])

let suites =
  [ ( "thread-routing"
    , [ test_case "deferred reply keeps thread_ts" `Quick
            test_message_body_preserves_reply_thread
      ; test_case "a same-token hello cannot enable an unregistered adapter" `Quick
            test_reload_during_session_registration
      ; test_case "an answer waits while its app is verified again" `Quick
            test_an_answer_waits_while_its_app_is_verified
      ; test_case "settled media uses file uploads and reports unavailable files" `Quick
            test_local_media_delivery
      ; test_case "a cancelled file notice keeps the complete answer receipt" `Quick
            test_cancelled_file_notice_keeps_the_answer_receipt
      ; test_case "a supplementary file may remain visible after Slack refuses the answer" `Quick
            test_supplementary_file_before_refused_text
      ; test_case "the notice of missing files" `Quick test_the_notice_of_missing_files
      ; test_case "a tool's model-made files go with the reply" `Quick
            test_tool_made_files_go_with_the_reply
      ] )
  ]
