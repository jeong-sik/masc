open Alcotest
open Test_keeper_chat_slack_fixture

module S = Masc.Keeper_chat_slack.For_testing

let test_adapter_terminal_success_once () =
  let sends = ref [] in
  let visible = ref [] in
  let outcomes =
    run_adapter ~on_visible_reply:(fun ~answer:_ r -> visible := Result.is_ok r :: !visible)
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-1"; thread_id = "thread-1" }
      ; Masc.Keeper_chat_events.Text_delta {text="done"; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-1" }
      ]
      ~send_plain:(fun ~content ->
        sends := ("plain", content) :: !sends;
        Ok ())
      ~send_blocks:(fun ~content ~blocks:_ ->
        sends := ("blocks", content) :: !sends;
        Ok ())
  in
  check (list bool) "visible delivery receipts" [true] !visible;
  check int "one terminal callback" 1 (List.length outcomes);
  check bool "terminal callback succeeds" true (outcomes = [ Ok () ]);
  check (list (pair string string)) "one final blocks send"
    [ "blocks", "done" ] (List.rev !sends)

let test_runtime_attempt_discards_unfinished_text () =
  let sends = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-retry"; thread_id = "thread-retry" }
      ; Masc.Keeper_chat_events.Text_delta {text="stale"; response=Server_text}
      ; Masc.Keeper_chat_events.Tool_call_start
          { occurrence =
              { stream_scope = 0; provider_message_id = None; block_index = 0 }
          ; tool_call_id = Some "call-retry"
          ; tool_call_name = "Read"
          }
      ; Masc.Keeper_chat_events.Agent_core_runtime_attempt_started
          { runtime_id = Some "claude-3-7-sonnet"; attempt_index = Some 1 }
      ; Masc.Keeper_chat_events.Text_delta {text="fresh"; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-retry" }
      ]
      ~send_plain:(fun ~content:_ -> fail "terminal reply uses block delivery")
      ~send_blocks:(fun ~content ~blocks:_ ->
        sends := content :: !sends;
        Ok ())
  in
  check bool "runtime attempt settles successfully" true (outcomes = [ Ok () ]);
  match List.rev !sends with
  | [ content ] ->
      check bool "prior attempt text is discarded" false (contains content "stale");
      check bool "fresh attempt text is delivered" true (contains content "fresh")
  | sent -> failf "expected one final Slack send, got %d" (List.length sent)

(* #57193: the responses are not joined; the turn's answer is delivered. *)
let test_the_turns_answer_is_delivered_not_its_responses () =
  let response generation scope =
    Masc.Keeper_chat_events.Observed_response
      {response_generation=generation; response_scope=scope} in
  let finals = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started {run_id="run-buffered";thread_id="thread-buffered"}
      ; Masc.Keeper_chat_events.Text_delta {text="A";response=response 1 1}
      ; Masc.Keeper_chat_events.Text_delta {text="B";response=response 1 2}
      ; Masc.Keeper_chat_events.Text_delta {text="stale";response=response 1 1}
      ; Masc.Keeper_chat_events.Text_delta {text="C";response=response 1 4}
      ; reply_details "C"
      ; Masc.Keeper_chat_events.Run_finished {run_id="run-buffered"}
      ]
      ~send_plain:(fun ~content:_ -> fail "terminal reply uses block delivery")
      ~send_blocks:(fun ~content ~blocks:_ -> finals := content :: !finals; Ok ()) in
  check bool "buffered delivery settles successfully" true (outcomes = [Ok ()]);
  check (list string) "buffered delivery sends the turn's answer" ["C"]
    (List.rev !finals)

(* The answer's send is on record before its first write, and the draft that
   came before it is not the answer. A send that is not admitted leaves
   nothing in the channel. *)
let test_the_answer_begins_before_its_first_write () =
  let turns = ref [] in
  let reply = "the whole answer is here" in
  let answered = [said 1 "the whole "; reply_details ~terminal_stream_scope:1 reply; run_finished] in
  let admits turn = turns := turn :: !turns; Ok () in
  let sends = ref 0 in
  let outcomes =
    run_adapter ~begin_answer:(fun turn ->
        check int "nothing was sent before the record" 0 !sends;
        admits turn)
      answered
      ~send_plain:(fun ~content:_ -> incr sends; Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> incr sends; Ok ()) in
  check bool "the answer is delivered" true (outcomes = [Ok ()] && !sends > 0);
  check (list (option string)) "the record names the turn, once"
    [Some (Ids.Turn_ref.to_string answer_turn)]
    (List.map (Option.map Ids.Turn_ref.to_string) !turns);
  let calls =
    stream_calls_of_run ~now:(preview_clock ()) ~begins:(fun _ -> Error "already begun")
      ~settles:(Error (Masc.Keeper_chat_slack_post.Other "already begun")) answered in
  let rec after_refusal = function
    | [] -> fail "the send was never asked about"
    | "refused" :: rest -> rest
    | _ :: rest -> after_refusal rest in
  check (list string) "a refused send only takes the draft away"
    ["stop s1 active: "; "delete: s1"] (after_refusal calls);
  let silent =
    run_adapter ~begin_answer:(fun _ -> fail "a silent turn sends nothing")
      [reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""; run_finished]
      ~send_plain:(fun ~content:_ -> fail "silent") ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "silent") in
  check bool "a silent turn settles" true (silent = [Ok ()])

let test_protocol_diagnostic_cannot_mask_final_failure () =
  let protocol_error : Masc.Keeper_chat_events.stream_protocol_error =
    { kind = Masc.Keeper_chat_events.Sse_error
    ; quarantined_occurrence = None
    ; index = None
    ; tool_call_id = None
    ; event_type = Some "error"
    ; reason = Some "upstream warning"
    ; raw_bytes = None
    }
  in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Agent_core_stream_protocol_error protocol_error
      ; Masc.Keeper_chat_events.Text_delta {text="final"; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-2" }
      ]
      ~send_plain:(fun ~content:_ -> Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        Error (Masc.Keeper_chat_slack_post.Other "final send failed"))
  in
  match outcomes with
  | [ Error (Masc.Keeper_chat_slack_post.Other message) ] ->
    check string "final error wins" "final send failed" message
  | _ -> fail "only the terminal final-send failure settles the callback"

let test_private_errors_never_reach_channel () =
  let secret = "orchid river seventy nine" in
  let base_path = "/private/keeper-runtime" in
  let diagnostic = secret ^ " at " ^ base_path ^ "/provider.trace" in
  let protocol_error : Masc.Keeper_chat_events.stream_protocol_error =
    { kind = Masc.Keeper_chat_events.Media_persist_failed
    ; quarantined_occurrence = None
    ; index = Some 7
    ; tool_call_id = Some "actual-tool-call"
    ; event_type = Some diagnostic
    ; reason = Some diagnostic
    ; raw_bytes = Some 19
    }
  in
  let sends = ref [] and visible = ref [] in
  let outcomes =
    run_adapter ~on_visible_reply:(fun ~answer:_ r -> visible := Result.is_ok r :: !visible)
      [ Masc.Keeper_chat_events.Agent_core_stream_protocol_error protocol_error
      ; Masc.Keeper_chat_events.event_error diagnostic
      ]
      ~send_plain:(fun ~content -> sends := content :: !sends; Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "diagnostics need no blocks")
  in
  check bool "terminal error delivery settles once" true (outcomes = [ Ok () ]);
  check (list bool) "only the terminal notice is a visible reply" [true] !visible;
  check (list string) "only fixed terminal message reaches Slack"
    [ "Keeper error: The Keeper turn failed." ] (List.rev !sends);
  List.iter (fun content ->
    check bool "non-prefix secret absent" false (contains content secret);
    check bool "private base path absent" false (contains content base_path))
    !sends;
  check (option string) "internal diagnostic remains intact"
    (Some diagnostic) protocol_error.reason

let test_a_settled_adapter_delivers_nothing_the_turn_publishes_after_it () =
  let sends = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-late"; thread_id = "thread-late" }
      ; Masc.Keeper_chat_events.Text_delta {text="final answer"; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-late" }
      ; Masc.Keeper_chat_events.Text_delta {text="published after the terminal"; response=Server_text}
      ; Masc.Keeper_chat_events.event_error "published after the terminal"
      ]
      ~send_plain:(fun ~content ->
        sends := content :: !sends;
        Ok ())
      ~send_blocks:(fun ~content ~blocks:_ ->
        sends := content :: !sends;
        Ok ())
  in
  check int "delivery settles exactly once" 1 (List.length outcomes);
  check bool "events after the terminal never reach the channel" false
    (List.exists (fun content -> contains content "published after the terminal") !sends)

(* The failure this bus contract exists for: a publisher that keeps writing
   after the terminal while the adapter has already settled. With the reader
   gone the writer parks in [Eio.Stream.add] once the bus is full and the turn
   never returns. The publisher is a daemon so a regression ends as a red
   assertion rather than a switch that never closes around it. *)
let events_past_the_terminal = 2 * Masc.Keeper_chat_events.bus_capacity

let test_publisher_is_not_wedged_behind_the_settled_adapter () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let stream = Masc.Keeper_chat_events.create () in
  let publisher_finished = ref false in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    List.iter (Masc.Keeper_chat_events.publish stream)
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-wedge"; thread_id = "thread-wedge" }
      ; Masc.Keeper_chat_events.Text_delta {text="final answer"; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-wedge" }
      ];
    for _ = 1 to events_past_the_terminal do
      Masc.Keeper_chat_events.publish stream
        (Masc.Keeper_chat_events.Text_delta {text="published after the terminal"; response=Server_text})
    done;
    Masc.Keeper_chat_events.close stream;
    publisher_finished := true;
    `Stop_daemon);
  let outcomes = ref [] in
  S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
    ~send_plain:(fun ~content:_ -> Ok ())
    ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
    ~on_send_result:(fun result -> outcomes := result :: !outcomes)
    ();
  check int "delivery settles exactly once" 1 (List.length !outcomes);
  (* The adapter settles at the terminal event and tells the bus it is gone,
     which releases a publisher parked in [add] and makes every publish after
     that skip the bus. Nothing the publisher does from there suspends, so one
     yield carries it through the remaining writes and the close. A publisher
     left parked stays parked and the flag stays false. *)
  Eio.Fiber.yield ();
  check bool "the publisher ran past the terminal and closed" true
    !publisher_finished

let test_adapter_settles_when_the_bus_closes_without_a_terminal () =
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-cut"; thread_id = "thread-cut" }
      ; Masc.Keeper_chat_events.Text_delta {text="half an "; response=Server_text}
      ]
      ~send_plain:(fun ~content:_ -> fail "no terminal event, no send")
      ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "no terminal event, no send")
  in
  match outcomes with
  | [ Error (Masc.Keeper_chat_slack_post.Other message) ] ->
    check bool "the settlement names the missing terminal" true
      (contains message "without a terminal event")
  | _ -> fail "a closed bus must settle exactly once with an error"

let test_adapter_empty_terminal_settles_ok () =
  let sends = ref 0 in
  let visible = ref [] in
  let outcomes =
    run_adapter ~on_visible_reply:(fun ~answer:_ r -> visible := Result.is_ok r :: !visible)
      [ Masc.Keeper_chat_events.Run_finished { run_id = "run-empty" } ]
      ~send_plain:(fun ~content:_ ->
        incr sends;
        Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        incr sends;
        Ok ())
  in
  check (list bool) "visible delivery receipts" [] !visible;
  check int "empty terminal makes no Slack call" 0 !sends;
  check bool "empty terminal settles Ok ()" true (outcomes = [ Ok () ])

let test_completed_external_effect_settles_without_duplicate_send () =
  let sends = ref 0 in
  let outcomes =
    run_adapter
      [ reply_details
          ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled ""
      ; Masc.Keeper_chat_events.External_effect_completed
          { target =
              Masc.Keeper_surface_post.Delivered_to_slack
                { channel_id = "C-effect"; thread_ts = None }
          }
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-effect" }
      ]
      ~send_plain:(fun ~content:_ ->
        incr sends;
        Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        incr sends;
        Ok ())
  in
  check int "completed effect makes no Slack call" 0 !sends;
  check bool "completed effect settles the receipt" true
    (outcomes = [ Ok () ])

let test_adapter_external_effect_status_is_terminal_success () =
  let sends = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-status"; thread_id = "thread-status" }
      ; Masc.Keeper_chat_events.Text_delta {text="assistant preface that must not survive"; response=Server_text}
      ; reply_details
          ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval ""
      ; Masc.Keeper_chat_events.Status_block
          { kind = Masc.Keeper_chat_blocks.Awaiting_gate_approval }
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-status" }
      ]
      ~send_plain:(fun ~content:_ -> fail "status uses Slack blocks")
      ~send_blocks:(fun ~content ~blocks ->
        sends := (content, blocks) :: !sends;
        Ok ())
  in
  check bool "typed status settles the terminal receipt" true
    (outcomes = [ Ok () ]);
  match List.rev !sends with
  | [ (content, [ block ]) ] ->
    check string "assistant preface cleared" "" content;
    check bool "status is visible" true
      (contains (json_string block)
         (Masc.Keeper_chat_blocks.status_kind_connector_text
            Masc.Keeper_chat_blocks.Awaiting_gate_approval))
  | _ -> fail "status must produce exactly one Slack block send"

(* The run that resumes writes the answer, and that answer is what a person
   rates. *)
let test_adapter_sends_the_words_before_an_approval () =
  let words = "I drew two drafts. The image waits for approval." in
  let buttons =
    Slack_feedback.buttons_block ~keeper_name:feedback_keeper ~turn:answer_turn
    |> Option.map json_string |> Option.get in
  let run turn_outcome =
    let sends = ref [] and answers = ref [] in
    let outcomes =
      run_adapter
        ~on_visible_reply:(fun ~answer _ -> answers := answer :: !answers)
        [ Masc.Keeper_chat_events.Run_started { run_id = "run-words"; thread_id = "thread-words" }
        ; reply_details ~turn_outcome words
        ; Masc.Keeper_chat_events.Text_message_end
        ; Masc.Keeper_chat_events.Run_finished { run_id = "run-words" }
        ]
        ~send_plain:(fun ~content -> sends := (content, []) :: !sends; Ok ())
        ~send_blocks:(fun ~content ~blocks -> sends := (content, blocks) :: !sends; Ok ())
    in
    check bool "the run settles once" true (outcomes = [ Ok () ]);
    match !sends, !answers with
    | [ (content, blocks) ], [ answer ] ->
      ( List.exists (fun text -> contains text words) (content :: List.map json_string blocks)
      , List.exists (fun block -> String.equal (json_string block) buttons) blocks
      , Option.is_some answer )
    | _ -> fail "one message and one notice are expected"
  in
  check (triple bool bool bool) "an answer is sent, rated and named" (true, true, true)
    (run Masc.Keeper_turn_outcome.Visible_reply);
  check (triple bool bool bool) "words before an approval are only sent" (true, false, false)
    (run Masc.Keeper_turn_outcome.Awaiting_gate_approval)

let test_native_activity_failure_does_not_affect_delivery () =
  let statuses = ref [] in
  let sends = ref [] in
  let outcomes =
    run_adapter
      ~set_activity_status:(fun ~status ->
        statuses := status :: !statuses;
        Error (Slack_rest_client.refusal_of_code "missing_scope"))
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-activity"; thread_id = "thread-activity" }
      ; Masc.Keeper_chat_events.Tool_call_start
          { occurrence =
              { stream_scope = 0; provider_message_id = None; block_index = 0 }
          ; tool_call_id = Some "call-activity"
          ; tool_call_name = "keeper_surface_post"
          }
      ; Masc.Keeper_chat_events.Tool_context_block
          { tool_call_id = "call-activity"
          ; name = "keeper_surface_post"
          ; args_summary = "private args"
          ; result_summary = Some "private result"
          }
      ; Masc.Keeper_chat_events.Tool_call_end
          { occurrence =
              { stream_scope = 0; provider_message_id = None; block_index = 0 }
          ; tool_call_id = Some "call-activity"
          }
      ; Masc.Keeper_chat_events.Text_delta {text="final"; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-activity" }
      ]
      ~send_plain:(fun ~content:_ -> fail "final reply uses blocks sender")
      ~send_blocks:(fun ~content ~blocks:_ ->
        sends := content :: !sends;
        Ok ())
  in
  check (list string) "the session is processing while the turn runs"
    [ "processing"; "active" ]
    (List.rev_map session_status_name !statuses);
  check (list string) "the reply is the answer" [ "final" ] (List.rev !sends);
  check bool "private tool context never reaches the channel" false
    (List.exists
       (fun sent -> contains sent "private args" || contains sent "private result")
       !sends);
  check bool "delivery still succeeds" true (outcomes = [ Ok () ])

(* RFC a-slack-app-is-one-keepers-agent §3.3: the stop button interrupts the
   turn by failing the switch its adapter runs on (Keeper_owner's child
   switch), so the adapter leaves without a terminal event. Slack keeps a
   session [processing] until the app says otherwise, so the way out sets it
   [active]. *)
let test_an_interrupted_turn_leaves_the_session_active () =
  let statuses = ref [] in
  Eio_main.run @@ fun _env ->
  let stream = Masc.Keeper_chat_events.create () in
  let processing, saw_processing = Eio.Promise.create () in
  (match
     Eio.Switch.run @@ fun turn_sw ->
     Eio.Fiber.fork ~sw:turn_sw (fun () ->
       S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
         ~send_plain:(fun ~content:_ -> Ok ())
         ~send_blocks:(fun ~content:_ ~blocks:_ -> Ok ())
         ~set_activity_status:(fun ~status ->
           statuses := status :: !statuses;
           ignore (Eio.Promise.try_resolve saw_processing ());
           Ok ())
         ());
     Masc.Keeper_chat_events.publish stream
       (Masc.Keeper_chat_events.Run_started
          { run_id = "run-stop"; thread_id = "thread-stop" });
     Eio.Promise.await processing;
     Eio.Switch.fail turn_sw Exit
   with
   | () -> fail "the interrupted turn's switch did not fail"
   | exception Exit -> ());
  check (list string) "processing, then active on the way out"
    [ "processing"; "active" ]
    (List.rev_map session_status_name !statuses)

(* ---- a reply that has to be released (RFC
   connector-requests-and-human-approval §3.5) ---- *)

(* Exercise the same release and paging path that handles live guest
   turns. No draft or fallback can start a write before it passes. *)
let run_guest_text ?(before = []) ~review ~send_plain ~send_blocks text =
  let released = ref false in
  let release_reply (draft : Masc.Keeper_chat_slack.outgoing_reply) =
    check bool "a single review for all pages" false !released;
    let result = review draft in
    released := Result.is_ok result;
    result
  in
  run_adapter ~release_reply ~mentionable:[ "U123" ]
    (before @ [ reply_details text; run_finished ])
    ~send_plain:(fun ~content ->
      check bool "plain text follows review" true !released;
      send_plain ~content)
    ~send_blocks:(fun ~content ~blocks ->
      check bool "rich message follows review" true !released;
      send_blocks ~content ~blocks)

let guest_document text =
  let documents = ref [] in
  let outcomes =
    run_guest_text text
      ~review:(fun draft ->
        check string "full source reviewed" text draft.text;
        check bool "no implicit attachments" true (draft.blocks = [] && draft.files = []);
        Ok ())
      ~send_plain:(fun ~content:_ -> fail "rich document used a fallback")
      ~send_blocks:(fun ~content ~blocks ->
        let body = S.build_message_body ~channel:"C1" ~thread_ts:"11.22" ~content ~blocks () in
        documents := Yojson.Safe.from_string body :: !documents;
        Ok ())
  in
  check bool "received" true (outcomes = [ Ok () ]);
  match !documents with [ body ] -> body | _ -> fail "one document expected"

let test_guest_chart_labels_are_escaped_once () =
  let open Yojson.Safe.Util in
  let document =
    {|```chart
{"title":"Fees","labels":["<@U123>"],"series":[{"label":"<!subteam^S1>","values":[1]}]}
```|}
  in
  check string "a label remains readable without notifying anyone"
    "Fees\n&lt;@U123&gt;\n&lt;!subteam^S1&gt; = 1"
    (guest_document document |> member "text" |> to_string)

let test_guest_figures_stay_in_the_original_exchange () =
  let open Yojson.Safe.Util in
  let table = "| Name | Code |\n| --- | --- |\n| Q1 | 007 |" in
  let text =
    "<@U123> <!channel> <!subteam^S1> ![photo](https://example.org/img.png)\n\n"
    ^ table ^ "\n\n" ^ sales_chart_fence
  in
  let body = guest_document text in
  check string "original channel" "C1" (body |> member "channel" |> to_string);
  check string "original thread" "11.22" (body |> member "thread_ts" |> to_string);
  check bool "no link unfurl" false (body |> member "unfurl_links" |> to_bool);
  check bool "no media unfurl" false (body |> member "unfurl_media" |> to_bool);
  check bool "no simultaneous markdown_text" false (List.mem_assoc "markdown_text" (to_assoc body));
  let blocks = body |> member "blocks" |> to_list in
  check (list string) "no image, action or mention block"
    [ "markdown"; "data_table"; "data_visualization" ]
    (List.map (fun block -> block |> member "type" |> to_string) blocks);
  let prose = List.hd blocks |> member "text" |> to_string in
  let fallback = body |> member "text" |> to_string in
  List.iter (fun raw ->
    check bool "guest mentions nobody" false (contains prose raw || contains fallback raw))
    [ "<@"; "<!" ];
  check bool "accessible table data" true (contains fallback "007");
  check bool "accessible chart with values" true (contains fallback "Sales\nQ1, Q2\nA = 1, 2");
  check bool "no chart JSON in notifications" false (contains fallback "```chart");
  let rows = List.nth blocks 1 |> member "rows" |> to_list in
  let code = List.nth rows 1 |> to_list |> fun row -> List.nth row 1 in
  check string "raw data, never an action" "raw_text" (code |> member "type" |> to_string);
  check string "leading zeros" "007" (code |> member "text" |> to_string)

let test_guest_fallback_requires_a_block_refusal () =
  let module R = Slack_rest_client in
  let attempt ?(before = []) ?(fallback = Error R.Delivery_withdrawn) error =
    let writes = ref [] in
    let result =
      run_guest_text ~before sales_chart_fence ~review:(fun _ -> Ok ())
        ~send_blocks:(fun ~content:_ ~blocks ->
          check bool "attempt rich chart first" true
            (contains (json_string (`List blocks)) "data_visualization");
          writes := "rich" :: !writes;
          Error error)
        ~send_plain:(fun ~content ->
          check string "accessible values" "Sales\nQ1, Q2\nA = 1, 2" content;
          writes := "plain" :: !writes;
          fallback)
    in
    result, List.rev !writes
  in
  List.iter (fun code ->
    match attempt (R.refusal_of_code code) with
    | [ Error R.Delivery_withdrawn ], [ "rich"; "plain" ] -> ()
    | _ -> fail "only one fallback, subject to its own delivery check")
    [ "invalid_blocks"; "invalid_blocks_format"; "msg_blocks_too_long" ];
  check bool "one confirmed fallback delivers the answer" true
    (attempt ~fallback:(Ok ()) (R.refusal_of_code "invalid_blocks")
     = ([ Ok () ], [ "rich"; "plain" ]));
  let no_retry ?before error =
    match attempt ?before error with
    | [ Error _ ], [ "rich" ] -> ()
    | _ -> fail "repeated an uncertain, revoked or unrepresentable write"
  in
  no_retry ~before:[ link_block ] (R.refusal_of_code "invalid_blocks");
  List.iter no_retry
    [ R.Other "no message receipt"; R.Delivery_withdrawn; R.refusal_of_code "internal_error"
    ; R.refusal_of_code "cannot_reply_to_message"; R.Http_status { code = 503; body = "" } ]

let test_guest_long_answer_is_reviewed_before_any_page () =
  let long = String.concat "" (List.init (Slack_limits.markdown_text_chars + 1) (fun _ -> "주")) in
  let source = long ^ long ^ long ^ long in
  let run verdict =
    let pages = ref [] and reviews = ref 0 in
    let outcomes =
      run_guest_text source
        ~review:(fun draft ->
          incr reviews;
          check string "reviewed together" source draft.text;
          verdict)
        ~send_plain:(fun ~content:_ -> fail "unexpected fallback")
        ~send_blocks:(fun ~content ~blocks:_ -> pages := content :: !pages; Ok ())
    in
    check int "one review" 1 !reviews;
    List.rev !pages, outcomes
  in
  let denied, outcomes = run (Error "held") in
  check (list string) "no prefix of a held answer" [] denied;
  check bool "held" true (outcomes = [ Error (Masc.Keeper_chat_slack_post.Other "held") ]);
  let delivered, outcomes = run (Ok ()) in
  check bool "uses several messages" true (List.length delivered > 1);
  check string "the complete answer" source (String.concat "" delivered);
  check bool "one settlement for all pages" true (outcomes = [ Ok () ])

(* What one run does to a channel that could be shown all of it (a stream,
   approval buttons, files), with [release] to ask first: every call in order,
   how the run settles, and the blocks that were sent. *)
let run_to_release ?upload_failure ?(review = ignore) ~base_path ~release events =
  let calls = ref [] and outcomes = ref [] and sent = ref [] in
  let note call = calls := call :: !calls in
  let noted call =
    note call;
    Ok ()
  in
  let bus = Masc.Keeper_chat_events.create () in
  List.iter (Masc.Keeper_chat_events.publish bus)
    (Masc.Keeper_chat_events.Run_started
       { run_id = "run-answer"; thread_id = "thread-answer" }
     :: events);
  Masc.Keeper_chat_events.close bus;
  S.adapter_loop ~keeper_name:feedback_keeper ~events:bus ~base_path
    ~mentionable:[ "U060QL6SV1V" ]
    ~extra_mentionable:(fun () -> fail "guest reads no owner mention roster")
    ~stream_transport:
      { S.start_stream =
          (fun ~chunks ->
            note ("start: " ^ chunks_line chunks);
            Ok "s1")
      ; append_stream = (fun ~ts:_ ~chunks -> noted ("append: " ^ chunks_line chunks))
      ; stop_stream =
          (fun ~wait:_ ~ts:_ ~chunks ~blocks:_ ~session_status:_ ->
            noted ("stop: " ^ chunks_line chunks))
      ; delete_stream = (fun ~ts -> noted ("delete: " ^ ts))
      }
    ~set_activity_status:(fun ~status:_ -> noted "session status")
    ~post_approval:(fun ~wait:_ ~content ~blocks:_ ->
      note ("buttons: " ^ content);
      Ok "1700000200.000001")
    ~upload_files:(fun ~on_sharing files ->
      let record (file : Slack_rest_client.upload_file_spec) = note ("file: " ^ file.filename) in
      match upload_failure with
      | None -> accept_files record ~on_sharing files
      | Some failure -> List.iter record files; Error failure)
    ~send_plain:(fun ~content -> noted ("plain: " ^ content))
    ~send_blocks:(fun ~content ~blocks ->
      sent := blocks @ !sent;
      noted ("sent: " ^ content))
    ~release_reply:(fun ({ text; blocks; files; _ } as reply : Masc.Keeper_chat_slack.outgoing_reply) ->
      review reply;
      note
        (Printf.sprintf "asked: %s + %d blocks + files [%s]" text (List.length blocks)
           (String.concat "; "
              (List.map
                 (fun (file : Masc.Keeper_chat_slack.outgoing_file) -> file.filename)
                 files)));
      release)
    ~on_visible_reply:(fun ~answer:_ _ -> note "seen")
    ~on_send_result:(fun result -> outcomes := result :: !outcomes)
    ();
  List.rev !calls, !outcomes, json_string (`List !sent)

let working_run picture =
  [ said 0 "Let me look. " ]
  @ tool_call 0 "Read"
  @ [ Masc.Keeper_chat_events.Tool_approval_requested
        { tool_call_id = "tc-2"
        ; approval_id = "ap-release"
        ; tool_call_name = "keeper_shell"
        ; args = "{}"
        ; question = "Allow?"
        ; because = "policy"
        }
    ; Masc.Keeper_chat_events.Tool_approval_settled
        { tool_call_id = "tc-2"
        ; approval_id = "ap-release"
        ; outcome = Masc.Keeper_chat_events.Answered_approve
        }
    ; link_block
    ; picture
    ; said 1 "Here it is. "
    ; reply_details "Here it is."
    ; run_finished
    ]

let test_a_reply_to_release_leaves_whole () =
  with_made_picture @@ fun ~base_path picture ->
  let asked = "asked: Here it is. + 1 blocks + files [made.png]" in
  let calls, outcomes, sent =
    run_to_release ~base_path ~release:(Ok ()) (working_run picture)
  in
  check (list string) "nothing before it is released, and all of it after"
    [ asked; "file: made.png"; "sent: Here it is."; "seen" ]
    calls;
  check bool "no tool or feedback controls" false (contains sent "\"actions\"");
  check bool "delivered" true (outcomes = [ Ok () ]);
  let calls, outcomes, (_ : string) =
    run_to_release ~base_path ~release:(Error "kept by the test") (working_run picture)
  in
  check (list string) "nothing of a reply that is not released" [ asked ] calls;
  check bool "the run settles with why" true
    (outcomes = [ Error (Masc.Keeper_chat_slack_post.Other "kept by the test") ])

let test_review_keeps_the_words_and_slack_keeps_the_destinations () =
  with_made_picture @@ fun ~base_path _ ->
  let module E = Masc.Keeper_chat_events in
  let token = Voice_bridge_core.fresh_audio_token () in
  let dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) Voice_bridge_core.audio_dirname in
  Fs_compat.mkdir_p dir;
  let bytes = "ID3 audio" in
  Fs_compat.save_file (Filename.concat dir (token ^ ".mp3")) bytes;
  let link = "https://example.org/hidden?sig=private-link" in
  let image = "https://example.org/private-image" in
  let reviewed = ref false in
  let review (reply : Masc.Keeper_chat_slack.outgoing_reply) =
    check bool "one review" false !reviewed;
    reviewed := true;
    check bool "no playback token in text" false (contains reply.text token);
    match reply.blocks, reply.files with
    | [ Link { destination = Public link_url; title; description }
      ; Image { destination = Public image_url; caption } ],
      [ { filename; title = spoken; content_type; size_bytes; stand_in = None } ] ->
      check string "reviewable link" "https://example.org/hidden?sig=[REDACTED]" link_url;
      check string "reviewable image" image image_url;
      check string "link title" "Report" title;
      check (option string) "link description" (Some "Monthly totals") description;
      check (option string) "image caption" (Some "Map") caption;
      check (option string) "audio title" (Some "Narration") spoken;
      check string "audio format" "audio/mpeg" content_type;
      check int "file size" (String.length bytes) size_bytes;
      check bool "no playback token in file name" false (contains filename token)
    | _ -> fail "expected two described blocks and one selected audio upload"
  in
  let calls, results, sent =
    run_to_release ~base_path ~release:(Ok ()) ~review
      [ E.Link_block { url = link; title = "Report"; description = Some "Monthly totals"; image = None }
      ; E.Image_block { url = image; caption = Some "Map" }
      ; E.Audio_block { token; mime = "audio/mpeg"; message_text = "Narration"; duration_sec = None }
      ; reply_details ("Read " ^ token)
      ; run_finished ]
  in
  check bool "released" true (!reviewed && results = [ Ok () ]);
  check bool "the clip is sent under its public name" true
    (List.mem ("file: " ^ Voice_bridge_core.clip_attachment_filename Mp3) calls);
  check bool "the original links are sent" true (contains sent link && contains sent image)
;;

(* Keep the file bytes outside the reviewer prompt. Only metadata is
   reviewed, and the transport gets the same, already selected file. *)
let test_guest_upload_uses_the_reviewed_snapshot () =
  with_made_picture @@ fun ~base_path picture ->
  let module E = Masc.Keeper_chat_events in
  let id =
    match picture with
    | E.Attachment_emitted { attachment_id; _ } -> attachment_id
    | _ -> fail "fixture should emit a generated attachment"
  in
  let store = Attachment_store.create ~base_path in
  let original =
    match Attachment_store.get_bytes store ~id with
    | Ok (Some bytes) -> bytes
    | Ok None | Error _ -> fail "fixture picture is missing"
  in
  let duplicate = E.Attachment_emitted
    { attachment_id = id; role = E.Attachment_assistant; tool_call_id = None
    ; caption = Some "Caption" }
  in
  let bus = E.create () in
  List.iter (E.publish bus)
    [ E.Run_started { run_id = "run-answer"; thread_id = "thread-answer" }
    ; picture; duplicate; link_block
    ; reply_details "Public reply xoxb-fake-guest-token"; run_finished ];
  E.close bus;
  let reviewed = ref None and uploads = ref 0 and posts = ref 0 in
  let review () = match !reviewed with
    | None -> fail "write before review"
    | Some snapshot -> snapshot
  in
  S.adapter_loop ~keeper_name:feedback_keeper ~events:bus ~base_path
    ~release_reply:(fun (draft : Masc.Keeper_chat_slack.outgoing_reply) ->
      check bool "only one review" true (Option.is_none !reviewed);
      check bool "the public text has already been masked" false
        (contains draft.text "xoxb-fake-guest-token");
      let file = match draft.files with
        | [ file ] -> file
        | _ -> fail "aliases must be combined before review"
      in
      check string "name" "made.png" file.filename;
      check (option string) "caption" (Some "Caption") file.title;
      check string "type" "image/png" file.content_type;
      check int "size" (String.length original) file.size_bytes;
      check bool "no unreviewed fallback" true (Option.is_none file.stand_in);
      (* This temporary fixture has no persistent references. Remove it
         during the review so a second lookup would find nothing. *)
      let sha256 = match Attachment_store.parse_id id with
        | Ok key -> key | Error why -> fail why
      in
      (match Attachment_store.delete_unreferenced store ~sha256 with
       | Ok true -> ()
       | Ok false | Error _ -> fail "failed to expire the temporary fixture");
      Eio.Fiber.yield ();
      let link =
        match draft.blocks with
        | [ Link { destination = Public url; title; description } ] ->
          check string "reviewed destination" "https://example.com" url;
          check string "reviewed title" "example" title;
          check (option string) "reviewed description" None description;
          S.link_block_json ~url ~title ~description
        | _ -> fail "expected one described link"
      in
      reviewed := Some (draft.text, link, file);
      Ok ())
    ~upload_files:(accept_files (fun file ->
      let _, _, (metadata : Masc.Keeper_chat_slack.outgoing_file) = review () in
      incr uploads;
      check string "approved upload name" metadata.filename file.filename;
      check (option string) "approved upload caption" metadata.title file.title;
      check string "approved media type" metadata.content_type file.content_type;
      check string "exact selected bytes" original file.bytes))
    ~send_plain:(fun ~content:_ -> fail "unexpected plain post")
    ~send_blocks:(fun ~content ~blocks ->
      let text, link, _ = review () in
      incr posts;
      check string "approved text" text content;
      check string "only the reviewed link follows the answer"
        (json_string (`List [ link ])) (json_string (`List (List.tl blocks)));
      Ok ())
    ~on_send_result:(function
      | Ok () -> ()
      | Error error -> fail (Format.asprintf "%a" Masc.Keeper_chat_slack_post.pp_error error))
    ();
  check int "one upload" 1 !uploads;
  check int "one post" 1 !posts

(* A run that stopped to wait is over for this adapter, and another one sends
   the answer. *)
let test_a_waiting_turn_shows_no_status_before_release () =
  with_made_picture @@ fun ~base_path picture ->
  let stages = ref [] in
  let review (draft : Masc.Keeper_chat_slack.outgoing_reply) =
    stages := draft.stage :: !stages
  in
  let waits =
    [ reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint ""
    ; Masc.Keeper_chat_events.Status_block
        { kind = Masc.Keeper_chat_blocks.Continuation_checkpoint }
    ; run_finished
    ]
  in
  let calls, outcomes, (_ : string) = run_to_release ~base_path ~release:(Ok ()) waits in
  check (list string) "the guest is not told that the turn waits" [] calls;
  check bool "nothing was to be delivered" true (outcomes = [ Ok () ]);
  let calls, outcomes, sent =
    run_to_release ~base_path ~release:(Ok ()) (picture :: link_block :: waits)
  in
  check (list string) "what it made is asked for and goes"
    [ "asked:  + 1 blocks + files [made.png]"; "file: made.png"; "sent: "; "seen" ]
    calls;
  check bool "delivered" true (outcomes = [ Ok () ]);
  check bool "without the status" false (contains sent "체크포인트");
  List.iter
    (fun (made, shown, asked) ->
      let calls, outcomes, (_ : string) =
        run_to_release ~base_path ~review ~release:(Error "kept by the test") (shown @ waits)
      in
      check (list string) (made ^ ": none of it goes when it is not released") [ asked ] calls;
      check bool (made ^ ": the run settles with why") true
        (outcomes = [ Error (Masc.Keeper_chat_slack_post.Other "kept by the test") ]))
    [ "a file and a link", [ picture; link_block ], "asked:  + 1 blocks + files [made.png]"
    ; "a file alone", [ picture ], "asked:  + 0 blocks + files [made.png]"
    ; "a link alone", [ link_block ], "asked:  + 1 blocks + files []"
    ];
  let (_ : string list), _, _ =
    run_to_release ~base_path ~review ~release:(Error "kept by the test")
      [ picture; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""; run_finished ]
  in
  let open Masc.Keeper_chat_run_signal in
  check bool "a file alone can be intermediate or final" true
    (!stages = [ Final_answer; Intermediate; Intermediate; Intermediate ])

let test_file_masking_failure_never_uploads () =
  with_made_picture @@ fun ~base_path picture ->
  let module E = Masc.Keeper_chat_events in
  let missing =
    E.Attachment_emitted
      { attachment_id = String.make 64 'f'; role = E.Attachment_tool
      ; tool_call_id = None; caption = None }
  in
  let attempt ~with_body ~unread =
    let snapshots = ref 0 and uploads = ref 0 and reviews = ref [] in
    let reports = ref [] and posts = ref [] and outcomes = ref [] in
    let events = E.create () in
    let body = "Reviewed summary" in
    let answer =
      if with_body then reply_details body
      else reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
    in
    E.publish events (E.Run_started { run_id = "run-answer"; thread_id = "thread-answer" });
    if unread then E.publish events missing;
    List.iter (E.publish events) [ picture; picture; answer; run_finished ];
    E.close events;
    let post ~content = posts := content :: !posts; Ok () in
    S.adapter_loop ~keeper_name:feedback_keeper ~events ~base_path
      ~file_snapshot:(fun () -> incr snapshots; failwith "private label")
      ~upload_files:(fun ~on_sharing:_ _ -> incr uploads; fail "unexpected upload")
      ~release_reply:(fun (draft : Masc.Keeper_chat_slack.outgoing_reply) ->
        reviews := (draft.text, draft.files = [], draft.unavailable_files) :: !reviews;
        Ok ())
      ~send_plain:post ~send_blocks:(fun ~content ~blocks:_ -> post ~content)
      ~on_upload:(fun report -> reports := report :: !reports)
      ~on_send_result:(fun outcome -> outcomes := outcome :: !outcomes) ();
    check int "one masking attempt across review and delivery" 1 !snapshots;
    check int "no request, even for an empty file list" 0 !uploads;
    let count = if unread then 2 else 1 in
    check (list (triple string bool int)) "only counts accompany a releasable body"
      (if with_body then [body, true, count] else []) !reviews;
    check (list string) "no file notice or unreviewed message"
      (if with_body then [body] else []) !posts;
    let refusal = Masc.Connector_upload.refused Slack ~required:(not with_body) in
    check bool "each distinct missing or unprepared file is counted once" true
      (!reports = List.init count (fun _ -> refusal));
    check bool "the operator receives one failure, even when text arrived" true
      (match !outcomes with [ Error _ ] -> true | _ -> false)
  in
  attempt ~with_body:true ~unread:false;
  attempt ~with_body:true ~unread:true;
  attempt ~with_body:false ~unread:false

let test_guest_delivery_never_adds_unreviewed_controls_or_file_notices () =
  with_made_picture @@ fun ~base_path picture ->
  let text = "See <@U060QL6SV1V> and <!subteam^S01EXR354RF>" in
  let calls, outcomes, sent =
    run_to_release ~base_path ~release:(Ok ())
      ~upload_failure:(Slack_rest_client.Staging_failed (Other "private file diagnostics"))
      [ picture; reply_details text; run_finished ]
  in
  check (list string) "only the approved answer follows the refused file"
    [ "asked: " ^ text ^ " + 0 blocks + files [made.png]"
    ; "file: made.png"; "sent: " ^ text; "seen" ] calls;
  List.iter (fun raw -> check bool raw false (contains sent raw))
    [ "<@U060QL6SV1V>"; "<!subteam^S01EXR354RF>"; "private file diagnostics"; "\"actions\"" ];
  check bool "the operator still receives the file failure" true
    (match outcomes with [ Error _ ] -> true | _ -> false)

let test_guest_failure_never_releases_an_operator_notice () =
  with_made_picture @@ fun ~base_path picture ->
  let calls, outcomes, (_ : string) =
    run_to_release ~base_path ~release:(Ok ())
      [ said 0 "Unfinished. "; picture; link_block
      ; Masc.Keeper_chat_events.event_error "internal provider diagnostics" ]
  in
  check (list string) "no draft, notice, upload or receipt" [] calls;
  check bool "operator sees the failure" true
    (match outcomes with [ Error _ ] -> true | _ -> false);
  let calls, outcomes, (_ : string) =
    run_to_release ~base_path ~release:(Ok ())
      [ Masc.Keeper_chat_events.Text_delta
          { text = "server reconciliation"; response = Masc.Keeper_chat_events.Server_text }
      ; run_finished ]
  in
  check (list string) "a server reconciliation is not the guest answer" [] calls;
  check bool "no answer was owed" true (outcomes = [ Ok () ])

let test_review_exception_settles_without_a_write () =
  with_made_picture @@ fun ~base_path picture ->
  let reviews = ref 0 in
  let review _ =
    incr reviews;
    Eio.Fiber.yield ();
    failwith "reviewer-only detail"
  in
  let calls, outcomes, _ =
    run_to_release ~base_path ~review ~release:(Ok ()) (working_run picture)
  in
  check int "one review" 1 !reviews;
  check (list string) "no upload, post or visible receipt" [] calls;
  match outcomes with
  | [ Error (Masc.Keeper_chat_slack_post.Other detail) ] ->
    check bool "reviewer details are private" false (contains detail "reviewer-only detail")
  | _ -> fail "the interrupted review must settle once as a failure"

(* The stop button fails the switch the adapter runs on, and a review may take
   long: whoever is asked is stopped with the turn. *)
let test_a_stopped_turn_ends_the_wait_for_release () =
  Eio_main.run @@ fun _env ->
  let bus = Masc.Keeper_chat_events.create () in
  let asked, ask = Eio.Promise.create () in
  let asked_was_stopped = ref false in
  (match
     Eio.Switch.run @@ fun turn_sw ->
     Eio.Fiber.fork ~sw:turn_sw (fun () ->
       S.adapter_loop ~keeper_name:feedback_keeper ~events:bus
         ~send_plain:(fun ~content:_ -> fail "a stopped turn sends nothing")
         ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "a stopped turn sends nothing")
         ~release_reply:(fun (_ : Masc.Keeper_chat_slack.outgoing_reply) ->
           Eio.Promise.resolve ask ();
           Fun.protect
             ~finally:(fun () -> asked_was_stopped := true)
             Eio.Fiber.await_cancel)
         ~on_send_result:(fun _ -> fail "a stopped turn settles no delivery")
         ());
     List.iter (Masc.Keeper_chat_events.publish bus)
       [ Masc.Keeper_chat_events.Run_started
           { run_id = "run-answer"; thread_id = "thread-answer" }
       ; reply_details "Here it is."
       ; run_finished
       ];
     Eio.Promise.await asked;
     Eio.Switch.fail turn_sw Exit
   with
   | () -> fail "the stopped turn's switch did not fail"
   | exception Exit -> ());
  check bool "whoever was asked is stopped" true !asked_was_stopped

let suites =
  [ ( "terminal-receipt"
    , [ test_case "terminal success settles once" `Quick
            test_adapter_terminal_success_once
      ; test_case "runtime retry drops stale text" `Quick
            test_runtime_attempt_discards_unfinished_text
      ; test_case "the turn's answer is delivered, not its responses" `Quick
            test_the_turns_answer_is_delivered_not_its_responses
      ; test_case "the answer begins before its first write" `Quick
          test_the_answer_begins_before_its_first_write
      ; test_case "protocol diagnostic cannot mask final failure" `Quick
            test_protocol_diagnostic_cannot_mask_final_failure
      ; test_case "private errors never reach channel" `Quick
            test_private_errors_never_reach_channel
      ; test_case "empty terminal settles Ok ()" `Quick
            test_adapter_empty_terminal_settles_ok
      ; test_case "completed effect sends no duplicate reply" `Quick
            test_completed_external_effect_settles_without_duplicate_send
      ; test_case "typed external-effect status settles successfully" `Quick
            test_adapter_external_effect_status_is_terminal_success
      ; test_case "words before an approval are sent but not rated" `Quick
            test_adapter_sends_the_words_before_an_approval
      ; test_case "native activity failure is isolated" `Quick
            test_native_activity_failure_does_not_affect_delivery
      ; test_case "an interrupted turn leaves the session active" `Quick
            test_an_interrupted_turn_leaves_the_session_active
      ; test_case "a settled adapter delivers nothing published after it" `Quick
            test_a_settled_adapter_delivers_nothing_the_turn_publishes_after_it
      ; test_case "a publisher is not wedged behind the settled adapter" `Quick
            test_publisher_is_not_wedged_behind_the_settled_adapter
      ; test_case "a bus closed without a terminal settles once" `Quick
            test_adapter_settles_when_the_bus_closes_without_a_terminal
      ] )
  ; ( "release"
    , [ test_case "tables and charts reach the same thread after review" `Quick
            test_guest_figures_stay_in_the_original_exchange
      ; test_case "guest chart labels are escaped exactly once" `Quick
            test_guest_chart_labels_are_escaped_once
      ; test_case "a fallback requires a block refusal" `Quick
            test_guest_fallback_requires_a_block_refusal
      ; test_case "a long answer is reviewed before any page" `Quick
            test_guest_long_answer_is_reviewed_before_any_page
      ; test_case "a reply to release leaves whole" `Quick
            test_a_reply_to_release_leaves_whole
      ; test_case "review typed descriptions and keep transport details for Slack" `Quick
            test_review_keeps_the_words_and_slack_keeps_the_destinations
      ; test_case "an upload uses the snapshot reviewed before the wait" `Quick
            test_guest_upload_uses_the_reviewed_snapshot
      ; test_case "unavailable labels never enter a Slack upload" `Quick
            test_file_masking_failure_never_uploads
      ; test_case "a waiting turn shows no status" `Quick
            test_a_waiting_turn_shows_no_status_before_release
      ; test_case "a guest receives no controls, pings or file failure notice" `Quick
            test_guest_delivery_never_adds_unreviewed_controls_or_file_notices
      ; test_case "guest failures and reconciliation stay private" `Quick
            test_guest_failure_never_releases_an_operator_notice
      ; test_case "a failed review settles once without publishing" `Quick
            test_review_exception_settles_without_a_write
      ; test_case "a stopped turn ends the wait" `Quick
            test_a_stopped_turn_ends_the_wait_for_release
      ] )
  ]
