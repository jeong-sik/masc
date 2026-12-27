open Alcotest
open Test_keeper_chat_slack_fixture

let test_unconfirmed_preview_is_not_reposted () =
  let lost = Slack_rest_client.Other "unusable stream timestamp" in
  let start ~chunks =
    if List.exists (function
      | Slack_chat_stream.Markdown_text _ -> true
      | Task_update _ | Plan_update _ -> false) chunks
    then Error (Slack_chat_stream.Transport lost)
    else Ok ()
  in
  let run ?append ?on_blocks ?(blocks_result = Error Slack_rest_client.Delivery_withdrawn) events =
    let receipts = ref [] in
    let calls = stream_calls_of_run ~start ?append ~settles:(Error lost)
        ?on_blocks ~blocks_result
        ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
        events in
    check bool "the text may be visible but cannot be rated" true
      (!receipts = [None, Error Connector_laws.Possibly_visible]);
    calls
  in
  check (list string) "no plain copy of the live answer"
    [ "start: text Done." ]
    (run [ said 0 "Done. "; reply_details "Done."; run_finished ]);
  check (list string) "the explicit terminal scope selected the preview"
    [ "start: text Done." ]
    (run [ said 0 "Done. "; reply_details ~terminal_stream_scope:0 "Done."; run_finished ]);
  check (list string) "an identical later delta cannot repeat the possibly visible text"
    [ "start: text Done." ]
    (run [ said 0 "Done. "; said 1 "Done. "; reply_details "Done."; run_finished ]);
  check (list string) "a different terminal scope needs no delta for duplicate prevention"
    [ "start: text Done." ]
    (run [ said 0 "Done. "; reply_details ~terminal_stream_scope:1 "Done."; run_finished ]);
  check (list string) "an independent run may give the same answer"
    [ "start: text Done."; "start: text Done." ]
    (run [ said 0 "Done. "
         ; Masc.Keeper_chat_events.Run_started { run_id = "run-next"; thread_id = "thread-next" }
         ; said 0 "Done. "
         ; reply_details ~terminal_stream_scope:0 "Done."
         ; Masc.Keeper_chat_events.Run_finished { run_id = "run-next" } ]);
  let posted = ref [] in
  check (list string) "only missing blocks go out when the final keeps trailing whitespace"
    [ "start: text Done."; "send blocks: " ]
    (run ~on_blocks:(fun blocks -> posted := blocks :: !posted) ~blocks_result:(Ok ())
       [ said 0 "Done. "; link_block; reply_details ~terminal_stream_scope:1 "Done. \n"; run_finished ]);
  check bool "the link is sent without a copy of the answer or rating buttons" true
    (!posted = [[Masc.Keeper_chat_slack_blocks.link_block_json ~url:"https://example.com" ~title:"example" ~description:None]]);
  check (list string) "no plain copy after the card stream expired"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "append s1: plan Completed | text Done."
    ; "start: text Done."
    ]
    (run ~append:(ended_after_one_append ())
       (tool_call 0 "Read" @ [ said 1 "Done. "; reply_details "Done."; run_finished ]))

let expired_preview ~scope ~reply =
  [ said 0 "First "; said 0 "part "; reply_details ~terminal_stream_scope:scope reply; run_finished ]

let expired_text_calls ~scope ~reply ~deleted ~settles ~receipt =
  let receipts = ref [] and opened = ref false in
  let start ~chunks:_ =
    if !opened then Error (Slack_chat_stream.Transport Slack_rest_client.Delivery_withdrawn)
    else (opened := true; Ok ())
  in
  let refused = Error Slack_rest_client.Delivery_withdrawn in
  let calls = stream_calls_of_run ~now:(preview_clock ()) ~start
      ~append:(fun ~ts:_ -> Error Slack_chat_stream.Not_in_streaming_state)
      ~delete:(fun ~ts:_ -> deleted) ~plain_result:refused ~blocks_result:refused ~settles
      ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
      (expired_preview ~scope ~reply) in
  check bool "only the acknowledged prefix can affect the receipt" true
    (!receipts = [None, Error receipt]);
  calls

let test_expired_text_receipt () =
  let run deleted receipt =
    expired_text_calls ~scope:0 ~reply:"First final." ~deleted ~receipt
      ~settles:(Error Slack_rest_client.Delivery_withdrawn)
  in
  check (list string) "a failed delete retains the prefix, not the refused delta"
    [ "start: text First"; "append s1: text  part"; "delete: s1"; "send blocks: First final." ]
    (run (Error (Slack_rest_client.Other "unknown deletion")) Connector_laws.Possibly_visible);
  check (list string) "a confirmed delete permits a fresh stream"
    [ "start: text First"; "append s1: text  part"; "delete: s1"; "start: text First final." ]
    (run (Ok ()) Connector_laws.Nothing_visible)

let test_expired_text_ownership () =
  let deleted = Error (Slack_rest_client.Other "unknown deletion") in
  let run = expired_text_calls ~scope:1 ~deleted in
  check (list string) "another response cannot claim the surviving prefix"
    [ "start: text First"; "append s1: text  part"; "delete: s1"; "send blocks: First final." ]
    (run ~reply:"First final." ~settles:(Error Slack_rest_client.Delivery_withdrawn)
       ~receipt:Connector_laws.Nothing_visible);
  check (list string) "never post a second copy of the surviving wire"
    [ "start: text First"; "append s1: text  part"; "delete: s1" ]
    (run ~reply:"First" ~settles:deleted ~receipt:Connector_laws.Possibly_visible)

let test_expired_text_wait () =
  Eio_main.run @@ fun _env ->
  let module E = Masc.Keeper_chat_events in
  let run deleted receipt =
    interrupt_reply (fun ~notify ~on_visible_reply ->
      let events = E.create () and expired = ref false in
      List.iter (E.publish events)
        (E.Run_started { run_id = "run-answer"; thread_id = "thread" }
         :: expired_preview ~scope:0 ~reply:"First part.");
      E.close events;
      let stream_transport =
        { Masc.Keeper_chat_slack_stream.start_stream = (fun ~chunks:_ -> Ok "draft")
        ; append_stream = (fun ~ts:_ ~chunks:_ -> Error Slack_chat_stream.Not_in_streaming_state)
        ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ -> Ok ())
        ; delete_stream = (fun ~ts:_ -> expired := true; deleted)
        }
      in
      let begin_post on_post =
        if !expired then interrupt_post `Wait ~notify on_post
        else on_post Slack_rest_client.In_flight
      in
      run_turn ~keeper_name:feedback_keeper ~events ~stream_transport ~begin_post
        ~now:(preview_clock ()) ~send_plain:(fun ~content:_ -> fail "unexpected post")
        ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected post") ~on_visible_reply ())
      (Error receipt)
  in
  run (Error (Slack_rest_client.Other "unknown deletion")) Connector_laws.Possibly_visible;
  run (Ok ()) Connector_laws.Nothing_visible

let test_surviving_preview_cannot_confirm_another_response () =
  let lost = Slack_rest_client.Other "delete unconfirmed" in
  let receipts = ref [] in
  let calls =
    stream_calls_of_run ~delete:(fun ~ts:_ -> Error lost) ~settles:(Error lost)
      ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
      [ said 0 "Done. "; reply_details ~terminal_stream_scope:1 "Done."; run_finished ]
  in
  check (list string) "stop and try to delete the earlier response only once"
    [ "start: text Done."; "stop s1 processing: "; "delete: s1" ] calls;
  check bool "the retired response may still be visible but cannot be rated" true
    (!receipts = [None, Error Connector_laws.Possibly_visible])

let test_retired_preview_uses_its_original_mentions () =
  let lost = Slack_rest_client.Other "lost preview acknowledgement" in
  let original = "Hi <@UOLD> and <@UNEW>." in
  let run ~answer ~settles ~start_lost ~delta ~roster ~deletion =
    let observed = ref [ "UOLD" ] and posted = ref [] and receipts = ref [] in
    let calls =
      stream_calls_of_run ~settles ~blocks_result:settles ~extra_mentionable:(fun () -> !observed)
        ~start:(fun ~chunks:_ ->
          observed := roster;
          if start_lost then Error (Slack_chat_stream.Transport lost) else Ok ())
        ~delete:(fun ~ts:_ -> deletion)
        ~on_blocks:(fun blocks -> posted := blocks :: !posted)
        ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
        (said 0 (original ^ " ") :: (if delta then [said 1 (answer ^ " ")] else [])
         @ [ reply_details ~terminal_stream_scope:1 answer; run_finished ])
    in
    calls, !posted, !receipts
  in
  let preview = "start: text Hi <@UOLD> and &lt;@UNEW>." in
  List.iter (fun (start_lost, delta) ->
    let calls, _, receipts =
      run ~start_lost ~delta ~roster:[ "UOLD"; "UNEW" ] ~answer:original
        ~deletion:(Error lost) ~settles:(Error lost)
    in
    check (list string) "a roster change cannot post the preview again"
      (if start_lost then [preview] else [preview; "stop s1 processing: "; "delete: s1"])
      calls;
    check bool "the retired preview cannot confirm the replacement" true
      (receipts = [None, Error Connector_laws.Possibly_visible]))
    [ true, false; false, true; true, true; false, false ];
  let replacement =
    run ~roster:[ "UNEW" ] ~answer:"Bye <@UOLD> and <@UNEW>."
      ~deletion:(Ok ()) ~settles:(Ok ())
  in
  let wire = "Bye &lt;@UOLD> and <@UNEW>." in
  let calls, _, _ = replacement ~start_lost:false ~delta:false in
  check bool "a new stream cannot inherit an old mention" true
    (List.mem ("start: text " ^ wire) calls);
  let _, posted, _ = replacement ~start_lost:true ~delta:true in
  match posted with
  | [block :: _] ->
    check string "a replacement post uses only the current roster" wire
      Yojson.Safe.Util.(block |> member "text" |> to_string)
  | _ -> fail "expected one replacement post"

let lost_delta_reply ~replacement ~deleted ~answer ~confirmed =
  let lost = Slack_rest_client.Other "append or deletion unconfirmed" in
  let settles = if confirmed then Ok () else Error lost in
  let original = "Done <@UOLD> and <@UNEW>." in
  let observed = ref ["UOLD"] and receipts = ref [] in
  let next = if replacement then [said 1 (answer ^ " ")] else [] in
  let calls = stream_calls_of_run ~now:(preview_clock ()) ~settles
      ~append:(fun ~ts:_ ->
        observed := ["UNEW"];
        Error (Slack_chat_stream.Transport lost))
      ~delete:(fun ~ts:_ -> if deleted then Ok () else Error lost)
      ~extra_mentionable:(fun () -> !observed)
      ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
      ([said 0 (original ^ " "); said 0 "Extra. "] @ next
       @ [reply_details ~terminal_stream_scope:1 answer; run_finished])
  in
  calls, !receipts

let test_lost_delta_keeps_both_possible_texts () =
  let prefix = "Done <@UOLD> and <@UNEW>." in
  List.iter (fun replacement ->
    List.iter (fun answer ->
      let calls, receipts =
        lost_delta_reply ~replacement ~deleted:false ~answer ~confirmed:false
      in
      check (list string) "the surviving text can be the acknowledged prefix or the attempted full text"
        [ "start: text Done <@UOLD> and &lt;@UNEW>."; "append s1: text  Extra."
        ; "stop s1 processing: "; "delete: s1" ] calls;
      check bool "neither copy confirms the other response" true
        (receipts = [None, Error Connector_laws.Possibly_visible]))
      [prefix ^ " Extra."; prefix])
    [false; true]

let test_lost_delta_permits_distinct_replacement () =
  let prefix = "Done <@UOLD> and <@UNEW>." in
  let run ~deleted ~suffix =
    let calls, receipts = lost_delta_reply ~replacement:false ~deleted ~confirmed:true
        ~answer:(prefix ^ suffix) in
    check bool "the new response uses the current mentions" true
      (List.mem ("start: text Done &lt;@UOLD> and <@UNEW>." ^ suffix) calls);
    check bool "the new response is confirmed exactly once" true
      (receipts = [Some answer_turn, Ok ()])
  in
  run ~deleted:true ~suffix:"";
  run ~deleted:false ~suffix:" New ending."

let interrupt_replacement point ~answer expected =
  Eio_main.run @@ fun _env ->
  let module E = Masc.Keeper_chat_events in
  let observed = ref ["UOLD"] and removed = ref false and stops = ref 0 in
  interrupt_reply (fun ~notify ~on_visible_reply ->
    let events = E.create () in
    List.iter (E.publish events)
      [ E.Run_started { run_id = "run-answer"; thread_id = "thread" }
      ; said 0 "Done <@UOLD> and <@UNEW>. "
      ; reply_details ~terminal_stream_scope:1 answer
      ; run_finished ];
    E.close events;
    let pause () = notify (); Eio.Fiber.await_cancel () in
    let stream_transport =
      { Masc.Keeper_chat_slack_stream.start_stream = (fun ~chunks:_ -> observed := ["UNEW"]; Ok "draft")
      ; append_stream = (fun ~ts:_ ~chunks:_ -> fail "unexpected append")
      ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ ->
          incr stops;
          if !stops > 1 then fail "duplicate stop";
          if point = `Stop then pause () else Ok ())
      ; delete_stream = (fun ~ts:_ ->
          if point = `Delete then pause () else (removed := true; Ok ()))
      }
    in
    let begin_post on_post =
      if !removed then interrupt_post `Wait ~notify on_post
      else on_post Slack_rest_client.In_flight
    in
    run_turn ~keeper_name:feedback_keeper ~events ~stream_transport ~begin_post
      ~now:(preview_clock ()) ~extra_mentionable:(fun () -> !observed)
      ~send_plain:(fun ~content:_ -> fail "unexpected post")
      ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected post") ~on_visible_reply ())
    (Error expected);
  check int "one stop" 1 !stops;
  check bool "only an acknowledged deletion retires the copy" (point = `After_delete) !removed

let test_matching_replacement_interrupted_at_stop () =
  interrupt_replacement `Stop ~answer:"Done <@UOLD> and <@UNEW>." Connector_laws.Possibly_visible

let test_matching_replacement_interrupted_at_delete () =
  interrupt_replacement `Delete ~answer:"Done <@UOLD> and <@UNEW>." Connector_laws.Possibly_visible

let test_replacement_interrupted_after_deletion () =
  interrupt_replacement `After_delete ~answer:"Done <@UOLD> and <@UNEW>." Connector_laws.Nothing_visible;
  interrupt_replacement `Delete ~answer:"Done <@UOLD> and <@UNEW>. Different." Connector_laws.Nothing_visible

(* Slack refuses the rest of the answer, and the refused stream is deleted. The
   whole answer then waits to be posted when the turn is interrupted. *)
let test_a_deleted_message_is_not_stopped_again () =
  Eio_main.run @@ fun _env ->
  let module E = Masc.Keeper_chat_events in
  let calls = ref [] in
  let note call = calls := call :: !calls in
  interrupt_reply (fun ~notify ~on_visible_reply ->
    let events = E.create () in
    List.iter (E.publish events)
      [ E.Run_started { run_id = "run-answer"; thread_id = "thread" }
      ; said 0 "Done "
      ; reply_details ~terminal_stream_scope:0 "Done later."
      ; run_finished ];
    E.close events;
    let refusal = Slack_chat_stream.Rejected { error = "invalid_blocks"; messages = [] } in
    let stream_transport =
      { Masc.Keeper_chat_slack_stream.start_stream = (fun ~chunks:_ -> Ok "draft")
      ; append_stream = (fun ~ts:_ ~chunks:_ -> fail "unexpected append")
      ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ ->
          note "stop"; Error refusal)
      ; delete_stream = (fun ~ts:_ -> note "delete"; Ok ())
      }
    in
    let begin_post on_post =
      if List.mem "delete" !calls then interrupt_post `Wait ~notify on_post
      else on_post Slack_rest_client.In_flight
    in
    run_turn ~keeper_name:feedback_keeper ~events ~stream_transport ~begin_post
      ~now:(preview_clock ())
      ~send_plain:(fun ~content:_ -> fail "unexpected post")
      ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "unexpected post") ~on_visible_reply ())
    (Error Connector_laws.Nothing_visible);
  check (list string) "with the rest, without it, and never after the deletion"
    [ "stop"; "stop"; "delete" ] (List.rev !calls)

let test_trailing_space_does_not_repost_a_confirmed_answer () =
  let receipts = ref [] in
  let calls = stream_calls_of_run ~now:(preview_clock ())
      ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ -> Error Slack_chat_stream.Not_in_streaming_state)
      ~delete:(fun ~ts:_ -> Error (Slack_rest_client.Other "deletion unconfirmed"))
      ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
      [said 0 "Done. "; reply_details ~terminal_stream_scope:0 "Done. \n"; run_finished] in
  check (list string) "a refused stop cannot duplicate the accepted text"
    ["start: text Done."; "stop s1 active:  +1 blocks"] calls;
  check bool "the original response was fully visible" true
    (!receipts = [Some answer_turn, Ok ()])

let test_unconfirmed_append_and_delete () =
  let lost = Slack_rest_client.Other "unanswered append" in
  let run ~scope ~replacement ~delete ~settles =
    let appends = ref 0 and seen = ref [] in
    let calls = stream_calls_of_run
        ~append:(fun ~ts:_ ->
          incr appends;
          if !appends = 1 then Ok () else Error (Slack_chat_stream.Transport lost))
        ~delete ~settles ~on_visible_reply:(fun ~answer:_ result -> seen := result :: !seen)
        (tool_call 0 "Read" @ [said 1 "Done. "] @ replacement
         @ [reply_details ~terminal_stream_scope:scope "Done."; run_finished])
    in
    check int "attempted text append" 2 !appends;
    check bool "old stream deletion attempted" true (List.mem "delete: s1" calls);
    calls, !seen
  in
  List.iter (fun (scope, replacement) ->
    let calls, results =
      run ~scope ~replacement ~delete:(fun ~ts:_ -> Error lost) ~settles:(Error lost)
    in
    check bool "no second copy after uncertain cleanup" false
      (List.exists (fun call -> String.starts_with ~prefix:"start: text" call
                             || String.starts_with ~prefix:"send blocks:" call) calls);
    check bool "retained uncertainty" true (results = [Error Connector_laws.Possibly_visible]);
    let _, results = run ~scope ~replacement ~delete:(fun ~ts:_ -> Ok ()) ~settles:(Ok ()) in
    check bool "confirmed deletion allows a replacement" true (results = [Ok ()]))
    [1, []; 2, []; 2, [said 2 "Done. "]]

let test_unconfirmed_intro_keeps_table_pages () =
  let lost = Slack_rest_client.Other "lost preview acknowledgement" in
  let values = List.init 201 string_of_int in
  let reply = "Intro\n\n" ^ table_of_values values in
  let run ?terminal_stream_scope ~blocks_result pages =
    let receipts = ref [] and posted = ref [] in
    let calls =
      stream_calls_of_run ~start:(fun ~chunks:_ -> Error (Slack_chat_stream.Transport lost))
        ~settles:(Error lost) ~blocks_result
        ~on_blocks:(fun blocks -> posted := blocks :: !posted)
        ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
        [ said 0 "Intro "; reply_details ?terminal_stream_scope reply; run_finished ]
    in
    check (list string) "send each remaining page once until the first refusal"
      ("start: text Intro" :: List.map (fun rows -> "send blocks: " ^ table_of_values rows) pages)
      calls;
    check bool "the introduction is still unconfirmed" true
      (!receipts = [None, Error Connector_laws.Possibly_visible]);
    let open Yojson.Safe.Util in
    List.iter2 (fun rows -> function
      | [table] ->
        check string "only a table" "data_table" (table |> member "type" |> to_string);
        check (list string) "each page keeps the selected rows" ("코드" :: rows)
          (table |> member "rows" |> to_list
           |> List.map (fun row -> row |> index 0 |> member "text" |> to_string))
      | _ -> fail "expected one table without prose or feedback")
      pages (List.rev !posted)
  in
  let first = List.take 200 values in
  run ~blocks_result:(Ok ()) [first; List.drop 200 values];
  run ~terminal_stream_scope:1 ~blocks_result:(Ok ()) [first; List.drop 200 values];
  run ~blocks_result:(Error (Slack_rest_client.refusal_of_code "invalid_blocks")) [first]

let test_unconfirmed_start_only_counts_for_its_text () =
  let start ~chunks:_ =
    Error (Slack_chat_stream.Transport (Slack_rest_client.Other "lost start"))
  in
  let withdrawn = Error Slack_rest_client.Delivery_withdrawn in
  let run ~receipt events =
    let receipts = ref [] in
    let calls = stream_calls_of_run ~start ~settles:withdrawn
        ~plain_result:withdrawn ~blocks_result:withdrawn
        ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
        events in
    check bool "only the answer contributes to its receipt" true
      (!receipts = [None, Error receipt]);
    calls
  in
  check (list string) "a longer answer still needs delivery"
    [ "start: text First"; "send blocks: First part." ]
    (run ~receipt:Connector_laws.Possibly_visible
       [ said 0 "First "; reply_details "First part."; run_finished ]);
  check (list string) "a distinct reply gets its own post"
    [ "start: text Draft"; "send blocks: Done." ]
    (run ~receipt:Connector_laws.Nothing_visible
       [ said 0 "Draft "; reply_details "Done."; run_finished ]);
  check (list string) "a different scope cannot support a prefix-only receipt"
    [ "start: text Done."; "send blocks: Done. More follows." ]
    (run ~receipt:Connector_laws.Nothing_visible
       [ said 0 "Done. "; reply_details ~terminal_stream_scope:1 "Done. More follows."; run_finished ]);
  check (list string) "a retired preview cannot suppress a changed answer"
    [ "start: text Draft"; "send blocks: Done." ]
    (run ~receipt:Connector_laws.Nothing_visible
       [ said 0 "Draft "; said 1 "Done. "; reply_details "Done."; run_finished ]);
  check (list string) "a notice gets its own post"
    [ "start: text Draft"; "send: Keeper error: The Keeper turn failed." ]
    (run ~receipt:Connector_laws.Nothing_visible
       [ said 0 "Draft "; Masc.Keeper_chat_events.event_error "private detail" ]);
  check (list string) "a card does not deliver the answer"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"; "send blocks: Done." ]
    (run ~receipt:Connector_laws.Nothing_visible
       (tool_call 0 "Read" @ [ reply_details "Done."; run_finished ]))

let test_rate_limited_stop_reports_cleanup_and_visible_fallback () =
  let run retry_after_sec =
    let deletion = Error (Masc.Keeper_chat_slack_post.Other "cannot delete stream") in
    let visible = ref [] in
    check (list string) "one refused stop, one cleanup and one complete fallback"
      [ "start: text Hello"
      ; "stop s1 active: text  world. +1 blocks"
      ; "delete: s1"
      ; "send blocks: Hello world."
      ]
      (stream_calls_of_run ~now:(fun () -> 0.)
         ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ ->
           Error (Slack_chat_stream.Rate_limited { retry_after_sec }))
         ~delete:(fun ~ts:_ -> deletion)
         ~on_visible_reply:(fun ~answer result ->
           visible := (Option.is_some answer, Result.is_ok result) :: !visible)
         [ said 0 "Hello "; reply_details "Hello world."; run_finished ]);
    check (list (pair bool bool)) "the full fallback has its own visible receipt"
      [true, true] !visible
  in
  run (Some 60.);
  run None

let test_cleanup_cannot_reclassify_an_incomplete_answer () =
  let detail = "operator-only cleanup detail" in
  let lost = Slack_rest_client.Other detail in
  let run events =
    let calls = stream_calls_of_run ~settles:(Error lost) ~now:(fun () -> 0.)
      ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ -> Error (Slack_chat_stream.Transport lost))
      events
    in
    check bool "no diagnostic in the channel" false
      (List.exists (fun call -> contains call detail) calls)
  in
  run [said 0 "Ready "; reply_details "Ready now"; run_finished];
  run [reply_details ("Ready\n\n" ^ table_of_values ["42"]); run_finished];
  (* Posting a notice about a missing file does not deliver the file. *)
  run [ Masc.Keeper_chat_events.Attachment_emitted
          { attachment_id = Agent_core_sha256.digest_string "unavailable"; role = Attachment_assistant
          ; tool_call_id = None; caption = None }
      ; reply_details "Ready"; run_finished ]

let test_rate_limited_rollover_preserves_the_stop_deadline () =
  let tool scope = tool_call scope (Printf.sprintf "t%d" scope) in
  let calls =
    stream_calls_of_run ~now:(fun () -> 0.)
      ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ ->
        Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some 60. }))
      (List.concat_map tool (List.init 51 Fun.id) @ [reply_details "Done."; run_finished])
  in
  check (list string) "the other methods remain available during a stop pause"
    [ "stop s1 processing: "
    ; "start: plan Working on tools | card tool-50-1 t50 in_progress"
    ; "append s2: card tool-50-1 t50 complete"
    ; "send blocks: Done."
    ]
    (List.drop_while (fun call -> not (String.starts_with ~prefix:"stop" call)) calls)

let test_replacement_stop_resumes_at_original_deadline () =
  let time = ref 0. in
  check (list string) "a locally skipped stop does not renew the provider pause"
    [ "start: text first"; "stop s1 processing: "; "delete: s1"
    ; "start: text second"; "delete: s2"
    ; "start: text answer"; "stop s3 active:  +1 blocks"
    ]
    (stream_calls_of_run ~now:(fun () -> !time)
       ~stop:(fun ~ts ~chunks:_ ~blocks:_ ->
         if String.equal ts "s1" then
           Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some 60. })
         else Ok ())
       ~delete:(fun ~ts:_ -> time := !time +. 30.; Ok ())
       [ said 0 "first "; said 1 "second "; said 2 "answer "
       ; reply_details "answer"; run_finished ])

(* Slack may have applied part of the call, and the answer is not sent twice. *)
let test_a_stop_slack_may_have_applied_is_not_sent_again () =
  check (list string) "no second message"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "stop s1 active: plan Completed | text Done. +1 blocks"
    ]
    (stream_calls_of_run
       ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ ->
         Error (Slack_chat_stream.Server_error { error = "internal_error" }))
       ~settles:
         (Error (Slack_rest_client.refusal_of_code "internal_error"))
       (tool_call 0 "Read" @ [ reply_details "Done."; run_finished ]))

let test_stop_lost_after_text_keeps_the_media_error () =
  let visible = ref [] in
  let image = Masc.Keeper_chat_events.Image_block
      { url = "https://example.com/answer.png"; caption = None } in
  check (list string) "the unanswered image is never posted again"
    [ "start: text Done."; "stop s1 active:  +2 blocks" ]
    (stream_calls_of_run
       ~on_visible_reply:(fun ~answer result ->
         visible := (Option.is_some answer, Result.is_ok result) :: !visible)
       ~stop:(fun ~ts:_ ~chunks:_ ~blocks ->
         check bool "the stop carried the picture" true
           (List.exists (fun b -> contains (json_string b) "answer.png") blocks);
         Error (Slack_chat_stream.Server_error { error = "internal_error" }))
       ~settles:(Error (Slack_rest_client.refusal_of_code "internal_error"))
       [ image; reply_details "Done."; run_finished ]);
  check (list (pair bool bool)) "the answer text has its own receipt"
    [true, true] !visible;
  let missing = Masc.Keeper_chat_events.Audio_block
      { token = Voice_bridge_core.fresh_audio_token (); mime = "audio/mpeg"
      ; message_text = "unavailable"; duration_sec = None } in
  let lose_stop events =
    stream_calls_of_run
      ~stop:(fun ~ts:_ ~chunks:_ ~blocks:_ ->
        Error (Slack_chat_stream.Server_error { error = "internal_error" }))
      ~settles:(Error (Slack_rest_client.refusal_of_code "internal_error"))
      (missing :: image :: events)
  in
  check (list string) "missing audio is reported once despite the lost image"
    [ "start: text Done."; "stop s1 active:  +2 blocks"
    ; "send: 파일 1개를 읽지 못해 올리지 못했습니다." ]
    (lose_stop [reply_details "Done."; run_finished]);
  check (list string) "no extra message if the last words are also unconfirmed"
    [ "start: text Hello"; "stop s1 active: text  world. +2 blocks" ]
    (lose_stop [said 0 "Hello "; reply_details "Hello world."; run_finished])

(* The person pressed stop. Slack takes no more cards; the run's end still
   stops the stream. *)
let test_a_stream_the_person_stopped_takes_no_more_cards () =
  check (list string) "one refused append, then the answer"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "append s1: card tool-0-1 Read complete"
    ; "stop s1 active: plan Completed | text Done. +1 blocks"
    ]
    (stream_calls_of_run
       ~append:(fun ~ts:_ -> Error Slack_chat_stream.Stopped_by_user)
       (tool_call 0 "Read" @ tool_call 1 "Grep"
        @ [ reply_details "Done."; run_finished ]))

(* RFC §3.3: an interrupted turn leaves without a terminal event. Its open
   cards fail and its stream stops, which leaves the session [active]. *)
let test_an_interrupted_turn_stops_its_stream () =
  let calls = ref [] in
  let statuses = ref [] in
  Eio_main.run @@ fun _env ->
  let stream = Masc.Keeper_chat_events.create () in
  let card_shown, show_card = Eio.Promise.create () in
  (match
     Eio.Switch.run @@ fun turn_sw ->
     Eio.Fiber.fork ~sw:turn_sw (fun () ->
       run_turn ~keeper_name:feedback_keeper ~events:stream
         ~stream_transport:
           { Masc.Keeper_chat_slack_stream.start_stream =
               (fun ~chunks ->
                 calls := ("start: " ^ chunks_line chunks) :: !calls;
                 ignore (Eio.Promise.try_resolve show_card ());
                 Ok "s1")
           ; append_stream =
               (fun ~ts:_ ~chunks:_ -> fail "no card changed after the start")
           ; stop_stream =
               (fun ~wait ~ts ~chunks ~blocks ~session_status ->
                 calls := stop_line ~wait ~ts ~chunks ~blocks ~session_status :: !calls;
                 Ok ())
           ; delete_stream =
               (fun ~ts:_ -> fail "an interrupted stream is stopped, not deleted")
           }
         ~send_plain:(fun ~content:_ -> fail "an interrupted turn sends nothing")
         ~send_blocks:(fun ~content:_ ~blocks:_ ->
           fail "an interrupted turn sends nothing")
         ~set_activity_status:(fun ~status ->
           statuses := status :: !statuses;
           Ok ())
         ());
     List.iter (Masc.Keeper_chat_events.publish stream)
       [ Masc.Keeper_chat_events.Run_started
           { run_id = "run-stop"; thread_id = "thread-stop" }
       ; tool_started 0 "Read"
       ];
     Eio.Promise.await card_shown;
     Eio.Switch.fail turn_sw Exit
   with
   | () -> fail "the interrupted turn's switch did not fail"
   | exception Exit -> ());
  check (list string) "the open card fails as the stream stops"
    [ "start: plan Working on tools | card tool-0-1 Read in_progress"
    ; "stop s1 active (no wait): card tool-0-1 Read error"
    ]
    (List.rev !calls);
  check (list string) "stopStream left the session active" [ "processing" ]
    (List.rev_map session_status_name !statuses)

let cleanup_after_media ~file_count ~successful ~stop_refused ~receipt events =
  with_made_picture @@ fun ~base_path picture ->
  let module E = Masc.Keeper_chat_events in
  let bus = E.create () and uploads = ref 0 and outcomes = ref [] and receipts = ref [] in
  List.iter (E.publish bus)
    (E.Run_started {run_id="run-answer";thread_id="thread"}
     :: tool_call 0 "Read" @ events picture @ [run_finished]);
  E.close bus;
  let lost = Slack_rest_client.Other "operator-only delete failure" in
  let stream_transport =
    { Masc.Keeper_chat_slack_stream.start_stream = (fun ~chunks:_ -> Ok "draft")
    ; append_stream = (fun ~ts:_ ~chunks:_ -> Ok ())
    ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ ->
        if stop_refused then Error (Slack_chat_stream.Rate_limited {retry_after_sec=None})
        else Ok ())
    ; delete_stream = (fun ~ts:_ -> Error lost) }
  in
  run_turn ~keeper_name:feedback_keeper ~events:bus ~base_path ~stream_transport
    ~upload_files:(accept_files (fun _ -> incr uploads))
    ~send_plain:(fun ~content -> check bool "no diagnostic text" false
      (contains content "operator-only"); Ok ())
    ~send_blocks:(fun ~content ~blocks -> check bool "no diagnostic blocks" false
      (contains (content ^ json_string (`List blocks)) "operator-only"); Ok ())
    ~on_visible_reply:(fun ~answer r -> receipts := (answer,r)::!receipts)
    ~on_send_result:(fun r -> outcomes := r::!outcomes)
    ();
  check int "shared files" file_count !uploads;
  check bool "only the proven receipt" true (!receipts = receipt);
  check (list bool) "delivery includes every requested item" [successful]
    (List.map Result.is_ok !outcomes)

let no_text = reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""

let test_file_cleanup_only () =
  cleanup_after_media ~file_count:1 ~successful:true ~stop_refused:false
    ~receipt:[None, Ok ()] (fun picture -> [picture;no_text])

let test_block_cleanup_only () =
  cleanup_after_media ~file_count:0 ~successful:true ~stop_refused:true
    ~receipt:[None, Ok ()] (fun _ -> [link_block;no_text])

let test_silent_cleanup () =
  cleanup_after_media ~file_count:0 ~successful:false ~stop_refused:false
    ~receipt:[] (fun _ -> [no_text])

let test_status_cleanup () =
  cleanup_after_media ~file_count:0 ~successful:false ~stop_refused:true
    ~receipt:[None, Ok ()] (fun _ -> [reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint ""])

let test_partial_file_cleanup () =
  let missing = Masc.Keeper_chat_events.Attachment_emitted
      { attachment_id = Agent_core_sha256.digest_string "unavailable"; role = Attachment_assistant
      ; tool_call_id = None; caption = None } in
  cleanup_after_media ~file_count:1 ~successful:false ~stop_refused:false
    ~receipt:[None, Error Connector_laws.Possibly_visible]
    (fun picture -> [picture;missing;no_text])

let suites =
  [ ( "stream ends"
    , [ test_case "expired text retains its acknowledged prefix" `Quick test_expired_text_receipt
      ; test_case "expired text cannot confirm another answer" `Quick test_expired_text_ownership
      ; test_case "expired prefix survives an interrupted wait" `Quick test_expired_text_wait
      ; test_case "a surviving preview cannot confirm another response" `Quick
            test_surviving_preview_cannot_confirm_another_response
      ; test_case "a retired preview uses its original mentions only for comparison" `Quick
            test_retired_preview_uses_its_original_mentions
      ; test_case "failed deletion can leave the last acknowledged text or the full attempted append" `Quick
            test_lost_delta_keeps_both_possible_texts
      ; test_case "a confirmed deletion or a distinct answer permits a new post" `Quick
            test_lost_delta_permits_distinct_replacement
      ; test_case "a deleted message is not stopped again" `Quick
            test_a_deleted_message_is_not_stopped_again
      ; test_case "an identical replacement stops during stream retirement" `Quick
            test_matching_replacement_interrupted_at_stop
      ; test_case "an identical replacement stops during deletion" `Quick
            test_matching_replacement_interrupted_at_delete
      ; test_case "successful deletion retracts only the old preview" `Quick
            test_replacement_interrupted_after_deletion
      ; test_case "a whitespace suffix cannot duplicate the accepted answer" `Quick
            test_trailing_space_does_not_repost_a_confirmed_answer
      ; test_case "an unconfirmed preview cannot repost the same answer" `Quick
            test_unconfirmed_preview_is_not_reposted
      ; test_case "an unconfirmed introduction still delivers missing table pages" `Quick
            test_unconfirmed_intro_keeps_table_pages
      ; test_case "lost append and delete cannot duplicate selected text" `Quick
            test_unconfirmed_append_and_delete
      ; test_case "an unconfirmed start only counts for its text" `Quick
            test_unconfirmed_start_only_counts_for_its_text
      ; test_case "a refused stop reports cleanup and visible fallback separately" `Quick
            test_rate_limited_stop_reports_cleanup_and_visible_fallback
      ; test_case "cleanup cannot reclassify an incomplete answer" `Quick
            test_cleanup_cannot_reclassify_an_incomplete_answer
      ; test_case "a shared file survives failed card cleanup" `Quick
            test_file_cleanup_only
      ; test_case "a posted block survives a refused stream close" `Quick
            test_block_cleanup_only
      ; test_case "silence does not confirm an answer" `Quick
            test_silent_cleanup
      ; test_case "a status does not confirm an answer" `Quick
            test_status_cleanup
      ; test_case "one shared file does not cover a missing one" `Quick
            test_partial_file_cleanup
      ; test_case "rollover shares stop backoff with the next stream" `Quick
            test_rate_limited_rollover_preserves_the_stop_deadline
      ; test_case "replacement stops resume at the original deadline" `Quick
            test_replacement_stop_resumes_at_original_deadline
      ; test_case "a stop Slack may have applied is not sent again" `Quick
            test_a_stop_slack_may_have_applied_is_not_sent_again
      ; test_case "unanswered final blocks fail delivery after acknowledged text" `Quick
            test_stop_lost_after_text_keeps_the_media_error
      ; test_case "a stream the person stopped takes no more cards" `Quick
            test_a_stream_the_person_stopped_takes_no_more_cards
      ; test_case "an interrupted turn stops its stream" `Quick
            test_an_interrupted_turn_stops_its_stream
      ] )
  ]
