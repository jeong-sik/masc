open Alcotest
open Test_keeper_chat_slack_fixture

let test_awaiting_gate_approval_suspends_agent_session () =
  let statuses = ref [] in
  let calls =
    stream_calls_of_run
      (tool_call 0 "Bash"
       @ [ reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval
             "approval needed"
         ; Masc.Keeper_chat_events.Status_block
             { kind = Masc.Keeper_chat_blocks.Awaiting_gate_approval }
         ; run_finished
         ])
  in
  check bool "an external-effect status does not promise a live tool question" false
    (List.exists (fun line -> contains line "in the dashboard") calls);
  check bool "stream stops with session_status=suspended" true
    (List.exists (fun line -> contains line "stop s1 suspended:") calls);
  let _ =
    run_adapter
      ~set_activity_status:(fun ~status ->
        statuses := status :: !statuses;
        Ok ())
      [ Masc.Keeper_chat_events.Run_started { run_id = "run-wait"; thread_id = "t" }
      ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval
          "approval needed"
      ; Masc.Keeper_chat_events.Status_block
          { kind = Masc.Keeper_chat_blocks.Awaiting_gate_approval }
      ; run_finished
      ]
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
  in
  check (list string) "non-stream turn transitions processing -> suspended"
    [ "processing"; "suspended" ]
    (List.rev_map session_status_name !statuses);
  let live_statuses = ref [] in
  let _ =
    run_adapter
      ~set_activity_status:(fun ~status ->
        live_statuses := status :: !live_statuses;
        Ok ())
      [ Masc.Keeper_chat_events.Run_started { run_id = "run-live-approval"; thread_id = "t" }
      ; Masc.Keeper_chat_events.Tool_approval_requested
          { occurrence = None; tool_call_id = "tc-1"
          ; approval_id = "ap-1"
          ; tool_call_name = "keeper_shell"
          ; args = "{}"
          ; question = "allow?"
          ; because = "policy"
          }
      ; Masc.Keeper_chat_events.Tool_approval_settled
          { tool_call_id = "tc-1"
          ; approval_id = "ap-1"
          ; outcome = Masc.Keeper_chat_events.Answered_approve
          }
      ; reply_details "approved and finished"
      ; run_finished
      ]
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
  in
  check (list string) "live tool approval transitions processing -> suspended -> processing -> active"
    [ "processing"; "suspended"; "processing"; "active" ]
    (List.rev_map session_status_name !live_statuses);
  let errored_statuses = ref [] in
  let _ =
    run_adapter
      ~set_activity_status:(fun ~status ->
        errored_statuses := status :: !errored_statuses;
        Ok ())
      [ Masc.Keeper_chat_events.Run_started { run_id = "run-err-approval"; thread_id = "t" }
      ; Masc.Keeper_chat_events.Tool_approval_requested
          { occurrence = None; tool_call_id = "tc-2"
          ; approval_id = "ap-2"
          ; tool_call_name = "keeper_shell"
          ; args = "{}"
          ; question = "allow?"
          ; because = "policy"
          }
      ; Masc.Keeper_chat_events.event_error "turn failed"
      ]
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
  in
  check (list string) "error while suspended returns session to active"
    [ "processing"; "suspended"; "active" ]
    (List.rev_map session_status_name !errored_statuses);
  let retried_statuses = ref [] in
  let _ =
    run_adapter
      ~set_activity_status:(fun ~status ->
        retried_statuses := status :: !retried_statuses;
        Ok ())
      [ Masc.Keeper_chat_events.Run_started { run_id = "run-retry-approval"; thread_id = "t" }
      ; Masc.Keeper_chat_events.Tool_approval_requested
          { occurrence = None; tool_call_id = "tc-3"
          ; approval_id = "ap-3"
          ; tool_call_name = "keeper_shell"
          ; args = "{}"
          ; question = "allow?"
          ; because = "policy"
          }
      ; Masc.Keeper_chat_events.Agent_core_runtime_attempt_started
          { runtime_id = Some "failover-runtime"; attempt_index = Some 1 }
      ; reply_details "retried and finished"
      ; run_finished
      ]
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
  in
  check (list string)
    "runtime attempt restart while suspended resumes processing then active"
    [ "processing"; "suspended"; "processing"; "active" ]
    (List.rev_map session_status_name !retried_statuses)

let count_utf8_codepoints text =
  let len = String.length text in
  let rec loop pos count =
    if pos >= len then count
    else
      let dec = String.get_utf_8_uchar text pos in
      let step = max 1 (Uchar.utf_decode_length dec) in
      loop (pos + step) (count + 1)
  in
  loop 0 0

let test_stream_plan_mode_and_session_title_builders () =
  let start_body =
    Slack_chat_stream.For_testing.build_start_body ~channel_id:"C123"
      ~thread_ts:"1710000000.000001"
      ~recipient:(Slack_chat_stream.Channel_member { user_id = "U1"; team_id = "T1" })
      ~task_display_mode:Slack_chat_stream.Task_display_plan
      ~chunks:
        [ Slack_chat_stream.Task_update
            { id = "t1"; title = "Read"; status = Slack_chat_stream.Task_in_progress }
        ]
      ()
    |> Yojson.Safe.to_string
  in
  check bool "task_display_mode plan encoded" true
    (contains start_body "\"task_display_mode\":\"plan\"");
  let plain_start_body =
    Slack_chat_stream.For_testing.build_start_body ~channel_id:"C123"
      ~thread_ts:"1710000000.000001"
      ~recipient:Slack_chat_stream.Direct_message
      ~chunks:[ Slack_chat_stream.Markdown_text "Hello." ]
      ()
    |> Yojson.Safe.to_string
  in
  check bool "task_display_mode omitted when not supplied" false
    (contains plain_start_body "\"task_display_mode\"");
  let status_with_title =
    Masc.Keeper_chat_slack_post.build_session_status_body ~channel:"D123" ~thread_ts:"1710000000.000001"
      ~title:"오늘 배포 체크" ~status:Masc.Keeper_chat_slack_post.Session_processing ()
  in
  check bool "setStatus body includes optional title on session creation" true
    (contains status_with_title "\"status\":\"processing\""
     && contains status_with_title "\"title\":\"오늘 배포 체크\"");
  let status_without_title =
    Masc.Keeper_chat_slack_post.build_session_status_body ~channel:"D123" ~thread_ts:"1710000000.000001"
      ~status:Masc.Keeper_chat_slack_post.Session_active ()
  in
  check bool "setStatus body omits title when absent" false
    (contains status_without_title "\"title\"");
  check (option string) "blank prompt produces no title" None
    (Slack_chat_stream.session_title_of_prompt "   \n\t ");
  check (option string) "multiline prompt collapses to single line"
    (Some "배포 현황 정리해줘")
    (Slack_chat_stream.session_title_of_prompt "  배포 현황\n  정리해줘  ");
  let limit = Slack_limits.session_title_chars in
  let exact = String.make limit 'a' in
  check (option string) "a full title needs no ellipsis"
    (Some exact) (Slack_chat_stream.session_title_of_prompt exact);
  check (option string) "trailing spaces do not overflow an exact title"
    (Some exact) (Slack_chat_stream.session_title_of_prompt (exact ^ "  "));
  check (option string) "the last title position can mark an omitted word"
    (Some (String.make (limit - 1) 'b' ^ "…"))
    (Slack_chat_stream.session_title_of_prompt (String.make (limit - 1) 'b' ^ " word"));
  check (option string) "control character prevents a malformed title" None
    (Slack_chat_stream.session_title_of_prompt "do\000not use");
  let long_hangul = String.concat "" (List.init (limit + 1) (fun _ -> "가")) in
  (match Slack_chat_stream.session_title_of_prompt long_hangul with
   | Some truncated ->
     check int "Hangul fits in the wire limit" limit (count_utf8_codepoints truncated);
     check bool "truncated Hangul is valid" true (String.is_valid_utf_8 truncated);
     check bool "truncated Hangul ends with ellipsis" true
       (String.ends_with ~suffix:"…" truncated)
   | None -> fail "expected truncated Hangul title")

(* Layer 5: live Text_delta streaming coalesces bursts on cadence and appends
   only the remaining suffix + feedback buttons in chat.stopStream. *)
let test_live_text_waits_for_append_budget () =
  let tick = ref 0. in
  let now () = tick := !tick +. 2.; !tick in
  check (list string) "429 coalesces on append only and stop delivers the unsent suffix"
    [ "start: text one"
    ; "append s1: text  two"
    ; "stop s1 active: text  two three four. +1 blocks"
    ]
    (stream_calls_of_run ~now
       ~append:(fun ~ts:_ -> Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some 60. }))
       [ said 0 "one "; said 0 "two "; said 0 "three "; said 0 "four."
       ; reply_details "one two three four."; run_finished ])
;;

(* Layer 5: Task_display_plan stream emits live Plan_update titles across tool
   start, approval wait, approval resume, and completion before final text. *)
let test_plan_update_emitted_across_tool_and_approval_lifecycle () =
  let lifecycle ?post_approval waiting =
    check (list string) ("plan transitions Working -> " ^ waiting ^ " -> Working -> Completed")
      [ "start: plan Working on tools | card tool-0-1 Bash in_progress"
      ; "append s1: plan " ^ waiting
      ; "append s1: plan Working on tools"
      ; "append s1: card tool-0-1 Bash complete"
      ; "append s1: plan Completed | text All checks passed."
      ; "stop s1 active:  +1 blocks"
      ]
      (stream_calls_of_run ?post_approval
         [ tool_started 0 "Bash"
         ; Masc.Keeper_chat_events.Tool_approval_requested
             { occurrence = None; tool_call_id = "Bash-call"
             ; approval_id = "ap-plan-1"
             ; tool_call_name = "Bash"
             ; args = "{}"
             ; question = "run?"
             ; because = "policy"
             }
         ; Masc.Keeper_chat_events.Tool_approval_settled
             { tool_call_id = "Bash-call"
             ; approval_id = "ap-plan-1"
             ; outcome = Masc.Keeper_chat_events.Answered_approve
             }
         ; tool_result 0 "Bash"
         ; said 1 "All checks passed. "
         ; reply_details "All checks passed."
         ; run_finished
         ])
  in
  (* A person's Keeper and a shared channel show no buttons. *)
  lifecycle "Waiting for approval in the dashboard";
  lifecycle "Waiting for approval in the dashboard"
    ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ -> Error (Slack_rest_client.Other "no post"));
  lifecycle "Waiting for approval"
    ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ -> Ok "1700000201.000003")

let test_plan_title_tracks_remaining_questions () =
  let module E = Masc.Keeper_chat_events in
  let ask id = E.Tool_approval_requested
    { occurrence = None; tool_call_id = id; approval_id = "ap-" ^ id; tool_call_name = "Edit"
    ; args = "{}"; question = "private prompt"; because = "private rule" }
  and finish id = E.Tool_approval_settled
    { tool_call_id = id; approval_id = "ap-" ^ id; outcome = E.Answered_deny }
  in
  let ordinary = "append s1: plan Waiting for approval"
  and dashboard = "append s1: plan Waiting for approval in the dashboard" in
  let run ~posted ~resolved_first expected =
    let attempts = ref 0 in
    let post_approval ~wait:_ ~content:_ ~blocks:_ =
      incr attempts;
      if !attempts = posted then Ok "1700000201.000005"
      else Error (Slack_rest_client.Other "private transport failure")
    in
    let last = if resolved_first = "one" then "two" else "one" in
    let calls = stream_calls_of_run ~post_approval
        [ tool_started 0 "Edit"; ask "one"; ask "two"; finish resolved_first
        ; finish resolved_first; finish last; tool_result 0 "Edit"
        ; said 1 "Done. "; reply_details "Done."; run_finished ]
    in
    check int "one attempt per question" 2 !attempts;
    check (list string) "only an unanswered question without a card needs the dashboard"
      ([ "start: plan Working on tools | card tool-0-1 Edit in_progress" ] @ expected @
       [ "append s1: plan Working on tools"; "append s1: card tool-0-1 Edit complete"
       ; "append s1: plan Completed | text Done."; "stop s1 active:  +1 blocks" ]) calls
  in
  run ~posted:1 ~resolved_first:"one" [ordinary; dashboard];
  run ~posted:1 ~resolved_first:"two" [ordinary; dashboard; ordinary];
  run ~posted:2 ~resolved_first:"one" [dashboard; ordinary];
  run ~posted:2 ~resolved_first:"two" [dashboard]

let session_closed turn =
  let would_send = ref false in
  let _ =
    Slack_session_turn.update (Some turn) ~previous:None ~requested:Session_processing
      (fun ~status:_ -> would_send := true; Error ())
  in
  not !would_send

let test_explicit_session_close_preserves_closed_terminal_status () =
  with_session_app @@ fun session_turn ->
  let start ~chunks:_ = close_session (fun () -> Ok ()); Ok () in
  check (list string) "stopStream sends session_status=closed"
    [ "start: text Goodbye."; "stop s1 closed:  +1 blocks" ]
    (stream_calls_of_run ~session_turn ~start
       [ reply_details "Goodbye."; run_finished ])

let test_session_close_dominates_replacement_and_approval () =
  with_session_app @@ fun session_turn ->
  let statuses = ref [] in
  let set_activity_status ~status = statuses := status :: !statuses; Ok () in
  let start ~chunks:_ =
    if not (session_closed session_turn) then close_session (fun () -> Ok ());
    Ok ()
  in
  let calls =
    stream_calls_of_run ~session_turn ~set_activity_status ~start
      ([ said 0 "Checking. " ] @ tool_call 1 "Read"
       @ [ reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval
             "approval needed"
         ; Masc.Keeper_chat_events.Status_block
             { kind = Masc.Keeper_chat_blocks.Awaiting_gate_approval }
         ; run_finished ])
  in
  check bool "an intermediate replacement preserves close" true
    (List.exists (fun call -> contains call "stop s1 closed:") calls);
  check bool "the terminal stop preserves close during approval" true
    (List.exists (fun call -> contains call "stop s2 closed:") calls);
  check (list string) "no setStatus after confirmation" [ "processing" ]
    (List.rev_map session_status_name !statuses)

let test_cancel_discard_queued_behind_close () =
  Eio_main.run @@ fun _ ->
  let module E = Masc.Keeper_chat_events in
  let run trigger =
    with_session_app @@ fun session_turn ->
    Eio.Switch.run @@ fun sw ->
    let events = E.create () in
    List.iter (E.publish events)
      [ E.Run_started { run_id = "run-answer"; thread_id = "thread" }
      ; said 0 "Checking. "; trigger ];
    E.close events;
    let release, acknowledge = Eio.Promise.create () in
    let opened, ready = Eio.Promise.create () in
    let calls = ref [] in
    let start_stream ~chunks:_ =
      (* The close owns the status lock on a different switch. The adapter
         then consumes the queued event and blocks on that same lock before
         the controller waiting on [opened] gets to run. *)
      Eio.Fiber.fork ~sw (fun () ->
        close_session (fun () -> Eio.Promise.await release; Ok ()));
      Eio.Promise.resolve ready ();
      Ok "draft"
    in
    let stream_transport =
      { Masc.Keeper_chat_slack_stream.start_stream
      ; append_stream = (fun ~ts:_ ~chunks:_ -> fail "unexpected append")
      ; stop_stream = (fun ~wait ~ts ~chunks ~blocks ~session_status ->
          Eio.Fiber.check ();
          calls := stop_line ~wait ~ts ~chunks ~blocks ~session_status :: !calls;
          Ok ())
      ; delete_stream = (fun ~ts:_ -> fail "interrupted discard must not delete")
      }
    in
    (match Eio.Switch.run (fun turn_sw ->
       Eio.Fiber.fork ~sw:turn_sw (fun () ->
         run_turn ~keeper_name:feedback_keeper ~session_turn ~events ~stream_transport
           ~send_plain:(fun ~content:_ -> fail "unexpected plain post")
           ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected blocks post") ());
       Eio.Promise.await opened;
       Eio.Switch.fail turn_sw Exit;
       Eio.Promise.resolve acknowledge ()) with
     | () -> fail "the adapter switch did not fail"
     | exception Exit -> ());
    check (list string) "protected cleanup stops the original stream once after close"
      [ "stop draft closed (no wait): " ] !calls
  in
  run (tool_started 1 "Read");
  run run_finished

let test_close_targets_only_live_turns () =
  Eio_main.run @@ fun _ ->
  with_session_app @@ fun first ->
  watch_session ~thread_ts:"1712345679.000500" @@ fun unrelated ->
  watch_session (fun overlapping ->
    let sent, on_sent = Eio.Promise.create () in
    let release, acknowledge = Eio.Promise.create () in
    Eio.Switch.run (fun sw ->
      Eio.Fiber.fork ~sw (fun () ->
        close_session (fun () ->
          Eio.Promise.resolve on_sent ();
          Eio.Promise.await release;
          Ok ()));
      Eio.Promise.await sent;
      check bool "unrelated thread keeps moving" false (session_closed unrelated);
      watch_session (fun newer ->
        let decision = Eio.Fiber.fork_promise ~sw (fun () -> session_closed newer) in
        check bool "the next write waits for the close" false (Eio.Promise.is_resolved decision);
        Eio.Promise.resolve acknowledge ();
        check bool "a late close cannot end a new turn" false (Eio.Promise.await_exn decision);
        check bool "the overlapping turn also saw the close" true (session_closed overlapping))));
  check bool "one adapter ending keeps its peer closed" true (session_closed first);
  check bool "another thread stays open" false (session_closed unrelated);
  watch_session (fun next ->
    let send ~status:_ = Ok () in
    check bool "new turn starts open" false (session_closed next);
    check bool "new turn starts processing" true
      (Slack_session_turn.update (Some next) ~previous:None ~requested:Session_processing send = Ok ());
    let seen = ref None in
    let _ =
      Slack_session_turn.stop (Some first) ~requested:Session_active (fun ~status ->
        seen := Some status;
        Ok ())
    in
    check (option string) "late cleanup respects newer processing" (Some "processing")
      (Option.map session_status_name !seen))

let test_close_rechecks_app_when_a_status_write_finishes () =
  Eio_main.run @@ fun _ ->
  with_session_app @@ fun turn ->
  Eio.Switch.run @@ fun sw ->
  let entered, notify = Eio.Promise.create () in
  let release, resume = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let _ =
      Slack_session_turn.update (Some turn) ~previous:None ~requested:Session_processing
        (fun ~status:_ ->
          Eio.Promise.resolve notify ();
          Eio.Promise.await release;
          Ok ())
    in
    ());
  Eio.Promise.await entered;
  let waiting, signal = Eio.Promise.create () in
  let pending =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Eio.Promise.resolve signal ();
      Slack_session_turn.close ~keeper_name:feedback_keeper ~token:session_token
        ~channel_id:session_channel ~thread_ts:session_root
        (fun () -> fail "a replaced installation cannot receive a queued close"))
  in
  Eio.Promise.await waiting;
  install_session_app ~team_id:"TSESSION" ~bot_app_id:"AREPLACED";
  Eio.Promise.resolve resume ();
  match Eio.Promise.await_exn pending with
  | Error (Slack_chat_stream.Transport Slack_rest_client.Delivery_withdrawn) ->
    check bool "delivery was withdrawn before closing" false (session_closed turn)
  | Ok () | Error _ -> fail "close must recheck the installation after waiting"

let test_interrupted_close_leaves_the_thread_writable () =
  Eio_main.run @@ fun _ ->
  with_session_app @@ fun turn ->
  (match close_session (fun () -> raise Exit) with
   | exception Exit -> ()
   | () -> fail "close should have been interrupted");
  check bool "the failed close did not retire the turn" false (session_closed turn);
  close_session (fun () -> Ok ());
  check bool "a later close can still acquire the lock" true (session_closed turn)

let test_close_respects_the_verified_installation () =
  Eio_main.run @@ fun _ ->
  with_session_app @@ fun original ->
  install_session_app ~team_id:"TOTHER" ~bot_app_id:"ASESSION";
  watch_session @@ fun moved ->
  install_session_app ~team_id:"TSESSION" ~bot_app_id:"AOTHER";
  watch_session @@ fun replaced ->
  close_session (fun () -> Ok ());
  check bool "first app" false (session_closed original);
  check bool "other workspace" false (session_closed moved);
  check bool "new app" true (session_closed replaced)

let test_fifty_card_rollover_preserves_suspended_status_and_syncs_activity () =
  let tool scope =
    let name = Printf.sprintf "t%d" scope in
    [ tool_started scope name; tool_result scope name ]
  in
  let approval_requested ~call_id ~approval_id =
    Masc.Keeper_chat_events.Tool_approval_requested
      { occurrence = None; tool_call_id = call_id
      ; approval_id
      ; tool_call_name = "keeper_shell"
      ; args = "{}"
      ; question = "allow?"
      ; because = "policy"
      }
  in
  let approval_settled ~call_id ~approval_id =
    Masc.Keeper_chat_events.Tool_approval_settled
      { tool_call_id = call_id
      ; approval_id
      ; outcome = Masc.Keeper_chat_events.Answered_approve
      }
  in
  let run_rollover ~reject_first_stop events =
    let calls = ref [] in
    let statuses = ref [] in
    let started = ref 0 in
    let rejected_once = ref false in
    let outcomes =
      run_adapter
        ~stream_transport:
          { Masc.Keeper_chat_slack_stream.start_stream =
              (fun ~chunks ->
                calls := ("start: " ^ chunks_line chunks) :: !calls;
                incr started;
                Ok (Printf.sprintf "s%d" !started))
          ; append_stream =
              (fun ~ts ~chunks ->
                calls := Printf.sprintf "append %s: %s" ts (chunks_line chunks) :: !calls;
                Ok ())
          ; stop_stream =
              (fun ~wait ~ts ~chunks ~blocks ~session_status ->
                calls := stop_line ~wait ~ts ~chunks ~blocks ~session_status :: !calls;
                if reject_first_stop && String.equal ts "s1" && not !rejected_once then begin
                  rejected_once := true;
                  Error (Slack_chat_stream.Rejected { error = "invalid_blocks"; messages = [] })
                end
                else Ok ())
          ; delete_stream =
              (fun ~ts:_ -> fail "rollover run with answer must not delete streams")
          }
        ~set_activity_status:(fun ~status ->
          statuses := status :: !statuses;
          Ok ())
        (Masc.Keeper_chat_events.Run_started
           { run_id = "run-rollover-suspended"; thread_id = "t" }
         :: events)
        ~send_plain:(fun ~content:_ -> fail "streamed rollover does not send plain")
        ~send_blocks:(fun ~content:_ ~blocks:_ ->
          fail "streamed rollover does not send fallback blocks")
    in
    check bool "rollover run settles once" true (outcomes = [ Ok () ]);
    let start_stop_calls =
      List.filter
        (fun call ->
          String.starts_with ~prefix:"start" call
          || String.starts_with ~prefix:"stop" call)
        (List.rev !calls)
    in
    start_stop_calls, List.rev_map session_status_name !statuses
  in
  let primary_calls, primary_statuses =
    run_rollover ~reject_first_stop:false
      (List.concat_map tool (List.init 50 Fun.id)
       @ [ approval_requested ~call_id:"tc-50" ~approval_id:"ap-50"
         ; tool_started 50 "t50"
         ; approval_settled ~call_id:"tc-50" ~approval_id:"ap-50"
         ; approval_requested ~call_id:"tc-51" ~approval_id:"ap-51"
         ; approval_settled ~call_id:"tc-51" ~approval_id:"ap-51"
         ; tool_result 50 "t50"
         ; reply_details "Done."
         ; run_finished
         ])
  in
  check (list string) "rollover while approval open stops s1 as suspended"
    [ "start: plan Working on tools | card tool-0-1 t0 in_progress"
    ; "stop s1 suspended: "
    ; "start: plan Waiting for approval in the dashboard | card tool-50-1 t50 in_progress"
    ; "stop s2 active: plan Completed | text Done. +1 blocks"
    ]
    primary_calls;
  check (list string)
    "last_activity_status stays synced across suspended rollover and subsequent approvals"
    [ "processing"; "suspended"; "processing"; "suspended"; "processing" ]
    primary_statuses;
  let fallback_calls, fallback_statuses =
    run_rollover ~reject_first_stop:true
      (List.concat_map tool (List.init 50 Fun.id)
       @ [ approval_requested ~call_id:"tc-50" ~approval_id:"ap-50"
         ; tool_started 50 "t50"
         ; approval_settled ~call_id:"tc-50" ~approval_id:"ap-50"
         ; tool_result 50 "t50"
         ; reply_details "Done."
         ; run_finished
         ])
  in
  check (list string) "rejected primary rollover fallback also stops s1 as suspended"
    [ "start: plan Working on tools | card tool-0-1 t0 in_progress"
    ; "stop s1 suspended: "
    ; "stop s1 suspended (no wait): "
    ; "start: plan Waiting for approval in the dashboard | card tool-50-1 t50 in_progress"
    ; "stop s2 active: plan Completed | text Done. +1 blocks"
    ]
    fallback_calls;
  check (list string) "fallback rollover keeps last_activity_status synced for settle"
    [ "processing"; "suspended"; "processing" ]
    fallback_statuses

let test_production_wiring_task_display_mode_initial_title_and_dm_derivation () =
  let sample_task =
    Slack_chat_stream.Task_update
      { id = "t1"; title = "Read"; status = Slack_chat_stream.Task_in_progress }
  in
  check bool "task card chunk selects Task_display_plan" true
    (Masc.Keeper_chat_slack_stream.task_display_mode_of_chunks [ sample_task ]
     = Some Slack_chat_stream.Task_display_plan);
  check bool "mixed markdown and task card selects Task_display_plan" true
    (Masc.Keeper_chat_slack_stream.task_display_mode_of_chunks
       [ Slack_chat_stream.Markdown_text "hi"; sample_task ]
     = Some Slack_chat_stream.Task_display_plan);
  check bool "markdown-only stream omits task_display_mode" true
    (Masc.Keeper_chat_slack_stream.task_display_mode_of_chunks [ Slack_chat_stream.Markdown_text "hi" ]
     = None);
  check bool "empty chunk list omits task_display_mode" true
    (Masc.Keeper_chat_slack_stream.task_display_mode_of_chunks [] = None);
  let sent_status_calls = ref [] in
  let set_activity_status =
    Masc.Keeper_chat_slack_post.make_initial_title_status_sender ~initial_session_title:"배포 현황 정리"
      ~send:(fun ?title ~status () ->
        sent_status_calls := (session_status_name status, title) :: !sent_status_calls;
        Ok ())
      ()
  in
  let _ =
    run_adapter
      ~set_activity_status
      [ Masc.Keeper_chat_events.Run_started { run_id = "run-title"; thread_id = "t" }
      ; Masc.Keeper_chat_events.Tool_approval_requested
          { occurrence = None; tool_call_id = "tc-t1"
          ; approval_id = "ap-t1"
          ; tool_call_name = "keeper_shell"
          ; args = "{}"
          ; question = "allow?"
          ; because = "policy"
          }
      ; Masc.Keeper_chat_events.Tool_approval_settled
          { tool_call_id = "tc-t1"
          ; approval_id = "ap-t1"
          ; outcome = Masc.Keeper_chat_events.Answered_approve
          }
      ; reply_details "완료했습니다."
      ; run_finished
      ]
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
  in
  check (list (pair string (option string)))
    "pending_initial_title is consumed once on first processing setStatus"
    [ "processing", Some "배포 현황 정리"
    ; "suspended", None
    ; "processing", None
    ; "active", None
    ]
    (List.rev !sent_status_calls);
  let direct_calls = ref [] in
  let direct_sender =
    Masc.Keeper_chat_slack_post.make_initial_title_status_sender ~initial_session_title:"첫 질문"
      ~send:(fun ?title ~status () ->
        direct_calls := (session_status_name status, title) :: !direct_calls;
        Ok ())
      ()
  in
  check bool "suspended before processing succeeds" true
    (direct_sender ~status:Masc.Keeper_chat_slack_post.Session_suspended = Ok ());
  check bool "first processing succeeds" true
    (direct_sender ~status:Masc.Keeper_chat_slack_post.Session_processing = Ok ());
  check bool "second processing succeeds" true
    (direct_sender ~status:Masc.Keeper_chat_slack_post.Session_processing = Ok ());
  check (list (pair string (option string)))
    "non-processing status does not consume pending_initial_title"
    [ "suspended", None
    ; "processing", Some "첫 질문"
    ; "processing", None
    ]
    (List.rev !direct_calls);
  check (option string) "root DM derives normalized initial session title"
    (Some "배포 현황 정리해줘")
    (Masc.Keeper_chat_slack.initial_session_title_of_turn
       ~direct_messages_team_id:(Some "T123")
       ~thread_ts:(Some "1710000001.000100")
       ~external_message_id:(Some "1710000001.000100")
       ~prompt:"  배포 현황\n  정리해줘  ");
  check (option string) "redaction precedes any title truncation"
    (Some "check [REDACTED]")
    (Masc.Keeper_chat_slack.initial_session_title_of_turn
       ~direct_messages_team_id:(Some "T123")
       ~thread_ts:(Some "1710000001.000100")
       ~external_message_id:(Some "1710000001.000100")
       ~prompt:"check xoxb-fake-guest-token");
  check (option string) "DM thread reply omits initial session title" None
    (Masc.Keeper_chat_slack.initial_session_title_of_turn
       ~direct_messages_team_id:(Some "T123")
       ~thread_ts:(Some "1710000001.000100")
       ~external_message_id:(Some "1710000002.000200")
       ~prompt:"추가 질문입니다");
  check (option string) "channel message omits initial session title" None
    (Masc.Keeper_chat_slack.initial_session_title_of_turn
       ~direct_messages_team_id:None
       ~thread_ts:(Some "1710000001.000100")
       ~external_message_id:(Some "1710000001.000100")
       ~prompt:"채널 질문입니다");
  check (option string) "root DM with blank prompt omits initial session title" None
    (Masc.Keeper_chat_slack.initial_session_title_of_turn
       ~direct_messages_team_id:(Some "T123")
       ~thread_ts:(Some "1710000001.000100")
       ~external_message_id:(Some "1710000001.000100")
       ~prompt:"   \t\n ");
  check (option string) "DM missing thread_ts omits initial session title" None
    (Masc.Keeper_chat_slack.initial_session_title_of_turn
       ~direct_messages_team_id:(Some "T123")
       ~thread_ts:None
       ~external_message_id:(Some "1710000001.000100")
       ~prompt:"질문");
  check (option string) "DM missing external_message_id omits initial session title" None
    (Masc.Keeper_chat_slack.initial_session_title_of_turn
       ~direct_messages_team_id:(Some "T123")
       ~thread_ts:(Some "1710000001.000100")
       ~external_message_id:None
       ~prompt:"질문")

let test_replaced_approval_prompt_cannot_be_claimed () =
  let module A = Slack_tool_approval in
  let approval_id = "ap-replacement" in
  let register registration =
    A.register_prompt ~approval_id ~tool_call_id:"tc-replacement"
      ~keeper_name:"luna" ~tool_call_name:"keeper_shell" ~channel_id:"D777"
      ~message_ts:"1700000100.000003" ~registration:(String.make 64 registration) ();
    Option.get (A.find_prompt ~now:0. ~approval_id)
  in
  let timed_out registration =
    ignore (register registration);
    ignore (A.mark_timed_out ~now:1. ~expires_at:(Some 11.) ~approval_id);
    Option.get (A.find_prompt ~now:2. ~approval_id)
  in
  let claim prompt =
    A.claim_slack_settlement ~prompt ~actor:"U123" ~outcome_label:"approved"
  in
  Fun.protect ~finally:(fun () -> A.remove_prompt ~approval_id) (fun () ->
    List.iter (fun expires_at ->
      ignore (register 'a');
      check bool "retire the buttons even when no late answer is possible" true
        (Option.is_some (A.mark_timed_out ~now:1. ~expires_at ~approval_id));
      check bool "no prompt remains for an expired or unrecorded wait" true
        (Option.is_none (A.find_prompt ~now:1. ~approval_id)))
      [ None; Some (Float.pred 1.) ];
    let old = register 'a' in
    let current = register 'b' in
    check bool "a stale lookup cannot claim its replacement" false (claim old);
    check bool "the replacement remains available" true (claim current);
    let racing = register 'a' in
    ignore (A.mark_timed_out ~now:1. ~expires_at:(Some 11.) ~approval_id);
    check bool "the journal recognizes the same card after its timeout" true
      (A.claim_late_settlement ~now:2. ~prompt:racing);
    check bool "one claim across both phases" false
      (A.claim_late_settlement ~now:2. ~prompt:racing);
    let replaced = register 'a' in
    let newer = timed_out 'a' in
    check bool "a new card may have exactly the same coordinates" false
      (A.claim_late_settlement ~now:2. ~prompt:replaced);
    check bool "its own late claim is still available" true
      (A.claim_late_settlement ~now:2. ~prompt:newer);
    let open_card = register 'a' in
    check bool "the journal can win before the adapter observes the timeout" true
      (A.claim_late_settlement ~now:2. ~prompt:open_card);
    check bool "the adapter has no second edit" true
      (Option.is_none (A.mark_timed_out ~now:2. ~expires_at:(Some 12.) ~approval_id));
    let old = timed_out 'a' in
    let current = timed_out 'b' in
    check bool "a stale late lookup cannot consume its replacement" false
      (A.claim_late_settlement ~now:2. ~prompt:old);
    check bool "the replacement late click remains available" true
      (A.claim_late_settlement ~now:2. ~prompt:current))

let test_approval_buttons_only_for_a_live_question () =
  let module Gate = Masc.Keeper_tool_approval_gate in
  let module Registry = Masc.Keeper_tool_approval_registry in
  let module Late = Masc.Keeper_late_approval in
  let module E = Masc.Keeper_chat_events in
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env and events = E.create () in
  E.publish events (tool_started 0 "Edit");
  let registry = Registry.create () and late_approvals = Late.create () in
  let module F = Masc_test_rbac_fixture in
  let module Route = Keeper_continuation_channel in
  let keeper_name = feedback_keeper and tool_call_id = "reused" in
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous) @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  F.with_fixture ~operator_keepers:[keeper_name] @@ fun owner ->
  let base_path = owner.base_path in
  let team = "T0TEAM" and user = "U0OWNER" and app_id = "A0KEEPER" in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "U0BOT"; team_id = team; bot_app_id = app_id
    ; bot_name = None; team_name = None }
  in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [keeper_name, Slack_apps.Starting { bot_token = session_token }];
  Result.get_ok (Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some app_id));
  ignore (F.register_slack_owner owner ~keeper:keeper_name ~owner:owner.admin_user_id ~team ~user ~app_id);
  let registration = Authz_record.Hash.to_hex (F.slack_owner_link owner ~keeper:keeper_name) in
  let reviewer = Masc.Outside_text_writer.slack_writer
      ~team_id:(Some team) ~user_id:(Some user) ~bot_id:None in
  let route = Route.slack_direct_message ~sender_team_id:(Some team)
      ~direct_messages_team_id:team ~team_id:(Some team) ~channel_id:session_channel
      ~thread_ts:None ~user_id:user |> Result.get_ok in
  let origin = Gate.origin_of_channel ~keeper_name
      (Result.get_ok (Route.with_slack_registration route registration)) in
  let invocation =
    Agent_core.Tool_contract.Invocation.create ~tool_use_id:tool_call_id ~turn:1
      ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1
                ; execution_mode = Agent_core.Tool_contract.Serial }
      ~completion:Agent_core.Tool_contract.Continue_after_success
  in
  let outcomes = ref [] in
  let ask ?(issued = ignore) timeout_sec =
    let publish event =
      E.publish events event;
      match event with
      | E.Tool_approval_requested { approval_id; _ } -> issued approval_id
      | E.Tool_approval_settled { outcome; _ } -> outcomes := outcome :: !outcomes
      | _ -> ()
    in
    let gate = Gate.create ~occurrence_for:(Fun.const None) ~registry ~late_approvals ~clock ~keeper_name ~base_path
        ~origin ~publish ~redact_text:Fun.id ~timeout_sec:(fun () -> timeout_sec) in
    gate.tool_approval { invocation; tool_name = "Edit"; input = `Assoc []
                       ; prompt = { question = "Allow?"; because = "operator" } }
  in
  (* Delay the Slack reader until the same provider call ID has been
     cancelled, timed out, retried from memory and genuinely asked again. *)
  let cancelled, signal = Eio.Promise.create () in
  Eio.Fiber.first
    (fun () -> ignore (ask ~issued:(Eio.Promise.resolve signal) None); fail "unexpected answer")
    (fun () -> ignore (Eio.Promise.await cancelled));
  let expired = ref None in
  check bool "first wait expires" true
    (ask ~issued:(fun id -> expired := Some id) (Some 0.) = Agent_core.Hooks.Timed_out);
  let approval_id = Option.get !expired in
  (match Late.remember_late late_approvals ~base_path ~keeper_name ~tool_call_id ~approval_id
           ~reviewer ~actor:("slack:" ^ user) Registry.Approve () with
   | Late.Remembered _ -> ()
   | Reviewer_unauthorized | Review_pending | No_matching_ask ->
     fail "the registered owner should be able to answer the expired question");
  check bool "the retry uses the remembered decision" true (ask (Some 0.) = Agent_core.Hooks.Approved);
  Eio.Switch.run @@ fun sw ->
  let live, issued = Eio.Promise.create () in
  let call = Eio.Fiber.fork_promise ~sw (fun () ->
    Fun.protect ~finally:(fun () -> E.close events) (fun () ->
      ask ~issued:(Eio.Promise.resolve issued) (Some 1.))) in
  let current = Eio.Fiber.first
      (fun () -> Eio.Promise.await live)
      (fun () -> ignore (Eio.Promise.await_exn call); fail "missing fresh request") in
  let pending = Registry.is_pending registry ~base_path ~keeper_name ~tool_call_id in
  check bool "the same call ID does not revive the first question" false (pending ~approval_id);
  let exact = Registry.is_pending registry ~approval_id:current in
  check bool "other workspaces cannot borrow this wait" false
    (exact ~base_path:(Filename.concat base_path "other") ~keeper_name ~tool_call_id);
  check bool "other Keepers cannot borrow this wait" false
    (exact ~base_path ~keeper_name:"other" ~tool_call_id);
  check bool "other calls cannot borrow this wait" false
    (exact ~base_path ~keeper_name ~tool_call_id:"other");
  let titles = ref [] in
  let record chunks =
    List.iter (function
      | Slack_chat_stream.Plan_update { title } -> titles := title :: !titles
      | _ -> ()) chunks
  in
  let posts = ref 0 and edits = ref 0 in
  run_turn ~keeper_name ~events ~base_path ~approval_registry:registry
    ~stream_transport:{
      Masc.Keeper_chat_slack_stream.start_stream = (fun ~chunks -> record chunks; Ok "s1");
      append_stream = (fun ~ts:_ ~chunks -> record chunks; Ok ());
      stop_stream = (fun ~wait:_ ~ts:_ ~chunks ~blocks:_ ~session_status:_ -> record chunks; Ok ());
      delete_stream = (fun ~ts:_ -> Ok ()) }
    ~approval_registration:registration ~approval_channel_id:session_channel
    ~send_plain:(fun ~content:_ -> Ok ()) ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
    ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ ->
      incr posts;
      check bool "only the live question has buttons" true
        (Option.is_some (Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id:current));
      check bool "the live answer applies" true
        (Registry.settle ~base_path ~reviewer registry ~keeper_name ~tool_call_id
           ~approval_id:current Registry.Deny);
      Ok "1700000100.000057")
    ~update_approval:(fun ~ts ~content:_ ~blocks:_ ->
      check bool "editing does not require a live wait" false (pending ~approval_id:current);
      check string "edit the only posted card" "1700000100.000057" ts;
      incr edits;
      Ok ()) ();
  check bool "the last call got its own decision" true (Eio.Promise.await_exn call = Agent_core.Hooks.Denied);
  check bool "the journal still records all four outcomes" true
    (List.rev !outcomes = [ E.Cancelled; E.Timed_out; E.Remembered_approve; E.Answered_deny ]);
  check (list string) "no waits after settlement, including a decision during the post"
    ["Working on tools"] (List.rev !titles);
  check int "one live prompt" 1 !posts;
  check int "one retirement" 1 !edits
;;

let test_approval_card_waits_for_its_registration () =
  Eio_mock.Backend.run_full @@ fun env ->
  let keeper_name = feedback_keeper and token = session_token in
  let clock = env#clock and limit = Slack_rest_client.default_http_timeout_sec in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "USESSION"; team_id = "TSESSION"; bot_app_id = "ASESSION"
    ; bot_name = None; team_name = None }
  in
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous) @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  Eio.Switch.run @@ fun sw ->
  let failures = ref [] in
  let ingress = Connector_ingress_lane.create ~sw
      ~on_failure:(fun failure -> failures := failure :: !failures) () in
  let verifying bot_token =
    Slack_apps.set_keeper_apps ~folder_problems:[] [keeper_name, Slack_apps.Bot_checked { bot_token; bot }]
  in
  let submit = function
    | Ok () -> ()
    | Error reason -> fail (Connector_ingress_lane.submit_error_to_string reason)
  in
  let run ~hello ~same_registration =
    let registration = ref true and edits = ref [] in
    let approval_id = "retired-card" and message_ts = "1700000100.000055" in
    let retired () =
      Option.is_none (Slack_tool_approval.find_prompt ~now:(Eio.Time.now clock) ~approval_id)
    in
    Slack_tool_approval.register_prompt ~approval_id ~tool_call_id:"retired-call" ~keeper_name
      ~tool_call_name:"read" ~channel_id:session_channel ~message_ts ();
    ignore (Slack_tool_approval.take_prompt ~approval_id);
    verifying token;
    let start = Eio.Time.now clock in
    let edit ~authorize =
      check bool "a worker never reopens a question" true (retired ());
      if authorize () then edits := message_ts :: !edits;
      Ok ()
    in
    Eio.Cancel.protect (fun () ->
      submit (Masc.Keeper_chat_slack_approval.enqueue_approval_update ~ingress ~clock
        ~keeper_name ~token ~opaque_id:message_ts ~authorize:(fun () -> !registration) ~edit));
    (* Queue time counts against each edit's own verification budget.
       An absent hello must not stall unrelated work once per card. *)
    if Option.is_none hello then
      submit (Masc.Keeper_chat_slack_approval.enqueue_approval_update ~ingress ~clock
        ~keeper_name ~token ~opaque_id:"1700000100.000056"
        ~authorize:(fun () -> !registration) ~edit);
    check (float 0.) "no wait on the submitter" start (Eio.Time.now clock);
    let done_, signal = Eio.Promise.create () in
    submit (Connector_ingress_lane.submit ingress ~lane:(Keeper_lane keeper_name)
      ~event_id:{ source = "test"; opaque_id = approval_id }
      (fun () -> Eio.Promise.resolve signal ()));
    Eio.Time.sleep clock (limit /. 2.);
    check bool "the pending edit still owns its place" false (Eio.Promise.is_resolved done_);
    registration := same_registration;
    Option.iter (fun live ->
      verifying live;
      match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
      | Ok () -> ()
      | Error _ -> fail "hello failed") hello;
    Eio.Promise.await done_;
    check bool "bounded verification" true (Eio.Time.now clock -. start <= limit);
    check bool "the question remains retired" true (retired ());
    !edits
  in
  check (list string) "same app, one edit" [ "1700000100.000055" ]
    (run ~hello:(Some token) ~same_registration:true);
  check (list string) "a different registration" [] (run ~hello:(Some token) ~same_registration:false);
  check (list string) "a replacement token" [] (run ~hello:(Some "replacement") ~same_registration:true);
  check (list string) "no hello" [] (run ~hello:None ~same_registration:true);
  verifying token;
  let started = Eio.Time.now clock in
  check bool "a missing hello releases the queue with an explicit pending result" true
    (Slack_apps.await_delivery_token ~clock ~keeper_name =
     Error (Slack_app.App_unreachable Slack_app.App_verifying));
  check (float 0.) "the same Slack deadline bounds queued work" limit
    (Eio.Time.now clock -. started);
  let offer ~live ~authorized ~reopen =
    verifying token;
    let pending = ref true and allowed = ref true in
    let posted = Eio.Fiber.fork_promise ~sw (fun () ->
      Masc.Keeper_chat_slack_approval.approval_poster ~keeper_name ~clock ~token
        ~pending:(fun () -> !pending) ~permitted:(fun () -> !allowed)) in
    Eio.Fiber.yield ();
    check bool "an unsettled hello keeps the live offer pending" false (Eio.Promise.is_resolved posted);
    pending := live;
    allowed := authorized;
    Option.iter (fun credential ->
      verifying credential;
      match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
      | Ok () -> ()
      | Error _ -> fail "could not restore the app") reopen;
    let result = Eio.Promise.await_exn posted in
    Option.iter (fun check_attempt ->
      check bool "the original DM can send once" true (check_attempt ());
      pending := false;
      check bool "a decision before HTTP cancels the offer" false (check_attempt ())) result;
    Option.is_some result
  in
  check bool "a live approval survives a settings refresh" true
    (offer ~live:true ~authorized:true ~reopen:(Some token));
  check bool "settled during refresh" false
    (offer ~live:false ~authorized:true ~reopen:(Some token));
  check bool "permission changed during refresh" false
    (offer ~live:true ~authorized:false ~reopen:(Some token));
  check bool "the replacement app cannot post the question" false
    (offer ~live:true ~authorized:true ~reopen:(Some "replacement"));
  check bool "no hello leaves the dashboard in charge" false
    (offer ~live:true ~authorized:true ~reopen:None);
  check int "callbacks finished" 0 (List.length !failures);
  (* Server shutdown cancels the pending edit, without adopting a new
     switch or leaving a worker behind for the next installation. *)
  let cancelled = ref false in
  (match Eio.Switch.run (fun sw ->
     let on_failure (failure : Connector_ingress_lane.failure) =
       match failure.reason with
       | Callback_cancelled _ -> cancelled := true
       | Callback_raised _ | Owner_released -> ()
     in
     let ingress = Connector_ingress_lane.create ~sw ~on_failure () in
     verifying token;
     submit (Masc.Keeper_chat_slack_approval.enqueue_approval_update ~ingress ~clock
       ~keeper_name ~token ~opaque_id:"shutdown" ~authorize:(fun () -> true)
       ~edit:(fun ~authorize:_ -> fail "the cancelled edit was sent"));
     Eio.Time.sleep clock (limit /. 2.);
     raise Exit) with
   | exception Exit -> ()
   | () -> fail "shutdown was swallowed");
  check bool "shutdown cancels the worker" true !cancelled
;;

(* A person presses a button on this text. The value in a header is hidden, and
   the command behind it stays in view wherever the text appears. *)
let test_an_approval_shows_what_runs_behind_a_header () =
  let open Yojson.Safe.Util in
  let value = "Zq81mmTPfk22" in
  let command step =
    Printf.sprintf {|curl -H "Authorization: Bearer %s" https://example.org && ./%s.sh|} value step
  in
  let posted = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started { run_id = "run-header"; thread_id = "t" }
      ; Masc.Keeper_chat_events.Tool_approval_requested
          { occurrence = None; tool_call_id = "tc-header"
          ; approval_id = "ap-header"
          ; tool_call_name = "Execute"
          ; args = json_string (`Assoc [ "command", `String (command "arguments") ])
          ; question = command "question"
          ; because = command "reason"
          }
      ; reply_details "done"
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-header" }
      ]
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
      ~post_approval:(fun ~wait:_ ~content ~blocks ->
        posted := Masc.Keeper_chat_slack_post.build_message_body ~channel:"C1" ~content ~blocks () :: !posted;
        Ok "1700000100.000004")
  in
  check bool "the answer settled" true (outcomes = [ Ok () ]);
  match !posted with
  | [ body ] ->
    check bool "the value is hidden" false (contains body value);
    let body = Yojson.Safe.from_string body in
    let card = json_string (body |> member "blocks") in
    List.iter
      (fun step -> check bool ("the card holds the " ^ step) true (contains card ("./" ^ step ^ ".sh")))
      [ "question"; "reason"; "arguments" ];
    check bool "the notification holds the question" true
      (contains (body |> member "text" |> to_string) "./question.sh")
  | _ -> fail "expected one posted approval prompt"

let test_tool_approval_prompt_post_and_settle_updates_message () =
  let posted = ref [] in
  let updated = ref [] in
  let statuses = ref [] in
  let approval_req =
    Masc.Keeper_chat_events.Tool_approval_requested
      { occurrence = None; tool_call_id = "tc-10"
      ; approval_id = "ap-10"
      ; tool_call_name = "keeper_shell"
      ; args =
          Printf.sprintf {|{"cmd":"echo ok","token":"%s"}|}
            ("xoxb-" ^ "secret-999999999999")
      ; question = "Run shell command?"
      ; because = "policy requires confirmation"
      }
  in
  let approval_settled =
    Masc.Keeper_chat_events.Tool_approval_settled
      { tool_call_id = "tc-10"
      ; approval_id = "ap-10"
      ; outcome = Masc.Keeper_chat_events.Answered_approve
      }
  in
  Eio_main.run @@ fun _env ->
  let stream = Masc.Keeper_chat_events.create () in
  List.iter (Masc.Keeper_chat_events.publish stream)
    [ Masc.Keeper_chat_events.Run_started { run_id = "run-ap"; thread_id = "t" }
    ; approval_req
    ; approval_settled
    ; reply_details "done after approval"
    ; Masc.Keeper_chat_events.Run_finished { run_id = "run-ap" }
    ];
  Masc.Keeper_chat_events.close stream;
  run_turn ~keeper_name:feedback_keeper ~events:stream
    ~send_plain:(fun ~content:_ -> Ok ())
    ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
    ~post_approval:(fun ~wait:_ ~content ~blocks ->
      posted := (content, blocks) :: !posted;
      Ok "1700000100.000001")
    ~update_approval:(fun ~ts ~content ~blocks ->
      updated := (ts, content, blocks) :: !updated;
      Ok ())
    ~set_activity_status:(fun ~status ->
      statuses := status :: !statuses;
      Ok ())
    ();
  check (list string) "session transitions processing -> suspended -> processing -> active"
    [ "processing"; "suspended"; "processing"; "active" ]
    (List.rev_map session_status_name !statuses);
  (match !posted with
   | [ (_content, blocks) ] ->
     let wire = json_string (`List blocks) in
     check bool "prompt includes approve action_id" true
       (contains wire Slack_tool_approval.approve_action_id);
     check bool "prompt includes deny action_id" true
       (contains wire Slack_tool_approval.deny_action_id);
     check bool "prompt redacts secret token" false
       (contains wire ("xoxb-" ^ "secret-999999999999"))
   | _ -> fail "expected one posted approval prompt");
  (match !updated with
   | [ (ts, _content, blocks) ] ->
     check string "chat.update targets exact posted message ts"
       "1700000100.000001" ts;
     let wire = json_string (`List blocks) in
     check bool "settled update removes actions block" false
       (contains wire "\"actions\"");
     check bool "settled update shows approval outcome" true
       (contains wire "승인됨")
   | _ -> fail "expected one chat.update on settlement");
  (* When the Slack gateway claims Settled_via_slack before Tool_approval_settled
     arrives, Keeper_chat_slack skips chat.update so only one update fires and
     the Slack actor mention is never overwritten. *)
  let claimed_updates = ref [] in
  let claimed_stream = Masc.Keeper_chat_events.create () in
  let claimed_id = "ap-10-slack-claimed" in
  let claimed_req =
    Masc.Keeper_chat_events.Tool_approval_requested
      { occurrence = None; tool_call_id = "tc-10-c"
      ; approval_id = claimed_id
      ; tool_call_name = "keeper_shell"
      ; args = "{}"
      ; question = "Allow?"
      ; because = "policy"
      }
  in
  let claimed_settled =
    Masc.Keeper_chat_events.Tool_approval_settled
      { tool_call_id = "tc-10-c"
      ; approval_id = claimed_id
      ; outcome = Masc.Keeper_chat_events.Answered_approve
      }
  in
  List.iter (Masc.Keeper_chat_events.publish claimed_stream)
    [ Masc.Keeper_chat_events.Run_started { run_id = "run-ap-c"; thread_id = "t" }
    ; claimed_req
    ; claimed_settled
    ; reply_details "done via slack"
    ; Masc.Keeper_chat_events.Run_finished { run_id = "run-ap-c" }
    ];
  Masc.Keeper_chat_events.close claimed_stream;
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id:claimed_id)
    (fun () ->
       run_turn ~keeper_name:feedback_keeper ~events:claimed_stream
         ~send_plain:(fun ~content:_ -> Ok ())
         ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
         ~approval_channel_id:"C123"
         ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ ->
           let prompt =
             Slack_tool_approval.find_prompt ~now:1000.0 ~approval_id:claimed_id |> Option.get
           in
           check bool "gateway claims settlement before Tool_approval_settled" true
             (Slack_tool_approval.claim_slack_settlement ~prompt
                ~actor:"U_OP" ~outcome_label:"승인됨");
           Ok "1700000100.000002")
         ~update_approval:(fun ~ts ~content ~blocks ->
           claimed_updates := (ts, content, blocks) :: !claimed_updates;
           Ok ())
         ~now:(fun () -> 1000.0)
         ();
       check int "gateway-claimed settlement skips duplicate adapter chat.update"
         0 (List.length !claimed_updates);
       check bool "settled prompt cleaned from registry" true
         (Option.is_none
            (Slack_tool_approval.find_prompt ~now:1001.0 ~approval_id:claimed_id)));
  (* The adapter handles the timeout halfway through the gate's interval. *)
  let timeout_updates = ref [] in
  let timeout_stream = Masc.Keeper_chat_events.create () in
  let timeout_id = "ap-10-timeout" in
  let module Late = Masc.Keeper_late_approval in
  let base_path = Filename.get_temp_dir_name () in
  let noted = 2000.0 and window = Late.configured_window_sec () in
  let expires_at = noted +. window in
  let registration = String.make 64 'a' in
  Late.note_timed_out (Late.shared ()) ~base_path ~keeper_name:feedback_keeper
    ~tool_call_id:"tc-10-t" ~approval_id:timeout_id ~tool_name:"keeper_shell"
    ~slack_registration:registration ~slack_owner_registration:registration
    ~args:(`Assoc []) ~now:noted ();
  List.iter (Masc.Keeper_chat_events.publish timeout_stream)
    [ Masc.Keeper_chat_events.Run_started { run_id = "run-ap-t"; thread_id = "t" }
    ; Masc.Keeper_chat_events.Tool_approval_requested
        { occurrence = None; tool_call_id = "tc-10-t"
        ; approval_id = timeout_id
        ; tool_call_name = "keeper_shell"
        ; args = "{}"
        ; question = "Allow?"
        ; because = "policy"
        }
    ; Masc.Keeper_chat_events.Tool_approval_settled
        { tool_call_id = "tc-10-t"
        ; approval_id = timeout_id
        ; outcome = Masc.Keeper_chat_events.Timed_out
        }
    ; reply_details "timed out"
    ; Masc.Keeper_chat_events.Run_finished { run_id = "run-ap-t" }
    ];
  Masc.Keeper_chat_events.close timeout_stream;
  Fun.protect
    ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id:timeout_id)
    (fun () ->
       run_turn ~keeper_name:feedback_keeper ~events:timeout_stream ~base_path
         ~send_plain:(fun ~content:_ -> Ok ())
         ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
         ~approval_channel_id:"C123"
         ~approval_registration:(String.make 64 'a')
         ~post_approval:(fun ~wait:_ ~content ~blocks ->
           check bool "registration stays off Slack" false
             (String_util.contains_substring
                (content ^ Yojson.Safe.to_string (`List blocks)) (String.make 64 'a'));
           Ok "1700000100.000003")
         ~update_approval:(fun ~ts ~content ~blocks ->
           timeout_updates := (ts, content, blocks) :: !timeout_updates;
           Ok ())
         ~now:(fun () -> noted +. window /. 2.)
         ();
       check int "timeout removes buttons via chat.update" 1
         (List.length !timeout_updates);
       (match
          Slack_tool_approval.find_prompt ~now:expires_at ~approval_id:timeout_id
        with
        | Some
            { Slack_tool_approval.settlement =
                Slack_tool_approval.Timed_out_pending_late _
            ; message_ts = Some "1700000100.000003"
            ; registration; _ } ->
          check (option string) "late approval keeps its original registration"
            (Some (String.make 64 'a')) registration
        | Some _ | None ->
          fail "timed-out prompt must stay retained for late approval within TTL");
       check bool "delayed settlement did not restart the clock" true
         (Option.is_none
            (Slack_tool_approval.find_prompt
               ~now:(Float.succ expires_at)
               ~approval_id:timeout_id)))

let test_approval_rate_limit_releases_prompt_without_retry () =
  Eio_main.run @@ fun _ ->
  let module E = Masc.Keeper_chat_events in
  let module Rest = Slack_rest_client in
  let stream = E.create () in
  let approval_id = "ap-private-rate-limit" in
  let attempts = ref 0 in
  let post_approval ~wait ~content:_ ~blocks:_ =
    let pause : Rest.pause =
      { now = (fun () -> 0.)
      ; sleep = (fun _ -> fail "private approval must not wait on an old authorization")
      }
    in
    match Rest.resend_after_rate_limit ~wait ~pause:(Some pause) ~timeout_sec:10.
            (fun ~timeout_sec:_ ->
              incr attempts;
              Ok { status = 429; headers = [ "Retry-After", "1" ]; body = "" }) with
    | Ok response -> Error (Rest.Http_status { code = response.status; body = response.body })
    | Error error -> fail (Format.asprintf "%a" Rest.pp_error error)
  in
  let registered () =
    Option.is_some (Slack_tool_approval.find_prompt ~now:1000. ~approval_id)
  in
  Fun.protect ~finally:(fun () -> Slack_tool_approval.remove_prompt ~approval_id) @@ fun () ->
  List.iter (E.publish stream)
    [ E.Run_started { run_id = "approval-rate-limit"; thread_id = "t" }
    ; E.Tool_approval_requested
        { occurrence = None; tool_call_id = "tc-rate-limit"; approval_id; tool_call_name = "keeper_shell"
        ; args = "{}"; question = "Allow?"; because = "policy" }
    ; E.Run_finished { run_id = "approval-rate-limit" } ];
  E.close stream;
  run_turn ~keeper_name:feedback_keeper ~events:stream
    ~send_plain:(fun ~content:_ -> Ok ()) ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
    ~approval_channel_id:"D123" ~now:(fun () -> 1000.) ~post_approval
    ~set_activity_status:(fun ~status ->
      if status = Masc.Keeper_chat_slack_post.Session_suspended then
        check bool "no Slack control remains while approval is pending" false (registered ());
      Ok ())
    ~update_approval:(fun ~ts:_ ~content:_ ~blocks:_ -> fail "no approval was posted") ();
  check int "only one POST under this authorization" 1 !attempts;
  check bool "no stale registration" false (registered ())

let test_tool_approval_stale_buttons_cleared_on_error_close_restart_and_interrupt () =
  let make_req id =
    Masc.Keeper_chat_events.Tool_approval_requested
      { occurrence = None; tool_call_id = "tc-" ^ id
      ; approval_id = "ap-" ^ id
      ; tool_call_name = "keeper_shell"
      ; args = "{}"
      ; question = "Allow?"
      ; because = "policy"
      }
  in
  (* A stale press can remove a gateway-owned prompt before the adapter
     sees the terminal event. That still leaves exactly one edit owner. *)
  let stale_claim () =
    let module E = Masc.Keeper_chat_events in
    let approval_id = "ap-consumed" and events = E.create () in
    List.iter (E.publish events)
      [ E.Run_started { run_id = "consumed"; thread_id = "t" }
      ; make_req "consumed"
      ; E.Tool_approval_settled { approval_id; tool_call_id = "tc-consumed"; outcome = Cancelled }
      ];
    E.close events;
    Eio_main.run @@ fun _ ->
    run_turn ~keeper_name:feedback_keeper ~events ~approval_channel_id:session_channel
      ~now:(fun () -> 1000.)
      ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ ->
        let prompt = Slack_tool_approval.find_prompt ~now:1000. ~approval_id |> Option.get in
        check bool "the gateway claimed the stale prompt" true
          (Slack_tool_approval.claim_slack_settlement ~prompt ~actor:"UOP" ~outcome_label:"expired");
        Slack_tool_approval.remove_prompt ~approval_id;
        Ok "1700000100.000056")
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
      ~update_approval:(fun ~ts:_ ~content:_ ~blocks:_ -> fail "duplicate card update") ()
  in
  stale_claim ();
  let run_and_count_updates ~events =
    let updates = ref [] in
    let seq = ref 0 in
    Eio_main.run @@ fun _env ->
    let stream = Masc.Keeper_chat_events.create () in
    List.iter (Masc.Keeper_chat_events.publish stream) events;
    Masc.Keeper_chat_events.close stream;
    run_turn ~keeper_name:feedback_keeper ~events:stream
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
      ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ ->
        incr seq;
        Ok (Printf.sprintf "1700000200.%06d" !seq))
      ~update_approval:(fun ~ts ~content:_ ~blocks ->
        updates := (ts, blocks) :: !updates;
        Ok ())
      ();
    List.rev !updates
  in
  let interrupt_updates tail expected =
    let module E = Masc.Keeper_chat_events in
    let stream = E.create () and posts = ref 0 and receipts = ref [] in
    let ids = ["pending-a"; "pending-b"] in
    let registered () = List.exists (fun id ->
      Option.is_some (Slack_tool_approval.find_prompt ~now:1000. ~approval_id:("ap-" ^ id))) ids in
    Fun.protect ~finally:(fun () ->
      List.iter (fun id -> Slack_tool_approval.remove_prompt ~approval_id:("ap-" ^ id)) ids)
    @@ fun () ->
    List.iter (E.publish stream)
      (E.Run_started { run_id = "run-answer"; thread_id = "t" } :: List.map make_req ids @ tail);
    E.close stream;
    Eio_main.run @@ fun _ ->
    check_raises "terminal approval cleanup was interrupted" (Eio.Cancel.Cancelled Exit) (fun () ->
      run_turn ~keeper_name:feedback_keeper ~events:stream
        ~approval_channel_id:"D123" ~now:(fun () -> 1000.)
        ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ ->
          incr posts;
          Ok (Printf.sprintf "1700000201.%06d" !posts))
        ~send_plain:(fun ~content:_ -> fail "unexpected plain post")
        ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected block post")
        ~update_approval:(fun ~ts:_ ~content:_ ~blocks:_ ->
          check int "both controls were created" 2 !posts;
          check bool "both prompts retired before the first update" false (registered ());
          raise (Eio.Cancel.Cancelled Exit))
        ~on_visible_reply:(fun ~answer r -> receipts := (answer, r) :: !receipts) ());
    check bool "no stale control remains" false (registered ());
    check bool "only terminal replies have receipts" true (!receipts = expected)
  in
  let not_sent = [None, Error Connector_laws.Nothing_visible] in
  interrupt_updates [Masc.Keeper_chat_events.event_error "boom"] not_sent;
  interrupt_updates [reply_details "Done."; run_finished] not_sent;
  interrupt_updates [reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply "";
                     run_finished] [];
  (* 1. Event_error clears open approval message. *)
  let err_updates =
    run_and_count_updates
      ~events:
        [ Masc.Keeper_chat_events.Run_started { run_id = "r-err"; thread_id = "t" }
        ; make_req "err"
        ; Masc.Keeper_chat_events.event_error "boom"
        ]
  in
  check int "Event_error updates stale approval prompt" 1
    (List.length err_updates);
  check bool "Event_error update removes actions" false
    (contains (json_string (`List (snd (List.hd err_updates)))) "\"actions\"");
  (* 2. Bus Closed without terminal clears open approval message. *)
  let closed_updates =
    run_and_count_updates
      ~events:
        [ Masc.Keeper_chat_events.Run_started { run_id = "r-close"; thread_id = "t" }
        ; make_req "closed"
        ]
  in
  check int "Closed bus updates stale approval prompt" 1
    (List.length closed_updates);
  (* 3. Second Run_started clears stale approval from previous run. *)
  let restart_updates =
    run_and_count_updates
      ~events:
        [ Masc.Keeper_chat_events.Run_started { run_id = "r-1"; thread_id = "t" }
        ; make_req "stale-1"
        ; Masc.Keeper_chat_events.Run_started { run_id = "r-2"; thread_id = "t" }
        ; reply_details "fresh run"
        ; Masc.Keeper_chat_events.Run_finished { run_id = "r-2" }
        ]
  in
  check int "Run_started clears leftover approval prompt" 1
    (List.length restart_updates);
  (* 4. Interrupted fiber (close_interrupted) clears open approval message. *)
  let interrupted_updates = ref [] in
  Eio_main.run @@ fun _env ->
  let stream = Masc.Keeper_chat_events.create () in
  let posted_p, posted_r = Eio.Promise.create () in
  (match
     Eio.Switch.run @@ fun turn_sw ->
     Eio.Fiber.fork ~sw:turn_sw (fun () ->
       run_turn ~keeper_name:feedback_keeper ~events:stream
         ~send_plain:(fun ~content:_ -> Ok ())
         ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
         ~post_approval:(fun ~wait:_ ~content:_ ~blocks:_ ->
           Eio.Promise.resolve posted_r ();
           Ok "1700000300.000001")
         ~update_approval:(fun ~ts ~content:_ ~blocks ->
           interrupted_updates := (ts, blocks) :: !interrupted_updates;
           Ok ())
         ());
     Masc.Keeper_chat_events.publish stream
       (Masc.Keeper_chat_events.Run_started { run_id = "r-int"; thread_id = "t" });
     Masc.Keeper_chat_events.publish stream (make_req "int");
     Eio.Promise.await posted_p;
     Eio.Switch.fail turn_sw Exit
   with
   | exception Exit -> ()
   | () -> fail "expected turn switch to fail with Exit");
  check int "close_interrupted updates stale approval prompt" 1
    (List.length !interrupted_updates);
  check string "close_interrupted targeted posted ts" "1700000300.000001"
    (fst (List.hd !interrupted_updates));
  check bool "close_interrupted update removes actions" false
    (contains (json_string (`List (snd (List.hd !interrupted_updates)))) "\"actions\"")

let suites =
  [ ( "sessions and approvals"
    , [ test_case "awaiting approval suspends the Slack agent session" `Quick
            test_awaiting_gate_approval_suspends_agent_session
      ; test_case "50-card rollover preserves suspended status and syncs activity" `Quick
            test_fifty_card_rollover_preserves_suspended_status_and_syncs_activity
      ; test_case "plan display mode and session title builders match Slack wire" `Quick
            test_stream_plan_mode_and_session_title_builders
      ; test_case "production wiring selects plan mode, consumes initial title once, and derives root DM title" `Quick
            test_production_wiring_task_display_mode_initial_title_and_dm_derivation
      ; test_case "only the live approval receives Slack buttons" `Quick
            test_approval_buttons_only_for_a_live_question
      ; test_case "a settled card waits for its original app" `Quick
            test_approval_card_waits_for_its_registration
      ; test_case "an approval shows what runs behind a header" `Quick
            test_an_approval_shows_what_runs_behind_a_header
      ; test_case "tool approval posts interactive buttons and updates on settlement" `Quick
            test_tool_approval_prompt_post_and_settle_updates_message
      ; test_case "a replaced prompt cannot be claimed after authorization" `Quick
            test_replaced_approval_prompt_cannot_be_claimed
      ; test_case "rate-limited private approvals drop the prompt without retry" `Quick
            test_approval_rate_limit_releases_prompt_without_retry
      ; test_case "stale tool approval buttons are cleared on error, close, restart, and interrupt" `Quick
            test_tool_approval_stale_buttons_cleared_on_error_close_restart_and_interrupt
      ; test_case "Slack respects per-method Retry-After" `Quick test_live_text_waits_for_append_budget
      ; test_case "approval title follows the remaining live questions" `Quick
            test_plan_title_tracks_remaining_questions
      ; test_case "Plan_update tracks tool start, approval wait, and completion" `Quick
            test_plan_update_emitted_across_tool_and_approval_lifecycle
      ; test_case "explicit session close preserves closed terminal status" `Quick
            test_explicit_session_close_preserves_closed_terminal_status
      ; test_case "explicit close survives replacement and approval" `Quick
            test_session_close_dominates_replacement_and_approval
      ; test_case "cancelling a discard queued behind close still stops its stream" `Quick
            test_cancel_discard_queued_behind_close
      ; test_case "a pending close applies only to its live turns" `Quick
            test_close_targets_only_live_turns
      ; test_case "session writes are scoped to verified app and workspace" `Quick
            test_close_respects_the_verified_installation
      ; test_case "queued close rechecks app after status write" `Quick
            test_close_rechecks_app_when_a_status_write_finishes
      ; test_case "interrupted close leaves the thread writable" `Quick
            test_interrupted_close_leaves_the_thread_writable
      ] )
  ]
