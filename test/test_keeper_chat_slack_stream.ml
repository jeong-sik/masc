open Alcotest
open Test_keeper_chat_slack_fixture

(* RFC §8 step 4 + Layer 5 live streaming: pre-tool narration streams live
   while open and is discarded (stop + delete) the moment each tool call
   starts, carrying completed cards onto the replacement plan stream so zero
   narration survives in the final message. *)
let test_three_tool_calls_end_as_three_cards_above_the_answer () =
  let samples = Masc_test_deps.first_text_previews Gate_connector_announce.slack in
  check (list string) "narration discarded on each tool start; final plan holds all cards and answer"
    [ "start: text Let me read the file first."
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s2: card tool-0-1 Read complete"
    ; "append s2: plan Completed | text Now grep."
    ; "stop s2 processing: "
    ; "delete: s2"
    ; "start: plan Working on tools | card tool-0-1 Read complete | card tool-1-1 Grep in_progress"
    ; "append s3: card tool-1-1 Grep error"
    ; "append s3: plan Completed | text And run it."
    ; "stop s3 processing: "
    ; "delete: s3"
    ; "start: plan Working on tools | card tool-0-1 Read complete | card tool-1-1 Grep error | card tool-2-1 Bash in_progress"
    ; "append s4: card tool-2-1 Bash complete"
    ; "append s4: plan Completed | text The answer is 42."
    ; "stop s4 active:  +1 blocks"
    ]
    (stream_calls_of_run
       ([ said 0 "Let me read the file first. " ]
        @ tool_call 0 "Read"
        @ [ said 1 "Now grep. " ]
        @ tool_call ~is_error:true 1 "Grep"
        @ [ said 2 "And run it. " ]
        @ tool_call 2 "Bash"
        @ [ said 3 "The answer is 42. "
          ; reply_details "The answer is 42."
          ; Masc.Keeper_chat_events.Text_message_end
          ; run_finished
          ]));
  check int "replacing a draft does not restart the first preview" 1 (samples ())

(* R2: the fence streams only once it is whole, then as a chart at the end:
   the text after it goes on from what streamed, and nothing is deleted. *)
let test_a_chart_streams_as_a_chart_at_the_end () =
  let times = ref [ 0.0; 1.0; 2.0; 3.0; 4.0 ] in
  let now () =
    match !times with
    | t :: rest ->
      times := rest;
      t
    | [] -> 5.0
  in
  let answer = "Sales went up.\n\n" ^ sales_chart_fence ^ "\n\nThat is all." in
  let stopped = ref [] in
  let calls =
    stream_calls_of_run ~now
      ~stop:(fun ~ts:_ ~chunks:_ ~blocks ->
        stopped := blocks;
        Ok ())
      (* The first piece ends inside the fence's JSON; the second ends
         after the closing fence; the third is the last line. *)
      [ said 0 (String.sub answer 0 30)
      ; said 0 (String.sub answer 30 (String.length answer - 30 - String.length "That is all."))
      ; said 0 "That is all."
      ; reply_details answer
      ; run_finished
      ]
  in
  check (list string) "the chart never streams as text"
    [ "start: text Sales went up."
    ; "append s1: text \n\nThat is"
    ; "stop s1 active: text  all. +2 blocks"
    ]
    calls;
  check bool "the stop draws the chart" true
    (List.exists (fun block -> contains (json_string block) "data_visualization") !stopped)

(* An answer that is only a chart has no text to stream: it is posted
   once, with the chart values as accessible text. *)
let test_an_answer_that_is_only_a_chart_is_posted_once () =
  check (list string) "no stream, one post"
    [ "send blocks: Sales\nQ1, Q2\nA = 1, 2" ]
    (stream_calls_of_run
       [ said 0 sales_chart_fence; reply_details sales_chart_fence; run_finished ])

let posted_answer answer =
  let open Yojson.Safe.Util in
  let bodies = ref [] in
  let outcomes =
    run_adapter [reply_details answer; run_finished]
      ~send_plain:(fun ~content:_ -> fail "expected a block post")
      ~send_blocks:(fun ~content ~blocks ->
        let wire = Masc.Keeper_chat_slack_post.build_message_body ~channel:"C1" ~content ~blocks () in
        bodies := Yojson.Safe.from_string wire :: !bodies;
        Ok ())
  in
  check bool "all pages settled" true (outcomes = [Ok ()]);
  let bodies = List.rev !bodies in
  let text body = body |> member "text" |> to_string in
  let markdown body =
    body |> member "blocks" |> to_list
    |> List.filter_map (fun block ->
      if block |> member "type" |> to_string = "markdown" then Some (text block) else None)
  in
  String.concat "" (List.concat_map markdown bodies), String.concat "" (List.map text bodies)

let test_chart_note_never_displaces_an_answer () =
  let chart =
    Printf.sprintf {|```chart
{"title":"%s","series":[{"label":"a","values":[1]}]}
```

|} (String.make 51 't')
  in
  let marker = "The last sentence." in
  let room = Slack_limits.markdown_text_chars - String.length chart - String.length marker in
  let answer = chart ^ String.make room 'x' ^ marker in
  let receipts = ref [] in
  let calls = stream_calls_of_run [reply_details answer; run_finished]
      ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts) in
  check bool "one complete receipt" true (!receipts = [Some answer_turn, Ok ()]);
  check bool "the stream carried the entire answer before confirmation" true
    (calls = ["start: text " ^ answer; "stop s1 active:  +1 blocks"]);
  let markdown, fallback = posted_answer answer in
  check bool "a block post preserves all prose" true (markdown = answer);
  check bool "the accessible answer also ends with the last sentence" true
    (String.ends_with ~suffix:marker fallback);
  let near_limit = chart ^ String.make 7_970 '&' ^ marker in
  let markdown, fallback = posted_answer near_limit in
  check bool "the note still fits the Markdown block" true (contains markdown "Slack did not draw");
  check bool "only the optional note is omitted from the full notification" true
    (fallback = Masc.Keeper_chat_slack_text.escape_mrkdwn_text near_limit)

let test_post_escapes_do_not_displace_an_answer () =
  let answer = String.make 8_001 '&' ^ "The last sentence." in
  let markdown, fallback = posted_answer answer in
  check bool "all pages preserve the original Markdown" true (markdown = answer);
  check bool "all pages preserve the complete accessible answer" true
    (fallback = Masc.Keeper_chat_slack_text.escape_mrkdwn_text answer)

let test_generated_point_labels_do_not_displace_an_answer () =
  let chart =
    Printf.sprintf {|```chart
{"title":"T","series":[{"label":"a","values":[%s]}]}
```|} (String.concat "," (List.init 20 (fun _ -> "1")))
  in
  (* The code fits beside the paragraph. The generated #1 through #20
     labels in a notification make the same post too long. *)
  let paragraph = String.make 7_974 '&' ^ "The last sentence." in
  let markdown, fallback = posted_answer (chart ^ "\n\n" ^ paragraph) in
  check bool "all chart labels survive" true (contains fallback "#19, #20");
  check bool "the prose follows the drawing" true (String.ends_with ~suffix:paragraph markdown);
  check bool "its entire accessible paragraph follows the labels" true
    (String.ends_with ~suffix:(Masc.Keeper_chat_slack_text.escape_mrkdwn_text paragraph) fallback)

let test_long_tables_reach_the_post_body_intact () =
  let open Yojson.Safe.Util in
  let post values expected_pages =
    let bodies = ref [] in
    let outcomes =
      run_adapter
        [ Masc.Keeper_chat_events.Run_started { run_id = "table"; thread_id = "thread" }
        ; reply_details (table_of_values values)
        ; run_finished ]
        ~send_plain:(fun ~content:_ -> fail "a table needs blocks")
        ~send_blocks:(fun ~content ~blocks ->
          let wire = Masc.Keeper_chat_slack_post.build_message_body ~channel:"C-table" ~content ~blocks () in
          bodies := Yojson.Safe.from_string wire :: !bodies;
          Ok ())
    in
    check bool "the reply settled" true (outcomes = [Ok ()]);
    check int "one post per table page" (List.length expected_pages) (List.length !bodies);
    List.iter2 (fun rows body ->
      check string "every value is in the accessible fallback"
        (Masc.Keeper_chat_slack_text.escape_mrkdwn_text (table_of_values rows)) (body |> member "text" |> to_string);
      let blocks = body |> member "blocks" |> to_list in
      let kind b = b |> member "type" |> to_string in
      check bool "no rows leaked as Markdown" false (List.exists (fun b -> kind b = "markdown") blocks);
      match List.filter (fun b -> kind b = "data_table") blocks with
      | [table] ->
        check int "page size counts body rows up to the Slack limit" (min 100 (List.length rows))
          (table |> member "page_size" |> to_int);
        check (list string) "each page has its header and all its rows"
          ("코드" :: rows)
          (table |> member "rows" |> to_list
           |> List.map (fun row -> row |> index 0 |> member "text" |> to_string))
      | _ -> fail "expected exactly one table block")
      expected_pages (List.rev !bodies)
  in
  let long n = List.init n (fun i -> Printf.sprintf "%03d%s" i (String.make 97 'x')) in
  post (long 130) [long 130];
  let over_cells = long 205 in
  post over_cells [List.take 199 over_cells; List.drop 199 over_cells];
  let over_rows = List.init 201 string_of_int in
  post over_rows [List.take 200 over_rows; List.drop 200 over_rows];
  let escaped = List.init 100 (fun _ -> String.make 100 '&') in
  post escaped [List.take 79 escaped; List.drop 79 escaped]

let test_a_table_streams_in_its_place () =
  let now = preview_clock () in
  let table = table_of_values [ "10" ] in
  check (list string) "with the paragraph after it, and only feedback at the end"
    [ "start: text 1월"; "append s1: text \n\n" ^ table ^ "\n\n2월"; "stop s1 active: text  끝 +1 blocks" ]
    (stream_calls_of_run ~now
       [ said 0 ("1월\n\n" ^ table ^ "\n")
       ; said 0 "\n2월 "
       ; said 0 "끝"
       ; reply_details ("1월\n\n" ^ table ^ "\n\n2월 끝")
       ; run_finished ])

let test_a_long_table_precedes_the_paragraph_after_it () =
  let now = preview_clock () in
  let values = List.init 130 (fun n -> Printf.sprintf "%03d%s" n (String.make 97 'x')) in
  let table = table_of_values values in
  let intro = "설명\n\n" in
  check (list string) "the introduction, every row in order, then the next paragraph"
    [ "start: text 설명"; "stop s1 active: "
    ; "send blocks: " ^ table; "send blocks: \n\n다음 문단" ]
    (stream_calls_of_run ~now
       [ said 0 (intro ^ "| 코드 ")
       ; said 0 (String.sub table (String.length "| 코드 ") (String.length table - String.length "| 코드 "))
       ; said 0 "\n\n다음 문단 "
       ; reply_details (intro ^ table ^ "\n\n다음 문단")
       ; run_finished ])

let test_table_pages_never_stream_as_markdown () =
  let check_pages rows first_page_rows =
    let answer = table_of_values rows ^ "\n\n다음 문단" in
    check (list string) "no provisional table or paragraph to retract"
      [ "send blocks: " ^ table_of_values (List.take first_page_rows rows)
      ; "send blocks: " ^ table_of_values (List.drop first_page_rows rows)
      ; "send blocks: \n\n다음 문단" ]
      (stream_calls_of_run [said 0 (answer ^ " "); reply_details answer; run_finished])
  in
  check_pages (List.init 201 string_of_int) 200;
  check_pages (List.init 100 (fun _ -> String.make 100 '&')) 79

let test_an_answer_without_tools_is_one_stream () =
  check (list string) "the answer starts the stream and the run stops it"
    [ "start: text Hello."; "stop s1 active:  +1 blocks" ]
    (stream_calls_of_run [ said 0 "Hello."; reply_details "Hello."; run_finished ])

(* The live text and the settled answer keep the same mentions, so the answer
   goes on from what already streamed instead of replacing it. *)
let test_a_streamed_answer_mentions_only_mentionable_people () =
  check (list string) "U1 is mentioned, U2 shows as text, and nothing is sent twice"
    [ "start: text Hi <@U1> and"; "stop s1 active: text  &lt;@U2>. +1 blocks" ]
    (stream_calls_of_run ~mentionable:[ "U1" ]
       [ said 0 "Hi <@U1> and "; reply_details "Hi <@U1> and <@U2>."; run_finished ]);
  let observed = ref [] in
  check (list string) "subteam and mid-turn observed user mentions stay intact"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "stop s1 active: plan Completed | text Hi <@UREAD> and <!subteam^S01EXR354RF> not &lt;@U2> &lt;!here>. +1 blocks"
    ]
    (stream_calls_of_run ~mentionable:[ "U1" ]
       ~append:(fun ~ts:_ -> observed := [ "UREAD" ]; Ok ())
       ~extra_mentionable:(fun () -> !observed)
       [ tool_started 0 "Read"
       ; tool_result 0 "Read"
       ; reply_details "Hi <@UREAD> and <!subteam^S01EXR354RF> not <@U2> <!here>."
       ; run_finished
       ])

(* Slack takes 12,000 markdown characters in one stream; masc counts them
   in codepoints. *)
let test_an_answer_past_the_markdown_limit_goes_on_in_the_thread () =
  let head = String.make 12_000 'a' in
  check (list string) "the first 12,000 characters stream, the rest follows"
    [ "start: text " ^ head; "stop s1 active: "; "send blocks: tail" ]
    (stream_calls_of_run [ reply_details (head ^ "tail"); run_finished ])

(* The answer is cut as if its mentions were escaped, which makes each three
   characters longer: 11,999 as written, 12,014 as counted. Live text that has
   passed the cut waits, or the stream would be deleted and sent again. *)
let test_live_text_past_the_first_piece_waits_for_the_answer () =
  let mentions = String.concat "" (List.init 5 (fun _ -> "<@U1>")) in
  let answer = mentions ^ String.make 11_974 'a' in
  check (list string) "one stream, and the rest in the thread"
    [ "start: text " ^ mentions ^ String.make 11_960 'a'
    ; "stop s1 active: "
    ; "send blocks: " ^ String.make 14 'a'
    ]
    (stream_calls_of_run ~mentionable:[ "U1" ]
       [ said 0 (answer ^ " "); reply_details answer; run_finished ])

let code_lines count = String.concat "" (List.init count (fun _ -> String.make 99 'x' ^ "\n"))

(* A code block longer than a piece is cut at a line end; the first piece
   closes the fence and the next opens it again with its info string. *)
let test_a_code_block_past_the_limit_is_closed_and_opened_again () =
  let answer = "Intro.\n\n```ocaml\n" ^ code_lines 150 ^ "```\n\nAfter." in
  check (list string) "each message holds whole fences"
    [ "start: text Intro.\n\n```ocaml\n" ^ code_lines 118 ^ String.make 99 'x' ^ "\n```"
    ; "stop s1 active: "
    ; "send blocks: ```ocaml\n" ^ code_lines 31 ^ "```\n\nAfter."
    ]
    (stream_calls_of_run [ reply_details answer; run_finished ])

(* A cut that would fall in a long code block's opening line moves the
   block to the next message instead of splitting its info string. *)
let test_a_cut_never_splits_a_fence_opening_line () =
  let before = String.make 11_990 'a' ^ "\n\n" in
  let answer = before ^ "```ocaml\n" ^ code_lines 150 ^ "```" in
  check (list string) "the opening line stays whole"
    [ "start: text " ^ before
    ; "stop s1 active: "
    ; "send blocks: ```ocaml\n" ^ code_lines 118 ^ String.make 99 'x' ^ "\n```"
    ; "send blocks: ```ocaml\n" ^ code_lines 31 ^ "```"
    ]
    (stream_calls_of_run [ reply_details answer; run_finished ])

(* A code block that would cross the cut but fits in one piece starts the
   next message whole. *)
let test_a_code_block_that_fits_a_piece_starts_the_next_message () =
  let before = String.make 11_990 'a' ^ "\n\n" in
  let code = "```sh\necho hi\n```" in
  check (list string) "the code block is not cut"
    [ "start: text " ^ before; "stop s1 active: "; "send blocks: " ^ code ]
    (stream_calls_of_run [ reply_details (before ^ code); run_finished ])

let test_a_settled_external_effect_deletes_the_stream () =
  check (list string) "the narration and card streams both go"
    [ "start: text I'll post it in the thread."
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 keeper_surface_post in_progress"
    ; "append s2: card tool-0-1 keeper_surface_post complete"
    ; "stop s2 active: "
    ; "delete: s2"
    ]
    (stream_calls_of_run
       ([ said 0 "I'll post it in the thread. " ]
        @ tool_call 0 "keeper_surface_post"
        @ [ reply_details
              ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled ""
          ; effect_completed
          ; Masc.Keeper_chat_events.Text_message_end
          ; run_finished
          ]))

(* The effect delivered the turn, so what the turn produced on the way stays
   out of this channel too; any live preview stream is deleted. *)
let test_a_settled_external_effect_keeps_its_blocks_out () =
  check (list string) "preview deleted and no link block goes out"
    [ "start: text Posting the link."; "stop s1 active: "; "delete: s1" ]
    (stream_calls_of_run
       [ said 0 "Posting the link. "
       ; link_block
       ; reply_details
           ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled ""
       ; effect_completed
       ; run_finished
       ])

let test_a_tool_only_turn_leaves_no_message () =
  check (list string) "the cards show while it works, then go"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "stop s1 active: "
    ; "delete: s1"
    ]
    (stream_calls_of_run
       (tool_call 0 "Read"
        @ [ reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
          ; run_finished
          ]))

let test_a_run_without_an_answer_deletes_its_stream () =
  check (list string) "a cancelled run leaves no message"
    [ "start: text Let me read."
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "stop s2 active: "
    ; "delete: s2"
    ]
    (stream_calls_of_run [ said 0 "Let me read. "; tool_started 0 "Read"; run_finished ]);
  check (list string) "live preview without Reply_details is deleted"
    [ "start: text half an answer"; "stop s1 active: "; "delete: s1" ]
    (stream_calls_of_run [ said 0 "half an answer "; run_finished ])

let test_blocks_of_a_turn_without_an_answer_still_go_out () =
  check (list string) "the link ends the stream"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "stop s1 active: plan Completed +1 blocks"
    ]
    (stream_calls_of_run
       (tool_call 0 "Read"
        @ [ link_block
          ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
          ; run_finished
          ]));
  check (list string) "without a stream the link is a message" [ "send blocks: " ]
    (stream_calls_of_run
       [ link_block
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; run_finished
       ])

(* RFC §3.5: the answer carries feedback buttons naming the Keeper and the
   turn Reply_details names. A notice carries none. *)
let test_the_answer_carries_feedback_buttons () =
  let stopped_blocks = ref [] in
  let capture ~ts:_ ~chunks:_ ~blocks =
    stopped_blocks := blocks;
    Ok ()
  in
  ignore
    (stream_calls_of_run ~stop:capture
       (tool_call 0 "Read" @ [ reply_details "Done."; run_finished ]));
  check (list string) "the buttons rate this Keeper's turn"
    (List.map Yojson.Safe.to_string
       (Option.to_list
          (Slack_feedback.buttons_block ~keeper_name:feedback_keeper ~turn:answer_turn)))
    (List.map Yojson.Safe.to_string !stopped_blocks);
  stopped_blocks := [];
  ignore
    (stream_calls_of_run ~stop:capture
       [ tool_started 0 "Read"
       ; Masc.Keeper_chat_events.event_error "provider down"
       ]);
  check int "a notice carries no buttons" 0 (List.length !stopped_blocks)

(* A checkpoint whose turn also posted elsewhere still leaves its status
   here: the post's receipt does not settle the turn. *)
let test_a_checkpoint_with_a_post_receipt_keeps_its_status () =
  let stopped_blocks = ref [] in
  check (list string) "the status ends the stream under the card"
    [ "start: plan Working on tools | card tool-0-1 keeper_surface_post in_progress"
    ; "append s1: card tool-0-1 keeper_surface_post complete"
    ; "stop s1 active: plan Completed +1 blocks"
    ]
    (stream_calls_of_run
       ~stop:(fun ~ts:_ ~chunks:_ ~blocks ->
         stopped_blocks := blocks;
         Ok ())
       (tool_call 0 "keeper_surface_post"
        @ [ reply_details
              ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint ""
          ; effect_completed
          ; Masc.Keeper_chat_events.Status_block
              { kind = Masc.Keeper_chat_blocks.Continuation_checkpoint }
          ; Masc.Keeper_chat_events.Text_message_end
          ; run_finished
          ]));
  check bool "the block is the checkpoint status" true
    (List.exists (fun block -> contains (json_string block) "체크포인트")
       !stopped_blocks)

(* Without text or media the server ends the turn with an error after
   Reply_details. *)
let test_an_error_fails_the_open_cards_and_ends_the_stream () =
  check (list string) "the notice ends the stream without narration"
    [ "start: text thinking out loud"
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "stop s2 active: card tool-0-1 Read error | text Keeper error: The Keeper turn failed."
    ]
    (stream_calls_of_run
       [ said 0 "thinking out loud "
       ; tool_started 0 "Read"
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; Masc.Keeper_chat_events.event_error "no visible reply"
       ]);
  check (list string) "pre-error streamed preview is deleted before sending notice"
    [ "start: text first step"
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "send: Keeper error: The Keeper turn failed."
    ]
    (stream_calls_of_run
       [ said 0 "first step "
       ; Masc.Keeper_chat_events.Text_message_end
       ; Masc.Keeper_chat_events.event_error "Prompt is too long"
       ])

let test_terminal_notice_delivery_evidence () =
  let module Stream = Slack_chat_stream in
  let module Rest = Slack_rest_client in
  let run ~opening ~closing ~settles ~visible ~fallback =
    let openings = ref 0 and receipts = ref [] in
    let calls =
      stream_calls_of_run
        ~start:(fun ~chunks:_ ->
          incr openings;
          if !openings = 1 then Ok () else opening)
        ~stop:(fun ~ts ~chunks:_ ~blocks:_ -> if String.equal ts "s1" then Ok () else closing)
        ~on_visible_reply:(fun ~answer result ->
          receipts := (answer, result) :: !receipts)
        ~settles
        (tool_call 0 "Read"
         @ [ said 1 "Preview "; Masc.Keeper_chat_events.event_error "private detail" ])
    in
    check int "the replacement carries the terminal notice" 2 !openings;
    check bool "one receipt, no answer reference" true (!receipts = [None, visible]);
    check int "only a known refusal permits a plain retry" fallback
      (List.length (List.filter (String.starts_with ~prefix:"send: ") calls));
    check bool "diagnostic stays private" false
      (List.exists (fun call -> contains call "private detail") calls)
  in
  let limited = Stream.Rate_limited { retry_after_sec = Some 1. } in
  let lost = Rest.Other "lost acknowledgement" in
  run ~opening:(Ok ()) ~closing:(Error limited)
    ~settles:(Error (Rest.refusal_of_code "ratelimited")) ~visible:(Ok ()) ~fallback:0;
  run ~opening:(Ok ()) ~closing:(Error (Stream.Transport lost))
    ~settles:(Error lost) ~visible:(Ok ()) ~fallback:0;
  run ~opening:(Error (Stream.Transport lost)) ~closing:(Ok ())
    ~settles:(Error lost) ~visible:(Error Connector_laws.Possibly_visible) ~fallback:0;
  run ~opening:(Error limited) ~closing:(Ok ())
    ~settles:(Ok ()) ~visible:(Ok ()) ~fallback:1

let test_discarded_draft_is_not_a_receipt () =
  let module Rest = Slack_rest_client in
  let withdrawn = Error Rest.Delivery_withdrawn in
  let run ?stop ?start events =
    let receipts = ref [] in
    ignore (stream_calls_of_run ?stop ?start ~plain_result:withdrawn
      ~blocks_result:withdrawn ~settles:withdrawn
      ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts) events);
    check bool "no answer, no surviving reply" true
      (!receipts = [None, Error Connector_laws.Nothing_visible])
  in
  let failed = Masc.Keeper_chat_events.event_error "private detail" in
  run [said 0 "The discarded draft"; failed];
  run ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ ->
      Error (Slack_chat_stream.Transport Rest.Delivery_withdrawn))
    (tool_call 0 "Read" @ [failed]);
  let n = ref 0 in
  run ~start:(fun ~chunks:_ ->
      incr n;
      if !n = 1 then Ok () else Error (Slack_chat_stream.Transport Rest.Delivery_withdrawn))
    (tool_call 0 "Read" @ [said 1 "A preview "; failed])

(* The reader loses access while the answer is being written. The rest may
   not go out. A half answer is taken back, and one already whole only ends. *)
let test_a_withdrawn_answer_is_not_left_half_written () =
  let module Rest = Slack_rest_client in
  let withdrawn = Error Rest.Delivery_withdrawn in
  let run ?delete ?(withdraw_on_empty = false) ~settles ~receipt events =
    let receipts = ref [] and first_stop = ref true in
    let calls =
      stream_calls_of_run ?delete ~settles ~now:(fun () -> 0.) events
        ~stop:(fun ~ts:_ ~chunks ~blocks ->
          let denied = !first_stop && (withdraw_on_empty || chunks <> [] || blocks <> []) in
          first_stop := false;
          if denied then Error (Slack_chat_stream.Transport Rest.Delivery_withdrawn)
          else Ok ())
        ~on_visible_reply:(fun ~answer:_ result -> receipts := result :: !receipts)
    in
    check bool "what the channel may still show" true (!receipts = [receipt]);
    calls
  in
  let half = [said 0 "Hello "; reply_details "Hello world."; run_finished] in
  let taken_back =
    [ "start: text Hello"; "stop s1 active: text  world. +1 blocks"; "stop s1 active: "; "delete: s1" ]
  in
  check (list string) "the half goes, and nothing is posted in its place" taken_back
    (run ~settles:withdrawn ~receipt:(Error Connector_laws.Nothing_visible) half);
  check (list string) "a half that stays is not called unsent" taken_back
    (run ~settles:withdrawn ~receipt:(Error Connector_laws.Possibly_visible) half
       ~delete:(fun ~ts:_ -> Error (Rest.refusal_of_code "cant_delete_message")));
  let head = String.make Slack_limits.markdown_text_chars 'a' in
  let split = [reply_details (head ^ " and more."); run_finished] in
  let removed = [ "start: text " ^ head; "stop s1 active: "; "stop s1 active: "; "delete: s1" ] in
  List.iter (fun events ->
      check (list string) "one page is not the whole answer, and no tail follows cleanup" removed
        (run ~withdraw_on_empty:true ~settles:withdrawn
           ~receipt:(Error Connector_laws.Nothing_visible) events);
      check (list string) "a lost installation cannot confirm deletion of the first page" removed
        (run ~withdraw_on_empty:true ~settles:withdrawn
           ~delete:(fun ~ts:_ -> withdrawn)
           ~receipt:(Error Connector_laws.Possibly_visible) events))
    [split; said 0 (head ^ " ") :: split];
  check (list string) "a whole answer stays, and its stream ends"
    [ "start: text Done."; "stop s1 active:  +1 blocks"; "stop s1 active (no wait): " ]
    (run ~settles:(Ok ()) ~receipt:(Ok ())
       [said 0 "Done. "; reply_details "Done."; run_finished])

let test_unclosed_stream_keeps_the_visible_receipt () =
  let module Stream = Slack_chat_stream in
  let rejected = Stream.Rejected { error = "invalid_blocks"; messages = [] } in
  let run ~stop events =
    let delivered = ref [] in
    let calls = stream_calls_of_run ~stop ~now:(fun () -> 0.) events
      ~on_visible_reply:(fun ~answer result ->
        delivered := (Option.is_some answer, Result.is_ok result) :: !delivered)
    in
    check (list (pair bool bool)) "answer remains delivered" [true,true] !delivered;
    calls
  in
  let fallback = run ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ -> Error rejected)
      (tool_call 0 "Read" @ [reply_details "Ready"; run_finished]) in
  check bool "definite refusal still sends the answer" true
    (List.mem "send blocks: Ready" fallback);
  let lost = Slack_rest_client.Other "stop acknowledgement lost" in
  let already_sent = run
      ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ -> Error (Stream.Transport lost))
      [reply_details "Ready"; run_finished] in
  check bool "no second copy of the acknowledged text" false
    (List.mem "send blocks: Ready" already_sent);
  let removed = run
      ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ -> Error (Stream.Rate_limited {retry_after_sec=None}))
      [said 0 "Hello "; reply_details "Hello world."; run_finished] in
  check bool "deletion resolves the close" true (List.mem "delete: s1" removed)

let test_interrupted_stream_receipt () =
  Eio_main.run @@ fun _env ->
  let module E = Masc.Keeper_chat_events in
  let run ?answer ?(replacement = false) ?(start = Ok "answer") stage body expected =
    interrupt_reply ?answer (fun ~notify ~on_visible_reply ->
      let events = E.create () in
      List.iter (E.publish events)
        (E.Run_started { run_id = "run-answer"; thread_id = "thread" } :: body);
      E.close events;
      (* Interrupt the post after this start. Let the protected close finish. *)
      let ready = ref (not replacement) and interrupt_next = ref false in
      let stream_transport =
        { Masc.Keeper_chat_slack_stream.start_stream = (fun ~chunks:_ ->
            if !ready then (interrupt_next := true; start) else Ok "draft")
        ; append_stream = (fun ~ts:_ ~chunks:_ -> Ok ())
        ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ -> Ok ())
        ; delete_stream = (fun ~ts:_ -> ready := true; Ok ())
        }
      in
      let begin_post on_post =
        if !interrupt_next then (
          interrupt_next := false;
          interrupt_post stage ~notify on_post)
        else on_post Slack_rest_client.In_flight
      in
      run_turn ~keeper_name:feedback_keeper ~events ~stream_transport ~begin_post
        ~send_plain:(fun ~content:_ -> fail "unexpected plain post")
        ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected completed post")
        ~on_visible_reply ()) expected
  in
  let done_text = said 0 "Done. " in
  let draft = tool_call 0 "Read" @ [said 1 "Preview "] in
  List.iter (fun stage ->
    run ~answer:answer_turn stage [reply_details "Done."; run_finished] (Ok ());
    run ~answer:answer_turn stage
      [done_text; reply_details ~terminal_stream_scope:0 "Done."; run_finished] (Ok ());
    run ~answer:answer_turn stage [done_text; link_block; reply_details "Done."; run_finished] (Ok ());
    run stage [reply_details ("Done.\n\n" ^ sales_chart_fence); run_finished]
      (Error Connector_laws.Possibly_visible);
    run stage [done_text; reply_details ("Done.\n\n" ^ table_of_values ["7"]); run_finished]
      (Error Connector_laws.Possibly_visible);
    run ~replacement:true stage (draft @ [E.event_error "private detail"]) (Ok ());
    run stage [done_text; reply_details "Done. More follows."; run_finished]
      (Error Connector_laws.Possibly_visible))
    [`Authorize; `Wait; `Reauthorize; `Retry];
  run `Authorize [reply_details (String.make (Slack_limits.markdown_text_chars + 1) 'a'); run_finished]
    (Error Connector_laws.Possibly_visible);
  run `Wait [done_text; reply_details ~terminal_stream_scope:1 "Done."; run_finished]
    (Error Connector_laws.Possibly_visible);
  run `Authorize
    [E.Text_delta { text = "Done. "; response = Server_text }
    ; reply_details "Done. More follows."; run_finished]
    (Error Connector_laws.Nothing_visible);
  run ~replacement:true `Wait (draft @ [reply_details sales_chart_fence; run_finished])
    (Error Connector_laws.Nothing_visible);
  run ~start:(Error (Slack_chat_stream.Transport (Slack_rest_client.Other "lost preview")))
    `Wait [done_text; link_block; reply_details "Done."; run_finished]
    (Error Connector_laws.Possibly_visible)

let test_partial_reply_never_looks_unsent () =
  let run ~reply ~first ~receipt =
    let attempts = ref 0 and receipts = ref [] in
    let outcomes =
      run_adapter
        ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
        [reply_details reply; run_finished]
        ~send_plain:(fun ~content:_ -> fail "unexpected plain send")
        ~send_blocks:(fun ~content:_ ~blocks:_ ->
          incr attempts;
          if !attempts = 1 then first else Error Slack_rest_client.Delivery_withdrawn)
    in
    check bool "delivery failed" true (match outcomes with [Error _] -> true | _ -> false);
    check bool "no answer reference, preserve evidence" true (!receipts = [None, Error receipt]);
    !attempts
  in
  check int "withdrawn before sending" 1
    (run ~reply:"hello" ~first:(Error Slack_rest_client.Delivery_withdrawn)
       ~receipt:Connector_laws.Nothing_visible);
  check int "unknown first result" 1
    (run ~reply:"hello" ~first:(Error (Slack_rest_client.Other "connection ended"))
       ~receipt:Connector_laws.Possibly_visible);
  check int "first part visible before withdrawal" 2
    (run ~reply:(String.make (Slack_limits.markdown_text_chars + 1) 'a')
       ~first:(Ok ()) ~receipt:Connector_laws.Possibly_visible)

(* The attempt that opened a card is gone, so the card ends as an error. The
   next attempt's answer still ends the stream. *)
let test_a_restarted_attempt_fails_its_open_cards () =
  check (list string) "the card fails, the answer follows"
    [ "start: text Let me read."
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s2: card tool-0-1 Read error"
    ; "append s2: plan Completed | text Done."
    ; "stop s2 active:  +1 blocks"
    ]
    (stream_calls_of_run
       [ said 0 "Let me read. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; Masc.Keeper_chat_events.Agent_core_runtime_attempt_started
           { runtime_id = Some "next-runtime"; attempt_index = Some 1 }
       ; Masc.Keeper_chat_events.Text_delta
           { text = "Done. "
           ; response =
               Masc.Keeper_chat_events.Observed_response
                 { response_generation = 2; response_scope = 0 }
           }
       ; reply_details "Done."
       ; run_finished
       ])

let test_a_new_run_deletes_the_stale_stream_and_drops_failed_attempt_blocks () =
  check (list string) "the prior run's stream goes; the answer streams live then appends suffix"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "stop s1 active: "
    ; "delete: s1"
    ; "start: text clean"
    ; "stop s2 active: text  failover"
    ]
    (stream_calls_of_run
       [ tool_started 0 "Read"
       ; Masc.Keeper_chat_events.Run_started
           { run_id = "run-current"; thread_id = "thread-current" }
       ; Masc.Keeper_chat_events.Link_block
           { url = "https://stale.example.com"
           ; title = "stale-link"
           ; description = None
           ; image = None
           }
       ; Masc.Keeper_chat_events.Agent_core_runtime_attempt_started
           { runtime_id = Some "failover-runtime"; attempt_index = Some 1 }
       ; Masc.Keeper_chat_events.Text_delta
           { text = "clean failover"; response = Server_text }
       ; Masc.Keeper_chat_events.Run_finished { run_id = "run-current" }
       ])

(* A turn that closes its bus before a terminal event has no reply, so its
   stream does not stay in the channel. *)
let test_a_closed_bus_deletes_the_stream () =
  check (list string) "the stream goes when the bus closes"
    [ "start: text Half an answer"
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "stop s2 active: "
    ; "delete: s2"
    ]
    (stream_calls_of_run
       ~settles:
         (Error
            (Masc.Keeper_chat_slack_post.Other
               "Keeper turn closed its event bus without a terminal event"))
       [ said 0 "Half an answer "; tool_started 0 "Read" ])

let test_an_ended_stream_carries_its_cards_on () =
  check (list string) "a new message takes the open and the just-closed cards"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-1-1 Grep in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "start: plan Working on tools | card tool-1-1 Grep in_progress | card tool-0-1 Read complete"
    ; "append s2: card tool-1-1 Grep complete"
    ; "stop s2 active: plan Completed | text Done. +1 blocks"
    ]
    (stream_calls_of_run ~append:(ended_after_one_append ())
       [ tool_started 0 "Read"
       ; tool_started 1 "Grep"
       ; tool_result 0 "Read"
       ; tool_result 1 "Grep"
       ; reply_details "Done."
       ; run_finished
       ])

let test_a_run_without_an_answer_deletes_every_stream_it_made () =
  check (list string) "the ended message goes too"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-1-1 Grep in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "start: plan Working on tools | card tool-1-1 Grep in_progress | card tool-0-1 Read complete"
    ; "stop s2 active: "
    ; "delete: s1"
    ; "delete: s2"
    ]
    (stream_calls_of_run ~append:(ended_after_one_append ())
       [ tool_started 0 "Read"
       ; tool_started 1 "Grep"
       ; tool_result 0 "Read"
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; run_finished
       ])

(* An append that failed is carried again by the message's last call. *)
let test_a_card_slack_did_not_take_goes_with_the_answer () =
  check (list string) "the final stop carries the card"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "stop s1 active: card tool-0-1 Read complete | plan Completed | text Done. +1 blocks"
    ]
    (stream_calls_of_run
       ~append:(fun ~ts:_ ->
         Error (Slack_chat_stream.Server_error { error = "internal_error" }))
       (tool_call 0 "Read" @ [ reply_details "Done."; run_finished ]))

(* The stream bridge quarantined the call's row, so no result follows. *)
let test_a_quarantined_call_ends_its_card_as_error () =
  let quarantined : Masc.Keeper_chat_events.stream_protocol_error =
    { kind = Masc.Keeper_chat_events.Sse_error
    ; quarantined_occurrence = Some (tool_occurrence 0)
    ; index = None
    ; tool_call_id = None
    ; event_type = None
    ; reason = None
    ; raw_bytes = None
    }
  in
  check (list string) "the card fails without posting interim protocol diagnostics"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read error"
    ; "stop s1 active: plan Completed | text Done. +1 blocks"
    ]
    (stream_calls_of_run
       [ tool_started 0 "Read"
       ; Masc.Keeper_chat_events.Agent_core_stream_protocol_error quarantined
       ; reply_details "Done."
       ; run_finished
       ]);
  let timeout_diag : Masc.Keeper_chat_events.stream_protocol_error =
    { kind = Masc.Keeper_chat_events.Sse_timeout
    ; quarantined_occurrence = None
    ; index = None
    ; tool_call_id = None
    ; event_type = None
    ; reason = Some "The live stream timed out waiting for the next event."
    ; raw_bytes = None
    }
  in
  let incomplete_diag index : Masc.Keeper_chat_events.stream_protocol_error =
    { kind = Masc.Keeper_chat_events.Sse_stream_incomplete
    ; quarantined_occurrence =
        Some { stream_scope = 0; provider_message_id = None; block_index = index }
    ; index = Some index
    ; tool_call_id = Some (Printf.sprintf "tc-%d" index)
    ; event_type = None
    ; reason = Some "The live stream ended before the response completed."
    ; raw_bytes = None
    }
  in
  check (list string) "retried timeout and parallel incomplete quarantines stay out of Slack"
    [ "start: text Retried"
    ; "stop s1 active: text  ok. +1 blocks"
    ]
    (stream_calls_of_run
       [ Masc.Keeper_chat_events.Agent_core_stream_protocol_error timeout_diag
       ; Masc.Keeper_chat_events.Agent_core_stream_protocol_error (incomplete_diag 2)
       ; Masc.Keeper_chat_events.Agent_core_stream_protocol_error (incomplete_diag 4)
       ; Masc.Keeper_chat_events.Agent_core_stream_protocol_error (incomplete_diag 6)
       ; said 0 "Retried ok."
       ; reply_details "Retried ok."
       ; run_finished
       ])

(* Slack keeps 50 cards on a message and drops the rest. *)
let test_past_fifty_cards_a_new_message_takes_the_open_card () =
  let tool scope =
    let name = Printf.sprintf "t%d" scope in
    [ tool_started scope name; tool_result scope name ]
  in
  let calls =
    stream_calls_of_run
      (List.concat_map tool (List.init 51 Fun.id)
       @ [ reply_details "Done."; run_finished ])
  in
  check (list string) "the 51st card opens a second message"
    [ "start: plan Working on tools | card tool-0-1 t0 in_progress"
    ; "stop s1 processing: "
    ; "start: plan Working on tools | card tool-50-1 t50 in_progress"
    ; "stop s2 active: plan Completed | text Done. +1 blocks"
    ]
    (List.filter
       (fun call ->
         String.starts_with ~prefix:"start" call
         || String.starts_with ~prefix:"stop" call)
       calls)

(* Slack refused and applied nothing, so the answer still goes out. A stop
   with only the cards ends the stream, which would show streaming until
   Slack ends it. *)
let refuse_what_is_not_cards ~ts:_ ~chunks ~blocks =
  let carries_text =
    List.exists
      (function
        | Slack_chat_stream.Markdown_text _ -> true
        | Slack_chat_stream.Task_update _ | Slack_chat_stream.Plan_update _ -> false)
      chunks
  in
  match carries_text, blocks with
  | false, [] -> Ok ()
  | true, _ | false, _ :: _ ->
    Error (Slack_chat_stream.Rejected { error = "invalid_blocks"; messages = [] })

let test_a_refused_stream_sends_the_answer_as_a_message () =
  let samples = Masc_test_deps.first_text_previews Gate_connector_announce.slack in
  check (list string) "a refused stop"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "stop s1 active: plan Completed | text Done. +1 blocks"
    ; "stop s1 active (no wait): "
    ; "send blocks: Done."
    ]
    (stream_calls_of_run ~stop:refuse_what_is_not_cards
       (tool_call 0 "Read" @ [ reply_details "Done."; run_finished ]));
  check (list string) "a refused stop of a streamed answer keeps its blocks"
    [ "start: text Hi."; "stop s1 active:  +2 blocks"; "stop s1 active (no wait): "
    ; "send blocks: " ]
    (stream_calls_of_run ~stop:refuse_what_is_not_cards
       [ link_block; reply_details "Hi."; run_finished ]);
  let refuse ~chunks:_ = Error (Slack_chat_stream.Rejected { error = "not_allowed"; messages = [] }) in
  check (list string) "a refused start of the answer"
    [ "start: text Hi."; "send blocks: Hi." ]
    (stream_calls_of_run ~start:refuse [ reply_details "Hi."; run_finished ]);
  check (list string) "a refused start of a matching preview"
    [ "start: text Hi."; "send blocks: Hi." ]
    (stream_calls_of_run ~start:refuse [ said 0 "Hi. "; reply_details "Hi."; run_finished ]);
  check (list string) "a refused start of the cards"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"; "send blocks: Done." ]
    (stream_calls_of_run ~start:refuse
       (tool_call 0 "Read" @ [ reply_details "Done."; run_finished ]));
  check int "cards, refused previews and final answers are not text previews" 0 (samples ())

let test_a_refused_table_keeps_its_accessible_text () =
  let table = table_of_values (List.init 60 (fun _ -> String.make 100 'x')) in
  let answer = "결과\n\n" ^ table in
  List.iter (fun live ->
    check (list string) "only the refused table goes in the new notification"
      [ "start: text 결과"; "stop s1 active:  +2 blocks"; "stop s1 active (no wait): "
      ; "send blocks: " ^ table ]
      (stream_calls_of_run ~stop:refuse_what_is_not_cards
         (live @ [reply_details answer; run_finished])))
    [ []; [said 0 (answer ^ " ")] ]

(* The visual carries part of the answer. Only a confirmed post of the
   data, together with the prose, supplies the identity used for feedback. *)
let test_a_visual_is_part_of_the_answer () =
  let module R = Slack_rest_client in
  let module C = Connector_laws in
  let one visual live =
    let answer = "Intro\n\n" ^ visual in
    let events = live @ [reply_details answer; run_finished] in
    let run ?delete ?blocks_result ~stop ~settles ~receipt ~posts ~deletes () =
      let receipts = ref [] and posted = ref [] in
      let calls = stream_calls_of_run ?delete ?blocks_result ~stop ~settles
        ~on_blocks:(fun blocks -> posted := blocks :: !posted)
        ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
        events in
      check bool "only a complete reply identifies the turn" true (!receipts = [receipt]);
      check int "one fallback only after a refusal" posts (List.length !posted);
      check int "only an unauthorized draft is withdrawn" deletes
        (List.length (List.filter (String.starts_with ~prefix:"delete: ") calls))
    in
    let refused = Error (R.refusal_of_code "invalid_blocks") in
    let partial = None, Error C.Possibly_visible in
    run ~stop:refuse_what_is_not_cards ~blocks_result:refused ~settles:refused
      ~receipt:partial ~posts:1 ~deletes:0 ();
    run ~stop:refuse_what_is_not_cards ~settles:(Ok ())
      ~receipt:(Some answer_turn, Ok ()) ~posts:1 ~deletes:0 ();
    let lost = R.Other "lost stop acknowledgement" in
    let lost_stop ~ts:_ ~chunks:_ ~blocks:_ = Error (Slack_chat_stream.Transport lost) in
    run ~stop:lost_stop ~settles:(Error lost) ~receipt:partial ~posts:0 ~deletes:0 ();
    let stop ~ts:_ ~chunks:_ ~blocks =
      if blocks = [] then Ok () else Error (Slack_chat_stream.Transport R.Delivery_withdrawn) in
    let withdrawn = Error R.Delivery_withdrawn in
    run ~stop ~settles:withdrawn ~receipt:(None, Error C.Nothing_visible)
      ~posts:0 ~deletes:1 ();
    run ~stop ~settles:withdrawn ~delete:(fun ~ts:_ -> withdrawn)
      ~receipt:partial ~posts:0 ~deletes:1 ()
  in
  List.iter (fun visual -> one visual []; one visual [said 0 "Intro "])
    [table_of_values ["42"]; sales_chart_fence]

let test_live_text_delta_streaming_coalesces_and_appends_suffix () =
  let times = ref [ 0.0; 0.2; 1.1; 1.2 ] in
  let now () =
    match !times with
    | t :: rest ->
      times := rest;
      t
    | [] -> 2.0
  in
  check (list string) "first word starts stream, burst coalesces, cadence flushes, stop appends suffix"
    [ "start: text Hello"
    ; "append s1: text  brave new"
    ; "stop s1 active: text  world. +1 blocks"
    ]
    (stream_calls_of_run ~now
       [ said 0 "Hello "
       ; said 0 "brave "
       ; said 0 "new "
       ; said 0 "world."
       ; reply_details "Hello brave new world."
       ; run_finished
       ])

(* Layer 5: if Reply_details.reply diverges from live streamed prefix, the
   diverged stream is stopped and deleted and replaced cleanly. *)
let test_live_text_divergence_replaces_stream_cleanly () =
  check (list string) "diverged prefix is deleted and replaced with canonical final"
    [ "start: text Draft prefix"
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: text Canonical final answer."
    ; "stop s2 active:  +1 blocks"
    ]
    (stream_calls_of_run
       [ said 0 "Draft prefix "
       ; reply_details "Canonical final answer."
       ; run_finished
       ])

(* Layer 5: Native_tool_start after streamed pre-tool narration also discards
   the narration stream so zero pre-tool text survives. *)
let test_native_tool_start_discards_streamed_narration () =
  let occ = tool_occurrence 0 in
  check (list string) "narration deleted before native tool card opens"
    [ "start: text Let me search"
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 WebSearch in_progress"
    ; "append s2: card tool-0-1 WebSearch complete"
    ; "stop s2 active: plan Completed | text Found it. +1 blocks"
    ]
    (stream_calls_of_run
       [ said 0 "Let me search "
       ; Masc.Keeper_chat_events.Native_tool_start
           { occurrence = occ; tool_call_id = Some "nt-1"; tool_call_name = Some "WebSearch" }
       ; Masc.Keeper_chat_events.Native_tool_end
           ( { occurrence = occ; tool_call_id = Some "nt-1"; tool_call_name = Some "WebSearch" }
           , { Runtime_native_tools.outcome = Runtime_native_tools.Completion_reported
             ; exit_code = Some 0
             } )
       ; reply_details "Found it."
       ; run_finished
       ])

(* Layer 5: once start_stream fails after narration replacement (stream becomes
   Unavailable), a subsequent Event_error delivers via send_plain directly
   without retrying start_stream. *)
let test_unavailable_stream_error_notice_goes_plain_without_restarting () =
  let samples = Masc_test_deps.first_text_previews Gate_connector_announce.slack in
  let starts = ref 0 in
  let start ~chunks:_ =
    incr starts;
    if !starts = 1 then Ok ()
    else Error (Slack_chat_stream.Rejected { error = "not_allowed"; messages = [] })
  in
  check (list string) "Unavailable stream sends plain notice without retrying start_stream"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "append s1: plan Completed | text Narration"
    ; "stop s1 processing: "
    ; "delete: s1"
    ; "start: plan Working on tools | card tool-0-1 Read complete | card tool-1-1 Grep in_progress"
    ; "send: Keeper error: The Keeper turn failed."
    ]
    (stream_calls_of_run ~start ~append:(fun ~ts:_ ->
       check int "no text has been acknowledged yet" 0 (samples ());
       Ok ())
       (tool_call 0 "Read"
        @ [ said 1 "Narration "
          ; tool_started 1 "Grep"
          ; Masc.Keeper_chat_events.event_error "boom"
          ]));
  check int "start_stream not retried after becoming Unavailable" 2 !starts;
  check int "the text appended after a card was acknowledged" 1 (samples ())

let suites =
  [ ( "stream"
    , [ test_case "three tool calls end as three cards above the answer" `Quick
            test_three_tool_calls_end_as_three_cards_above_the_answer
      ; test_case "an answer without tools is one stream" `Quick
            test_an_answer_without_tools_is_one_stream
      ; test_case "a chart streams as a chart at the end" `Quick
            test_a_chart_streams_as_a_chart_at_the_end
      ; test_case "an answer that is only a chart is posted once" `Quick
            test_an_answer_that_is_only_a_chart_is_posted_once
      ; test_case "a chart note never displaces an answer" `Quick
            test_chart_note_never_displaces_an_answer
      ; test_case "escaped fallback text reaches all pages" `Quick
            test_post_escapes_do_not_displace_an_answer
      ; test_case "generated point labels leave room for the answer" `Quick
            test_generated_point_labels_do_not_displace_an_answer
      ; test_case "long tables reach the post body with all rows" `Quick
            test_long_tables_reach_the_post_body_intact
      ; test_case "a table streams in its place" `Quick test_a_table_streams_in_its_place
      ; test_case "a long table precedes the paragraph after it" `Quick
            test_a_long_table_precedes_the_paragraph_after_it
      ; test_case "a paginated table never streams as Markdown" `Quick
            test_table_pages_never_stream_as_markdown
      ; test_case "a refused table keeps its accessible fallback" `Quick
            test_a_refused_table_keeps_its_accessible_text
      ; test_case "visual data is part of the reply receipt" `Quick
            test_a_visual_is_part_of_the_answer
      ; test_case "a streamed answer mentions only mentionable people" `Quick
            test_a_streamed_answer_mentions_only_mentionable_people
      ; test_case "live text past the first piece waits" `Quick
            test_live_text_past_the_first_piece_waits_for_the_answer
      ; test_case "an answer past the markdown limit goes on in the thread" `Quick
            test_an_answer_past_the_markdown_limit_goes_on_in_the_thread
      ; test_case "a code block past the limit is closed and opened again" `Quick
            test_a_code_block_past_the_limit_is_closed_and_opened_again
      ; test_case "a code block that fits a piece starts the next message" `Quick
            test_a_code_block_that_fits_a_piece_starts_the_next_message
      ; test_case "a cut never splits a fence opening line" `Quick
            test_a_cut_never_splits_a_fence_opening_line
      ; test_case "a settled external effect deletes the stream" `Quick
            test_a_settled_external_effect_deletes_the_stream
      ; test_case "a settled external effect keeps its blocks out" `Quick
            test_a_settled_external_effect_keeps_its_blocks_out
      ; test_case "a tool-only turn leaves no message" `Quick
            test_a_tool_only_turn_leaves_no_message
      ; test_case "a run without an answer deletes its stream" `Quick
            test_a_run_without_an_answer_deletes_its_stream
      ; test_case "blocks of a turn without an answer still go out" `Quick
            test_blocks_of_a_turn_without_an_answer_still_go_out
      ; test_case "a checkpoint with a post receipt keeps its status" `Quick
            test_a_checkpoint_with_a_post_receipt_keeps_its_status
      ; test_case "an error fails the open cards and ends the stream" `Quick
            test_an_error_fails_the_open_cards_and_ends_the_stream
      ; test_case "recarried error notices are posted once" `Quick
            test_terminal_notice_delivery_evidence
      ; test_case "discarded drafts do not confirm terminal content" `Quick
            test_discarded_draft_is_not_a_receipt
      ; test_case "an unresolved close does not retract accepted content" `Quick
            test_unclosed_stream_keeps_the_visible_receipt
      ; test_case "a withdrawn answer is not left half written" `Quick
            test_a_withdrawn_answer_is_not_left_half_written
      ; test_case "an interrupted stop preserves only acknowledged answer text or notice" `Quick
            test_interrupted_stream_receipt
      ; test_case "a receipt distinguishes withdrawal from partial delivery" `Quick
            test_partial_reply_never_looks_unsent
      ; test_case "a restarted attempt fails its open cards" `Quick
            test_a_restarted_attempt_fails_its_open_cards
      ; test_case "a new run deletes the stale stream" `Quick
            test_a_new_run_deletes_the_stale_stream_and_drops_failed_attempt_blocks
      ; test_case "a closed bus deletes the stream" `Quick
            test_a_closed_bus_deletes_the_stream
      ; test_case "the answer carries feedback buttons" `Quick
            test_the_answer_carries_feedback_buttons
      ; test_case "an ended stream carries its cards on" `Quick
            test_an_ended_stream_carries_its_cards_on
      ; test_case "a run without an answer deletes every stream it made" `Quick
            test_a_run_without_an_answer_deletes_every_stream_it_made
      ; test_case "a card Slack did not take goes with the answer" `Quick
            test_a_card_slack_did_not_take_goes_with_the_answer
      ; test_case "a quarantined call ends its card as error" `Quick
            test_a_quarantined_call_ends_its_card_as_error
      ; test_case "past fifty cards a new message takes the open card" `Quick
            test_past_fifty_cards_a_new_message_takes_the_open_card
      ; test_case "a refused stream sends the answer as a message" `Quick
            test_a_refused_stream_sends_the_answer_as_a_message
      ; test_case "live Text_delta streaming coalesces and appends suffix" `Quick
            test_live_text_delta_streaming_coalesces_and_appends_suffix
      ; test_case "diverged final reply replaces live stream cleanly" `Quick
            test_live_text_divergence_replaces_stream_cleanly
      ; test_case "Native_tool_start discards streamed narration" `Quick
            test_native_tool_start_discards_streamed_narration
      ; test_case "Unavailable stream delivers error notice plainly without restarting" `Quick
            test_unavailable_stream_error_notice_goes_plain_without_restarting
      ] )
  ]
