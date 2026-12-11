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

let test_public_voice_audio_url_uses_base_url () =
  let url = S.public_voice_audio_url ~base_url:"https://chat.example.com" "tok123" in
  check string "audio URL"
    "https://chat.example.com/api/v1/voice/audio/tok123" url

let test_public_voice_audio_url_strips_trailing_slash () =
  let url =
    S.public_voice_audio_url ~base_url:"https://chat.example.com/" "tok123"
  in
  check string "audio URL"
    "https://chat.example.com/api/v1/voice/audio/tok123" url

(* No [Unix.unsetenv] exists in the stdlib, so a variable this helper found
   absent is restored to "" -- which [Env_config_core.trim_opt] reads as
   absent, the state the rest of the file expects. *)
let with_base_url value f =
  let key = "MASC_HTTP_BASE_URL" in
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value previous ~default:""))
    f

(* The argument and the env fallback name the same server, so the link must
   not depend on which branch resolved it. Before #30476 this file folded the
   argument and took the env value verbatim. *)
let test_public_voice_audio_url_agrees_with_the_env_fallback () =
  let base = "http://0.0.0.0:8935" in
  let from_argument = S.public_voice_audio_url ~base_url:base "tok" in
  let from_env =
    with_base_url base (fun () -> S.public_voice_audio_url "tok")
  in
  check string "a wildcard is not a link anyone can open"
    "http://127.0.0.1:8935/api/v1/voice/audio/tok" from_argument;
  check string "both branches build the same link" from_argument from_env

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

let test_audio_block_renders_voice_link () =
  let json =
    S.audio_block_json ~base_url:(Some "https://chat.example.com") ~token:"tok456"
      ~message_text:"hello"
  in
  let s = json_string json in
  check bool "type section" true (contains s "\"type\":\"section\"");
  check bool "voice link" true
    (contains s "<https://chat.example.com/api/v1/voice/audio/tok456|Voice message>");
  check bool "message text" true (contains s "hello")

let test_audio_block_escapes_message_text () =
  let json =
    S.audio_block_json ~base_url:(Some "https://chat.example.com") ~token:"tok456"
      ~message_text:"<@U123> & done"
  in
  let s = json_string json in
  check bool "raw mention removed" false (contains s "<@U123>");
  check bool "message escaped" true (contains s "&lt;@U123&gt; &amp; done")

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
    S.message_blocks_of_text ~mention_user_ids:[ "U060QL6SV1V" ]
      "**PR report** raw <@U_UNTRUSTED>"
  in
  check int "mention plus markdown" 2 (List.length blocks);
  let mention = json_string (List.hd blocks) in
  check bool "Slack wire mention remains visible" true
    (contains mention "<@U060QL6SV1V>");
  let markdown = json_string (List.nth blocks 1) in
  check bool "report uses native markdown" true
    (contains markdown "**PR report**");
  check bool "raw mention syntax is escaped" false
    (contains markdown "<@U_UNTRUSTED>")

let reply_details ?(turn_outcome = Masc.Keeper_turn_outcome.Visible_reply) reply =
  Masc.Keeper_chat_events.Reply_details
    { reply
    ; turn_outcome
    ; turn_ref = Ids.Turn_ref.make ~trace_id:"slack-reply" ~absolute_turn:1
    ; terminal_stream_scope = None
    }

let run_adapter ?streaming_transport ?now ?sleep
    ?set_activity_status events ~send_plain ~send_blocks =
  Eio_main.run @@ fun _env ->
  let stream = Masc.Keeper_chat_events.create () in
  List.iter (Masc.Keeper_chat_events.publish stream) events;
  (* The turn closes its bus when it returns; the adapter reads to that close. *)
  Masc.Keeper_chat_events.close stream;
  let outcomes = ref [] in
  S.adapter_loop ~events:stream ~send_plain ~send_blocks
    ?streaming_transport ?now ?sleep
    ?set_activity_status
    ~on_send_result:(fun result -> outcomes := result :: !outcomes)
    ();
  List.rev !outcomes

let test_adapter_streams_one_edited_reply () =
  let posts = ref [] in
  let stream_edits = ref [] in
  let final_edits = ref [] in
  let clock = ref 0.0 in
  let now () =
    let current = !clock in
    clock := current +. 4.0;
    current
  in
  let outcomes =
    run_adapter
      ~now
      ~streaming_transport:
        { S.post_stream =
            (fun ~content ->
              posts := content :: !posts;
              Ok "slack-message-1")
        ; edit_stream =
            (fun ~message_id ~content ->
              check string "stream message identity" "slack-message-1" message_id;
              stream_edits := content :: !stream_edits;
              Ok ())
        ; edit_blocks =
            (fun ~message_id ~content ~blocks ->
              check string "final message identity" "slack-message-1" message_id;
              final_edits := (content, blocks) :: !final_edits;
              Ok ())
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "successful streaming reply must not be deleted")
        }
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-stream"; thread_id = "thread-stream" }
      ; Masc.Keeper_chat_events.Text_delta {text="hello "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="world "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-stream" }
      ]
      ~send_plain:(fun ~content:_ -> fail "streaming success needs no side message")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        fail "streaming success must finalize the accepted message")
  in
  check bool "terminal callback succeeds" true (outcomes = [ Ok () ]);
  check (list string) "one initial Slack post" [ "hello " ] (List.rev !posts);
  check (list string)
    "rate-limited incremental edit"
    [ "hello world " ]
    (List.rev !stream_edits);
  (match List.rev !final_edits with
   | [ (content, [ block ]) ] ->
     check string "final rich edit keeps complete text" "hello world " content;
     check bool "final rich edit adds native markdown" true
       (contains (json_string block) "\"type\":\"markdown\"")
   | _ -> fail "streamed reply must receive one terminal rich edit")
;;

let test_adapter_stream_error_edits_accepted_reply () =
  let error_edits = ref [] in
  let outcomes =
    run_adapter
      ~streaming_transport:
        { S.post_stream = (fun ~content:_ -> Ok "slack-message-error")
        ; edit_stream =
            (fun ~message_id ~content ->
              error_edits := (message_id, content) :: !error_edits;
              Ok ())
        ; edit_blocks =
            (fun ~message_id:_ ~content:_ ~blocks:_ ->
              fail "failed run must not use the success finalizer")
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "failed run must not delete its error reply")
        }
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-error"; thread_id = "thread-error" }
      ; Masc.Keeper_chat_events.Text_delta {text="partial "; response=Server_text}
      ; Masc.Keeper_chat_events.Event_error { message = "tool failed" }
      ]
      ~send_plain:(fun ~content:_ ->
        fail "streaming error must replace the accepted reply")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        fail "streaming error must not create a second reply")
  in
  check bool "error callback succeeds" true (outcomes = [ Ok () ]);
  check (list (pair string string)) "same reply becomes terminal error"
    [ "slack-message-error", "Keeper error: The Keeper turn failed." ]
    (List.rev !error_edits)
;;

let test_adapter_terminal_success_once () =
  let sends = ref [] in
  let outcomes =
    run_adapter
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
  check int "one terminal callback" 1 (List.length outcomes);
  check bool "terminal callback succeeds" true (outcomes = [ Ok () ]);
  check (list (pair string string)) "one final blocks send"
    [ "blocks", "done" ] (List.rev !sends)

let test_runtime_attempt_discards_unfinished_text_and_keeps_tool_trail () =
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
      check bool "fresh attempt text is delivered" true (contains content "fresh");
      check bool "prior tool evidence is retained" true (contains content "Read")
  | sent -> failf "expected one final Slack send, got %d" (List.length sent)

let test_response_owner_survives_stream_and_retry () =
  let response generation scope =
    Masc.Keeper_chat_events.Observed_response
      {response_generation=generation; response_scope=scope} in
  let finals = ref [] in
  let posts = ref [] in
  let edits = ref [] in
  (* Four seconds pass between reads of the clock, past Slack's interval, so
     every change the adapter admits is edited in; a stale delta that got
     through would be. *)
  let clock = ref 0. in
  let outcomes =
    run_adapter ~now:(fun () -> clock := !clock +. 4.; !clock) ~sleep:(fun _ -> ())
      ~streaming_transport:
        { S.post_stream = (fun ~content -> posts := content :: !posts; Ok "stream-message")
        ; edit_stream = (fun ~message_id:_ ~content -> edits := content :: !edits; Ok ())
        ; edit_blocks =
            (fun ~message_id:_ ~content ~blocks:_ ->
              finals := content :: !finals;
              Ok ())
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "the streamed message must not be deleted")
        }
      [ Masc.Keeper_chat_events.Run_started {run_id="run-owner";thread_id="thread-owner"}
      ; Masc.Keeper_chat_events.Text_delta {text="old ";response=response 1 1}
      ; Masc.Keeper_chat_events.Text_delta {text="newer ";response=response 1 2}
      ; Masc.Keeper_chat_events.Agent_core_runtime_attempt_started
          {runtime_id=Some "next-runtime";attempt_index=Some 1}
      ; Masc.Keeper_chat_events.Text_delta {text="late ";response=response 1 2}
      ; Masc.Keeper_chat_events.Text_delta {text="fresh";response=response 2 0}
      ; reply_details "fresh"
      ; Masc.Keeper_chat_events.Run_finished {run_id="run-owner"}
      ]
      ~send_plain:(fun ~content:_ -> fail "the streamed message must be edited")
      ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "the streamed message must be edited") in
  check bool "streaming settles successfully" true (outcomes = [Ok ()]);
  check (list string) "the first response opens the draft" ["old "] (List.rev !posts);
  check (list string) "retired response bytes are never edited in" ["newer "]
    (List.rev !edits);
  check (list string) "the answer is the final edit" ["fresh"] (List.rev !finals);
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
  (* #57193: the responses are not joined; the turn's answer is delivered. *)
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
        Error (Masc.Keeper_chat_slack.Other "final send failed"))
  in
  match outcomes with
  | [ Error (Masc.Keeper_chat_slack.Other message) ] ->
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
  let sends = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Agent_core_stream_protocol_error protocol_error
      ; Masc.Keeper_chat_events.Event_error { message = diagnostic }
      ]
      ~send_plain:(fun ~content -> sends := content :: !sends; Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ -> fail "diagnostics need no blocks")
  in
  check bool "terminal error delivery settles once" true (outcomes = [ Ok () ]);
  check (list string) "typed public diagnostic and fixed terminal message"
    [ "Keeper stream protocol: media_persist_failed | index=7 | tool_call_id=actual-tool-call | The stream event could not be used. | raw_bytes=19"
    ; "Keeper error: The Keeper turn failed."
    ] (List.rev !sends);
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
      ; Masc.Keeper_chat_events.Event_error
          { message = "published after the terminal" }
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
  S.adapter_loop ~events:stream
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
  | [ Error (Masc.Keeper_chat_slack.Other message) ] ->
    check bool "the settlement names the missing terminal" true
      (contains message "without a terminal event")
  | _ -> fail "a closed bus must settle exactly once with an error"

let test_adapter_empty_terminal_settles_ok () =
  let sends = ref 0 in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_finished { run_id = "run-empty" } ]
      ~send_plain:(fun ~content:_ ->
        incr sends;
        Ok ())
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        incr sends;
        Ok ())
  in
  check int "empty terminal makes no Slack call" 0 !sends;
  check bool "empty terminal settles Ok ()" true (outcomes = [ Ok () ])

let test_runtime_attempt_discards_failed_attempt_blocks_and_run_started_cleans_stream () =
  let deleted = ref [] in
  let sent_blocks = ref [] in
  let outcomes =
    run_adapter
      ~streaming_transport:
        { S.post_stream = (fun ~content:_ -> Ok "slack-stale-draft")
        ; edit_stream = (fun ~message_id:_ ~content:_ -> Ok ())
        ; edit_blocks =
            (fun ~message_id:_ ~content ~blocks ->
              sent_blocks := (content, blocks) :: !sent_blocks;
              Ok ())
        ; delete_stream =
            (fun ~message_id ->
              deleted := message_id :: !deleted;
              Ok ())
        }
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-prior"; thread_id = "thread-prior" }
      ; Masc.Keeper_chat_events.Text_delta
          { text = "abandoned "; response = Server_text }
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
      ]
      ~send_plain:(fun ~content:_ -> fail "final reply uses block delivery")
      ~send_blocks:(fun ~content ~blocks ->
        sent_blocks := (content, blocks) :: !sent_blocks;
        Ok ())
  in
  check bool "failover run settles Ok ()" true (outcomes = [ Ok () ]);
  check (list string) "Run_started deletes prior live stream draft"
    [ "slack-stale-draft" ] (List.rev !deleted);
  match List.rev !sent_blocks with
  | [ (content, blocks) ] ->
    check string "failover text delivered" "clean failover" content;
    check bool "failed attempt blocks do not leak into failover message" false
      (List.exists
         (fun block -> contains (json_string block) "stale.example.com")
         blocks)
  | _ -> fail "expected exactly one final block delivery"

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

let test_completed_external_effect_deletes_streamed_draft () =
  let deleted = ref [] in
  let outcomes =
    run_adapter
      ~streaming_transport:
        { S.post_stream = (fun ~content:_ -> Ok "slack-draft")
        ; edit_stream = (fun ~message_id:_ ~content:_ -> Ok ())
        ; edit_blocks =
            (fun ~message_id:_ ~content:_ ~blocks:_ ->
              fail "external effect must not finalize the streamed draft")
        ; delete_stream =
            (fun ~message_id ->
              deleted := message_id :: !deleted;
              Ok ())
        }
      [ Masc.Keeper_chat_events.Text_delta
          { text = "partial "
          ; response =
              Masc.Keeper_chat_events.Observed_response
                { response_generation = 1; response_scope = 0 }
          }
      ; reply_details
          ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled ""
      ; Masc.Keeper_chat_events.External_effect_completed
          { target =
              Masc.Keeper_surface_post.Delivered_to_slack
                { channel_id = "C-effect"; thread_ts = None }
          }
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-effect-draft" }
      ]
      ~send_plain:(fun ~content:_ -> fail "external effect needs no side message")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        fail "external effect needs no final message")
  in
  check (list string) "streamed draft deleted once" [ "slack-draft" ]
    (List.rev !deleted);
  check bool "draft cleanup settles the receipt" true (outcomes = [ Ok () ])

let test_terminal_edit_waits_for_slack_interval () =
  let clock = ref 0.0 in
  let sleeps = ref [] in
  let edits = ref [] in
  let final_edits = ref [] in
  let outcomes =
    run_adapter
      ~now:(fun () -> !clock)
      ~sleep:(fun seconds ->
        sleeps := seconds :: !sleeps;
        clock := !clock +. seconds)
      ~streaming_transport:
        { S.post_stream = (fun ~content:_ -> Ok "slack-paced")
        ; edit_stream =
            (fun ~message_id ~content ->
              edits := (message_id, content) :: !edits;
              Ok ())
        ; edit_blocks =
            (fun ~message_id ~content ~blocks ->
              final_edits := (message_id, content, blocks) :: !final_edits;
              Ok ())
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "successful streaming reply must not be deleted")
        }
      [ Masc.Keeper_chat_events.Text_delta {text="hello "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="world"; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-paced" }
      ]
      ~send_plain:(fun ~content:_ -> fail "streaming success needs no side message")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        fail "streaming success must not create a second message")
  in
  check (list (float 0.0001)) "terminal edit sleeps for remaining interval"
    [ 3.0 ] (List.rev !sleeps);
  check (list (pair string string)) "the reply is settled once, at the run end"
    [] (List.rev !edits);
  (match List.rev !final_edits with
   | [ (message_id, content, [ block ]) ] ->
     check string "rich edit keeps accepted message" "slack-paced" message_id;
     check string "rich edit keeps complete content" "hello world" content;
     check bool "rich edit carries markdown block" true
       (contains (json_string block) "\"type\":\"markdown\"")
   | _ -> fail "terminal delivery must add one rich edit");
  check bool "paced delivery settles successfully" true (outcomes = [ Ok () ])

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
    (body |> member "thread_ts" |> to_string)

let session_status_name = function
  | Masc.Keeper_chat_slack.Session_processing -> "processing"
  | Masc.Keeper_chat_slack.Session_active -> "active"

let test_native_activity_failure_does_not_affect_delivery () =
  let statuses = ref [] in
  let sends = ref [] in
  let outcomes =
    run_adapter
      ~set_activity_status:(fun ~status ->
        statuses := status :: !statuses;
        Error (Masc.Keeper_chat_slack.Slack_api { error = "missing_scope" }))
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
  (* The trail names the call the turn made. Tool_context_block's summaries are
     a different thing and stay off the channel -- that is the property this
     case exists to hold, so it is now checked for itself rather than implied
     by the reply being bare. *)
  check (list string) "the reply carries the call's name"
    [ "final\n```\n\xe2\x94\x94 keeper_surface_post\n```" ]
    (List.rev !sends);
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
       S.adapter_loop ~events:stream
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
    (Masc.Keeper_chat_slack.effect_disposition
       (Masc.Keeper_chat_slack.Slack_api { error = "invalid_blocks" }))

let test_unproven_slack_failures_stay_unknown () =
  let unknown = Tool_result.Effect_outcome_unknown in
  check disposition_testable "network"
    unknown
    (Masc.Keeper_chat_slack.effect_disposition
       (Masc.Keeper_chat_slack.Network "connection reset"));
  check disposition_testable "http status"
    unknown
    (Masc.Keeper_chat_slack.effect_disposition
       (Masc.Keeper_chat_slack.Http_status { code = 503; body = "" }));
  check disposition_testable "other"
    unknown
    (Masc.Keeper_chat_slack.effect_disposition
       (Masc.Keeper_chat_slack.Other "ok=true but missing 'ts'"))

(* A failed streaming edit consumed Slack's rate budget just like a
   successful one. Leaving last_edit_time stale let the very next token retry
   immediately, so a 429 window attracted one edit attempt per token. The
   failure must re-arm the throttle. *)
let test_failed_stream_edit_rearms_the_throttle () =
  let times = ref [ 10.0; 13.2; 13.3; 13.4; 16.5; 16.6; 16.7 ] in
  let now () =
    match !times with
    | t :: rest ->
        times := rest;
        t
    | [] -> 16.7
  in
  let edits = ref [] in
  let outcomes =
    run_adapter ~now ~sleep:(fun _ -> ())
      ~streaming_transport:
        { S.post_stream = (fun ~content:_ -> Ok "slack-message-1")
        ; edit_stream =
            (fun ~message_id:_ ~content ->
              edits := content :: !edits;
              Error (Masc.Keeper_chat_slack.Network "rate limited"))
        ; edit_blocks =
            (fun ~message_id:_ ~content:_ ~blocks:_ ->
              Error (Masc.Keeper_chat_slack.Network "rate limited"))
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "a rate-limited reply must not be deleted")
        }
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-throttle"; thread_id = "thread-throttle" }
      ; Masc.Keeper_chat_events.Text_delta {text="a "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="b "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="c "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="d "; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-throttle" }
      ]
      ~send_plain:(fun ~content:_ ->
        fail "a streaming failure needs no side message")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        fail "the accepted streaming message is edited, not replaced")
  in
  check bool "terminal callback reports the failure" true
    (outcomes = [ Error (Masc.Keeper_chat_slack.Network "rate limited") ]);
  check (list string)
    "a failed edit re-arms the throttle: one retry per interval"
    [ "a b "; "a b c d " ]
    (List.rev !edits)

(* A checkpointed turn delivers its status in place of the streamed text, as
   the direct reply path and Discord do. *)
let test_checkpoint_outcome_delivers_its_status () =
  let final_edits = ref [] in
  let outcomes =
    run_adapter
      ~streaming_transport:
        { S.post_stream = (fun ~content:_ -> Ok "slack-message-ckpt")
        ; edit_stream = (fun ~message_id:_ ~content:_ -> Ok ())
        ; edit_blocks =
            (fun ~message_id:_ ~content ~blocks ->
              final_edits := (content, blocks) :: !final_edits;
              Ok ())
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "a checkpointed reply must not be deleted")
        }
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-ckpt"; thread_id = "thread-ckpt" }
      ; Masc.Keeper_chat_events.Text_delta {text="hello "; response=Server_text}
      ; reply_details
          ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint "hello "
      ; Masc.Keeper_chat_events.Status_block
          { kind = Masc.Keeper_chat_blocks.Continuation_checkpoint }
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-ckpt" }
      ]
      ~send_plain:(fun ~content:_ ->
        fail "a checkpoint status needs no side message")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        fail "the accepted streaming message is edited, not replaced")
  in
  check bool "terminal callback succeeds" true (outcomes = [ Ok () ]);
  match List.rev !final_edits with
  | [ (content, [ block ]) ] ->
      check string "the streamed text is cleared" "" content;
      check bool "the checkpoint status is the message" true
        (contains (json_string block) "체크포인트")
  | _ -> fail "a checkpointed reply must receive one terminal rich edit"

(* A failed placeholder POST may still have landed server-side; Slack has no
   idempotency key for chat.postMessage. One bounded retry, then the turn
   degrades to a single final message instead of risking a duplicate. *)
let test_unknown_outcome_post_retries_once_then_degrades () =
  let posts = ref [] in
  let finals = ref [] in
  let outcomes =
    run_adapter
      ~streaming_transport:
        { S.post_stream =
            (fun ~content ->
              posts := content :: !posts;
              Error (Masc.Keeper_chat_slack.Network "connection reset after send"))
        ; edit_stream =
            (fun ~message_id:_ ~content:_ ->
              fail "without a message id there is nothing to edit")
        ; edit_blocks =
            (fun ~message_id:_ ~content:_ ~blocks:_ ->
              fail "without a message id there is nothing to finalize")
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "without a message id there is nothing to delete")
        }
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-post"; thread_id = "thread-post" }
      ; Masc.Keeper_chat_events.Text_delta {text="a "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="b "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="c "; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-post" }
      ]
      ~send_plain:(fun ~content:_ ->
        fail "the final reply uses block delivery")
      ~send_blocks:(fun ~content ~blocks:_ ->
        finals := content :: !finals;
        Ok ())
  in
  check bool "terminal callback succeeds" true (outcomes = [ Ok () ]);
  check (list string) "the placeholder POST is retried at most once"
    [ "a "; "a b " ] (List.rev !posts);
  check (list string) "the reply still arrives as one final message"
    [ "a b c " ] (List.rev !finals)

(* #57193: the channel keeps the turn's answer. These runs use the tags the
   stream bridge gives one runtime attempt: each provider response is its own
   scope, and a tool call starts inside the response that asked for it. *)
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

let run_finished = Masc.Keeper_chat_events.Run_finished { run_id = "run-answer" }

let trail_of name = "```\n\xe2\x94\x94 " ^ name ^ "\n```"

(* Every Slack call of one run, in order. Each [now] is four seconds after the
   last, past Slack's edit interval, so pacing never hides a draft change.
   [settles] is the one settlement the run is expected to make. *)
let slack_calls_of_run ?(tick = 4.) ?(settles = Ok ()) events =
  let calls = ref [] in
  let note call = calls := call :: !calls in
  let clock = ref 0. in
  let outcomes =
    run_adapter
      ~now:(fun () ->
        clock := !clock +. tick;
        !clock)
      ~sleep:(fun seconds -> note (Printf.sprintf "sleep: %.1f" seconds))
      ~streaming_transport:
        { S.post_stream =
            (fun ~content ->
              note ("post: " ^ content);
              Ok "draft")
        ; edit_stream =
            (fun ~message_id ~content ->
              check string "the draft is the edited message" "draft" message_id;
              note ("edit: " ^ content);
              Ok ())
        ; edit_blocks =
            (fun ~message_id ~content ~blocks:_ ->
              check string "the draft is the final message" "draft" message_id;
              note ("final: " ^ content);
              Ok ())
        ; delete_stream =
            (fun ~message_id ->
              note ("delete: " ^ message_id);
              Ok ())
        }
      (Masc.Keeper_chat_events.Run_started
         { run_id = "run-answer"; thread_id = "thread-answer" }
       :: events)
      ~send_plain:(fun ~content ->
        note ("send: " ^ content);
        Ok ())
      ~send_blocks:(fun ~content ~blocks:_ ->
        note ("send blocks: " ^ content);
        Ok ())
  in
  check bool "the run settles once" true (outcomes = [ settles ]);
  List.rev !calls

let read_trail = trail_of "Read"

let test_narration_leaves_when_its_tool_call_starts () =
  check (list string) "only the answer and its trail remain"
    [ "post: Let me read the file first. "
    ; "edit: " ^ read_trail
    ; "edit: The answer is 42. \n" ^ read_trail
    ; "final: The answer is 42.\n" ^ read_trail
    ]
    (slack_calls_of_run
       [ said 0 "Let me read the file first. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "The answer is 42. "
       ; reply_details "The answer is 42."
       ; Masc.Keeper_chat_events.Text_message_end
       ; run_finished
       ])

let test_a_settled_external_effect_deletes_the_draft () =
  check (list string) "the preface is deleted, not edited back"
    [ "post: I'll post it in the thread. "
    ; "edit: " ^ trail_of "keeper_surface_post"
    ; "delete: draft"
    ]
    (slack_calls_of_run
       [ said 0 "I'll post it in the thread. "
       ; tool_started 0 "keeper_surface_post"
       ; tool_ended 0 "keeper_surface_post"
       ; reply_details
           ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled ""
       ; Masc.Keeper_chat_events.External_effect_completed
           { target =
               Masc.Keeper_surface_post.Delivered_to_slack
                 { channel_id = "C-effect"; thread_ts = None }
           }
       ; Masc.Keeper_chat_events.Text_message_end
       ; run_finished
       ])

(* Without text or media the server ends the turn with an error after
   Reply_details; the draft becomes that notice. *)
let test_a_silent_turn_ends_in_the_error_notice () =
  check (list string) "the narration is replaced by the notice"
    [ "post: thinking out loud "; "edit: Keeper error: The Keeper turn failed." ]
    (slack_calls_of_run
       [ said 0 "thinking out loud "
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; Masc.Keeper_chat_events.Event_error { message = "no visible reply" }
       ])

let test_a_run_without_reply_details_deletes_the_draft () =
  check (list string) "a cancelled run leaves no draft"
    [ "post: half an answer "; "delete: draft" ]
    (slack_calls_of_run [ said 0 "half an answer "; run_finished ])

let test_a_tool_only_turn_calls_slack_never () =
  check (list string) "no text, no message" []
    (slack_calls_of_run
       [ tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; run_finished
       ])

let test_blocks_of_a_turn_without_an_answer_still_go_out () =
  check (list string) "the link goes out without text"
    [ "send blocks: " ]
    (slack_calls_of_run
       [ Masc.Keeper_chat_events.Link_block
           { url = "https://example.com"; title = "example"; description = None
           ; image = None }
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; run_finished
       ])

let test_an_error_replaces_the_draft () =
  check (list string) "the draft becomes the error notice"
    [ "post: first step "; "edit: Keeper error: The Keeper turn failed." ]
    (slack_calls_of_run
       [ said 0 "first step "
       ; Masc.Keeper_chat_events.Text_message_end
       ; Masc.Keeper_chat_events.Event_error { message = "Prompt is too long" }
       ])

(* The effect delivered the turn, so what the turn produced on the way stays
   out of this channel too. *)
let test_a_settled_external_effect_keeps_its_blocks_out () =
  check (list string) "only the draft is deleted"
    [ "post: Posting the link. "; "delete: draft" ]
    (slack_calls_of_run
       [ said 0 "Posting the link. "
       ; Masc.Keeper_chat_events.Link_block
           { url = "https://example.com"; title = "example"; description = None
           ; image = None }
       ; reply_details
           ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled ""
       ; Masc.Keeper_chat_events.External_effect_completed
           { target =
               Masc.Keeper_surface_post.Delivered_to_slack
                 { channel_id = "C-effect"; thread_ts = None }
           }
       ; run_finished
       ])

(* With the clock held inside one interval, the narration on screen still
   leaves when its tool call starts: the edit waits out the interval. *)
let test_shown_narration_leaves_after_the_interval () =
  check (list string) "the removal waits, then edits"
    [ "post: Let me read. "
    ; "sleep: 3.0"
    ; "edit: " ^ read_trail
    ; "sleep: 3.0"
    ; "final: Done.\n" ^ read_trail
    ]
    (slack_calls_of_run ~tick:0.
       [ said 0 "Let me read. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "Done. "
       ; reply_details "Done."
       ; run_finished
       ])

(* Narration that pacing never put on screen needs no edit to take out: the
   second tool call starts with only the trail in Slack. *)
let test_narration_never_shown_needs_no_edit () =
  check (list string) "one removal, then the answer"
    [ "post: Look. "
    ; "sleep: 3.0"
    ; "edit: " ^ read_trail
    ; "sleep: 3.0"
    ; "final: Done.\n```\n\xe2\x94\x9c Read\n\xe2\x94\x94 Grep\n```"
    ]
    (slack_calls_of_run ~tick:0.
       [ said 0 "Look. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "Then grep. "
       ; tool_started 1 "Grep"
       ; tool_ended 1 "Grep"
       ; reply_details "Done."
       ; run_finished
       ])

(* A checkpoint whose turn also posted elsewhere still leaves its status
   here, under the trail: the post's receipt does not settle the turn. *)
(* A runtime attempt that ends early leaves its text on screen until the
   next attempt writes. The restart takes it out by the tool-call rule. *)
let test_a_restarted_attempt_takes_its_narration_out () =
  check (list string) "the interrupted text leaves before the next attempt"
    [ "post: Let me read. "
    ; "edit: " ^ read_trail
    ; "edit: Interrupted thought \n" ^ read_trail
    ; "edit: " ^ read_trail
    ; "edit: Done. \n" ^ read_trail
    ; "final: Done.\n" ^ read_trail
    ]
    (slack_calls_of_run
       [ said 0 "Let me read. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "Interrupted thought "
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

(* A turn that closes its bus before a terminal event has no reply, so its
   preview does not stay in the channel. *)
let test_a_closed_bus_deletes_the_draft () =
  check (list string) "the draft goes when the bus closes"
    [ "post: Half an answer "; "delete: draft" ]
    (slack_calls_of_run
       ~settles:
         (Error
            (Masc.Keeper_chat_slack.Other
               "Keeper turn closed its event bus without a terminal event"))
       [ said 0 "Half an answer " ])

let test_a_checkpoint_with_a_post_receipt_keeps_its_status () =
  let final_edits = ref [] in
  let trail = trail_of "keeper_surface_post" in
  let clock = ref 0. in
  let outcomes =
    run_adapter
      ~now:(fun () -> clock := !clock +. 4.; !clock)
      ~sleep:(fun _ -> ())
      ~streaming_transport:
        { S.post_stream = (fun ~content:_ -> Ok "slack-message-ckpt")
        ; edit_stream = (fun ~message_id:_ ~content:_ -> Ok ())
        ; edit_blocks =
            (fun ~message_id:_ ~content ~blocks ->
              final_edits := (content, blocks) :: !final_edits;
              Ok ())
        ; delete_stream =
            (fun ~message_id:_ ->
              fail "a checkpointed reply must not be deleted")
        }
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-ckpt"; thread_id = "thread-ckpt" }
      ; said 0 "Posting progress. "
      ; tool_started 0 "keeper_surface_post"
      ; tool_ended 0 "keeper_surface_post"
      ; reply_details
          ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint ""
      ; Masc.Keeper_chat_events.External_effect_completed
          { target =
              Masc.Keeper_surface_post.Delivered_to_slack
                { channel_id = "C-effect"; thread_ts = None }
          }
      ; Masc.Keeper_chat_events.Status_block
          { kind = Masc.Keeper_chat_blocks.Continuation_checkpoint }
      ; Masc.Keeper_chat_events.Text_message_end
      ; run_finished
      ]
      ~send_plain:(fun ~content:_ -> fail "the status needs no side message")
      ~send_blocks:(fun ~content:_ ~blocks:_ ->
        fail "the streaming message is edited, not replaced")
  in
  check bool "terminal callback succeeds" true (outcomes = [ Ok () ]);
  match List.rev !final_edits with
  | [ (content, blocks) ] ->
      check string "the trail is the text" trail content;
      check bool "the checkpoint status is the last block" true
        (match List.rev blocks with
         | last :: _ -> contains (json_string last) "체크포인트"
         | [] -> false)
  | _ -> fail "a checkpointed reply must receive one terminal rich edit"

let test_a_live_draft_shortens_text_for_the_trail () =
  let trail = Some read_trail in
  let content =
    S.live_content ~preview:(String.make 4100 'x' ^ " ") ~trail
  in
  check bool "the draft fits Slack" true (String_util.utf8_length content <= 4000);
  check bool "the draft ends with the whole trail" true
    (String.ends_with ~suffix:("\n" ^ read_trail) content);
  check string "a draft without text shows the trail" read_trail
    (S.live_content ~preview:"" ~trail)

let () =
  run "keeper_chat_slack"
    [
      ( "effect-disposition"
      , [ test_case "Slack refusal proves no post" `Quick
            test_slack_api_refusal_is_proven_pre_effect
        ; test_case "unproven failures stay unknown" `Quick
            test_unproven_slack_failures_stay_unknown
        ] )
    ; ( "audio-url"
      , [ test_case "uses base URL" `Quick test_public_voice_audio_url_uses_base_url
        ; test_case "strips trailing slash" `Quick
            test_public_voice_audio_url_strips_trailing_slash
        ; test_case "argument and env fallback agree" `Quick
            test_public_voice_audio_url_agrees_with_the_env_fallback
        ] )
    ; ( "block-rendering"
      , [ test_case "link block renders section" `Quick test_link_block_renders_section
        ; test_case "escapes mrkdwn control chars" `Quick
            test_escape_mrkdwn_control_chars
        ; test_case "link block escapes mrkdwn fields" `Quick
            test_link_block_escapes_mrkdwn_fields
        ; test_case "image block renders image" `Quick test_image_block_renders_image
        ; test_case "audio block renders voice link" `Quick
            test_audio_block_renders_voice_link
        ; test_case "audio block escapes message text" `Quick
            test_audio_block_escapes_message_text
        ; test_case "truncate keeps utf8 boundary" `Quick
            test_truncate_to_limit_keeps_utf8_boundary
        ; test_case "block limit adds visible omission notice" `Quick
            test_limit_blocks_adds_visible_omission_notice
        ] )
    ; ( "content-blocks"
      , [ test_case "plain text uses native markdown" `Quick
            test_content_blocks_use_native_markdown_for_plain_text
        ; test_case "detects markdown image" `Quick
            test_content_blocks_detects_markdown_image
        ; test_case "detects code fences" `Quick
            test_content_blocks_detects_code
        ; test_case "detects mermaid blocks" `Quick
            test_content_blocks_detects_mermaid
        ; test_case "detects bare image URL" `Quick
            test_content_blocks_detects_bare_image_url
        ; test_case "detects link" `Quick test_content_blocks_detects_link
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
        ; test_case "runtime retry drops stale text and keeps tool evidence" `Quick
            test_runtime_attempt_discards_unfinished_text_and_keeps_tool_trail
        ; test_case "response ownership survives stream and retry" `Quick
            test_response_owner_survives_stream_and_retry
        ; test_case "streams one edited reply" `Quick
            test_adapter_streams_one_edited_reply
        ; test_case "stream error edits accepted reply" `Quick
            test_adapter_stream_error_edits_accepted_reply
        ; test_case "protocol diagnostic cannot mask final failure" `Quick
            test_protocol_diagnostic_cannot_mask_final_failure
        ; test_case "private errors never reach channel" `Quick
            test_private_errors_never_reach_channel
        ; test_case "empty terminal settles Ok ()" `Quick
            test_adapter_empty_terminal_settles_ok
        ; test_case "runtime retry drops failed blocks and Run_started cleans live draft" `Quick
            test_runtime_attempt_discards_failed_attempt_blocks_and_run_started_cleans_stream
        ; test_case "completed effect sends no duplicate reply" `Quick
            test_completed_external_effect_settles_without_duplicate_send
        ; test_case "completed effect deletes streamed draft" `Quick
            test_completed_external_effect_deletes_streamed_draft
        ; test_case "terminal edit observes Slack interval" `Quick
            test_terminal_edit_waits_for_slack_interval
        ; test_case "typed external-effect status settles successfully" `Quick
            test_adapter_external_effect_status_is_terminal_success
        ; test_case "failed stream edit re-arms the throttle" `Quick
            test_failed_stream_edit_rearms_the_throttle
        ; test_case "checkpoint outcome delivers its status" `Quick
            test_checkpoint_outcome_delivers_its_status
        ; test_case "unknown-outcome POST retries once then degrades" `Quick
            test_unknown_outcome_post_retries_once_then_degrades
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
    ; ( "turn-answer"
      , [ test_case "narration leaves when its tool call starts" `Quick
            test_narration_leaves_when_its_tool_call_starts
        ; test_case "a settled external effect deletes the draft" `Quick
            test_a_settled_external_effect_deletes_the_draft
        ; test_case "a silent turn ends in the error notice" `Quick
            test_a_silent_turn_ends_in_the_error_notice
        ; test_case "a run without reply details deletes the draft" `Quick
            test_a_run_without_reply_details_deletes_the_draft
        ; test_case "a tool-only turn calls Slack never" `Quick
            test_a_tool_only_turn_calls_slack_never
        ; test_case "blocks of a turn without an answer still go out" `Quick
            test_blocks_of_a_turn_without_an_answer_still_go_out
        ; test_case "an error replaces the draft" `Quick
            test_an_error_replaces_the_draft
        ; test_case "a settled external effect keeps its blocks out" `Quick
            test_a_settled_external_effect_keeps_its_blocks_out
        ; test_case "shown narration leaves after the interval" `Quick
            test_shown_narration_leaves_after_the_interval
        ; test_case "narration never shown needs no edit" `Quick
            test_narration_never_shown_needs_no_edit
        ; test_case "a restarted attempt takes its narration out" `Quick
            test_a_restarted_attempt_takes_its_narration_out
        ; test_case "a closed bus deletes the draft" `Quick
            test_a_closed_bus_deletes_the_draft
        ; test_case "a checkpoint with a post receipt keeps its status" `Quick
            test_a_checkpoint_with_a_post_receipt_keeps_its_status
        ; test_case "a live draft shortens text for the trail" `Quick
            test_a_live_draft_shortens_text_for_the_trail
        ] )
    ; ( "thread-routing"
      , [ test_case "deferred reply keeps thread_ts" `Quick
            test_message_body_preserves_reply_thread
        ] )
    ]
