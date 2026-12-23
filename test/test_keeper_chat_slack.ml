open Alcotest

module S = Masc.Keeper_chat_slack.For_testing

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

let test_link_block_renders_section () =
  let json =
    S.link_block_json ~url:"https://example.com"
      ~title:"Example" ~description:(Some "A description")
  in
  let s = json_string json in
  check bool "type section" true (contains s "\"type\":\"section\"");
  check bool "mrkdwn text" true (contains s "\"type\":\"mrkdwn\"");
  check bool "link syntax" true (contains s "*<https://example.com|Example>*");
  check bool "description" true (contains s "A description")

let test_escape_mrkdwn_control_chars () =
  check string "control chars escaped"
    "&lt;@U123&gt; &amp; &lt;b&gt;"
    (S.escape_mrkdwn_text "<@U123> & <b>")

let test_link_block_escapes_mrkdwn_fields () =
  let json =
    S.link_block_json ~url:"https://example.com/?a=1&b=2"
      ~title:"<@U123> & title" ~description:(Some "a > b")
  in
  let s = json_string json in
  check bool "raw mention removed" false (contains s "<@U123>");
  check bool "title escaped" true (contains s "&lt;@U123&gt; &amp; title");
  check bool "url escaped" true
    (contains s "<https://example.com/?a=1&amp;b=2|");
  check bool "description escaped" true (contains s "a &gt; b")

let test_image_block_renders_image () =
  let json =
    S.image_block_json ~url:"https://example.com/img.png"
      ~caption:(Some "caption text")
  in
  let s = json_string json in
  check bool "type image" true (contains s "\"type\":\"image\"");
  check bool "image_url" true (contains s "\"image_url\":\"https://example.com/img.png\"");
  check bool "alt_text" true (contains s "\"alt_text\":\"caption text\"")

let test_truncate_to_limit_keeps_utf8_boundary () =
  let s = String.concat "" (List.init 10 (fun _ -> "가")) in
  let truncated = S.truncate_to_limit s 4 in
  check bool "valid utf8" true (String.is_valid_utf_8 truncated);
  check string "first four codepoints" "가가가가" truncated

let test_limit_blocks_adds_visible_omission_notice () =
  let mk_block n =
    S.link_block_json ~url:(Printf.sprintf "https://example.com/%d" n)
      ~title:(Printf.sprintf "item %d" n) ~description:None
  in
  let blocks = List.init 55 mk_block |> S.limit_blocks_for_slack in
  check int "max 50 blocks" 50 (List.length blocks);
  let last = List.nth blocks 49 |> json_string in
  check bool "visible omission notice" true
    (contains last "6 Slack block(s) omitted")

(* ── content_blocks_of_text ─────────────────────────────────────── *)

let test_content_blocks_use_native_markdown_for_plain_text () =
  let blocks = S.content_blocks_of_text "> quoted\n\n**just plain text**\n<@U123> <!channel>" in
  check int "one markdown block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "native markdown block" true (contains s "\"type\":\"markdown\"");
  check bool "standard markdown stays intact" true
    (contains s "**just plain text**");
  check bool "blockquote marker stays intact" true (contains s "> quoted");
  check bool "raw user mention is suppressed" false (contains s "<@U123>");
  check bool "raw broadcast mention is suppressed" false (contains s "<!channel>");
  check bool "user mention is escaped" true (contains s "&lt;@U123>");
  check bool "broadcast mention is escaped" true (contains s "&lt;!channel>")

let test_content_blocks_keep_only_mentions_of_mentionable_people () =
  let block =
    S.content_blocks_of_text ~mentionable:[ "U1" ]
      "<@U1> <@U12> <@U1|one> `<@U1>` <!here> <@U1"
    |> List.hd
  in
  check string "only the bare mention of U1 stays"
    "<@U1> &lt;@U12> &lt;@U1|one> `<@U1>` &lt;!here> &lt;@U1"
    Yojson.Safe.Util.(block |> member "text" |> to_string)

let test_table_cells_use_the_same_mention_rules_as_prose () =
  let open Yojson.Safe.Util in
  let table = "| 담당 | 검토 |\n| --- | --- |\n| <@U1> | <@U2> |" in
  match S.content_blocks_of_text ~mentionable:[ "U1" ] table with
  | [ block ] ->
    check string "mentions need Markdown" "markdown" (block |> member "type" |> to_string);
    check string "only U1 can be mentioned" "| 담당 | 검토 |\n| --- | --- |\n| <@U1> | &lt;@U2> |"
      (block |> member "text" |> to_string)
  | _ -> fail "expected the original table in one Markdown block"

let test_content_blocks_keep_strict_subteam_mentions () =
  let block =
    S.content_blocks_of_text ~mentionable:[ "U1" ]
      "<!subteam^S01EXR354RF> <!subteam^S01EXR354RF|@fe> <!subteam^bad> <!subteam^S1|a b> <!subteam^S1|a&b> <!subteam^S1|a|b> <!here> <!channel> <!everyone>"
    |> List.hd
  in
  check string "only strict subteam tokens stay unescaped"
    "<!subteam^S01EXR354RF> <!subteam^S01EXR354RF|@fe> &lt;!subteam^bad> &lt;!subteam^S1|a b> &lt;!subteam^S1|a&b> &lt;!subteam^S1|a|b> &lt;!here> &lt;!channel> &lt;!everyone>"
    Yojson.Safe.Util.(block |> member "text" |> to_string);
  let suppressed =
    S.content_blocks_of_text ~allow_subteam:false ~mentionable:[]
      "<!subteam^S01EXR354RF>"
    |> List.hd
  in
  check string "allow_subteam=false escapes subteam tokens"
    "&lt;!subteam^S01EXR354RF>"
    Yojson.Safe.Util.(suppressed |> member "text" |> to_string);
  check string "markdown_of_text defaults to escaping subteam tokens"
    "&lt;!subteam^S01EXR354RF>"
    (Masc.Keeper_chat_slack_text.markdown_of_text ~mentionable:[]
       "<!subteam^S01EXR354RF>")

let test_content_blocks_detects_markdown_image () =
  let blocks =
    S.content_blocks_of_text "Hello ![alt text](https://example.com/img.png) world"
  in
  check int "markdown plus image block" 2 (List.length blocks);
  let s = json_string (List.nth blocks 1) in
  check bool "type image" true (contains s "\"type\":\"image\"");
  check bool "image_url" true
    (contains s "\"image_url\":\"https://example.com/img.png\"");
  check bool "alt_text" true (contains s "\"alt_text\":\"alt text\"")

let test_content_blocks_detects_bare_image_url () =
  let blocks = S.content_blocks_of_text "https://example.com/photo.jpg" in
  check int "markdown plus image block" 2 (List.length blocks);
  let s = json_string (List.nth blocks 1) in
  check bool "type image" true (contains s "\"type\":\"image\"");
  check bool "image_url" true
    (contains s "\"image_url\":\"https://example.com/photo.jpg\"")

let test_content_blocks_detects_link () =
  let blocks = S.content_blocks_of_text "https://example.com/page" in
  check int "one block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "type markdown" true (contains s "\"type\":\"markdown\"");
  check bool "link retained for Slack translation" true
    (contains s "https://example.com/page")

let test_content_blocks_detects_code () =
  let blocks = S.content_blocks_of_text "```ocaml\nlet x = 1 + 2\n```" in
  check int "one code block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "code block text" true (contains s "```ocaml")

let test_content_blocks_detects_mermaid () =
  let blocks = S.content_blocks_of_text "```mermaid\nflowchart TD\nA-->B\n```" in
  check int "one mermaid block" 1 (List.length blocks);
  let s = json_string (List.hd blocks) in
  check bool "mermaid block text" true (contains s "```mermaid")

(* RFC a-keeper-uses-slack-to-the-full §3.6 R2: a chart fence is drawn by
   Slack after the text, not shown as JSON. *)
let sales_chart_fence =
  "```chart\n{\"type\":\"bar\",\"title\":\"Sales\",\"labels\":[\"Q1\",\"Q2\"],\"series\":[{\"label\":\"A\",\"values\":[1,2]}]}\n```"

let test_content_blocks_draw_a_chart_after_the_text () =
  let blocks = S.content_blocks_of_text ("Sales went up.\n\n" ^ sales_chart_fence) in
  check (list string) "the text, then the chart"
    [ "markdown"; "data_visualization" ]
    (List.map
       (fun block ->
          match block with
          | `Assoc fields ->
            (match List.assoc_opt "type" fields with
             | Some (`String kind) -> kind
             | Some _ | None -> "?")
          | _ -> "?")
       blocks);
  check bool "no JSON in the text" false (contains (json_string (List.hd blocks)) "```chart")

let test_chart_descriptions_do_not_mention_people () =
  let open Yojson.Safe.Util in
  let mentionable = ["U123"] in
  let chart = {|```chart
{"type":"bar","title":"Revenue","labels":["<@U123>"],"series":[{"label":"<!subteam^S456>","values":[9]}]}
```|} in
  let source = "For <@U123>\n\n" ^ chart in
  let blocks = S.content_blocks_of_text ~mentionable source in
  let content = Masc.Keeper_chat_slack_chart.fallback_text source in
  let wire = S.build_message_body ~allow_subteam:true ~mentionable
      ~channel:"C1" ~content ~blocks () |> Yojson.Safe.from_string in
  let text = wire |> member "text" |> to_string in
  check string "the description is readable and addresses nobody"
    "For &lt;@U123&gt;\n\nRevenue\n&lt;@U123&gt;\n&lt;!subteam^S456&gt; = 9" text;
  check bool "the intended reader remains in the prose block" true
    (contains (wire |> member "blocks" |> index 0 |> member "text" |> to_string) "<@U123>")

let test_content_blocks_mixed_content () =
  let blocks =
    S.content_blocks_of_text
      "Check this out\nhttps://example.com/page\n![diagram](https://example.com/diagram.png)\nignore me"
  in
  check int "two blocks" 2 (List.length blocks)

let test_content_blocks_redacts_text_derived_image_secrets () =
  let secret = "sk-proj-abcdefghijklmnopqrstuvwxyz" in
  let blocks =
    S.content_blocks_of_text
      (Printf.sprintf "![%s](https://example.com/diagram.png?token=%s)"
         secret secret)
  in
  check int "markdown plus image block" 2 (List.length blocks);
  let s = json_string (List.nth blocks 1) in
  check bool "raw secret removed" false (contains s secret);
  check bool "redaction marker present" true (contains s "[REDACTED]")

let test_content_blocks_keeps_standard_markdown_contract_for_credential_url () =
  let blocks =
    S.content_blocks_of_text "https://user:pass@example.com/diagram.png"
  in
  check int "no image block for credential URL" 1 (List.length blocks);
  check bool "remaining block is markdown" true
    (contains (json_string (List.hd blocks)) "\"type\":\"markdown\"")

let test_final_message_blocks_merges_text_and_event_blocks () =
  let event_block =
    S.link_block_json ~url:"https://event.example.com"
      ~title:"event" ~description:None
  in
  let blocks =
    S.final_message_blocks
      ~content:"https://example.com/photo.jpg"
      ~event_blocks:[ event_block ]
  in
  check int "markdown, image, and event block" 3 (List.length blocks);
  let first = json_string (List.hd blocks) in
  check bool "native markdown first" true
    (contains first "\"type\":\"markdown\"");
  let second = json_string (List.nth blocks 2) in
  check bool "event block preserved" true
    (contains second "https://event.example.com")

let test_message_blocks_render_visible_stable_mentions () =
  let blocks =
    S.message_blocks_of_text ~mention_user_ids:[ "U060QL6SV1V"; "S01EXR354RF" ]
      "**PR report** <@U060QL6SV1V> <!subteam^S01EXR354RF> raw <@U_UNTRUSTED> <!here>"
  in
  check int "mention plus markdown" 2 (List.length blocks);
  let mention = json_string (List.hd blocks) in
  check bool "Slack user mention remains visible" true
    (contains mention "<@U060QL6SV1V>");
  check bool "Slack subteam mention remains visible" true
    (contains mention "<!subteam^S01EXR354RF>");
  let markdown = json_string (List.nth blocks 1) in
  check bool "report uses native markdown" true
    (contains markdown "**PR report**");
  check bool "validated inline user mention stays intact" true
    (contains markdown "<@U060QL6SV1V>");
  check bool "inline subteam mention stays intact" true
    (contains markdown "<!subteam^S01EXR354RF>");
  check bool "raw untrusted mention syntax is escaped" false
    (contains markdown "<@U_UNTRUSTED>");
  check bool "broadcast mention is escaped" false
    (contains markdown "<!here>");
  let comment =
    Masc.Keeper_chat_slack_blocks.file_comment_text
      ~mention_user_ids:[ "U060QL6SV1V"; "S01EXR354RF" ]
      "hi <@U060QL6SV1V> <!subteam^S01EXR354RF> <@U_UNTRUSTED> <!channel>"
  in
  check string "file comment keeps validated user and subteam mentions"
    "<@U060QL6SV1V> <!subteam^S01EXR354RF>\nhi <@U060QL6SV1V> <!subteam^S01EXR354RF> &lt;@U_UNTRUSTED&gt; &lt;!channel&gt;"
    comment

let feedback_keeper = "slack-keeper"

let answer_turn = Ids.Turn_ref.make ~trace_id:"slack-reply" ~absolute_turn:1

let reply_details ?(turn_outcome = Masc.Keeper_turn_outcome.Visible_reply) ?terminal_stream_scope reply =
  Masc.Keeper_chat_events.Reply_details
    { reply; turn_outcome; turn_ref = answer_turn; terminal_stream_scope }

let run_adapter ?release_reply ?post_approval ?on_visible_reply ?stream_transport ?set_activity_status
    ?session_turn ?now ?mentionable ?extra_mentionable events ~send_plain ~send_blocks =
  Eio_main.run @@ fun _env ->
  let stream = Masc.Keeper_chat_events.create () in
  List.iter (Masc.Keeper_chat_events.publish stream) events;
  (* The turn closes its bus when it returns; the adapter reads to that close. *)
  Masc.Keeper_chat_events.close stream;
  let outcomes = ref [] in
  S.adapter_loop ~keeper_name:feedback_keeper ?mentionable ?extra_mentionable ~events:stream ~send_plain ~send_blocks
    ?stream_transport ?set_activity_status ?session_turn ?now
    ?release_reply ?post_approval ?on_visible_reply
    ~on_send_result:(fun result -> outcomes := result :: !outcomes)
    ();
  List.rev !outcomes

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
          ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval
          "assistant preface that must not survive"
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
      (contains (json_string block) "승인 대기")
  | _ -> fail "status must produce exactly one Slack block send"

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

let session_status_name = function
  | Masc.Keeper_chat_slack_post.Session_processing -> "processing"
  | Masc.Keeper_chat_slack_post.Session_active -> "active"
  | Masc.Keeper_chat_slack_post.Session_suspended -> "suspended"
  | Masc.Keeper_chat_slack_post.Session_closed -> "closed"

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

let disposition_testable =
  testable
    (fun fmt disposition ->
      Format.pp_print_string fmt
        (Tool_result.failure_effect_disposition_to_string disposition))
    ( = )

(* Slack answers logical refusals with HTTP 200 and [{ok:false,error}]
   (Slack_rest_client), so a refused post never happened.
   Keeper_tools_agent_core_handler skips mark_terminal_effect_failed on
   Proven_pre_effect, so this mapping is what keeps an invalid_blocks refusal
   correctable inside the provider turn instead of ending it. *)
let test_slack_api_refusal_is_proven_pre_effect () =
  check disposition_testable "invalid_blocks"
    Tool_result.Proven_pre_effect
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Slack_rest_client.refusal_of_code "invalid_blocks"))

let test_unproven_slack_failures_stay_unknown () =
  let unknown = Tool_result.Effect_outcome_unknown in
  check disposition_testable "network"
    unknown
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Masc.Keeper_chat_slack_post.Network
          (Masc_http_client.Request_failed
             (Masc_http_client.Pool.Exchange_failed "connection reset"))));
  check disposition_testable "http status"
    unknown
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Masc.Keeper_chat_slack_post.Http_status { code = 503; body = "" }));
  check disposition_testable "other"
    unknown
    (Masc.Keeper_chat_slack_post.effect_disposition
       (Masc.Keeper_chat_slack_post.Other "ok=true but missing 'ts'"));
  (* Slack says only these two codes may leave a call partly applied. *)
  List.iter
    (fun error ->
      check disposition_testable error unknown
        (Masc.Keeper_chat_slack_post.effect_disposition
           (Slack_rest_client.refusal_of_code error)))
    [ "fatal_error"; "internal_error" ]

(* RFC a-keeper-answers-slack-with-rich-blocks-and-files §3.1: the Keeper
   reads which block Slack refused and why. The body is Slack's answer to an
   [alert] block in a chat.postMessage, measured 2026-12-14. *)
let test_slack_refusal_carries_slack_reason () =
  let sentence =
    "[ERROR] Block type is not supported in this container [json-pointer:/blocks/0]"
  in
  let refusal body =
    match Gate_rest_json.parse ~context:"test" body with
    | Ok json -> Slack_rest_client.refusal_of_answer json
    | Error message -> Alcotest.fail message
  in
  let measured =
    refusal
      (Printf.sprintf
         {|{"ok":false,"error":"invalid_blocks","response_metadata":{"messages":[%S]}}|}
         sentence)
  in
  (match measured with
   | Masc.Keeper_chat_slack_post.Slack_api { error; messages; outcome = _ } ->
     check string "code" "invalid_blocks" error;
     check (list string) "Slack's sentences" [ sentence ] messages
   | Masc.Keeper_chat_slack_post.Delivery_withdrawn | Network _ | Http_status _ | Other _ ->
     fail "a Slack refusal is Slack_api");
  check bool "the Keeper reads Slack's sentence" true
    (List.mem sentence
       (String.split_on_char '\n' (Masc.Keeper_chat_slack_post.keeper_reason measured)));
  check bool "the log line stays one line" false
    (String.contains (Format.asprintf "%a" Masc.Keeper_chat_slack_post.pp_error measured) '\n');
  match refusal {|{"ok":false,"error":"invalid_blocks"}|} with
  | Masc.Keeper_chat_slack_post.Slack_api { messages; _ } ->
    check (list string) "no sentences" [] messages
  | Masc.Keeper_chat_slack_post.Delivery_withdrawn | Network _ | Http_status _ | Other _ ->
    fail "a Slack refusal is Slack_api"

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
        { S.start_stream =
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

(* RFC §8 step 4 + Layer 5 live streaming: pre-tool narration streams live
   while open and is discarded (stop + delete) the moment each tool call
   starts, carrying completed cards onto the replacement plan stream so zero
   narration survives in the final message. *)
let test_three_tool_calls_end_as_three_cards_above_the_answer () =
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
          ]))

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
        let wire = S.build_message_body ~channel:"C1" ~content ~blocks () in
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
    (fallback = S.escape_mrkdwn_text near_limit)

let test_post_escapes_do_not_displace_an_answer () =
  let answer = String.make 8_001 '&' ^ "The last sentence." in
  let markdown, fallback = posted_answer answer in
  check bool "all pages preserve the original Markdown" true (markdown = answer);
  check bool "all pages preserve the complete accessible answer" true
    (fallback = S.escape_mrkdwn_text answer)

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
    (String.ends_with ~suffix:(S.escape_mrkdwn_text paragraph) fallback)

let table_of_values values =
  String.concat "\n" ("| 코드 |" :: "| --- |" :: List.map (fun s -> "| " ^ s ^ " |") values)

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
          let wire = S.build_message_body ~channel:"C-table" ~content ~blocks () in
          bodies := Yojson.Safe.from_string wire :: !bodies;
          Ok ())
    in
    check bool "the reply settled" true (outcomes = [Ok ()]);
    check int "one post per table page" (List.length expected_pages) (List.length !bodies);
    List.iter2 (fun rows body ->
      check string "every value is in the accessible fallback"
        (S.escape_mrkdwn_text (table_of_values rows)) (body |> member "text" |> to_string);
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

let preview_clock () =
  let step = Env_config_runtime.Transport.connector_preview_interval_sec () +. 1. in
  let tick = ref 0. in
  fun () -> tick := !tick +. step; !tick
;;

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
        { S.start_stream = (fun ~chunks:_ ->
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
      S.adapter_loop ~keeper_name:feedback_keeper ~events ~stream_transport ~begin_post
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
       (tool_call 0 "Read" @ [ reply_details "Done."; run_finished ]))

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
    (!posted = [[S.link_block_json ~url:"https://example.com" ~title:"example" ~description:None]]);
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
        { S.start_stream = (fun ~chunks:_ -> Ok "draft")
        ; append_stream = (fun ~ts:_ ~chunks:_ -> Error Slack_chat_stream.Not_in_streaming_state)
        ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ -> Ok ())
        ; delete_stream = (fun ~ts:_ -> expired := true; deleted)
        }
      in
      let begin_post on_post =
        if !expired then interrupt_post `Wait ~notify on_post
        else on_post Slack_rest_client.In_flight
      in
      S.adapter_loop ~keeper_name:feedback_keeper ~events ~stream_transport ~begin_post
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
      { S.start_stream = (fun ~chunks:_ -> observed := ["UNEW"]; Ok "draft")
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
    S.adapter_loop ~keeper_name:feedback_keeper ~events ~stream_transport ~begin_post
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
          { attachment_id = "unavailable"; role = Attachment_assistant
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
       S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
         ~stream_transport:
           { S.start_stream =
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
          { tool_call_id = "tc-1"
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
          { tool_call_id = "tc-2"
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
          { tool_call_id = "tc-3"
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
    S.build_session_status_body ~channel:"D123" ~thread_ts:"1710000000.000001"
      ~title:"오늘 배포 체크" ~status:Masc.Keeper_chat_slack_post.Session_processing ()
  in
  check bool "setStatus body includes optional title on session creation" true
    (contains status_with_title "\"status\":\"processing\""
     && contains status_with_title "\"title\":\"오늘 배포 체크\"");
  let status_without_title =
    S.build_session_status_body ~channel:"D123" ~thread_ts:"1710000000.000001"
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
   | None -> fail "expected truncated Hangul title");
  let prompts_body =
    Slack_chat_stream.For_testing.build_set_suggested_prompts_body ~channel_id:"D123"
      ~title:"무엇을 도와드릴까요?"
      ~prompts:
        [ { title = "요약"; message = "최근 대화를 요약해줘" }
        ; { title = "  "; message = "blank title dropped" }
        ; { title = "이슈"; message = "열린 이슈를 정리해줘" }
        ; { title = "배포"; message = "배포 체크리스트 확인해줘" }
        ; { title = "리뷰"; message = "PR 리뷰해줘" }
        ; { title = "초과"; message = "5번째는 잘린다" }
        ]
      ()
    |> Yojson.Safe.to_string
  in
  check bool "suggested prompts encodes channel_id and title" true
    (contains prompts_body "\"channel_id\":\"D123\""
     && contains prompts_body "\"title\":\"무엇을 도와드릴까요?\"");
  check bool "suggested prompts omits thread_ts per agent_view docs" false
    (contains prompts_body "\"thread_ts\"");
  check bool "suggested prompts drops blank entries and caps at 4" true
    (contains prompts_body "PR 리뷰해줘"
     && not (contains prompts_body "blank title dropped")
     && not (contains prompts_body "5번째는 잘린다"))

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
             { tool_call_id = "Bash-call"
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
    { tool_call_id = id; approval_id = "ap-" ^ id; tool_call_name = "Edit"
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
      { S.start_stream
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
         S.adapter_loop ~keeper_name:feedback_keeper ~session_turn ~events ~stream_transport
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

(* Layer 5: once start_stream fails after narration replacement (stream becomes
   Unavailable), a subsequent Event_error delivers via send_plain directly
   without retrying start_stream. *)
let test_unavailable_stream_error_notice_goes_plain_without_restarting () =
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
    (stream_calls_of_run ~start
       (tool_call 0 "Read"
        @ [ said 1 "Narration "
          ; tool_started 1 "Grep"
          ; Masc.Keeper_chat_events.event_error "boom"
          ]));
  check int "start_stream not retried after becoming Unavailable" 2 !starts

let test_fifty_card_rollover_preserves_suspended_status_and_syncs_activity () =
  let tool scope =
    let name = Printf.sprintf "t%d" scope in
    [ tool_started scope name; tool_result scope name ]
  in
  let approval_requested ~call_id ~approval_id =
    Masc.Keeper_chat_events.Tool_approval_requested
      { tool_call_id = call_id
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
          { S.start_stream =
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
    (S.task_display_mode_of_chunks [ sample_task ]
     = Some Slack_chat_stream.Task_display_plan);
  check bool "mixed markdown and task card selects Task_display_plan" true
    (S.task_display_mode_of_chunks
       [ Slack_chat_stream.Markdown_text "hi"; sample_task ]
     = Some Slack_chat_stream.Task_display_plan);
  check bool "markdown-only stream omits task_display_mode" true
    (S.task_display_mode_of_chunks [ Slack_chat_stream.Markdown_text "hi" ]
     = None);
  check bool "empty chunk list omits task_display_mode" true
    (S.task_display_mode_of_chunks [] = None);
  let sent_status_calls = ref [] in
  let set_activity_status =
    S.make_initial_title_status_sender ~initial_session_title:"배포 현황 정리"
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
          { tool_call_id = "tc-t1"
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
    S.make_initial_title_status_sender ~initial_session_title:"첫 질문"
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

(* Of the files a tool call named, what the model made goes with the reply; a
   capture and the asker's own upload stay behind. *)
let accept_files record ~on_sharing files =
  on_sharing Slack_rest_client.In_flight;
  Ok (List.mapi (fun i (spec : Slack_rest_client.upload_file_spec) ->
    record spec;
    Printf.sprintf "F%d" (i + 1)) files)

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
    ignore (A.mark_timed_out ~now:1. ~ttl_sec:10. ~approval_id);
    Option.get (A.find_prompt ~now:2. ~approval_id)
  in
  let claim prompt =
    A.claim_slack_settlement ~prompt ~actor:"U123" ~outcome_label:"approved"
  in
  Fun.protect ~finally:(fun () -> A.remove_prompt ~approval_id) (fun () ->
    let old = register 'a' in
    let current = register 'b' in
    check bool "a stale lookup cannot claim its replacement" false (claim old);
    check bool "the replacement remains available" true (claim current);
    let racing = register 'a' in
    ignore (A.mark_timed_out ~now:1. ~ttl_sec:10. ~approval_id);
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
      (Option.is_none (A.mark_timed_out ~now:2. ~ttl_sec:10. ~approval_id));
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
    let gate = Gate.create ~registry ~late_approvals ~clock ~keeper_name ~base_path
        ~origin ~publish ~redact_text:Fun.id ~timeout_sec in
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
  S.adapter_loop ~keeper_name ~events ~base_path ~approval_registry:registry
    ~stream_transport:{
      S.start_stream = (fun ~chunks -> record chunks; Ok "s1");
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
      S.approval_poster ~keeper_name ~clock ~token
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

let test_tool_approval_prompt_post_and_settle_updates_message () =
  let posted = ref [] in
  let updated = ref [] in
  let statuses = ref [] in
  let approval_req =
    Masc.Keeper_chat_events.Tool_approval_requested
      { tool_call_id = "tc-10"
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
  S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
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
      { tool_call_id = "tc-10-c"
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
       S.adapter_loop ~keeper_name:feedback_keeper ~events:claimed_stream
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
  (* On Timed_out, Keeper_chat_slack removes buttons and retains the prompt in
     Timed_out_pending_late for Keeper_late_approval.ttl_sec so a racing late
     Slack click remains verifiable. *)
  let timeout_updates = ref [] in
  let timeout_stream = Masc.Keeper_chat_events.create () in
  let timeout_id = "ap-10-timeout" in
  List.iter (Masc.Keeper_chat_events.publish timeout_stream)
    [ Masc.Keeper_chat_events.Run_started { run_id = "run-ap-t"; thread_id = "t" }
    ; Masc.Keeper_chat_events.Tool_approval_requested
        { tool_call_id = "tc-10-t"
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
       S.adapter_loop ~keeper_name:feedback_keeper ~events:timeout_stream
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
         ~now:(fun () -> 2000.0)
         ();
       check int "timeout removes buttons via chat.update" 1
         (List.length !timeout_updates);
       (match
          Slack_tool_approval.find_prompt ~now:2050.0 ~approval_id:timeout_id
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
       check bool "timed-out prompt expires after ttl_sec" true
         (Option.is_none
            (Slack_tool_approval.find_prompt
               ~now:(2000.0 +. Masc.Keeper_late_approval.ttl_sec +. 1.0)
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
        { tool_call_id = "tc-rate-limit"; approval_id; tool_call_name = "keeper_shell"
        ; args = "{}"; question = "Allow?"; because = "policy" }
    ; E.Run_finished { run_id = "approval-rate-limit" } ];
  E.close stream;
  S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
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
      { tool_call_id = "tc-" ^ id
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
    S.adapter_loop ~keeper_name:feedback_keeper ~events ~approval_channel_id:session_channel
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
    S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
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
      S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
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
       S.adapter_loop ~keeper_name:feedback_keeper ~events:stream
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
              { attachment_id = meta.id
              ; role = Masc.Keeper_chat_events.Attachment_tool
              ; tool_call_id = Some "tc-1"
              ; caption = None
              }))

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
    { S.start_stream = (fun ~chunks:_ -> Ok "draft")
    ; append_stream = (fun ~ts:_ ~chunks:_ -> Ok ())
    ; stop_stream = (fun ~wait:_ ~ts:_ ~chunks:_ ~blocks:_ ~session_status:_ ->
        if stop_refused then Error (Slack_chat_stream.Rate_limited {retry_after_sec=None})
        else Ok ())
    ; delete_stream = (fun ~ts:_ -> Error lost) }
  in
  S.adapter_loop ~keeper_name:feedback_keeper ~events:bus ~base_path ~stream_transport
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
      { attachment_id = "unavailable"; role = Attachment_assistant
      ; tool_call_id = None; caption = None } in
  cleanup_after_media ~file_count:1 ~successful:false ~stop_refused:false
    ~receipt:[None, Error Connector_laws.Possibly_visible]
    (fun picture -> [picture;missing;no_text])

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

let () =
  run "keeper_chat_slack"
    [
      ( "effect-disposition"
      , [ test_case "Slack refusal proves no post" `Quick
            test_slack_api_refusal_is_proven_pre_effect
        ; test_case "unproven failures stay unknown" `Quick
            test_unproven_slack_failures_stay_unknown
        ; test_case "Slack refusal carries Slack's reason" `Quick
            test_slack_refusal_carries_slack_reason
        ] )
    ; ( "block-rendering"
      , [ test_case "link block renders section" `Quick test_link_block_renders_section
        ; test_case "escapes mrkdwn control chars" `Quick
            test_escape_mrkdwn_control_chars
        ; test_case "link block escapes mrkdwn fields" `Quick
            test_link_block_escapes_mrkdwn_fields
        ; test_case "image block renders image" `Quick test_image_block_renders_image
        ; test_case "truncate keeps utf8 boundary" `Quick
            test_truncate_to_limit_keeps_utf8_boundary
        ; test_case "block limit adds visible omission notice" `Quick
            test_limit_blocks_adds_visible_omission_notice
        ] )
    ; ( "content-blocks"
      , [ test_case "plain text uses native markdown" `Quick
            test_content_blocks_use_native_markdown_for_plain_text
        ; test_case "keeps only mentions of mentionable people" `Quick
            test_content_blocks_keep_only_mentions_of_mentionable_people
        ; test_case "table cells use the same mention rules as prose" `Quick
            test_table_cells_use_the_same_mention_rules_as_prose
        ; test_case "keeps strict subteam mentions" `Quick
            test_content_blocks_keep_strict_subteam_mentions
        ; test_case "detects markdown image" `Quick
            test_content_blocks_detects_markdown_image
        ; test_case "detects code fences" `Quick
            test_content_blocks_detects_code
        ; test_case "detects mermaid blocks" `Quick
            test_content_blocks_detects_mermaid
        ; test_case "detects bare image URL" `Quick
            test_content_blocks_detects_bare_image_url
        ; test_case "detects link" `Quick test_content_blocks_detects_link
        ; test_case "draw a chart after the text" `Quick
            test_content_blocks_draw_a_chart_after_the_text
        ; test_case "chart labels cannot mention a reader" `Quick
            test_chart_descriptions_do_not_mention_people
        ; test_case "mixed content" `Quick test_content_blocks_mixed_content
        ; test_case "redacts text-derived image secrets" `Quick
            test_content_blocks_redacts_text_derived_image_secrets
        ; test_case "credential URL gets no image block" `Quick
            test_content_blocks_keeps_standard_markdown_contract_for_credential_url
        ; test_case "final delivery merges text and event blocks" `Quick
            test_final_message_blocks_merges_text_and_event_blocks
        ; test_case "stable mentions are visible" `Quick
            test_message_blocks_render_visible_stable_mentions
        ] )
    ; ( "terminal-receipt"
      , [ test_case "terminal success settles once" `Quick
            test_adapter_terminal_success_once
        ; test_case "runtime retry drops stale text" `Quick
            test_runtime_attempt_discards_unfinished_text
        ; test_case "the turn's answer is delivered, not its responses" `Quick
            test_the_turns_answer_is_delivered_not_its_responses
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
    ; ( "stream"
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
        ; test_case "expired text retains its acknowledged prefix" `Quick test_expired_text_receipt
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
        ; test_case "awaiting approval suspends the Slack agent session" `Quick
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
        ; test_case "tool approval posts interactive buttons and updates on settlement" `Quick
            test_tool_approval_prompt_post_and_settle_updates_message
        ; test_case "a replaced prompt cannot be claimed after authorization" `Quick
            test_replaced_approval_prompt_cannot_be_claimed
        ; test_case "rate-limited private approvals drop the prompt without retry" `Quick
            test_approval_rate_limit_releases_prompt_without_retry
        ; test_case "stale tool approval buttons are cleared on error, close, restart, and interrupt" `Quick
            test_tool_approval_stale_buttons_cleared_on_error_close_restart_and_interrupt
        ; test_case "Slack respects per-method Retry-After" `Quick test_live_text_waits_for_append_budget
        ; test_case "live Text_delta streaming coalesces and appends suffix" `Quick
            test_live_text_delta_streaming_coalesces_and_appends_suffix
        ; test_case "diverged final reply replaces live stream cleanly" `Quick
            test_live_text_divergence_replaces_stream_cleanly
        ; test_case "Native_tool_start discards streamed narration" `Quick
            test_native_tool_start_discards_streamed_narration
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
        ; test_case "Unavailable stream delivers error notice plainly without restarting" `Quick
            test_unavailable_stream_error_notice_goes_plain_without_restarting
        ] )
    ; ( "thread-routing"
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
