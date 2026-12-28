open Alcotest

module D = Masc.Keeper_chat_discord_turn
module Draft = Masc.Keeper_chat_reply_draft
module Text = Masc.Keeper_chat_discord_text

let embeds_of_text = Masc.Keeper_chat_discord_embeds.of_text

let live_content ?trail text =
  let draft = Draft.append_text Draft.empty ~response:Server_text text in
  fst (Text.live draft ~trail)

let contains haystack needle =
  String_util.contains_substring haystack needle

let run_adapter ?release_reply ?on_upload ?authorize ?destination ?send_files ?prepare_files ?base_url ?on_visible_reply ?show_activity ?now ?sleep ?fresh_nonce ?reply_to_message_id
    ?(real_clock = false)
    ?(note_target = fun _ -> ()) ?(send_embed = fun ~reply_to_message_id:_ _ -> Ok ())
    ?(delete_message = fun ~message_id -> failf "unexpected delete of %s" message_id)
    events ~post_message
    ~edit_message ~send_message =
  Eio_main.run
  @@ fun env ->
  let clock = if real_clock then Some (Eio.Stdenv.clock env) else None in
  let stream = Masc.Keeper_chat_events.create () in
  List.iter (Masc.Keeper_chat_events.publish stream) events;
  (* The turn closes its bus when it returns; the adapter reads to that close. *)
  Masc.Keeper_chat_events.close stream;
  let outcomes = ref [] in
  let prepare_files = match send_files with
    | None -> prepare_files
    | Some post -> Some (fun ~reply_to_message_id ~files ->
        Ok (fun () -> post ~reply_to_message_id ~files |> Result.map (fun () -> "810")))
  in
  D.run ?release_reply ?on_upload ?authorize ?destination ?prepare_files ?base_url ?reply_to_message_id ~events:stream ~edit_message ~delete_message
    ~send_embed
    ~post_message:(fun ~reply_to_message_id ~nonce ~content ->
      note_target reply_to_message_id;
      post_message ~nonce ~content)
    ~send_message:(fun ~reply_to_message_id ~content ->
      note_target reply_to_message_id;
      send_message ~content)
    ?show_activity ?clock ?now ?sleep ?fresh_nonce
    ?on_visible_reply
    ~on_send_result:(fun result -> outcomes := result :: !outcomes) ();
  List.rev !outcomes

let check_single_ok label = function
  | [ Ok () ] -> ()
  | outcomes ->
      failf "%s: expected one Ok callback, got %d callback(s)" label
        (List.length outcomes)

let check_single_network_error label expected = function
  | [ Error (Discord_rest_client.Network actual) ] ->
      check string label expected actual
  | outcomes ->
      failf "%s: expected one Network error callback, got %d callback(s)"
        label (List.length outcomes)

let test_streaming_holds_back_trailing_token () =
  let content =
    live_content "prefix sk-proj-abcdefghijklmnop"
  in
  check string "only stable prefix is published" "prefix " content;
  check bool "raw token prefix withheld" false (contains content "sk-proj")

let test_streaming_redacts_delimited_secret () =
  let secret = "sk-proj-abcdefghijklmnopqrstuvwxyz" in
  let content =
    live_content ("prefix " ^ secret ^ " done ")
  in
  check bool "redaction marker present" true
    (contains content "[REDACTED]");
  check bool "raw secret removed" false (contains content secret)

let test_streaming_single_word_waits_for_final_send () =
  let content = live_content "hello" in
  check string "no stable segment yet" "" content

let trail_of name = Some ("```\n\xe2\x94\x94 " ^ name ^ "\n```")

let test_final_split_preserves_overflow () =
  let input = String.concat "" (List.init 420 (fun _ -> "word ")) in
  match Text.final_parts ~text:input ~trail:None with
  | [ head; overflow ], None ->
      check int "head capped at Discord limit" 2000 (String.length head);
      check int "overflow preserves tail" (String.length input - 2000)
        (String.length overflow);
      check string "reconstructed final text" input (head ^ overflow)
  | _ -> fail "expected two answer chunks without a supplementary message"

let test_final_split_redacts_before_chunking () =
  let secret = "sk-proj-abcdefghijklmnopqrstuvwxyz" in
  let chunks, activity =
    Text.final_parts ~text:("prefix " ^ secret ^ " suffix") ~trail:None
  in
  check (option string) "no supplementary message" None activity;
  let full = String.concat "" chunks in
  check bool "redaction marker present" true (contains full "[REDACTED]");
  check bool "raw secret removed" false (contains full secret)

(* #57193: the overflow split ran through the trail's fence, so the next
   message began with half a row and a closing fence. Only the text is split;
   the trail block is whole in the last message, or alone after it. *)
let test_final_split_keeps_the_trail_whole () =
  let trail = trail_of "Read" in
  let block = Option.get trail in
  let whole_trail_in messages =
    List.exists (fun message -> contains message block) messages
  in
  let fences message =
    List.length (String.split_on_char '`' message) - 1
  in
  List.iter
    (fun text_len ->
      let text = String.make text_len 'x' in
      let chunks, activity = Text.final_parts ~text ~trail in
      let last_length = 1 + ((text_len - 1) mod 2000) in
      check (option string) "only overflowing activity is supplementary"
        (if last_length + 1 + String_util.utf8_length block > 2000 then trail else None)
        activity;
      let messages = chunks @ Option.to_list activity in
      check bool (Printf.sprintf "%d: the trail block is whole" text_len) true
        (whole_trail_in messages);
      List.iter
        (fun message ->
          check bool (Printf.sprintf "%d: within the limit" text_len) true
            (String_util.utf8_length message <= 2000);
          check bool (Printf.sprintf "%d: fences come in pairs" text_len) true
            (fences message mod 6 = 0))
        messages)
    [ 10; 1990; 1999; 2000; 2001; 3990; 4100 ]

let test_live_draft_shortens_text_for_the_trail () =
  let trail = trail_of "Read" in
  let block = Option.get trail in
  let content =
    live_content ?trail (String.make 2100 'x' ^ " ")
  in
  check bool "the draft fits Discord" true (String_util.utf8_length content <= 2000);
  check bool "the draft ends with the whole trail" true
    (String.ends_with ~suffix:("\n" ^ block) content);
  check string "a draft without text shows the trail" block
    (fst (Text.live Draft.empty ~trail))

let test_draft_and_posts_keep_whole_graphemes () =
  let limit = Discord_rest_client.message_content_limit in
  let leading n = String.concat "" (List.init (n - 1) (fun _ -> "가")) in
  let remaining = "👩\u{200d}💻 done " in
  let before = leading limit in
  let text = before ^ remaining in
  check string "unfinished emoji is absent from the preview" before (live_content text);
  let sent = ref [] in
  let post ~content = sent := content :: !sent; Ok () in
  check bool "send the whole answer" true (Result.is_ok (Text.send_chunks ~post text));
  check (list string) "the next post starts with the intact emoji"
    [before; remaining] (List.rev !sent);
  let block = "```\nRead\n```" in
  let room = limit - String_util.utf8_length block - 1 in
  let before_trail = leading room in
  check string "reserve the activity block before cutting" (before_trail ^ "\n" ^ block)
    (live_content ~trail:block (before_trail ^ remaining));
  let one_slot = String.make (limit - 2) 'x' in
  check string "one slot does not show half the first emoji" one_slot
    (live_content ~trail:one_slot remaining);
  check (pair (list string) (option string)) "the final activity follows the last chunk"
    ([before; remaining ^ "\n" ^ block], None) (Text.final_parts ~text ~trail:(Some block))

let test_rich_embeds_of_text_projects_links_and_images () =
  let embeds =
    embeds_of_text
      "https://example.com/page\n![diagram](https://example.com/diagram.png)\nplain text"
  in
  check int "two embeds" 2 (List.length embeds);
  let link_json =
    Discord_rest_client.embed_to_json (List.hd embeds) |> Yojson.Safe.to_string
  in
  check bool "link title" true (contains link_json "\"title\":\"example.com\"");
  check bool "link url" true
    (contains link_json "\"url\":\"https://example.com/page\"");
  let image_json =
    Discord_rest_client.embed_to_json (List.nth embeds 1)
    |> Yojson.Safe.to_string
  in
  check bool "image url" true
    (contains image_json "\"url\":\"https://example.com/diagram.png\"");
  check bool "image caption" true
    (contains image_json "\"description\":\"diagram\"")

let test_rich_embeds_redacts_text_derived_image_secrets () =
  let secret = "sk-proj-abcdefghijklmnopqrstuvwxyz" in
  let embeds =
    embeds_of_text
      (Printf.sprintf "![%s](https://example.com/diagram.png?token=%s)"
         secret secret)
  in
  check int "one image embed" 1 (List.length embeds);
  let image_json =
    Discord_rest_client.embed_to_json (List.hd embeds) |> Yojson.Safe.to_string
  in
  check bool "raw secret removed" false (contains image_json secret);
  check bool "redaction marker present" true
    (contains image_json "[REDACTED]")

let test_rich_embeds_suppresses_credential_url () =
  let embeds =
    embeds_of_text "https://user:pass@example.com/diagram.png"
  in
  check int "credential URL does not become embed" 0 (List.length embeds)

let test_rich_embeds_includes_code_and_mermaid () =
  let embeds =
    embeds_of_text
      "```ocaml\nlet x = 1 + 2\n```\n```mermaid\nflowchart TD\nA-->B\n```"
  in
  check int "code and mermaid embeds" 2 (List.length embeds);
  let code_json = List.hd embeds |> Discord_rest_client.embed_to_json |> Yojson.Safe.to_string in
  check bool "code title" true (contains code_json "Code (ocaml)");
  check bool "code body" true
    (contains code_json "```ocaml\\nlet x = 1 + 2\\n```");
  let mermaid_json =
    List.nth embeds 1 |> Discord_rest_client.embed_to_json |> Yojson.Safe.to_string
  in
  check bool "mermaid title" true (contains mermaid_json "Mermaid Diagram");
  check bool "mermaid body" true
    (contains mermaid_json "```mermaid\\nflowchart TD\\nA-->B\\n```")

let test_rich_embeds_cut_long_hangul_between_characters () =
  let hangul = String.concat "" (List.init Discord_rest_client.embed_description_limit (fun _ -> "가")) in
  let embeds =
    embeds_of_text
      ("```ocaml\n" ^ hangul ^ "\n```\n```mermaid\n" ^ hangul ^ "\n```")
  in
  check int "code and mermaid embeds" 2 (List.length embeds);
  List.iter
    (fun (embed : Discord_rest_client.embed) ->
       match embed.description with
       | None -> failf "%s: no description" embed.title
       | Some description ->
         check bool (embed.title ^ " decodes as UTF-8") true
           (String_util.is_valid_utf8 description);
         check int (embed.title ^ " uses the description budget")
           Discord_rest_client.embed_description_limit (String_util.utf8_length description);
         check bool (embed.title ^ " marks the cut") true
           (contains description "\xe2\x80\xa6\n```"))
    embeds

let test_terminal_callback_once_for_fallback_post () =
  let final_posts = ref [] in
  let visible = ref [] in
  let outcomes =
    run_adapter ~on_visible_reply:(fun ~answer:_ r -> visible := Result.is_ok r :: !visible)
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-fallback"; thread_id = "thread-fallback" }
      ; Masc.Keeper_chat_events.Text_delta {text="hello"; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-fallback" }
      ]
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "stable prefix should not POST")
      ~edit_message:(fun ~message_id:_ ~content:_ ->
        fail "fallback delivery should not PATCH")
      ~send_message:(fun ~content ->
        final_posts := content :: !final_posts;
        Ok ())
  in
  check (list bool) "visible delivery receipts" [true] !visible;
  check_single_ok "fallback terminal result" outcomes;
  check (list string) "one final POST" [ "hello" ] (List.rev !final_posts)

let test_runtime_attempt_discards_unfinished_text_and_keeps_tool_trail () =
  let final_posts = ref [] in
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
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "single words stay buffered")
      ~edit_message:(fun ~message_id:_ ~content:_ ->
        fail "retry fixture never opens a streaming message")
      ~send_message:(fun ~content ->
        final_posts := content :: !final_posts;
        Ok ())
  in
  check_single_ok "runtime attempt terminal result" outcomes;
  match List.rev !final_posts with
  | [ content ] ->
      check bool "prior attempt text is discarded" false (contains content "stale");
      check bool "fresh attempt text is delivered" true (contains content "fresh");
      check bool "prior tool evidence is retained" true (contains content "Read")
  | posts -> failf "expected one final POST, got %d" (List.length posts)

let reply_details ?terminal_stream_scope ?(turn_outcome = Masc.Keeper_turn_outcome.Visible_reply) reply =
  Masc.Keeper_chat_events.Reply_details
    { reply
    ; turn_outcome
    ; turn_ref = Ids.Turn_ref.make ~trace_id:"discord-reply" ~absolute_turn:1
    ; terminal_stream_scope
    }

let test_streamed_response_owner_survives_retry () =
  let samples = Masc_test_deps.first_text_previews Gate_connector_announce.discord in
  let edits = ref [] in
  let response generation scope =
    Masc.Keeper_chat_events.Observed_response
      {response_generation=generation; response_scope=scope} in
  let posts = ref [] in
  (* Ten seconds pass between reads of the clock, so every change the
     adapter admits is edited in; a stale delta that got through would be. *)
  let clock = ref 0. in
  let outcomes =
    run_adapter ~now:(fun () -> clock := !clock +. 10.; !clock)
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
      ~post_message:(fun ~nonce:_ ~content ->
        posts := content :: !posts; Ok "stream-message")
      ~edit_message:(fun ~message_id:_ ~content -> edits := content :: !edits; Ok ())
      ~send_message:(fun ~content:_ -> fail "the streamed message must be edited") in
  check_single_ok "response ownership terminal result" outcomes;
  check int "a new response and retry stay in the same run" 1 (samples ());
  check (list string) "the first response opens the draft" ["old "] (List.rev !posts);
  check (list string) "retired response bytes do not return after retry"
    ["newer "; "응답을 준비하고 있습니다."; "fresh"] (List.rev !edits)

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
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "stream-message")
      ~edit_message:(fun ~message_id:_ ~content ->
        sends := content :: !sends;
        Ok ())
      ~send_message:(fun ~content ->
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
  D.run
    ~events:stream
    ~post_message:(fun ~reply_to_message_id:_ ~nonce:_ ~content:_ -> Ok "stream-message")
    ~edit_message:(fun ~message_id:_ ~content:_ -> Ok ())
    ~delete_message:(fun ~message_id:_ -> fail "the answered draft stays")
    ~send_message:(fun ~reply_to_message_id:_ ~content:_ -> Ok ())
    ~send_embed:(fun ~reply_to_message_id:_ _ -> Ok ())
    ~on_send_result:(fun result -> outcomes := result :: !outcomes) ();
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
  let deleted = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-cut"; thread_id = "thread-cut" }
      ; Masc.Keeper_chat_events.Text_delta {text="half an "; response=Server_text}
      ]
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "stream-message")
      ~edit_message:(fun ~message_id:_ ~content:_ -> Ok ())
      ~delete_message:(fun ~message_id ->
        deleted := message_id :: !deleted;
        Ok ())
      ~send_message:(fun ~content:_ -> fail "no terminal event, no final send")
  in
  (* The turn has no reply, so its preview does not stay in the channel. *)
  check (list string) "the draft is deleted" [ "stream-message" ] (List.rev !deleted);
  match outcomes with
  | [ Error (Discord_rest_client.Other { reason; _ }) ] ->
      check bool "the settlement names the missing terminal" true
        (contains reason "without a terminal event")
  | outcomes ->
      failf "a closed bus must settle exactly once with an error, got %d callback(s)"
        (List.length outcomes)

let test_adapter_empty_terminal_settles_ok () =
  let sends = ref 0 in
  let visible = ref [] in
  let outcomes =
    run_adapter ~on_visible_reply:(fun ~answer:_ r -> visible := Result.is_ok r :: !visible)
      [ Masc.Keeper_chat_events.Run_finished { run_id = "run-empty" } ]
      ~post_message:(fun ~nonce:_ ~content:_ ->
        incr sends;
        Ok "unexpected-stream-message")
      ~edit_message:(fun ~message_id:_ ~content:_ ->
        incr sends;
        Ok ())
      ~send_message:(fun ~content:_ ->
        incr sends;
        Ok ())
  in
  check (list bool) "visible delivery receipts" [] !visible;
  check int "empty terminal makes no Discord call" 0 !sends;
  check_single_ok "empty terminal settles Ok ()" outcomes

let test_completed_external_effect_settles_without_duplicate_send () =
  let sends = ref 0 in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.External_effect_completed
          { target =
              Masc.Keeper_surface_post.Delivered_to_discord
                { channel_id = "channel-effect" }
          }
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-effect" }
      ]
      ~post_message:(fun ~nonce:_ ~content:_ ->
        incr sends;
        Ok "unexpected-stream-message")
      ~edit_message:(fun ~message_id:_ ~content:_ ->
        incr sends;
        Ok ())
      ~send_message:(fun ~content:_ ->
        incr sends;
        Ok ())
  in
  check int "completed effect makes no Discord call" 0 !sends;
  check_single_ok "completed effect settles the receipt" outcomes

let test_terminal_callback_reports_final_patch_failure () =
  let patch_calls = ref 0 in
  let visible = ref [] in
  let outcomes =
    run_adapter ~on_visible_reply:(fun ~answer:_ r -> visible := Result.is_ok r :: !visible)
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-patch"; thread_id = "thread-patch" }
      ; Masc.Keeper_chat_events.Text_delta {text="hello "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-patch" }
      ]
      ~post_message:(fun ~nonce:_ ~content ->
        check string "streaming POST content" "hello " content;
        Ok "discord-message-1")
      ~edit_message:(fun ~message_id ~content ->
        incr patch_calls;
        check string "final PATCH message" "discord-message-1" message_id;
        check string "final PATCH content" "hello " content;
        Error (Discord_rest_client.Network "final patch failed"))
      ~send_message:(fun ~content:_ -> fail "no overflow expected")
  in
  check (list bool) "visible delivery receipts" [false] !visible;
  check int "one final PATCH" 1 !patch_calls;
  check_single_network_error "final PATCH failure" "final patch failed" outcomes

let test_terminal_callback_reports_overflow_failure () =
  let content = String.make 2100 'x' ^ " " in
  let overflow_posts = ref 0 in
  let targets = ref [] in
  let outcomes =
    run_adapter ~reply_to_message_id:"901"
      ~note_target:(fun target -> targets := target :: !targets)
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-overflow"; thread_id = "thread-overflow" }
      ; Masc.Keeper_chat_events.Text_delta {text=content; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-overflow" }
      ]
      ~post_message:(fun ~nonce:_ ~content ->
        check int "streaming head length" 2000 (String.length content);
        Ok "discord-message-2")
      ~edit_message:(fun ~message_id:_ ~content ->
        check int "final head length" 2000 (String.length content);
        Ok ())
      ~send_message:(fun ~content ->
        incr overflow_posts;
        check int "overflow length" 101 (String.length content);
        Error (Discord_rest_client.Network "overflow failed"))
  in
  check int "one overflow POST" 1 !overflow_posts;
  check (list (option string)) "head and overflow reference the original"
    [ Some "901"; Some "901" ] !targets;
  check_single_network_error "overflow failure" "overflow failed" outcomes

let test_overflow_stops_at failed () =
  let content =
    String.make (2 * Discord_rest_client.message_content_limit) 'x' ^ " "
  in
  let attempts = ref 0 and visible = ref [] and targets = ref [] in
  let write () =
    incr attempts;
    if !attempts = failed then Error (Discord_rest_client.Network "interrupted")
    else Ok ()
  in
  let outcomes =
    run_adapter ~reply_to_message_id:"901"
      ~on_visible_reply:(fun ~answer:_ r -> visible := Result.is_ok r :: !visible)
      ~note_target:(fun target -> targets := target :: !targets)
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "overflow"; thread_id = "thread" }
      ; Masc.Keeper_chat_events.Text_delta {text=content; response=Server_text}
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "overflow" }
      ]
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "draft")
      ~edit_message:(fun ~message_id:_ ~content:_ -> write ())
      ~send_message:(fun ~content:_ -> write ())
  in
  check int "stop at first failed part" failed !attempts;
  check (list (option string)) "one original target"
    (List.init failed (fun _ -> Some "901")) !targets;
  check (list bool) "no successful delivery" [false] !visible;
  check_single_network_error "first failure" "interrupted" outcomes

let test_error_reply_callback_once () =
  let sends = ref 0 in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-error"; thread_id = "thread-error" }
      ; Masc.Keeper_chat_events.event_error "provider failed"
      ]
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "error reply should use final sender")
      ~edit_message:(fun ~message_id:_ ~content:_ ->
        fail "error reply should not PATCH")
      ~send_message:(fun ~content ->
        incr sends;
        check string "error reply" "Keeper error: The Keeper turn failed." content;
        Error (Discord_rest_client.Network "error post failed"))
  in
  check int "one error POST" 1 !sends;
  check_single_network_error "error POST failure" "error post failed" outcomes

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
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "diagnostics must use final sender")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no message to edit")
      ~send_message:(fun ~content -> sends := content :: !sends; Ok ())
  in
  check_single_ok "terminal error delivery settles once" outcomes;
  check (list bool) "only the terminal notice is a visible reply" [true] !visible;
  check (list string) "only fixed terminal message reaches Discord"
    [ "Keeper error: The Keeper turn failed." ] (List.rev !sends);
  List.iter (fun content ->
    check bool "non-prefix secret absent" false (contains content secret);
    check bool "private base path absent" false (contains content base_path))
    !sends;
  check (option string) "internal diagnostic remains intact"
    (Some diagnostic) protocol_error.reason

(* The server sends a status outcome as Reply_details, then a Status_block
   of the same kind. The status is written over the draft that held the
   streamed preface. *)
let check_status_outcome_replaces_the_preface ~turn_outcome kind =
  let posts = ref [] in
  let edits = ref [] in
  let outcomes =
    run_adapter
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-status"; thread_id = "thread-status" }
      ; Masc.Keeper_chat_events.Text_delta {text="assistant preface that must not survive"; response=Server_text}
      ; reply_details ~turn_outcome ""
      ; Masc.Keeper_chat_events.Status_block { kind }
      ; Masc.Keeper_chat_events.Text_message_end
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-status" }
      ]
      ~post_message:(fun ~nonce:_ ~content ->
        posts := content :: !posts;
        Ok "status-message")
      ~edit_message:(fun ~message_id ~content ->
        check string "typed status edits the streaming message"
          "status-message" message_id;
        edits := content :: !edits;
        Ok ())
      ~send_message:(fun ~content:_ ->
        fail "typed status must replace the existing streaming message")
  in
  check_single_ok "typed status terminal result" outcomes;
  check int "streaming preface is posted once" 1 (List.length !posts);
  check (list string) "typed status is the terminal message"
    [ Masc.Keeper_chat_blocks.status_kind_connector_text kind ]
    (List.rev !edits)

let test_external_effect_status_replaces_assistant_preface () =
  check_status_outcome_replaces_the_preface
    ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval
    Masc.Keeper_chat_blocks.Awaiting_gate_approval

let test_tool_activity_uses_native_surface_without_messages () =
  let activity_refreshes = ref 0 in
  let final_sends = ref [] in
  let outcomes =
    run_adapter
      ~show_activity:(fun () ->
        incr activity_refreshes;
        Error (Discord_rest_client.Network "typing unavailable"))
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-tool"; thread_id = "thread-tool" }
      ; Masc.Keeper_chat_events.Tool_call_start
          { occurrence =
              { stream_scope = 0; provider_message_id = None; block_index = 0 }
          ; tool_call_id = Some "call-1"
          ; tool_call_name = "keeper_surface_read"
          }
      ; Masc.Keeper_chat_events.Tool_context_block
          { tool_call_id = "call-1"
          ; name = "keeper_surface_read"
          ; args_summary = "surface=discord"
          ; result_summary = Some "private tool result"
          }
      ; Masc.Keeper_chat_events.Tool_call_end
          { occurrence =
              { stream_scope = 0; provider_message_id = None; block_index = 0 }
          ; tool_call_id = Some "call-1"
          }
      ; Masc.Keeper_chat_events.Text_delta {text="done"; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-tool" }
      ]
      ~post_message:(fun ~nonce:_ ~content:_ ->
        fail "tool activity and one-word final reply must not stream POST")
      ~edit_message:(fun ~message_id:_ ~content:_ ->
        fail "tool activity must not create a message to edit")
      ~send_message:(fun ~content ->
        final_sends := content :: !final_sends;
        Ok ())
  in
  check int "run start and tool start refresh native activity" 2
    !activity_refreshes;
  (* The tool trail rides on that one reply. Tool activity still creates no
     message of its own -- post_message and edit_message fail the test above if
     it does -- which is the property this case exists to hold. *)
  check (list string) "only the final reply is sent, carrying the turn's trail"
    [ "done\n```\n\xe2\x94\x94 keeper_surface_read\n```" ]
    (List.rev !final_sends);
  check bool "private tool context never reaches the channel" false
    (List.exists (fun sent -> contains sent "private tool result") !final_sends);
  check_single_ok "activity failure does not affect delivery" outcomes

(* A failed streaming edit consumed Discord's rate budget just like a
   successful one. Leaving last_edit_time stale let the very next token retry
   immediately, so a 429 window attracted one edit attempt per token. The
   failure must re-arm the throttle. *)
let test_stream_backoff_is_respected_at_settlement () =
  let ts = ref 0. and edits = ref [] and waits = ref [] in
  let now () = !ts in
  let sleep s = ts := !ts +. s; waits := s :: !waits in
  let ticks = ref [0.; 2.; 2.; 2.; 4.; 5.] in
  let clock () =
    (match !ticks with [] -> () | t :: rest -> ts := t; ticks := rest);
    now ()
  in
  let outcomes =
    run_adapter ~now:clock ~sleep
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "draft")
      ~edit_message:(fun ~message_id:_ ~content ->
        edits := content :: !edits;
        if List.length !edits = 1 then
          Error (Discord_rest_client.Rate_limited { request_id = "limited"; retry_after_sec = 10. })
        else Ok ())
      ~send_message:(fun ~content:_ -> fail "reuse the draft")
      [ Masc.Keeper_chat_events.Run_started {run_id="run"; thread_id="room"}
      ; Masc.Keeper_chat_events.Text_delta {text="a "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="b "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="c "; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished {run_id="run"}
      ]
  in
  check_single_ok "final edit" outcomes;
  check (list string) "no extra write during a provider pause" ["a b "; "a b c "] (List.rev !edits);
  check (list (float 0.0001)) "settlement waits through the remaining pause" [7.] !waits
;;

let test_stable_draft_is_independent_of_chunk_boundaries () =
  let module Draft = Masc.Keeper_chat_reply_draft in
  let chunks = ["한"; "글 "; "문장\t끝"; "\n"; "last"; "Word"] in
  let _ =
    List.fold_left
      (fun (draft, full) text ->
         let draft = Draft.append_text draft ~response:Server_text text in
         let full = full ^ text in
         check string "stable prefix" (Draft.stable_prefix full) (Draft.stable_preview draft);
         check string "full text" full (Draft.preview draft);
         draft, full)
      (Draft.empty, "") chunks
  in
  let long = List.init 10000 (fun _ -> "z") in
  let full =
    List.fold_left (fun d -> Draft.append_text d ~response:Server_text) Draft.empty long
  in
  check string "one long open token" "" (Draft.stable_preview full);
  check int "all pieces survive settlement" 10000 (String.length (Draft.preview full))
;;

let test_failed_stream_edit_rearms_the_throttle () =
  let times = ref [ 10.0; 11.2; 11.3; 11.4; 12.5; 12.6 ] in
  let now () =
    match !times with
    | t :: rest ->
        times := rest;
        t
    | [] -> 12.6
  in
  let edits = ref [] in
  let outcomes =
    run_adapter ~now
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "discord-message-1")
      ~edit_message:(fun ~message_id:_ ~content ->
        edits := content :: !edits;
        Error (Discord_rest_client.Network "rate limited"))
      ~send_message:(fun ~content:_ ->
        fail "the accepted streaming message is edited, not replaced")
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-throttle"; thread_id = "thread-throttle" }
      ; Masc.Keeper_chat_events.Text_delta {text="a "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="b "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="c "; response=Server_text}
      ; Masc.Keeper_chat_events.Text_delta {text="d "; response=Server_text}
      ; Masc.Keeper_chat_events.Run_finished { run_id = "run-throttle" }
      ]
  in
  check_single_network_error "terminal callback reports the failure"
    "rate limited" outcomes;
  check (list string)
    "a failed edit re-arms the throttle: one retry per interval"
    [ "a b "; "a b c d "; "a b c d " ]
    (List.rev !edits)

let test_checkpoint_outcome_delivers_its_status () =
  check_status_outcome_replaces_the_preface
    ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint
    Masc.Keeper_chat_blocks.Continuation_checkpoint

(* A failed streaming POST may still have landed server-side. The final
   delivery used to post the reply as a new message, so a landed POST showed
   the reply twice. The streaming POST, its retry and the final POST now carry
   the reply's nonce, so the later two ask Discord for the message an earlier
   attempt created, and a PATCH writes the intended text over the partial text
   that message may hold. The fixture answers the create-message requests
   with [post_results] in order and fails a reply posted as a fresh message. *)
let run_reply_with_unanswered_posts ?now ?reply_to_message_id ?note_target ?delete_message
    ~post_results events =
  let nonces_made = ref 0 in
  let fresh_nonce () =
    incr nonces_made;
    match
      Discord_rest_client.nonce_of_string (Printf.sprintf "reply-%d" !nonces_made)
    with
    | Ok nonce -> nonce
    | Error message -> failf "invalid test nonce: %s" message
  in
  let post_results = ref post_results in
  let posts = ref [] in
  let edits = ref [] in
  let outcomes =
    run_adapter ~fresh_nonce ?now ?reply_to_message_id ?note_target ?delete_message
      ~post_message:(fun ~nonce ~content ->
        posts := (Discord_rest_client.nonce_to_string nonce, content) :: !posts;
        match !post_results with
        | result :: rest ->
            post_results := rest;
            result
        | [] -> fail "more create-message requests than one reply needs")
      ~edit_message:(fun ~message_id ~content ->
        edits := (message_id, content) :: !edits;
        Ok ())
      ~send_message:(fun ~content:_ ->
        fail "a reply whose POST went unanswered must not be posted anew")
      events
  in
  (outcomes, List.rev !posts, List.rev !edits)

let lost_post = Error (Discord_rest_client.Network "connection reset after send")

let reply_text text =
  Masc.Keeper_chat_events.Text_delta { text; response = Server_text }

let reply_started =
  Masc.Keeper_chat_events.Run_started
    { run_id = "run-post"; thread_id = "thread-post" }

let reply_finished = Masc.Keeper_chat_events.Run_finished { run_id = "run-post" }

(* Every create-message request of the reply carries the first one's nonce,
   in the order sent. *)
let check_one_reply_nonce label expected_contents posts =
  match posts with
  | [] -> fail "the reply never asked Discord to create its message"
  | (reply_nonce, _) :: _ ->
      check (list (pair string string)) label
        (List.map (fun content -> (reply_nonce, content)) expected_contents)
        posts

(* The last delta "c" leaves the stable prefix at "a b ", so a third streaming
   POST would send "a b " and only the final POST sends "a b c". *)
let test_unanswered_post_is_asked_again_with_the_reply_nonce () =
  let targets = ref [] in
  let outcomes, posts, edits =
    run_reply_with_unanswered_posts ~reply_to_message_id:"901"
      ~note_target:(fun target -> targets := target :: !targets)
      ~post_results:[ lost_post; lost_post; Ok "discord-landed" ]
      [ reply_started; reply_text "a "; reply_text "b "; reply_text "c"
      ; reply_finished ]
  in
  check_single_ok "the reply settles" outcomes;
  check_one_reply_nonce
    "streaming POST, its one retry and the final POST share one nonce"
    [ "a "; "a b "; "a b c" ] posts;
  check (list (option string)) "every POST refers to the same original"
    [ Some "901"; Some "901"; Some "901" ] !targets;
  check (list (pair string string))
    "the complete reply is written over the returned message"
    [ ("discord-landed", "a b c") ] edits

let test_single_post_preserves_the_reply_target () =
  let sent = ref [] in
  let outcomes =
    run_adapter ~reply_to_message_id:"901"
      ~note_target:(fun target -> sent := target :: !sent)
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "unexpected streaming POST")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "unexpected edit")
      ~send_message:(fun ~content -> check string "complete answer" "hello" content; Ok ())
      [ reply_started; reply_text "hello"; reply_finished ]
  in
  check_single_ok "the reply settles" outcomes;
  check (list (option string)) "the one-shot POST refers to the original"
    [ Some "901" ] !sent

let test_rich_only_reply_reports_delivery_failure () =
  let run ?reply_to_message_id () =
    let sent = ref [] in
    let outcomes =
      run_adapter ?reply_to_message_id
        ~post_message:(fun ~nonce:_ ~content:_ -> fail "unexpected text POST")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "unexpected edit")
        ~send_message:(fun ~content:_ -> fail "unexpected text fallback")
        ~send_embed:(fun ~reply_to_message_id (embed : Discord_rest_client.embed) ->
          sent := (reply_to_message_id, embed.image) :: !sent;
          Error (Discord_rest_client.Network "embed send failed"))
        [ reply_started
        ; Masc.Keeper_chat_events.Image_block
            { url = "https://example.com/image.png"; caption = None }
        ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
        ; reply_finished ]
    in
    check (list (pair (option string) (option string))) "image carries the turn target"
      [ reply_to_message_id, Some "https://example.com/image.png" ] !sent;
    outcomes
  in
  check_single_network_error "referenced image failure" "embed send failed"
    (run ~reply_to_message_id:"901" ());
  check_single_network_error "unthreaded media failures also settle" "embed send failed" (run ())

let test_rich_attempt_boundary () =
  let module E = Masc.Keeper_chat_events in
  let image suffix =
    E.Image_block { url = "https://example.com/" ^ suffix; caption = None }
  in
  let run ?(withheld = false) events =
    let images = ref [] in
    let outcomes =
      run_adapter ~post_message:(fun ~nonce:_ ~content:_ -> fail "no text draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
        ~send_message:(fun ~content:_ -> Ok ())
        ~send_embed:(fun ~reply_to_message_id:_ embed ->
          images := embed.Discord_rest_client.image :: !images;
          Ok ())
        (reply_started :: image "retired.png" :: events)
    in
    (match outcomes, withheld with
     | [Error (Discord_rest_client.Other { request_id; reason = detail; body_bytes = 0 })], true ->
       check string "withheld" "keeper_chat_discord.media_withheld" request_id;
       check bool "the failed attempt's media was not published" true
         (contains detail "withheld" && contains detail "embeds=1")
     | results, false -> check_single_ok "one settlement" results
     | _ -> fail "omitting rich media needs an explicit delivery outcome");
    List.rev !images
  in
  let restart = E.Agent_core_runtime_attempt_started { runtime_id = None; attempt_index = Some 1 } in
  check (list (option string)) "a retry drops the earlier image and sends the selected image once"
    [Some "https://example.com/new.png"]
    (run [restart; image "new.png"; image "new.png";
          reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply "";
          reply_finished]);
  check (list (option string)) "a failed turn publishes no previous media" []
    (run ~withheld:true [E.event_error "provider timeout"]);
  check (list (option string)) "the next attempt inherits no omissions" []
    (run [restart; E.event_error "later failure"]);
  check (list (option string)) "a settled post owns the reply" []
    (run [reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled "";
          reply_finished])
;;

let chart_answer kind =
  Printf.sprintf
    "결과\n\n```chart\n{\"type\":\"%s\",\"title\":\"월별 주문\",\"labels\":[\"1월\",\"2월\"],\"series\":[{\"label\":\"완료\",\"values\":[12,34]}]}\n```\n\n끝" kind
;;

let test_negative_chart_baseline () =
  let module Plot = Masc.Keeper_chat_plot in
  let draw chart =
    match Plot.draw chart with
    | Ok plot -> plot.png
    | Error reason -> fail reason
  in
  List.iter (fun kind ->
    let source = Printf.sprintf
      "```chart\n{\"type\":\"%s\",\"title\":\"Loss\",\"yMax\":-10,\"series\":[{\"label\":\"A\",\"values\":[-12,-11]}]}\n```" kind
    in
    match Masc.Keeper_chat_blocks.parse_text_to_blocks source with
    | [ Chart ({ y_max = Some (-10.); _ } as chart) ] ->
      check bool (kind ^ " includes zero for a negative maximum") true
        (String.equal (draw chart) (draw { chart with y_max = None }))
    | _ -> fail "expected a chart with a negative maximum")
    [ "bar"; "area" ]
;;

let test_discord_figures () =
  let module Figures = Masc.Keeper_chat_discord_visuals in
  let module Plot = Masc.Keeper_chat_plot in
  let module Rest = Discord_rest_client in
  let project ?(filenames = []) ?(available_bytes = Attachment_store.max_video_bytes ()) answer =
    Figures.project ~filenames ~available_bytes answer
  in
  List.iter (fun kind ->
    let answer = chart_answer kind in
    match Masc.Keeper_chat_blocks.parse_text_to_blocks answer with
    | [ Text _; Chart chart; Text _ ] ->
      (match Plot.draw chart with
       | Error detail -> fail detail
       | Ok plot ->
         check bool "complete image" true (Rgb_png.has_complete_chunks plot.png);
         check bool "point labels remain readable" true (contains plot.summary "2월");
         check bool "exact values remain readable" true (contains plot.summary "34"))
    | _ -> fail "expected typed chart")
    [ "bar"; "area"; "line"; "pie" ];
  let answer = chart_answer "bar" in
  let numbers values upper =
    Printf.sprintf
      "```chart\n{\"title\":\"Balance\",\"yMax\":%s,\"series\":[{\"label\":\"A\",\"values\":[%s]}]}\n```"
      upper values
  in
  let exact = "9007199254740992" and rounded = "9007199254740993" in
  List.iter (fun source ->
    let result = project source in
    check string "preserve integers the chart would round" source result.content;
    check bool "no misleading chart" true (result.files = []))
    [ numbers (exact ^ "," ^ rounded) exact; numbers exact rounded ];
  check (list string) "an exactly representable large integer still plots" [ "image/png" ]
    (List.map Rest.upload_media_type (project (numbers exact exact)).files);
  let shown = project ~filenames:["chart-1.png"] answer in
  check (list string) "avoid explicit file names" [ "chart-2.png" ]
    (List.map Rest.upload_filename shown.files);
  check bool "chart JSON replaced with source values" true
    (not (contains shown.content "```") && contains shown.content "월별 주문" &&
     String.starts_with ~prefix:"결과" shown.content && String.ends_with ~suffix:"끝" shown.content);
  let exhausted = List.init Rest.max_files_per_message string_of_int in
  check string "no free file slot" answer (project ~filenames:exhausted answer).content;
  check string "no byte budget" answer (project ~available_bytes:0 answer).content;
  check string "open fence holds JSON" "before\n\n" (Figures.preview "before\n\n```chart\n{\"title\": ");
  let table = "| 제품 | 코드 |\n| --- | --- |\n| A | 005 |\n| 커피 | 7 |" in
  let small = project table in
  check bool "aligned code without numeric coercion" true
    (contains small.content "A    │ 005" && contains small.content "커피 │ 7");
  let large = project (table ^ "\n| " ^ String.make Rest.message_content_limit 'z' ^ " | 7 |") in
  check (list string) "retain large tables as readable files" ["text/plain"]
    (List.map Rest.upload_media_type large.files)
;;

let expanding_table =
  let rows = List.init 12 (fun _ -> "| A | 1 |") in
  String.concat "\n"
    ("| A | B |" :: "| --- | --- |" :: ("| " ^ String.make 80 'x' ^ " | 1 |") :: rows)
;;

let test_combined_figure_lengths () =
  let module Rest = Discord_rest_client in
  let check_message source expected =
    let projected = Masc.Keeper_chat_discord_visuals.project ~filenames:[]
      ~available_bytes:(Attachment_store.max_video_bytes ()) source in
    check (list string) "uploaded in source order" expected
      (List.map Rest.upload_media_type projected.files);
    check (pair (list string) (option string)) "no split within an aligned table"
      ([ projected.content ], None)
      (Text.final_parts ~text:projected.content ~trail:None);
    projected.content
  in
  let together = check_message (expanding_table ^ "\n\n" ^ expanding_table) [ "text/plain" ] in
  check bool "the first table is inline" true (String.starts_with ~prefix:"```\n" together);
  let values = List.init 100 string_of_int |> String.concat "," in
  let chart = Printf.sprintf
    "```chart\n{\"title\":\"Trend\",\"series\":[{\"label\":\"A\",\"values\":[%s]}]}\n```" values in
  let mixed = check_message (expanding_table ^ "\n\n" ^ chart) [ "text/plain"; "image/png" ] in
  check bool "the later chart's full key stays readable" true (contains mixed "100. #100")
;;

let test_table_upload_is_part_of_answer () =
  let module Rest = Discord_rest_client in
  let body = "| A | B |\n| --- | --- |\n| " ^ String.make Rest.message_content_limit 'x' ^ " | 1 |" in
  let run ?release_reply ?denial ~upload ~expected_answer notices =
    let receipts = ref [] and posts = ref [] and uploads = ref 0 in
    let armed = ref false in
    let authorize () =
      match denial with
      | Some why when !armed -> armed := false; Error why
      | None | Some _ -> Ok ()
    in
    let result =
      run_adapter ?release_reply ~authorize ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
        ~send_message:(fun ~content -> posts := content :: !posts; Ok ())
        ~send_embed:(fun ~reply_to_message_id:_ _ -> armed := true; Error (Rest.Network "optional embed"))
        ~send_files:(fun ~reply_to_message_id:_ ~files:(file, rest) ->
          incr uploads;
          check (list string) "the body goes in this upload" [ "text/plain" ]
            (List.map Rest.upload_media_type (file :: rest));
          upload)
        ~on_visible_reply:(fun ~answer outcome ->
          receipts := (Option.is_some answer, outcome) :: !receipts)
        [ reply_started; reply_details ("![logo](https://example.com/logo.png)\n\n" ^ body)
        ; reply_finished ]
    in
    check_single_network_error "first rich failure is reported" "optional embed" result;
    check int "no retry or send after withdrawal" (if Option.is_some denial then 0 else 1) !uploads;
    (match List.rev !posts with
     | summary :: notes ->
       check bool "a summary contains no table rows" false (contains summary "xxx");
       check (list string) "only an unreviewed omission notice, never repeated rows" notices notes
     | [] -> fail "missing summary");
    match !receipts with
    | [ (has_answer, outcome) ] ->
      check bool "only the full answer names the turn" expected_answer has_answer;
      check bool "the visible receipt follows the table upload" true
        (outcome = Result.map_error (fun _ -> Connector_laws.Possibly_visible) upload)
    | _ -> fail "expected one visible reply receipt"
  in
  let upload = Error (Rest.Network "table upload failed") in
  run ~upload ~expected_answer:false [ "파일 1개가 올라갔는지 확인하지 못했습니다." ];
  run ~release_reply:(fun ~draft:_ -> Ok ()) ~upload ~expected_answer:false [];
  run ~denial:Rest.Withdrawn ~upload ~expected_answer:false [];
  run ~denial:Rest.Unverifiable ~upload ~expected_answer:false [];
  run ~upload:(Ok ()) ~expected_answer:true []
;;

(* A channel that takes no files still takes text. The rows go out as the
   Keeper wrote them, and the missing attachments are counted. *)
let test_a_refused_table_file_goes_out_as_text () =
  let module Rest = Discord_rest_client in
  let table = "| A | B |\n| --- | --- |\n| " ^ String.make Rest.message_content_limit 'x' ^ " | 1 |" in
  let refused = Error (Rest.Http_status { request_id = "no-files"; code = 403; body_bytes = 0 }) in
  let run ~sends =
    let texts = ref [] and receipts = ref [] in
    let results =
      run_adapter ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
        ~send_message:(fun ~content ->
          texts := content :: !texts;
          if List.length !texts <= sends then Ok () else refused)
        ~send_files:(fun ~reply_to_message_id:_ ~files:_ -> refused)
        ~on_visible_reply:(fun ~answer outcome ->
          receipts := (Option.is_some answer, outcome) :: !receipts)
        [ reply_started; reply_details (chart_answer "bar" ^ "\n\n" ^ table); reply_finished ]
    in
    results, List.rev !texts, !receipts
  in
  let results, texts, receipts = run ~sends:max_int in
  check_single_ok "the whole answer is there" results;
  check bool "with a full receipt" true (receipts = [true, Ok ()]);
  (match texts with
   | summary :: rest ->
     check bool "first the text without the rows" false (contains summary "xxx");
     check string "then the rows and a notice about the missing picture"
       (table ^ "파일 1개를 올리지 못했습니다.") (String.concat "" rest)
   | [] -> fail "no text was sent");
  let results, texts, receipts = run ~sends:1 in
  check int "a refused row ends the text without a missing-file notice" 2 (List.length texts);
  check bool "refused rows fail the delivery" true (results = [refused]);
  check bool "and the answer is not complete" true
    (receipts = [false, Error Connector_laws.Possibly_visible])
;;

let test_chart_delivery_uses_the_settled_answer () =
  let module Rest = Discord_rest_client in
  let sent = ref [] in
  let outcome =
    run_adapter ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
      ~send_message:(fun ~content ->
        check bool "no source JSON" false (contains content "\"series\"");
        sent := "text" :: !sent; Ok ())
      ~send_files:(fun ~reply_to_message_id:_ ~files:(first, rest) ->
        sent := List.map Rest.upload_media_type (first::rest) @ !sent; Ok ())
      [ reply_started; reply_details (chart_answer "area"); reply_finished ]
  in
  check_single_ok "chart posted" outcome;
  check (list string) "text first, a single image at settlement" ["text";"image/png"] (List.rev !sent)
;;

let test_final_derived_embed_affects_settlement () =
  let seen = ref [] in
  let outcomes =
    run_adapter ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
      ~send_message:(fun ~content:_ -> seen := "text" :: !seen; Ok ())
      ~send_embed:(fun ~reply_to_message_id:_ _ ->
        seen := "image" :: !seen;
        Error (Discord_rest_client.Network "no image"))
      ~on_visible_reply:(fun ~answer outcome ->
        check bool "text has its own receipt" true (Option.is_some answer && Result.is_ok outcome);
        seen := "visible" :: !seen)
      [ reply_started; reply_details "![diagram](https://example.com/diagram.png)"; reply_finished ]
  in
  check (list string) "media attempts finish before the visible receipt"
    ["text"; "image"; "visible"] (List.rev !seen);
  check_single_network_error "partial delivery" "no image" outcomes;
  let missing = Masc.Keeper_chat_events.Audio_block
      { token = Voice_bridge_core.fresh_audio_token (); mime = "audio/mpeg"
      ; message_text = "unavailable"; duration_sec = None } in
  let posts = ref [] in
  let outcomes =
    run_adapter ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
      ~send_message:(fun ~content -> posts := content :: !posts; Ok ())
      ~send_embed:(fun ~reply_to_message_id:_ _ -> Error (Discord_rest_client.Network "no image"))
      [ reply_started; missing; reply_details "![diagram](https://example.com/diagram.png)"
      ; reply_finished ]
  in
  check (list string) "missing audio is reported once despite the lost image"
    ["![diagram](https://example.com/diagram.png)"; "파일 1개를 읽지 못해 올리지 못했습니다."]
    (List.rev !posts);
  check_single_network_error "the notice preserves the image error" "no image" outcomes
;;

let with_saved_media test =
  let base_path = Filename.temp_dir "masc-discord-turn-" "" in
  let store = Attachment_store.create ~base_path in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let save origin filename mime data =
    match Attachment_store.put ~origin ~declared_mime:mime ~filename ~created_by:"keeper"
            ~retention:Attachment_store.Durable store ~bytes:data with
    | Ok meta -> meta.id
    | Error error -> fail (Attachment_store.put_error_to_string error)
  in
  test ~base_path ~store ~save
;;

let sha256_of id = Result.get_ok (Attachment_store.parse_id id)

let media_event id =
  Masc.Keeper_chat_events.Attachment_emitted
    { attachment_id = sha256_of id; role = Attachment_assistant; tool_call_id = None; caption = None }

let test_failed_attempt_keeps_media_out_of_the_channel () =
  let module E = Masc.Keeper_chat_events in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let file = save Model_generated "internal.txt" "text/plain" "not released" in
  let image =
    E.Image_block { url = "https://example.com/internal.png"; caption = Some "internal" }
  in
  let link =
    E.Link_block { url = "https://example.com/report"; title = "internal"
                 ; description = None; image = None }
  in
  let clip = E.Audio_block
      { token = Voice_bridge_core.fresh_audio_token (); mime = "audio/mpeg"
      ; message_text = "not stored"; duration_sec = None }
  in
  let run ~reject =
    let observations = ref [] and files = ref [] and receipts = ref [] in
    let observe value = observations := value :: !observations in
    let results =
      run_adapter ~destination:{ base_path; keeper_name = "atlas" }
        ~post_message:(fun ~nonce:_ ~content:_ -> observe "draft"; Ok "501")
        ~edit_message:(fun ~message_id ~content ->
          check string "replaced the original" "501" message_id;
          check bool "no internal details" false (contains content "internal");
          observe "notice";
          if reject then Error (Discord_rest_client.Network "edit unavailable") else Ok ())
        ~send_message:(fun ~content:_ -> fail "no duplicate notice")
        ~send_embed:(fun ~reply_to_message_id:_ _ -> fail "no stale image or link")
        ~prepare_files:(fun ~reply_to_message_id:_ ~files:_ -> fail "no upload preparation")
        ~on_upload:(fun (group : Masc.Connector_upload.t) ->
          check bool "file unavailable before upload" true
            (group.provider = Discord && not group.required && group.status = Unshared);
          files := group.count :: !files)
        ~on_visible_reply:(fun ~answer result ->
          check bool "error notice is not an answer" true (Option.is_none answer);
          receipts := Result.is_ok result :: !receipts)
        [ reply_started; reply_text "draft "; image; image; link; media_event file; media_event file
        ; clip; E.event_error "internal provider error"; reply_finished ]
    in
    check (list string) "only the draft and its replacement" ["draft"; "notice"]
      (List.rev !observations);
    check (list bool) "the notice has its own receipt" [not reject] !receipts;
    check int "one file and one unavailable clip" 2 (List.fold_left (+) 0 !files);
    results
  in
  (match run ~reject:false with
   | [Error (Discord_rest_client.Other { request_id; reason = detail; body_bytes = 0 })] ->
     check string "local delivery outcome" "keeper_chat_discord.media_withheld" request_id;
     check bool "explicit omission with no private detail" true
       (contains detail "withheld" && contains detail "embeds=2"
        && contains detail "files=2" && not (contains detail "https:")
        && not (contains detail file) && not (contains detail "internal"))
   | _ -> fail "missing error-turn delivery evidence");
  check_single_network_error "the first network failure wins" "edit unavailable"
    (run ~reject:true)
;;

let media_only_reply = reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""

let run_generated ?release_reply ?(send_message = fun ~content:_ -> Ok ()) ?on_upload ?(real_clock = false) ?(authorize = fun () -> Ok ())
    ~base_path ?(answer = media_only_reply) ~prepare_files files =
  let receipts = ref [] in
  let result = run_adapter ?release_reply ?on_upload ~real_clock ~authorize
    ~destination:{ base_path; keeper_name = "atlas" } ~reply_to_message_id:"505"
    ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
    ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
    ~send_message
    ~prepare_files:(fun ~reply_to_message_id ~files:(first, rest) ->
      check (option string) "reply reference for every part" (Some "505") reply_to_message_id;
      prepare_files (List.map Discord_rest_client.upload_filename (first :: rest)))
    ~on_visible_reply:(fun ~answer outcome ->
      receipts := (Option.is_some answer, outcome) :: !receipts)
    (reply_started :: List.map media_event files @ [answer; reply_finished])
  in
  result, !receipts
;;

let test_missing_file_after_review () =
  let module R = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let id = save Model_generated "result.txt" "text/plain" "file" in
  let run ?release_reply answer ~expected ~upload ~receipt =
    let messages = ref [] and attempts = ref 0 and groups = ref [] in
    let send_message ~content =
      messages := content :: !messages;
      if List.length !messages = 1 then Ok () else Error (R.Network "notice lost")
    in
    let prepare_files _ =
      Ok (fun () -> incr attempts; Error (R.Network "upload lost"))
    in
    let on_upload (group : Masc.Connector_upload.t) =
      groups := (group.required, group.count, group.status) :: !groups
    in
    let result, receipts =
      run_generated ?release_reply ~base_path ~answer ~send_message ~prepare_files ~on_upload [id]
    in
    check (list string) "only permitted posts, each once" expected (List.rev !messages);
    check bool "the notice cannot change the answer receipt" true (receipts = [receipt]);
    match upload with
    | None ->
      check int "a withheld file never posts" 0 !attempts;
      check bool "no upload report" true (!groups = []);
      check (list bool) "one failed review" [true] (List.map Result.is_error result)
    | Some required ->
      check int "no repeated upload" 1 !attempts;
      check bool "one uncertain upload" true
        (!groups = [required, 1, Connector_laws.Share_unknown]);
      check_single_network_error "the original upload error survives" "upload lost" result
  in
  let answer = reply_details "Here." in
  let release_reply ~draft:_ = Ok () in
  run ~release_reply answer ~expected:["Here."] ~upload:(Some false) ~receipt:(true, Ok ());
  run ~release_reply media_only_reply ~expected:[] ~upload:(Some true)
    ~receipt:(false, Error Connector_laws.Possibly_visible);
  run ~release_reply:(fun ~draft:_ -> Error "held") answer
    ~expected:[Masc.Keeper_chat_run_signal.answer_not_sent_notice] ~upload:None ~receipt:(false, Ok ());
  run answer ~expected:["Here."; "파일 1개가 올라갔는지 확인하지 못했습니다."]
    ~upload:(Some false) ~receipt:(true, Ok ())
;;

let test_review_hides_an_image_of_this_server () =
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let id = save Model_generated "chart.txt" "text/plain" "chart" in
  let digest = Agent_core_sha256.to_hex (sha256_of id) in
  let drafts = ref [] in
  let outcomes =
    run_adapter ~destination:{ base_path; keeper_name = "atlas" }
      ~release_reply:(fun ~draft -> drafts := draft :: !drafts; Error "held")
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
      ~send_message:(fun ~content:_ -> Ok ())
      ~prepare_files:(fun ~reply_to_message_id:_ ~files:_ ->
        Ok (fun () -> fail "a held file is not posted"))
      [ reply_started
      ; Masc.Keeper_chat_events.Image_block
          { url = Attachment_store.url_of_id id; caption = None }
      ; reply_details ("The chart is " ^ digest)
      ; reply_finished
      ]
  in
  check (list bool) "the answer is held" [ true ] (List.map Result.is_error outcomes);
  check (list bool) "the one draft leaves out the file's digest" [ false ]
    (List.map (fun draft -> contains draft digest) !drafts)
;;

let test_upload_groups () =
  let module R = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let count = R.max_files_per_message in
  let names = List.init (2 * count + 1) (fun i -> Printf.sprintf "result-%d.txt" i) in
  let ids = List.map (fun name -> save Model_generated name "text/plain" name) names in
  let prepared = ref [] and attempts = ref [] in
  let prepare_files files =
    prepared := files :: !prepared;
    let part = List.length !prepared in
    Ok (fun () ->
      let retry = part = 2 && !attempts = [1] in
      attempts := part :: !attempts;
      if retry then Error (R.Rate_limited { request_id = "busy"; retry_after_sec = 0. })
      else Ok (string_of_int (800 + part)))
  in
  let seen = ref [] in
  let on_upload (report : Masc.Connector_upload.t) =
    seen := (report.required, report.count, report.status) :: !seen
  in
  let outcome, receipts =
    run_generated ~on_upload ~real_clock:true ~base_path ~prepare_files (ids @ ids)
  in
  check bool "only one receipt per group, retaining its confirmed message id" true
    (List.rev !seen =
     [true, count, Connector_laws.Shared (Some ["801"]);
      true, count, Shared (Some ["802"]); true, 1, Shared (Some ["803"])]);
  seen := [];
  check_single_ok "complete in three requests" outcome;
  check (list int) "only the second request is repeated" [1;2;2;3] (List.rev !attempts);
  check (list int) "one preparation per distinct batch" [count;count;1]
    (List.rev_map List.length !prepared);
  check (list string) "first occurrence across all batches" names (List.concat (List.rev !prepared));
  check bool "media-only delivery confirmed" true (receipts = [false, Ok ()]);
  let live = ref true and sent = ref 0 in
  let prepare_files _ = Ok (fun () -> incr sent; live := false; Ok "804") in
  let outcome, receipts = run_generated ~on_upload ~base_path ~authorize:(fun () -> Discord_rest_client.permission !live) ~prepare_files ids in
  check bool "withdrawal has no ids of its own" true
    (List.rev !seen =
     [true, count, Connector_laws.Shared (Some ["804"]);
      true, count, Unshared; true, 1, Unshared]);
  check int "a rebind retires every unsent batch" 1 !sent;
  check bool "withdrawn is not a transport error" true (outcome = [Error R.Delivery_withdrawn]);
  check bool "retain the first posted batch on partial failure" true
    (receipts = [false, Error Connector_laws.Possibly_visible])
;;

let test_discord_upload_interruption () =
  let module U = Masc.Connector_upload in
  let module R = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let ids = List.init (2 * R.max_files_per_message + 1) (fun i ->
    let name = Printf.sprintf "item%d.txt" i in save Model_generated name "text/plain" name) in
  let run ~before =
    let reports = ref [] and receipts = ref [] and n = ref 0 in
    let prepare_files ~reply_to_message_id:_ ~files:_ =
      incr n;
      if !n = 2 && before then raise (Eio.Cancel.Cancelled Exit);
      Ok (fun () ->
        if !n = 2 then raise (Eio.Cancel.Cancelled Exit)
        else Ok "123")
    in
    (match run_adapter
       ~destination:{ base_path; keeper_name = "atlas" }
       ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
       ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
       ~send_message:(fun ~content:_ -> fail "no text")
       ~prepare_files
       ~on_upload:(fun (group : U.t) -> reports := group.status :: !reports)
       ~on_visible_reply:(fun ~answer:_ result -> receipts := result :: !receipts)
       (reply_started :: List.map media_event ids @ [media_only_reply; reply_finished]) with
     | exception Eio.Cancel.Cancelled Exit -> ()
     | _ -> fail "cancellation escaped as success");
    check int "unattempted tail" 2 !n;
    check bool "confirmed, interrupted and unattempted groups" true
      (List.rev !reports =
       [Connector_laws.Shared (Some ["123"]); (if before then Unshared else Share_unknown); Unshared]);
    check bool "the prior send remains visible" true
      (!receipts = [Error Connector_laws.Possibly_visible])
  in
  run ~before:true;
  run ~before:false
;;

let test_group_upload_bytes () =
  let module R = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let half = R.max_message_request_bytes / 2 in
  let file name c = save Model_generated name "text/plain" (String.make half c) in
  let left = file "left.txt" 'a' in
  let right = file "right.txt" 'b' in
  let last = save Model_generated "last.txt" "text/plain" "end" in
  let batches = ref [] in
  let prepare_files files = Ok (fun () -> batches := files :: !batches; Ok (string_of_int (List.length !batches))) in
  let result, _ = run_generated ~base_path ~prepare_files [left; right; last] in
  check_single_ok "two individually deliverable large uploads" result;
  check (list (list string)) "framing forces a split and the next file still fits"
    [["left.txt"]; ["right.txt"; "last.txt"]] (List.rev !batches)
;;

let test_refused_middle_upload () =
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let text name = save Model_generated name "text/plain" name in
  (* The video fits the store, but multipart framing puts it over the
     Discord request limit even when sent alone. *)
  let header = "\x00\x00\x00\x18ftypM4V \x00\x00\x00\x00M4V isom" in
  let padding = Discord_rest_client.max_message_request_bytes - String.length header in
  let video = save Model_generated "middle.mp4" "video/mp4" (header ^ String.make padding '\x00') in
  let posted = ref [] in
  let prepare_files files = Ok (fun () -> posted := files :: !posted; Ok (string_of_int (List.length !posted))) in
  let result, receipts = run_generated ~base_path ~prepare_files
      [text "left.txt"; video; text "right.txt"] in
  check (list (list string)) "both neighbors post separately and in order"
    [["left.txt"]; ["right.txt"]] (List.rev !posted);
  (match result with
   | [Error (Discord_rest_client.Request_refused _)] -> ()
   | _ -> fail "expected one refusal for the oversized upload");
  check bool "media-only reply is partially visible" true
    (receipts = [false, Error Connector_laws.Possibly_visible])
;;

let with_generated_files_and_table test =
  let module R = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let ids = List.init R.max_files_per_message (fun i ->
    let name = Printf.sprintf "file-%d.txt" i in
    save Model_generated name "text/plain" name)
  in
  let table = "| A | B |
| --- | --- |
| " ^ String.make R.message_content_limit 'x' ^ " | 1 |" in
  test ~base_path ~ids ~table
;;

let test_group_table_receipt () =
  let module R = Discord_rest_client in
  with_generated_files_and_table @@ fun ~base_path ~ids ~table ->
  let run ~fail_batch expected =
    let batches = ref [] and notices = ref [] in
    let send_message ~content =
      if !batches <> [] then notices := content :: !notices;
      Ok ()
    in
    let prepare_files files = Ok (fun () ->
      batches := files :: !batches;
      if List.length !batches = fail_batch then Error (R.Network "upload failed")
      else Ok (string_of_int (List.length !batches)))
    in
    let reports = ref [] in
    let on_upload (group : Masc.Connector_upload.t) =
      reports := (group.required, group.status) :: !reports in
    let result, receipts = run_generated ~send_message ~on_upload ~base_path ~answer:(reply_details table) ~prepare_files ids in
    check bool "table remains essential and attachments remain supplementary" true
      (List.rev !reports =
       [false, (if fail_batch = 1 then Connector_laws.Share_unknown else Shared (Some ["1"]));
        true, (if fail_batch = 2 then Share_unknown else Shared (Some ["2"]))]);
    (match expected with
     | true, _ ->
       let sent =
         match !notices with
         | [ text ] -> text
         | texts -> failf "expected one file notice after posting, got %d" (List.length texts)
       in
       let expected = Masc.Keeper_chat_left_out.(
         notice (files empty Connector_laws.Share_unknown ~count:R.max_files_per_message))
       in
       check (option string) "the notice counts the unconfirmed files" expected (Some sent);
       check_single_ok "the answer stands without its files" result
     | false, _ ->
       check (list string) "only the table is unconfirmed"
         [ "파일 1개가 올라갔는지 확인하지 못했습니다." ] !notices;
       check_single_network_error "failed part notified" "upload failed" result);
    check (list int) "required table follows generated files" [R.max_files_per_message;1]
      (List.rev_map List.length !batches);
    check bool "only a missing table invalidates the answer" true (receipts = [expected])
  in
  run ~fail_batch:1 (true, Ok ());
  run ~fail_batch:2 (false, Error Connector_laws.Possibly_visible)
;;


let test_labels_use_the_policy_at_settlement () =
  let open Masc in
  let module M = Keeper_chat_reply_media in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let value = "pearl-fixture" and keeper_name = "atlas" in
  let late = sha256_of (save Model_generated ("late-" ^ value ^ ".txt") "text/plain" "report") in
  let second = sha256_of (save Model_generated "second.txt" "text/plain" "second") in
  let attach ?title batch sha256 =
    M.collect batch (M.Stored sha256)
      (M.reply_attachment ~batch ~base_path ~keeper_name ~title sha256)
  in
  let unavailable t sha256 = M.collect t (M.Stored sha256) (Unavailable "missing") in
  let pending = unavailable (unavailable M.empty late) late in
  check (list string) "one unavailable file before recovery" ["missing"] (M.refusals pending);
  let excluded = M.collect pending (M.Stored late) Excluded in
  check (list string) "no refusal after policy exclusion" [] (M.refusals excluded);
  let recovered = attach (attach pending second) late in
  let batch = attach ~title:("caption " ^ value) recovered late in
  check int "the repeated attachment adds no file" 2 (M.count batch);
  check (list string) "a successful lookup supersedes the earlier refusal" [] (M.refusals batch);
  check (list string) "a later missing alias does not duplicate a ready file"
    [] (M.refusals (unavailable batch late));
  check (result unit string) "masking changed while the stream was open" (Ok ())
    (Keeper_secret_projection.set_env_entry ~base_path ~keeper_name
       ~scope:Keeper_secret ~name:"REPORT_CODE" ~value);
  match Result.get_ok (M.prepare ~base_path ~keeper_name batch) with
  | [file; other] ->
    check string "the later file stays second after recovery" "second.txt" other.filename;
    check string "name at settlement" "late-[REDACTED].txt" file.filename;
    check (option string) "caption at settlement" (Some "caption [REDACTED]") file.title
  | _ -> fail "two distinct files should remain"
;;

let test_unavailable_file_labels () =
  let open Masc in
  let module M = Keeper_chat_reply_media in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let keeper_name = "atlas" in
  let first = sha256_of (save Model_generated "first.txt" "text/plain" "one") in
  let second = sha256_of (save Model_generated "second.txt" "text/plain" "two") in
  let attach batch sha256 =
    M.collect batch (M.Stored sha256)
      (M.reply_attachment ~batch ~base_path ~keeper_name ~title:(Some "private") sha256)
  in
  let failed = M.collect M.empty (M.audio_reference "missing") (Unavailable "offline") in
  let batch = attach (attach (attach failed first) second) first in
  let calls = Atomic.make 0 in
  let snapshot () = Atomic.incr calls; failwith "private" in
  let prepare = M.For_testing.prepare_with_snapshot ~snapshot in
  check bool "an unread file needs no policy" true (prepare failed = Ok []);
  (match prepare batch with
   | Ok _ -> fail "unmasked files reached delivery"
   | Error failure ->
     check int "each readable file counted once" 2 failure.count;
     check bool "no exception details in the refusal" false (contains failure.detail "private"));
  check int "one snapshot for the whole batch" 1 (Atomic.get calls);
  check (list string) "the unread file stays separate" [ "offline" ] (M.refusals batch);
  let cancel () = raise (Eio.Cancel.Cancelled Exit) in
  (match M.For_testing.prepare_with_snapshot ~snapshot:cancel batch with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | _ -> fail "cancellation was turned into a refusal")
;;

let test_recovered_voice_clip () =
  let open Masc in
  let module M = Keeper_chat_reply_media in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let keeper_name = "atlas" and token = Voice_bridge_core.fresh_audio_token () in
  let clip = M.audio_reference token in
  let voice batch =
    M.collect batch clip
      (M.load_local_audio_clip ~batch ~base_path ~keeper_name ~message_text:"voice" clip)
  in
  let attach batch sha256 =
    M.collect batch (M.Stored sha256)
      (M.reply_attachment ~batch ~base_path ~keeper_name ~title:None sha256)
  in
  let second = sha256_of (save Model_generated "second.txt" "text/plain" "second") in
  let pending = attach (voice M.empty) second in
  check int "the clip has not been written yet" 1 (List.length (M.refusals pending));
  let bytes = "ID3\x03\x00\x00\x00\x00\x00\x00spoken words" in
  let dir = Filename.concat (Common.masc_dir_from_base_path ~base_path)
      Voice_bridge_core.audio_dirname in
  Fs_compat.mkdir_p dir;
  Fs_compat.save_file (Filename.concat dir (token ^ ".mp3")) bytes;
  let capture = sha256_of (save Tool_capture "capture.mp3" "audio/mpeg" bytes) in
  let recovered = attach (voice pending) capture in
  check int "the clip and its hash count once" 2 (M.count recovered);
  check (list string) "the recovered clip keeps the first position"
    ["voice.mp3"; "second.txt"]
    (List.map (fun (file : M.item) -> file.filename)
       (Result.get_ok (M.prepare ~base_path ~keeper_name recovered)));
  check (list string) "the clip is available now" [] (M.refusals recovered);
  (* The authorized clip fits by itself. The second file already occupies
     part of the reply, and the separate tool capture is excluded. *)
  let key = Env_config_runtime.Attachments.max_video_bytes_env in
  Masc_test_deps.with_file_owned_values [key, string_of_int (String.length bytes)] @@ fun () ->
  let refused = attach (voice pending) capture in
  check int "only the second file was admitted" 1 (M.count refused);
  check (list string) "the excluded capture preserves the clip refusal"
    ["reply files exceed the local byte limit"] (M.refusals refused)
;;

let test_generated_labels_and_metadata () =
  let module E = Masc.Keeper_chat_events in
  let module Rest = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store ~save ->
  let value = "orchard-fixture" and keeper_name = "atlas" in
  check (result unit string) "keeper-specific masking" (Ok ())
    (Masc.Keeper_secret_projection.set_env_entry ~base_path ~keeper_name
       ~scope:Keeper_secret ~name:"REPORT_CODE" ~value);
  let id = save Model_generated ("report-" ^ value ^ ".txt") "text/plain" "report contents" in
  let body = ref None in
  let run answer = run_adapter
    ~destination:{ base_path; keeper_name }
    ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
    ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
    ~send_message:(fun ~content:_ -> Ok ())
    ~send_files:(fun ~reply_to_message_id ~files ->
      let document = Rest.prepare_files ~channel_id:"12" ?reply_to_message_id ~files ()
                     |> Result.get_ok in
      let _, _, payload = Rest.build_document_request ~token:"test" document in
      body := Some payload;
      Ok ())
    [reply_started; media_event id
    ; E.Attachment_emitted
        { attachment_id = sha256_of id; role = Attachment_assistant
        ; tool_call_id = None; caption = Some ("Report " ^ value) }
    ; answer; reply_finished]
  in
  List.iter (fun answer ->
    body := None;
    check_single_ok "valid upload" (run answer);
    let text = Option.get !body in
    check bool "masked filename" true (contains text "report-[REDACTED].txt");
    check bool "masked later caption" true (contains text "Report [REDACTED]");
    check bool "no raw name or caption" false (contains text value);
    check bool "unchanged contents" true (contains text "report contents"))
    [media_only_reply; reply_details "Result"];
  let file =
    Attachment_store.get_meta_by_sha256 store
      ~sha256:(sha256_of id)
    |> Result.get_ok |> Option.get
  in
  let hex = Agent_core_sha256.to_hex file.sha256 in
  let sidecar = Filename.concat (Attachment_store.root_dir store)
      (Printf.sprintf "meta/%s/%s.json" (String.sub hex 0 2) hex) in
  let original = Yojson.Safe.from_file sidecar |> Yojson.Safe.Util.to_assoc in
  List.iter (fun (key, attr) ->
    Yojson.Safe.to_file sidecar (`Assoc ((key, attr) :: List.remove_assoc key original));
    body := None;
    check bool "inconsistent local file fails delivery" true
      (match run media_only_reply with [Error (Rest.Request_refused _)] -> true | _ -> false);
    check (option string) "no upload" None !body)
    ["bytes", `Int (file.bytes + 1); "mime_type", `String "text/plain; charset=utf-8"]
;;

let test_checkpoint_respects_keeper_pins () =
  let module Rest = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store ~save:_ ->
  let save keeper =
    match Attachment_store.put ~origin:Model_generated ~declared_mime:"text/plain"
            ~filename:(keeper ^ ".txt") ~created_by:"keeper" ~retention:(Ephemeral { keeper })
            store ~bytes:("generated for " ^ keeper) with
    | Ok meta -> media_event meta.id
    | Error error -> fail (Attachment_store.put_error_to_string error)
  in
  let local = save "atlas" and other = save "mira" in
  let posted = ref [] in
  let send_files ~reply_to_message_id ~files =
    match Rest.prepare_files ~channel_id:"123" ?reply_to_message_id ~files () with
    | Error detail -> fail detail
    | Ok document ->
      let _, _, body = Rest.build_document_request ~token:"fixture" document in
      check bool "the pinned bytes reach the multipart body" true (contains body "generated for atlas");
      check bool "another Keeper's bytes stay private" false (contains body "generated for mira");
      posted := List.map Rest.upload_filename (fst files :: snd files) :: !posted;
      Ok ()
  in
  let checkpoint = reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint "" in
  check_single_ok "the checkpoint completed"
    (run_adapter ~destination:{ base_path; keeper_name = "atlas" } ~send_files
       ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
       ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
       ~send_message:(fun ~content:_ -> Ok ())
       [reply_started; other; local; local; checkpoint; reply_finished]);
  check (list (list string)) "only the current Keeper's file, once" [["atlas.txt"]] !posted
;;

let test_upload_caption_boundary () =
  let module Media = Masc.Keeper_chat_discord_media in
  let module Rest = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  Eio_main.run @@ fun _ ->
  let filename = "report.txt" and media_type = "text/plain" and body = "table" in
  let id = save Model_generated filename media_type body in
  let media = Media.create ~destination:{ base_path; keeper_name = "atlas" } () in
  let before = String.make (Rest.upload_description_limit - 1) 'x' in
  let caption = Some (before ^ "\u{1112}\u{1161}\u{11ab}") in
  Media.attachment media ~attachment_id:(sha256_of id) ~caption;
  match Media.finish media ~reply_to_message_id:None with
  | [Upload (file, [])] ->
    check (option string) "the description ends before the syllable" (Some before) file.description;
    let expected = Rest.upload_metadata ~filename ~media_type ~description:before
      (String.length body) in
    check bool "the prepared request carries the same description" true
      (expected = Ok (Rest.metadata_of_upload file.upload))
  | _ -> fail "expected one prepared upload"
;;

let test_uploads_resolve_at_the_keeper_boundary () =
  let module E = Masc.Keeper_chat_events in
  let module Rest = Discord_rest_client in
  with_saved_media @@ fun ~base_path ~store ~save ->
  let image = save Model_generated "result.png" "image/png" (Base64.decode_exn
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jpTcAAAAASUVORK5CYII=") in
  (* An existing deduplicated clip can still carry its playback name. *)
  let clip = save Model_generated (Voice_bridge_core.fresh_audio_token () ^ ".mp3") "audio/mpeg"
      "ID3\x03\x00\x00\x00\x00\x00\x00spoken words" in
  let doc = save Model_generated "table.txt" "text/plain" "day,value\nMon,7" in
  let incoming = save Connector_inbound "input.txt" "text/plain" "private input" in
  let capture = save Tool_capture "screen.txt" "text/plain" "only on explicit post" in
  let uploaded = ref [] in
  let attach role id =
    E.Attachment_emitted { attachment_id = sha256_of id; role; tool_call_id = None; caption = None }
  in
  let outcomes =
    run_adapter ~destination:{ base_path; keeper_name = "atlas" }
      ~reply_to_message_id:"505"
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no draft")
      ~send_message:(fun ~content:_ -> fail "no local URL")
      ~send_embed:(fun ~reply_to_message_id:_ _ -> fail "no internal URLs in embeds")
      ~send_files:(fun ~reply_to_message_id ~files:(first, rest) ->
        check (option string) "thread reply target" (Some "505") reply_to_message_id;
        uploaded := List.map (fun file -> Rest.upload_filename file, Rest.upload_media_type file)
          (first :: rest);
        Ok ())
      [ reply_started; attach Attachment_user incoming; attach (Attachment_tool None) capture
      ; attach Attachment_assistant incoming; attach Attachment_assistant image
      ; E.Image_block { url = Attachment_store.url_of_id image; caption = Some "chart" }
      ; attach (Attachment_tool None) clip
      ; E.Audio_block { token = clip; mime = "audio/mpeg"; message_text = "voice"; duration_sec = None }
      ; E.Agent_core_media_delta
          { index = 1; media_type = "text/plain"; media_ref = Attachment_store.url_of_id doc
          ; source_type = Agent_core.Types.Base64_kind
          ; response = {response_generation = 1; response_scope = 0} }
      ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
      ; reply_finished ]
  in
  check (list (pair string string)) "only generated media, in order and once"
    [ "result.png", "image/png"; "voice.mp3", "audio/mpeg"; "table.txt", "text/plain" ] !uploaded;
  check_single_ok "one successful rich reply" outcomes;
  let module Outcome = Masc.Keeper_turn_outcome in
  let base_url = "https://masc.example.com" in
  let media_only = reply_details ~turn_outcome:Outcome.No_visible_reply "" in
  let local_url = Attachment_store.url_of_id image in
  let delta = E.Agent_core_media_delta
      { index = 0; media_type = "image/png"; media_ref = local_url
      ; source_type = Agent_core.Types.Base64_kind
      ; response = {response_generation = 0; response_scope = 0} } in
  let no_upload ?on_visible_reply ?on_upload ~expected events =
    let texts = ref [] in
    let results =
      run_adapter ~destination:{ base_path; keeper_name = "atlas" } ~base_url ?on_visible_reply ?on_upload
        ~post_message:(fun ~nonce:_ ~content:_ -> fail "unexpected draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "unexpected edit")
        ~send_message:(fun ~content -> texts := content :: !texts; Ok ())
        ~send_embed:(fun ~reply_to_message_id:_ _ -> fail "unexpected embed")
        ~send_files:(fun ~reply_to_message_id:_ ~files:_ -> fail "unexpected file upload")
        (reply_started :: events @ [reply_finished])
    in
    check (list string) "only requested text or status is sent" expected (List.rev !texts);
    results
  in
  let quoted = "![quoted](" ^ base_url ^ local_url ^ ")" in
  check_single_ok "a Markdown reference never authorizes reading a local file"
    (no_upload ~expected:[quoted] [reply_details quoted]);
  let remote = E.Image_block { url = "https://example.com/retired.png"; caption = None } in
  let pending = [attach (Attachment_tool None) image; delta; remote] in
  List.iter (fun terminal ->
    check_single_ok "no rich result escapes an abandoned or externally delivered attempt"
      (no_upload ~expected:[] (pending @ terminal)))
    [ []; [reply_details ~turn_outcome:Outcome.Input_restart ""]
    ; [reply_details ~turn_outcome:Outcome.Terminal_effect_settled ""]
    ; [reply_details ~turn_outcome:Outcome.Handed_to_next_turn ""] ];
  let completed_post = E.External_effect_completed
      { target = Masc.Keeper_surface_post.Delivered_to_discord { channel_id = "other" } } in
  let status = Masc.Keeper_chat_blocks.status_kind_connector_text in
  let approval = status Masc.Keeper_chat_blocks.Awaiting_gate_approval in
  let waiting = reply_details ~turn_outcome:Outcome.Awaiting_gate_approval "" in
  check_single_ok "private captures and incoming files are never announced"
    (no_upload ~expected:[approval] [attach Attachment_user incoming; attach (Attachment_tool None) capture; waiting]);
  let restart = E.Agent_core_runtime_attempt_started { runtime_id = None; attempt_index = Some 1 } in
  check_single_ok "a discarded attempt cannot affect the next approval"
    (no_upload ~expected:[approval] (pending @ [restart; waiting]));
  List.iter (fun (paused, first_message, receipt) ->
    let sent = ref [] in
    let send what = sent := what :: !sent; Ok () in
    check_single_ok "a paused run publishes this run's files"
      (run_adapter ~destination:{ base_path; keeper_name = "atlas" } ~base_url
         ~post_message:(fun ~nonce:_ ~content:_ -> fail "unexpected draft")
         ~edit_message:(fun ~message_id:_ ~content:_ -> fail "unexpected edit")
         ~send_message:(fun ~content -> send content)
         ~send_embed:(fun ~reply_to_message_id:_ _ -> send "embed")
         ~send_files:(fun ~reply_to_message_id:_ ~files:(first, rest) ->
           send (String.concat "," (List.map Rest.upload_filename (first :: rest))))
         ((reply_started :: pending)
          @ [paused] @ receipt @ [reply_finished]));
    check (list string) "each part arrives once"
      [ first_message; "embed"; "result.png" ] (List.rev !sent))
    (List.concat_map
       (fun receipt ->
         [ reply_details ~turn_outcome:Outcome.Continuation_checkpoint "",
           status Masc.Keeper_chat_blocks.Continuation_checkpoint, receipt
         ; waiting, approval, receipt
         ; reply_details ~turn_outcome:Outcome.Awaiting_gate_approval "초안이에요.", "초안이에요.", receipt ])
       [ []; [completed_post] ]);
  List.iter (fun notice_delivered ->
    let posts = ref [] and uploads = ref 0 in
    let lost = Rest.Network "private upload failure" in
    let outcomes =
      run_adapter ~destination:{ base_path; keeper_name = "atlas" } ~base_url
        ~post_message:(fun ~nonce:_ ~content:_ -> fail "unexpected draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "unexpected edit")
        ~send_message:(fun ~content ->
          posts := content :: !posts;
          if List.length !posts = 1 || notice_delivered then Ok ()
          else Error (Rest.Network "notice failed"))
        ~send_files:(fun ~reply_to_message_id:_ ~files:_ -> incr uploads; Error lost)
        [reply_started; attach (Attachment_tool None) image; reply_details "Here."; reply_finished]
    in
    check int "never retry a share after a lost response" 1 !uploads;
    check (list string) "tell only what is known, once"
      ["Here."; "파일 1개가 올라갔는지 확인하지 못했습니다."] (List.rev !posts);
    check bool "an untold omission keeps its original failure" true
      (outcomes = [if notice_delivered then Ok () else Error lost]))
    [true; false];
  let sha256 = match Attachment_store.parse_id image with Ok sha -> sha | Error detail -> fail detail in
  (match Attachment_store.delete_unreferenced store ~sha256 with
   | Ok true -> ()
   | Ok false -> fail "missing chart fixture"
   | Error detail -> fail detail);
  let missing_voice = E.Audio_block
      { token = Voice_bridge_core.fresh_audio_token (); mime = "audio/mpeg"
      ; message_text = "not stored"; duration_sec = None } in
  let groups = ref [] in
  let on_upload (report : Masc.Connector_upload.t) =
    groups := (report.required, report.count, report.status) :: !groups in
  let image_block = E.Image_block { url = base_url ^ local_url; caption = None } in
  ignore (no_upload ~on_upload ~expected:["파일 2개를 읽지 못해 올리지 못했습니다."]
    [attach (Attachment_tool None) image; delta; image_block; missing_voice; missing_voice; media_only]);
  check bool "two missing files despite five events" true
    (!groups = [true, 1, Connector_laws.Unshared; true, 1, Unshared]);
  let unread = "파일 1개를 읽지 못해 올리지 못했습니다." in
  List.iter (fun event ->
    check_single_ok "an unread file is told after the approval notice"
      (no_upload ~expected:[approval; unread] [event; waiting]);
    check_single_ok "a discarded file error is private to its attempt"
      (no_upload ~expected:[approval] [event; restart; waiting]);
    List.iter (fun (details, expected, body) ->
      let receipts = ref [] in
      let results =
        no_upload ~expected
          ~on_visible_reply:(fun ~answer result ->
            receipts := (Option.is_some answer, Result.is_ok result) :: !receipts)
          [event; details]
      in
      check bool "media that is gone fails only a reply of media" true
        (match results with
         | [Error (Rest.Request_refused _)] -> not body
         | [Ok ()] -> body
         | _ -> false);
      check (list (pair bool bool)) "only a delivered body has an answer receipt"
        [body, body] !receipts)
      [media_only, [unread], false; reply_details "Here.", ["Here."; unread], true])
    [attach (Attachment_tool None) image; delta; missing_voice]
;;

let limited_for retry_after_sec =
  Error (Discord_rest_client.Rate_limited { request_id = "limited"; retry_after_sec })

let test_rebinding_retires_writes_after_a_wait () =
  let image = Masc.Keeper_chat_events.Image_block
      { url = "https://example.com/image.png"; caption = None } in
  let live = ref true and receipts = ref [] and time = ref 0. in
  let results =
    run_adapter ~authorize:(fun () -> Discord_rest_client.permission !live) ~now:(fun () -> !time)
      ~sleep:(fun seconds -> time := !time +. seconds; live := false)
      ~post_message:(fun ~nonce:_ ~content:_ -> limited_for 2.)
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no posted draft")
      ~send_embed:(fun ~reply_to_message_id:_ _ -> fail "embed reached the new binding")
      ~send_message:(fun ~content:_ -> fail "text reached the new binding")
      ~on_visible_reply:(fun ~answer:_ result -> receipts := result :: !receipts)
      [ reply_started; reply_text "a "; image; reply_details "complete"; reply_finished ]
  in
  check bool "the withdrawal follows the wait" false !live;
  check bool "no request reached the new channel" true
    (results = [Error Discord_rest_client.Delivery_withdrawn]);
  check bool "no part was delivered" true (!receipts = [Error Connector_laws.Nothing_visible])
;;

(* The channel passes to another Keeper while the answer is being written.
   The rest may not go there, and the half already there is taken back. *)
let test_rebinding_takes_back_the_draft () =
  let run ~delete ~receipt ending =
    let live = ref true and deleted = ref [] and receipts = ref [] in
    let results =
      run_adapter ~authorize:(fun () -> Discord_rest_client.permission !live)
        ~post_message:(fun ~nonce:_ ~content:_ -> live := false; Ok "draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "an edit reached the new binding")
        ~send_message:(fun ~content:_ -> fail "text reached the new binding")
        ~delete_message:(fun ~message_id -> deleted := message_id :: !deleted; delete)
        ~on_visible_reply:(fun ~answer:_ result -> receipts := result :: !receipts)
        [ reply_started; reply_text "same "; ending ]
    in
    check bool "the answer was withdrawn" true
      (results = [Error Discord_rest_client.Delivery_withdrawn]);
    check (list string) "the draft is deleted once" ["draft"] !deleted;
    check bool "what may still be visible" true (!receipts = [Error receipt])
  in
  run ~delete:(Ok ()) ~receipt:Connector_laws.Nothing_visible reply_finished;
  run ~delete:(Error (Discord_rest_client.Network "reset"))
    ~receipt:Connector_laws.Possibly_visible reply_finished;
  run ~delete:(Error Discord_rest_client.Delivery_withdrawn)
    ~receipt:Connector_laws.Possibly_visible reply_finished;
  run ~delete:(Ok ()) ~receipt:Connector_laws.Nothing_visible
    (Masc.Keeper_chat_events.event_error "stopped")
;;

let test_rebinding_after_first_part_preserves_the_receipt () =
  let live = ref true and receipts = ref [] in
  let answer = String.make Discord_rest_client.message_content_limit 'a' ^ " tail" in
  let results =
    run_adapter ~authorize:(fun () -> Discord_rest_client.permission !live)
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "no preview")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no patch")
      ~send_message:(fun ~content:_ ->
        if not !live then fail "a continuation escaped";
        live := false; Ok ())
      ~on_visible_reply:(fun ~answer:_ result -> receipts := result :: !receipts)
      [ reply_started; reply_details answer; reply_finished ]
  in
  check bool "no follow-up after withdrawal" true
    (results = [Error Discord_rest_client.Delivery_withdrawn]);
  check bool "an earlier visible part cannot be retried" true
    (!receipts = [Error Connector_laws.Possibly_visible])
;;

let test_draft_and_rich_messages_share_backoff () =
  let image = Masc.Keeper_chat_events.Image_block
      { url = "https://example.com/image.png"; caption = None } in
  let link = Masc.Keeper_chat_events.Link_block
      { url = "https://example.com/page"; title = "example"; description = None; image = None } in
  let time = ref 0. and writes = ref [] in
  let note what = writes := (what, !time) :: !writes in
  let outcomes =
    run_adapter ~base_url:"https://masc.example.com" ~reply_to_message_id:"901" ~now:(fun () -> !time)
      ~sleep:(fun seconds -> time := !time +. seconds)
      ~post_message:(fun ~nonce:_ ~content:_ -> note "preview"; limited_for 2.)
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no draft was created")
      ~send_embed:(fun ~reply_to_message_id:_ (embed : Discord_rest_client.embed) ->
        match embed.image with
        | Some _ -> note "image"; limited_for 3.
        | None -> note "link"; limited_for 4.)
      ~send_message:(fun ~content ->
        check string "one final body" "answer" content;
        note "final"; Ok ())
      [ reply_started; reply_text "a "; image; reply_text "b "; link
      ; reply_text "c "; reply_details "answer"; reply_finished ]
  in
  check (list (pair string (float 0.0001))) "each POST honors the previous deadline"
    [ "preview", 0.; "final", 2.; "image", 2.; "image", 5.; "link", 8.; "link", 12. ]
    (List.rev !writes);
  match outcomes with
  | [ Error (Discord_rest_client.Rate_limited { retry_after_sec = 3.; _ }) ] -> ()
  | _ -> fail "referenced reply must retain the first rich delivery failure"

let test_image_limit_cannot_leave_the_answer_as_a_draft () =
  let pause = Masc_http_client.default_request_timeout_sec +. 1. in
  let now = ref 0. and writes = ref [] and receipts = ref [] in
  let note kind = writes := (kind, !now) :: !writes in
  let result =
    run_adapter ~now:(fun () -> !now) ~sleep:(fun seconds -> now := !now +. seconds)
      ~post_message:(fun ~nonce:_ ~content:_ -> note "draft"; Ok "901")
      ~edit_message:(fun ~message_id ~content ->
        check string "PATCH targets the draft" "901" message_id;
        check string "PATCH carries the settled answer" "answer" content;
        note "answer"; Ok ())
      ~send_message:(fun ~content:_ -> fail "the answer must reuse the draft")
      ~send_embed:(fun ~reply_to_message_id:_ _ -> note "image"; limited_for pause)
      ~on_visible_reply:(fun ~answer result ->
        receipts := (Option.is_some answer, Result.is_ok result) :: !receipts)
      [ reply_started; reply_text "draft "
      ; Masc.Keeper_chat_events.Image_block
          { url = "https://example.com/image.png"; caption = None }
      ; reply_details "answer"; reply_finished ]
  in
  check (list (pair string (float 0.0001))) "the answer lands before the image waits and retries"
    [ "draft", 0.; "answer", 0.; "image", 0.; "image", pause ] (List.rev !writes);
  check (list (pair bool bool)) "the answer has one successful receipt" [ true, true ] !receipts;
  match result with
  | [ Error (Discord_rest_client.Rate_limited { retry_after_sec; _ }) ] ->
    check (float 0.) "the failed image still reports its pause" pause retry_after_sec
  | _ -> fail "the image refusal must remain visible to the caller"
;;

(* Discord paused the preview for longer than one request may take. The
   answer is what the reader waits for, so it waits all of that pause; only
   the preview's removal does not. *)
let test_the_answer_waits_out_a_long_pause () =
  let time = ref 0. and writes = ref [] in
  let note what = writes := (what, !time) :: !writes in
  let now () = !time and sleep seconds = time := !time +. seconds in
  let outcomes =
    run_adapter ~now ~sleep
      ~post_message:(fun ~nonce:_ ~content:_ -> note "preview"; limited_for 30.)
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no draft was created")
      ~send_message:(fun ~content -> check string "the answer" "answer" content; note "answer"; Ok ())
      [ reply_started; reply_text "a "; reply_details "answer"; reply_finished ]
  in
  check_single_ok "the answer lands" outcomes;
  check (list (pair string (float 0.0001))) "after the whole pause"
    [ "preview", 0.; "answer", 30. ] (List.rev !writes)

let test_new_limit_on_terminal_write () =
  (* The final PATCH and the file POST each receive their own pause. The
     multipart body stays the same, and the caller gets one settlement. *)
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let file = save Model_generated "result.txt" "text/plain" "file body" in
  let time = ref 0. and writes = ref [] and prepared = ref 0 and groups = ref [] in
  let retry_once label ok =
    let first = ref true in
    fun () ->
      writes := (label, !time) :: !writes;
      if !first then (first := false; limited_for 30.) else Ok ok
  in
  let patch = retry_once "patch" () and upload = retry_once "file" "811" in
  let outcome =
    run_adapter ~destination:{base_path; keeper_name = "atlas"}
      ~now:(fun () -> !time) ~sleep:(fun seconds -> time := !time +. seconds)
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "draft")
      ~send_message:(fun ~content:_ -> fail "unexpected additional message")
      ~edit_message:(fun ~message_id ~content ->
        check string "one draft" "draft" message_id;
        check string "settled answer" "answer" content;
        patch ())
      ~prepare_files:(fun ~reply_to_message_id:_ ~files:_ -> incr prepared; Ok upload)
      ~on_upload:(fun (g : Masc.Connector_upload.t) -> groups := g.status :: !groups)
      [reply_started; reply_text "a "; media_event file; reply_details "answer"; reply_finished]
  in
  check_single_ok "the terminal edit and file both arrived" outcome;
  check (list (pair string (float 0.0001))) "honor each provider delay once"
    ["patch", 0.; "patch", 30.; "file", 30.; "file", 60.] (List.rev !writes);
  check int "prepare the multipart body once" 1 !prepared;
  check bool "record the uploaded group once" true
    (!groups = [Connector_laws.Shared (Some ["811"])])
;;

let test_new_limit_rechecks_binding () =
  let run ~withdraw =
    let live = ref true and sent = ref 0 and receipts = ref [] in
    let result =
      run_adapter ~authorize:(fun () -> Discord_rest_client.permission !live)
        ~sleep:(fun seconds ->
          check (float 0.) "all of Retry-After" 30. seconds;
          if withdraw then live := false)
        ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no draft")
        ~send_message:(fun ~content:_ -> incr sent; if !sent = 1 then limited_for 30. else Ok ())
        ~on_visible_reply:(fun ~answer:_ r -> receipts := r :: !receipts)
        [reply_started; reply_details "answer"; reply_finished]
    in
    if withdraw then (
      check int "no retry to a new binding" 1 !sent;
      check bool "withdrawal is final" true (result = [Error Discord_rest_client.Delivery_withdrawn]);
      check bool "a 429 posted nothing" true (!receipts = [Error Connector_laws.Nothing_visible]))
    else (
      check_single_ok "the final POST arrived" result;
      check int "one retry" 2 !sent;
      check bool "one visible reply" true (!receipts = [Ok ()]))
  in
  run ~withdraw:false;
  run ~withdraw:true
;;

let test_zero_delay_post_still_batches_preview () =
  let posts = ref [] in
  let outcomes =
    run_adapter ~now:(fun () -> 0.)
      ~post_message:(fun ~nonce:_ ~content -> posts := content :: !posts; limited_for 0.)
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no draft was created")
      ~send_message:(fun ~content -> check string "full answer" "a b c " content; Ok ())
      [ reply_started; reply_text "a "; reply_text "b "; reply_text "c "; reply_finished ]
  in
  check_single_ok "settlement skips local pacing" outcomes;
  check (list string) "a 429 consumes one preview interval" ["a "] !posts

let test_unanswered_posts_that_all_fail_settle_the_final_error () =
  let outcomes, posts, edits =
    run_reply_with_unanswered_posts
      ~post_results:
        [ lost_post; lost_post
        ; Error (Discord_rest_client.Network "final post failed") ]
      [ reply_started; reply_text "a "; reply_text "b "; reply_text "c"
      ; reply_finished ]
  in
  check_single_network_error "the final POST failure settles the reply"
    "final post failed" outcomes;
  check_one_reply_nonce
    "one streaming retry, then only the final POST" [ "a "; "a b "; "a b c" ]
    posts;
  check (list (pair string string)) "no message id, nothing edited" [] edits

(* Discord may answer the retry with the message the first attempt created,
   holding "a ". The retry's text is written over it at once, so a turn that
   ends without a terminal event does not leave the shorter text behind. *)
let test_answered_retry_writes_its_text_over_the_returned_message () =
  let deleted = ref [] in
  let outcomes, posts, edits =
    run_reply_with_unanswered_posts
      ~delete_message:(fun ~message_id ->
        deleted := message_id :: !deleted;
        Ok ())
      ~post_results:[ lost_post; Ok "discord-landed" ]
      [ reply_started; reply_text "a "; reply_text "b " ]
  in
  check (list string) "the bus closes without a terminal, so the draft goes"
    [ "discord-landed" ] (List.rev !deleted);
  check_one_reply_nonce "the retry carries the reply's nonce" [ "a "; "a b " ]
    posts;
  check (list (pair string string)) "the retry's text is on the message"
    [ ("discord-landed", "a b ") ] edits;
  match outcomes with
  | [ Error (Discord_rest_client.Other _) ] -> ()
  | outcomes ->
      failf "a bus closed without a terminal settles once with an error, got %d"
        (List.length outcomes)

(* #57193: the channel keeps the turn's answer. These runs use the tags the
   stream bridge gives one runtime attempt: each provider response is its own
   scope, and a tool call starts inside the response that asked for it. *)
let said ?(generation = 1) scope text =
  Masc.Keeper_chat_events.Text_delta
    { text
    ; response =
        Masc.Keeper_chat_events.Observed_response
          { response_generation = generation; response_scope = scope }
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

let refused_write =
  Error (Discord_rest_client.Http_status { request_id = "refused"; code = 403; body_bytes = 0 })

let test_withheld_uploads_after_text_failure () =
  let module R = Discord_rest_client in
  let module U = Masc.Connector_upload in
  let open Connector_laws in
  with_generated_files_and_table @@ fun ~base_path ~ids ~table ->
  let run ~failure ~expected =
    let reports = ref [] and receipts = ref [] and sends = ref 0 in
    let text = String.make R.message_content_limit 'x' ^ "\n\n" ^ table in
    let authorize () =
      match failure with
      | `Before_send -> raise (Eio.Cancel.Cancelled Exit)
      | `Before_retry when !sends > 0 -> raise (Eio.Cancel.Cancelled Exit)
      | `Refused | `Overflow_refused | `In_flight | `Before_retry -> Ok ()
    in
    let send_message ~content:_ =
      incr sends;
      match failure with
      | `Before_send -> fail "unauthorized send"
      | `Before_retry -> limited_for 0.
      | `In_flight -> raise (Eio.Cancel.Cancelled Exit)
      | `Overflow_refused when !sends = 1 -> Ok ()
      | `Refused | `Overflow_refused -> refused_write
    in
    let run () =
      run_adapter ~real_clock:true ~authorize ~destination:{ base_path; keeper_name = "atlas" }
        ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
        ~send_message
        ~prepare_files:(fun ~reply_to_message_id:_ ~files:_ -> fail "withheld multipart request")
        ~on_upload:(fun (group : U.t) ->
          check bool "group reported before reply settlement" true (!receipts = []);
          reports := (group.provider, group.required, group.count, group.status) :: !reports)
        ~on_visible_reply:(fun ~answer result -> receipts := (answer, result) :: !receipts)
        (reply_started :: List.map media_event ids @ [reply_details text; reply_finished])
    in
    (match failure with
     | `Refused | `Overflow_refused ->
       check bool "original text refusal" true (run () = [refused_write])
     | `Before_send | `Before_retry | `In_flight ->
       (match run () with
        | exception Eio.Cancel.Cancelled Exit -> ()
        | _ -> fail "text cancellation did not propagate"));
    check int "text stops at failure"
      (match failure with
       | `Before_send -> 0
       | `Refused | `Before_retry | `In_flight -> 1
       | `Overflow_refused -> 2)
      !sends;
    check bool "generated files and required table were never sent" true
      (List.rev !reports =
       [U.Discord, false, R.max_files_per_message, Unshared; U.Discord, true, 1, Unshared]);
    check bool "withheld table cannot erase text evidence or confirm the answer" true
      (!receipts = [None, Error expected])
  in
  run ~failure:`Refused ~expected:Nothing_visible;
  run ~failure:`Overflow_refused ~expected:Possibly_visible;
  run ~failure:`Before_send ~expected:Nothing_visible;
  run ~failure:`Before_retry ~expected:Nothing_visible;
  run ~failure:`In_flight ~expected:Possibly_visible
;;

let test_cancelled_file_notice_keeps_answer () =
  let module U = Masc.Connector_upload in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let id = save Model_generated "result.txt" "text/plain" "file" in
  let sent = ref [] and uploads = ref 0 and observed = ref [] in
  (match run_adapter ~destination:{ base_path; keeper_name = "atlas" }
     ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
     ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
     ~send_message:(fun ~content ->
       sent := content :: !sent;
       if List.length !sent = 1 then Ok () else raise (Eio.Cancel.Cancelled Exit))
     ~send_files:(fun ~reply_to_message_id:_ ~files:_ ->
       incr uploads; Error (Discord_rest_client.Network "upload response lost"))
     ~on_upload:(fun (g : U.t) -> observed := `File (g.required, g.status) :: !observed)
     ~on_visible_reply:(fun ~answer result ->
       observed := `Reply (Option.is_some answer, result) :: !observed)
     [reply_started; media_event id; reply_details "Here."; reply_finished] with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | _ -> fail "notice cancellation did not propagate");
  check (list string) "exactly one notice after the confirmed answer"
    ["Here."; "파일 1개가 올라갔는지 확인하지 못했습니다."] (List.rev !sent);
  check int "the uncertain upload was never repeated" 1 !uploads;
  check bool "cancellation retains the file and answer receipts once" true
    (List.rev !observed =
     [`File (false, Connector_laws.Share_unknown); `Reply (true, Ok ())])
;;

let test_cancelled_withdrawal_keeps_preview_evidence () =
  let module U = Masc.Connector_upload in
  let module R = Discord_rest_client in
  let run ~denial ~selected ~table =
    let posted = ref false and deleted = ref [] and reports = ref [] and replies = ref [] in
    let answer = "Here is the answer." ^ table in
    (match run_adapter ~authorize:(fun () -> if !posted then Error denial else Ok ())
       ~post_message:(fun ~nonce:_ ~content:_ -> posted := true; Ok "draft")
       ~delete_message:(fun ~message_id ->
         deleted := message_id :: !deleted; raise (Eio.Cancel.Cancelled Exit))
       ~edit_message:(fun ~message_id:_ ~content:_ -> fail "an edit reached the new channel")
       ~send_message:(fun ~content:_ -> fail "no additional post")
       ~prepare_files:(fun ~reply_to_message_id:_ ~files:_ -> fail "no table upload")
       ~on_upload:(fun (g : U.t) -> reports := (g.required, g.count, g.status) :: !reports)
       ~on_visible_reply:(fun ~answer result -> replies := (answer, result) :: !replies)
       [reply_started; said 1 "Here "; reply_details ~terminal_stream_scope:selected answer;
        reply_finished] with
     | exception Eio.Cancel.Cancelled Exit -> ()
     | _ -> fail "deletion cancellation did not propagate");
    check (list string) "only one attempted deletion" ["draft"] !deleted;
    check bool "the table stayed local" true
      (!reports = if table = "" then [] else [true, 1, Connector_laws.Unshared]);
    let expected = if selected = 1 then Connector_laws.Possibly_visible else Nothing_visible in
    check bool "only a selected preview provides evidence" true
      (!replies = [None, Error expected])
  in
  run ~denial:R.Withdrawn ~selected:1 ~table:"";
  run ~denial:R.Unverifiable ~selected:2 ~table:"";
  with_generated_files_and_table @@ fun ~base_path:_ ~ids:_ ~table ->
  run ~denial:R.Withdrawn ~selected:1 ~table:("\n\n" ^ table)
;;

let test_failed_attempt_with_only_an_unread_file () =
  let module U = Masc.Connector_upload in
  let module E = Masc.Keeper_chat_events in
  let missing = E.Audio_block
      { token = Voice_bridge_core.fresh_audio_token (); mime = "audio/mpeg"
      ; message_text = "private"; duration_sec = None } in
  let sent = ref 0 and reports = ref [] and replies = ref [] in
  let results =
    run_adapter
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "no draft")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no edit")
      ~send_message:(fun ~content:_ -> incr sent; Ok ())
      ~prepare_files:(fun ~reply_to_message_id:_ ~files:_ -> fail "no upload")
      ~on_upload:(fun (g : U.t) -> reports := (g.required, g.count, g.status) :: !reports)
      ~on_visible_reply:(fun ~answer result -> replies := (answer, result) :: !replies)
      [reply_started; missing; E.event_error "private"; reply_finished]
  in
  check int "only the public failure was sent" 1 !sent;
  check bool "the notice arrived without an answer" true (!replies = [None, Ok ()]);
  check bool "one local refusal, no missing embed" true
    (!reports = [false, 1, Connector_laws.Unshared]);
  match results with
  | [Error (Discord_rest_client.Other { request_id; reason; _ })] ->
    check string "operation failed" "keeper_chat_discord.media_withheld" request_id;
    check bool "the withheld item was a file" true (contains reason "embeds=0, files=1")
  | _ -> fail "a delivered notice cannot hide an unavailable file"
;;


let test_cancelled_draft_cleanup_reports_unsent_media () =
  let module U = Masc.Connector_upload in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let file = save Model_generated "report.txt" "text/plain" "report" in
  let run media expected =
    let observations = ref [] in
    let note event = observations := event :: !observations in
    let preview = "working " in
    (match run_adapter ~destination:{ base_path; keeper_name = "atlas" }
       ~post_message:(fun ~nonce:_ ~content -> note (`Preview content); Ok "draft")
       ~delete_message:(fun ~message_id ->
         note (`Delete message_id);
         raise (Eio.Cancel.Cancelled Exit))
       ~edit_message:(fun ~message_id:_ ~content:_ -> fail "no final edit")
       ~send_message:(fun ~content:_ -> fail "preview cannot be the answer")
       ~prepare_files:(fun ~reply_to_message_id:_ ~files:_ -> fail "withheld multipart request")
       ~on_upload:(fun (group : U.t) ->
         note (`Upload (group.provider, group.required, group.count, group.status)))
       ~on_visible_reply:(fun ~answer result -> note (`Reply (answer, result)))
       ([reply_started; reply_text preview] @ media @ [media_only_reply; reply_finished]) with
     | exception Eio.Cancel.Cancelled Exit -> ()
     | _ -> fail "draft cleanup cancellation did not propagate");
    check bool "the preview contributes no evidence for the selected reply" true
      (List.rev !observations = [`Preview preview; `Delete "draft"] @ expected)
  in
  run [media_event file]
    [`Upload (U.Discord, true, 1, Connector_laws.Unshared);
     `Reply (None, Error Connector_laws.Nothing_visible)];
  run [] []
;;

let check_receipt ~expected ~answer ?now ?(post = fun ~nonce:_ ~content:_ -> fail "unexpected preview")
    ?(patch = fun ~message_id:_ ~content:_ -> fail "unexpected edit")
    ?(delete = fun ~message_id:_ -> fail "unexpected delete")
    ?(send = fun ~content:_ -> fail "unexpected message")
    ?(embed = fun ~reply_to_message_id:_ _ -> fail "unexpected embed") events =
  let receipts = ref [] in
  let results =
    run_adapter ?now ~post_message:post ~edit_message:patch ~delete_message:delete
      ~send_message:send ~send_embed:embed
      ~on_visible_reply:(fun ~answer result ->
        receipts := (Option.is_some answer, result) :: !receipts)
      (reply_started :: events @ [ reply_finished ])
  in
  check bool "the operator sees a delivery problem" true
    (match results with [Error _] -> true | _ -> false);
  check bool "visible receipt and answer reference match" true
    (!receipts = List.map (fun outcome -> answer, outcome) expected)

let test_receipt_distinguishes_refusal_from_lost_confirmations () =
  let open Connector_laws in
  let only ~expected result =
    check_receipt ~answer:false ~expected:[Error expected]
      ~send:(fun ~content:_ -> result) [reply_details "Ready."]
  in
  only ~expected:Nothing_visible refused_write;
  only ~expected:Nothing_visible
    (Error (Discord_rest_client.Rate_limited { request_id = "wait"; retry_after_sec = 1. }));
  only ~expected:Possibly_visible lost_post;
  only ~expected:Possibly_visible
    (Error (Discord_rest_client.Http_status { request_id = "timeout"; code = 408; body_bytes = 0 }));
  let parts = ref 0 in
  check_receipt ~answer:false ~expected:[Error Possibly_visible]
    ~send:(fun ~content:_ ->
      incr parts;
      if !parts = 1 then Ok () else refused_write)
    [reply_details (String.make (Discord_rest_client.message_content_limit + 1) 'x')];
  check int "exactly the two required parts" 2 !parts

let test_receipt_preserves_nonce_and_draft_evidence () =
  let open Connector_laws in
  let post ~nonce:_ ~content:_ = Ok "draft" in
  let patch ~message_id:_ ~content:_ = refused_write in
  check_receipt ~answer:false ~expected:[Error Possibly_visible] ~post ~patch
    [reply_text "same "];
  check_receipt ~answer:false ~expected:[Error Nothing_visible] ~post ~patch
    [reply_text "earlier "; reply_details "Final."];
  check_receipt ~answer:false ~expected:[Error Nothing_visible] ~post ~patch
    [reply_text "earlier "; Masc.Keeper_chat_events.event_error "stopped"];
  let attempts = ref 0 in
  check_receipt ~answer:false ~expected:[Error Possibly_visible] ~patch
    ~post:(fun ~nonce:_ ~content:_ -> incr attempts; if !attempts = 1 then lost_post else Ok "draft")
    [reply_text "preview "; reply_details "Done."];
  check int "one nonce recovery" 2 !attempts;
  let again = ref false in
  check_receipt ~answer:false ~expected:[Error Possibly_visible]
    ~post:(fun ~nonce:_ ~content:_ ->
      if !again then refused_write else (again := true; lost_post))
    [reply_text "same "]

let advancing_clock () =
  let time = ref 0. in
  fun () -> time := !time +. 10.; !time

let test_refused_preview_stops_until_settlement () =
  let samples = Masc_test_deps.first_text_previews Gate_connector_announce.discord in
  let open Connector_laws in
  let events first =
    [ first; said 1 "is "; said 1 "still "; said 1 "pending. "
    ; reply_details ~terminal_stream_scope:1 "Answer is still pending." ]
  in
  let posts = ref [] and sent = ref [] in
  check_receipt ~answer:false ~expected:[Error Nothing_visible] ~now:(advancing_clock ())
    ~post:(fun ~nonce:_ ~content -> posts := content :: !posts; refused_write)
    ~send:(fun ~content -> sent := content :: !sent; refused_write)
    (events (said 1 "Answer "));
  check (list string) "no later previews after the first refusal" ["Answer "] !posts;
  check (list string) "settlement still sends the full reply" ["Answer is still pending."] !sent;
  let lost_then_refused first expected retry =
    let attempts = ref [] in
    check_receipt ~answer:false ~expected:[Error expected] ~now:(advancing_clock ())
      ~post:(fun ~nonce ~content ->
        attempts := (Discord_rest_client.nonce_to_string nonce, content) :: !attempts;
        match !attempts with [_] -> lost_post | _ -> refused_write)
      (events first);
    check_one_reply_nonce "only settlement follows a refused retry"
      ["Answer "; retry; "Answer is still pending."] (List.rev !attempts)
  in
  lost_then_refused (said 1 "Answer ") Possibly_visible "Answer is ";
  lost_then_refused (said 0 "Answer ") Nothing_visible "is ";
  check int "refused and unanswered writes do not confirm any preview" 0 (samples ())

let test_rate_limit_preserves_preview_retry () =
  let samples = Masc_test_deps.first_text_previews Gate_connector_announce.discord in
  let outcomes, posts, edits =
    run_reply_with_unanswered_posts ~now:(advancing_clock ())
      ~post_results:[lost_post; limited_for 3.; Ok "recovered"]
      [ reply_started; reply_text "a "; reply_text "b "; reply_text "c "; reply_finished ]
  in
  check_single_ok "rate limited retry recovers" outcomes;
  check int "only the recovered preview counts" 1 (samples ());
  check_one_reply_nonce "retry after the pause still uses the original nonce"
    ["a "; "a b "; "a b c "] posts;
  check (list (pair string string)) "recovered draft and terminal edit"
    ["recovered", "a b c "; "recovered", "a b c "] edits

let test_selected_response_prefix_receipt () =
  let open Connector_laws in
  let post ~nonce:_ ~content:_ = Ok "draft" in
  let patch ~message_id:_ ~content:_ = refused_write in
  let answer = reply_details ~terminal_stream_scope:1 "Answer is pending." in
  let prefix = said 1 "Answer is pending." in
  check_receipt ~answer:false ~expected:[Error Possibly_visible] ~post ~patch
    [prefix; answer];
  let attempts = ref [] in
  check_receipt ~answer:false ~expected:[Error Possibly_visible]
    ~post:(fun ~nonce ~content ->
      attempts := (Discord_rest_client.nonce_to_string nonce, content) :: !attempts;
      match !attempts with [_] -> lost_post | _ -> refused_write)
    [prefix; answer];
  check_one_reply_nonce "a lost prefix can survive a refused final POST"
    ["Answer is "; "Answer is pending."] (List.rev !attempts);
  check_receipt ~answer:false ~expected:[Error Nothing_visible] ~post ~patch
    [said 0 "Answer is "; answer];
  check_receipt ~answer:false ~expected:[Error Nothing_visible] ~post ~patch
    [prefix; said ~generation:2 1 "pending."; answer];
  let with_trail selected expected =
    check_receipt ~answer:false ~expected:[Error expected] ~now:(advancing_clock ()) ~post
      ~patch:(fun ~message_id:_ ~content ->
        if String.equal content ("Answer is pending.\n" ^ Option.get (trail_of "Read"))
        then refused_write else Ok ())
      [ said 0 "Checking. "; tool_started 0 "Read"; tool_ended 0 "Read"; selected; answer ]
  in
  with_trail (said 1 "Answer is pending. ") Possibly_visible;
  with_trail (said 1 "pending.") Nothing_visible

let test_media_only_and_cleanup_receipts () =
  let open Connector_laws in
  let empty = reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply "" in
  let photo path = Masc.Keeper_chat_events.Image_block
    { url = "https://example.com/" ^ path ^ ".png"; caption = None } in
  let post ~nonce:_ ~content:_ = Ok "draft" in
  let delete ~message_id:_ = refused_write in
  check_receipt ~answer:false ~expected:[] ~post ~delete
    [reply_text "earlier "; empty];
  check_receipt ~answer:false ~expected:[Ok ()] ~post ~delete
    ~embed:(fun ~reply_to_message_id:_ _ -> Ok ())
    [reply_text "earlier "; photo "new"; empty];
  check_receipt ~answer:false ~expected:[Error Nothing_visible]
    ~embed:(fun ~reply_to_message_id:_ _ -> refused_write)
    [photo "new"; empty];
  let writes = ref 0 in
  check_receipt ~answer:false ~expected:[Error Possibly_visible]
    ~embed:(fun ~reply_to_message_id:_ _ ->
      incr writes;
      if !writes = 1 then refused_write else Ok ())
    [photo "a"; photo "b"; empty];
  let audio = Masc.Keeper_chat_events.Audio_block
    { token = Voice_bridge_core.fresh_audio_token (); mime = "audio/mpeg"
    ; message_text = "absent"; duration_sec = None } in
  let notices = ref [] in
  check_receipt ~answer:false ~expected:[Error Nothing_visible]
    ~send:(fun ~content -> notices := content :: !notices; Ok ())
    [audio; empty];
  check (list string) "the private clip reference stays out of the warning"
    [ "파일 1개를 읽지 못해 올리지 못했습니다." ] !notices

let test_trail_failure_keeps_complete_receipt () =
  let writes = ref 0 in
  check_receipt ~answer:true ~expected:[Ok ()]
    ~send:(fun ~content:_ -> incr writes; if !writes = 1 then Ok () else refused_write)
    [tool_started 0 "Read"; tool_ended 0 "Read";
     reply_details (String.make Discord_rest_client.message_content_limit 'x')];
  check int "the trail is a separate message" 2 !writes

type discord_call =
  | Posted of string
  | Edited of string
  | Deleted of string
  | Sent of string
  | Slept of float

let discord_call_to_string = function
  | Posted content -> "post: " ^ content
  | Edited content -> "edit: " ^ content
  | Deleted message_id -> "delete: " ^ message_id
  | Sent content -> "send: " ^ content
  | Slept seconds -> Printf.sprintf "sleep: %.1f" seconds

(* Every Discord call of one run, in order, with the adapter's waits. Each
   [now] is [tick] seconds after the last: the default ten keeps edit pacing
   from hiding a draft change, and zero holds the clock inside one edit
   interval. *)
let discord_calls_of_run ?(tick = 10.) events =
  let calls = ref [] in
  let note call = calls := call :: !calls in
  let clock = ref 0. in
  let outcomes =
    run_adapter
      ~now:(fun () ->
        clock := !clock +. tick;
        !clock)
      ~sleep:(fun seconds -> note (Slept seconds))
      (Masc.Keeper_chat_events.Run_started
         { run_id = "run-answer"; thread_id = "thread-answer" }
       :: events)
      ~post_message:(fun ~nonce:_ ~content ->
        note (Posted content);
        Ok "draft")
      ~edit_message:(fun ~message_id ~content ->
        check string "the draft is the edited message" "draft" message_id;
        note (Edited content);
        Ok ())
      ~delete_message:(fun ~message_id ->
        note (Deleted message_id);
        Ok ())
      ~send_message:(fun ~content ->
        note (Sent content);
        Ok ())
  in
  check_single_ok "the run settles once" outcomes;
  List.rev_map discord_call_to_string !calls

let read_trail = Option.get (trail_of "Read")

let test_narration_leaves_when_its_tool_call_starts () =
  check (list string) "only the answer and its trail remain"
    [ "post: Let me read the file first. "
    ; "edit: " ^ read_trail
    ; "edit: The answer is 42. \n" ^ read_trail
    ; "edit: The answer is 42.\n" ^ read_trail
    ]
    (discord_calls_of_run
       [ said 0 "Let me read the file first. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "The answer is 42. "
       ; reply_details "The answer is 42."
       ; Masc.Keeper_chat_events.Text_message_end
       ; run_finished
       ])

let test_a_new_response_replaces_the_preview () =
  check (list string) "the preview shows the newest response"
    [ "post: first response "; "edit: second response "
    ; "edit: second response" ]
    (discord_calls_of_run
       [ said 0 "first response "; said 1 "second response "
       ; reply_details "second response"; run_finished ])

(* The case in #57193: a preface streamed, then keeper_surface_post delivered
   the answer, and the preface stayed with the trail under it. *)
let test_a_settled_external_effect_deletes_the_draft () =
  check (list string) "the preface is deleted, not edited back"
    [ "post: I'll post it in the thread. "
    ; "edit: " ^ Option.get (trail_of "keeper_surface_post")
    ; "delete: draft"
    ]
    (discord_calls_of_run
       [ said 0 "I'll post it in the thread. "
       ; tool_started 0 "keeper_surface_post"
       ; tool_ended 0 "keeper_surface_post"
       ; reply_details
           ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled ""
       ; Masc.Keeper_chat_events.External_effect_completed
           { target =
               Masc.Keeper_surface_post.Delivered_to_discord
                 { channel_id = "channel-effect" }
           }
       ; Masc.Keeper_chat_events.Text_message_end
       ; run_finished
       ])

(* The server finishes a turn without text quietly only when the turn made
   media. The adapter sends that media after cleaning up the draft. *)
let test_a_media_only_turn_deletes_the_draft () =
  check (list string) "the narration goes; the media stays"
    [ "post: Drawing the chart. "; "delete: draft" ]
    (discord_calls_of_run
       [ said 0 "Drawing the chart. "
       ; Masc.Keeper_chat_events.Image_block
           { url = "https://example.invalid/chart.png"; caption = None }
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; run_finished
       ])

(* Without text or media the server ends the turn with an error after
   Reply_details; the draft becomes that notice. *)
let test_a_silent_turn_ends_in_the_error_notice () =
  check (list string) "the narration is replaced by the notice"
    [ "post: thinking out loud "; "edit: Keeper error: The Keeper turn failed." ]
    (discord_calls_of_run
       [ said 0 "thinking out loud "
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; Masc.Keeper_chat_events.event_error "no visible reply"
       ])

let test_shown_narration_leaves_without_local_wait () =
  check (list string) "removal and settlement bypass the preview interval"
    [ "post: Let me read. "
    ; "edit: " ^ read_trail
    ; "edit: Done.\n" ^ read_trail
    ]
    (discord_calls_of_run ~tick:0.
       [ said 0 "Let me read. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "Done. "
       ; reply_details "Done."
       ; run_finished
       ])

(* Narration that pacing never put on screen needs no edit to take out: the
   second tool call starts with only the trail in Discord. *)
let test_narration_never_shown_needs_no_edit () =
  check (list string) "one removal, then the answer"
    [ "post: Look. "
    ; "edit: " ^ read_trail
    ; "edit: Done.\n```\n\xe2\x94\x9c Read\n\xe2\x94\x94 Grep\n```"
    ]
    (discord_calls_of_run ~tick:0.
       [ said 0 "Look. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "Then grep. "
       ; tool_started 1 "Grep"
       ; tool_ended 1 "Grep"
       ; reply_details "Done."
       ; run_finished
       ])

let attempt_restart =
  Masc.Keeper_chat_events.Agent_core_runtime_attempt_started
    { runtime_id = Some "next-runtime"; attempt_index = Some 1 }

let test_refused_retirement_keeps_the_original_deadline () =
  let timeout = Masc_http_client.default_request_timeout_sec in
  let ticks = ref [-2.; 0.; 0.; 0.; 5.; timeout +. 5.] in
  let now () =
    match !ticks with
    | tick :: rest -> ticks := rest; tick
    | [] -> timeout +. 5.
  in
  let edits = ref [] and sleeps = ref [] in
  let outcomes =
    run_adapter ~now ~sleep:(fun seconds -> sleeps := seconds :: !sleeps)
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "draft")
      ~edit_message:(fun ~message_id:_ ~content ->
        edits := content :: !edits;
        match !edits with [_] -> limited_for (timeout +. 10.) | _ -> Ok ())
      ~send_message:(fun ~content:_ -> fail "reuse the draft")
      [ reply_started; said 0 "a "; said 0 "b "; attempt_restart
      ; reply_details "answer"; reply_finished ]
  in
  check_single_ok "settles at the provider's original deadline" outcomes;
  check (list string) "no retirement PATCH while refused" ["a b "; "answer"] (List.rev !edits);
  check (list (float 0.0001)) "only the remaining delay" [5.] !sleeps

let test_ambiguous_patch_requires_retirement () =
  let time = ref 0. and edits = ref [] in
  let outcomes =
    run_adapter ~now:(fun () ->
        let current = !time in
        time := current +. 2.;
        current)
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "draft")
      ~send_embed:(fun ~reply_to_message_id:_ _ -> fail "retired image was sent")
      ~edit_message:(fun ~message_id:_ ~content ->
        edits := content :: !edits;
        if List.length !edits = 2 then Error (Discord_rest_client.Network "timeout")
        else Ok ())
      ~send_message:(fun ~content:_ -> fail "reuse the draft")
      [ reply_started; said 0 "read "; tool_started 0 "Read"; tool_ended 0 "Read"
      ; Masc.Keeper_chat_events.Image_block { url = "https://example.com/p.png"; caption = None }
      ; said 1 "possibly visible "; attempt_restart; reply_details "answer"; reply_finished ]
  in
  check_single_ok "final edit" outcomes;
  check (list string) "a timed-out edit invalidates the previous trail"
    [ read_trail; "possibly visible \n" ^ read_trail; read_trail; "answer\n" ^ read_trail ]
    (List.rev !edits)

let test_a_restarted_attempt_takes_its_narration_out () =
  check (list string) "the interrupted text leaves before the next attempt"
    [ "post: Let me read. "
    ; "edit: " ^ read_trail
    ; "edit: Interrupted thought \n" ^ read_trail
    ; "edit: " ^ read_trail
    ; "edit: Done. \n" ^ read_trail
    ; "edit: Done.\n" ^ read_trail
    ]
    (discord_calls_of_run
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

(* The final edit is the reply's last write, so one 429 on it is waited out
   and the edit sent again, rather than leaving the preview as the reply. *)
let test_a_rate_limited_final_edit_is_sent_again () =
  let edits = ref [] in
  let limited = ref true in
  let outcomes =
    run_adapter ~real_clock:true
      [ Masc.Keeper_chat_events.Run_started
          { run_id = "run-limited"; thread_id = "thread-limited" }
      ; said 0 "Hello there "
      ; reply_details "Hello there."
      ; run_finished
      ]
      ~post_message:(fun ~nonce:_ ~content:_ -> Ok "draft")
      ~edit_message:(fun ~message_id:_ ~content ->
        edits := content :: !edits;
        if !limited then begin
          limited := false;
          Error
            (Discord_rest_client.Rate_limited
               { request_id = "discord-edit-limited"; retry_after_sec = 0.01 })
        end
        else Ok ())
      ~send_message:(fun ~content:_ -> fail "the draft is edited, not posted again")
  in
  check_single_ok "the final edit lands after the wait" outcomes;
  check (list string) "the same final edit is sent twice"
    [ "Hello there."; "Hello there." ] (List.rev !edits)

let test_a_native_tool_start_takes_narration_out () =
  check (list string) "the native call removes the narration above the trail"
    [ "post: Reading. "
    ; "edit: " ^ read_trail
    ; "edit: Running a shell. \n" ^ read_trail
    ; "edit: " ^ read_trail
    ; "edit: Done.\n" ^ read_trail
    ]
    (discord_calls_of_run
       [ said 0 "Reading. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; said 1 "Running a shell. "
       ; Masc.Keeper_chat_events.Native_tool_start
           { occurrence = tool_occurrence 1
           ; tool_call_id = Some "native-call"
           ; tool_call_name = Some "Bash"
           }
       ; reply_details "Done."
       ; run_finished
       ])

(* A checkpoint whose turn also posted elsewhere still leaves its status
   here: the post's receipt does not settle the turn. *)
let test_a_checkpoint_with_a_post_receipt_keeps_its_status () =
  let trail = Option.get (trail_of "keeper_surface_post") in
  check (list string) "the status replaces the preface"
    [ "post: Posting progress. "
    ; "edit: " ^ trail
    ; "edit: "
      ^ Masc.Keeper_chat_blocks.status_kind_connector_text
          Masc.Keeper_chat_blocks.Continuation_checkpoint
      ^ "\n" ^ trail
    ]
    (discord_calls_of_run
       [ said 0 "Posting progress. "
       ; tool_started 0 "keeper_surface_post"
       ; tool_ended 0 "keeper_surface_post"
       ; reply_details
           ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint ""
       ; Masc.Keeper_chat_events.External_effect_completed
           { target =
               Masc.Keeper_surface_post.Delivered_to_discord
                 { channel_id = "channel-effect" }
           }
       ; Masc.Keeper_chat_events.Status_block
           { kind = Masc.Keeper_chat_blocks.Continuation_checkpoint }
       ; Masc.Keeper_chat_events.Text_message_end
       ; run_finished
       ])

let test_a_run_without_reply_details_deletes_the_draft () =
  check (list string) "a cancelled run leaves no draft"
    [ "post: half an answer "; "delete: draft" ]
    (discord_calls_of_run [ said 0 "half an answer "; run_finished ])

let test_a_tool_only_turn_calls_discord_never () =
  check (list string) "no text, no message" []
    (discord_calls_of_run
       [ tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
       ; run_finished
       ])

let test_delimiter_in_the_last_grapheme () =
  let limit = Discord_rest_client.message_content_limit in
  let before = String.concat "" (List.init (limit - 1) (fun _ -> "가")) in
  let rest = " \u{0301}y" in
  let answer = before ^ rest in
  check (list string) "preview and final edit end before the space with the accent"
    [ "post: " ^ before; "edit: " ^ before; "send: " ^ rest ]
    (discord_calls_of_run [ said 0 answer; reply_details answer; run_finished ]);
  let append draft delta = Draft.append_text draft ~response:Server_text delta in
  let check_split ~visible chunks =
    let draft = List.fold_left append Draft.empty chunks in
    let original = String.concat "" chunks in
    check string "withhold the open group" visible (fst (Text.live draft ~trail:None));
    check string "one or several deltas give the same preview" visible (live_content original);
    check string "the draft retains every byte" original (Draft.preview draft);
    check string "the next delimiter releases the group whole" (live_content (original ^ " "))
      (fst (Text.live (append draft " ") ~trail:None))
  in
  check_split ~visible:before [ before; " "; "\u{0301}"; "y" ];
  List.iter
    (fun mark ->
      check_split ~visible:"start" [ "start"; "\u{0600}"; "\u{0600} "; mark; "tail" ];
      check_split ~visible:"start" [ "start "; mark ^ "tail" ];
      check_split ~visible:"start\t" [ "start\t"; mark; "tail" ])
    [ "\u{0301}"; "\u{093E}"; "\u{200D}" ];
  check_split ~visible:"start\r\n" [ "start\r"; "\n"; "\u{0301}tail" ];
  check string "a complete word restores both the space and its accent"
    "start \u{0301}y " (live_content "start \u{0301}y ")
;;

let test_a_long_answer_splits_only_its_text () =
  let answer = String.make 2500 'x' in
  match
    discord_calls_of_run
      [ said 0 "Reading. "
      ; tool_started 0 "Read"
      ; tool_ended 0 "Read"
      ; reply_details answer
      ; run_finished
      ]
  with
  | [ _post; _trail_edit; head; rest ] ->
      check string "the draft holds the first 2000 characters"
        ("edit: " ^ String.make 2000 'x') head;
      check string "the rest carries the whole trail"
        ("send: " ^ String.make 500 'x' ^ "\n" ^ read_trail) rest
  | calls ->
      failf "expected post, trail edit, head edit and one send, got:\n%s"
        (String.concat "\n" calls)

(* The run that resumes writes the answer. These words are what the person has
   until then. *)
let test_words_before_an_approval_stay () =
  let waiting = reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval in
  check (list string) "the draft becomes the Keeper's words"
    [ "post: Let me draw it. "
    ; "edit: " ^ read_trail
    ; "edit: I drew two drafts. The image waits for approval.\n" ^ read_trail
    ]
    (discord_calls_of_run
       [ said 0 "Let me draw it. "
       ; tool_started 0 "Read"
       ; tool_ended 0 "Read"
       ; waiting "I drew two drafts. The image waits for approval."
       ; Masc.Keeper_chat_events.Text_message_end
       ; run_finished
       ])

let test_an_error_replaces_the_draft () =
  check (list string) "the draft becomes the error notice"
    [ "post: first step "; "edit: Keeper error: The Keeper turn failed." ]
    (discord_calls_of_run
       [ said 0 "first step "
       ; Masc.Keeper_chat_events.Text_message_end
       ; Masc.Keeper_chat_events.event_error "Prompt is too long"
       ])


let observed scope =
  Masc.Keeper_chat_events.Observed_response
    { response_generation = 1; response_scope = scope }

let delivered draft = Draft.delivery ~reviewed:false draft

let draft_final draft =
  match (delivered draft).projection with
  | Some (Masc.Keeper_chat_blocks.Connector_text text) -> "text: " ^ text
  | Some (Masc.Keeper_chat_blocks.Connector_waiting_text text) -> "waiting: " ^ text
  | Some (Masc.Keeper_chat_blocks.Connector_status _) -> "status"
  | Some Masc.Keeper_chat_blocks.Connector_no_visible_reply -> "no reply"
  | None -> "none"

let test_draft_same_response_extends_another_replaces () =
  let draft =
    Draft.append_text
      (Draft.append_text
         (Draft.append_text Draft.empty ~response:(observed 0) "a")
         ~response:(observed 0) "b")
      ~response:(observed 1) "c"
  in
  check string "only the newest response is previewed" "c" (Draft.preview draft)

let test_draft_unsettled_text_is_the_answer_only_when_the_server_wrote_it () =
  let server_note =
    Draft.append_text Draft.empty
      ~response:(Masc.Keeper_chat_events.Server_text)
      "Reconciliation needed."
  in
  check string "server-written text is the answer" "text: Reconciliation needed."
    (draft_final server_note);
  check string "a tool call takes it back" "none"
    (draft_final (Draft.tool_call_started server_note));
  check string "model text before Reply_details is no answer" "none"
    (draft_final (Draft.append_text Draft.empty ~response:(observed 0) "narration"))

let test_connector_delivery_decisions () =
  let module B = Masc.Keeper_chat_blocks in
  let module O = Masc.Keeper_turn_outcome in
  let open Connector_laws in
  let text = "  확정된 답\n" in
  let turn_ref = Ids.Turn_ref.make ~trace_id:"decision" ~absolute_turn:4 in
  let preview = Draft.append_text Draft.empty ~response:(observed 2) text in
  let settle draft turn_outcome reply =
    Draft.settle draft { Masc.Keeper_chat_events.reply; turn_outcome; turn_ref;
                         terminal_stream_scope = Some 2 } in
  let inspect (outcome, body, projection, media) =
    let label = O.to_label outcome in
    let draft = settle preview outcome body in
    let delivery = delivered draft in
    let speaks, answer = match projection with
      | B.Connector_text _ -> true, true
      | B.Connector_waiting_text _ -> true, false
      | B.Connector_no_visible_reply | B.Connector_status _ -> false, false in
    check bool (label ^ " keeps the public projection") true (delivery.projection = Some projection);
    check bool (label ^ " admits just the intended files") true (delivery.media = media);
    check bool (label ^ " selects only a stream it keeps") true
      (delivery.selected_response = (if speaks then Some (observed 2) else None));
    check bool (label ^ " rates only an answer") true
      (delivery.answer_turn = (if answer then Some turn_ref else None));
    check bool (label ^ " shows the channel all of it") true
      (delivery.shown = delivery.projection);
    check bool (label ^ " passes a reviewer only as an answer") true
      ((Draft.delivery ~reviewed:true draft).shown
       = (if answer then Some projection else None));
    let retry = draft |> Draft.attempt_restarted |> Draft.attempt_restarted in
    check bool (label ^ " a retry cannot reuse media") true
      (let retired = delivered retry in
       retired.media = Omit_media && retired.projection = delivery.projection
       && retired.selected_response = delivery.selected_response
       && retired.answer_turn = delivery.answer_turn);
    let next = settle retry O.No_visible_reply "" |> delivered in
    check bool (label ^ " the next settlement can own a new file") true
      (next.media = Include_media && next.projection = Some B.Connector_no_visible_reply
       && next.answer_turn = None && next.selected_response = None)
  in
  List.iter inspect
    [ O.Visible_reply, text, B.Connector_text text, Include_media
    ; O.Visible_reply, " \t", B.Connector_no_visible_reply, Include_media
    ; O.No_visible_reply, text, B.Connector_no_visible_reply, Include_media
    ; O.Input_restart, text, B.Connector_no_visible_reply, Omit_media
    ; O.Terminal_effect_settled, text, B.Connector_no_visible_reply, Omit_media
    ; O.Handed_to_next_turn, text, B.Connector_no_visible_reply, Omit_media
    ; O.Continuation_checkpoint, text, B.Connector_status {kind = Continuation_checkpoint}, Include_media
    ; O.Awaiting_gate_approval, text, B.Connector_waiting_text text, Include_media
    ; O.Awaiting_gate_approval, " \t", B.Connector_status {kind = Awaiting_gate_approval}, Include_media ];
  let server text = Draft.append_text Draft.empty ~response:Masc.Keeper_chat_events.Server_text text in
  let blank = server " \t\n" in
  check bool "a whitespace-only server stream cannot own the answer" true
    ((delivered blank).selected_response = None && (delivered blank).projection = None);
  let unscoped draft reply =
    Draft.settle draft { Masc.Keeper_chat_events.reply; turn_ref; turn_outcome = O.Visible_reply;
                         terminal_stream_scope = None } in
  let adopted = unscoped preview (text ^ "more") in
  let delivery = delivered adopted in
  check bool "the provider prefix is eligible without selecting the response" true
    (delivery.selected_response = None && delivery.prefix_response = Some (observed 2));
  List.iter (fun inactive ->
    check bool "retiring a prefix cannot make it current a second time" true
      ((delivered (Draft.append_text inactive ~response:(observed 2) text)).prefix_response = None))
    [ Draft.attempt_restarted adopted; Draft.tool_call_started adopted
    ; Draft.append_text adopted ~response:(observed 3) text ];
  check bool "only complete server replay is eligible" true
    ((delivered (unscoped (server text) (text ^ "more"))).prefix_response = None
     && (delivered (unscoped (server text) text)).prefix_response = Some Server_text);
  let live = delivered (server text) in
  check bool "unsettled server text has no media or rating" true
    (live.projection = Some (B.Connector_text text) && live.media = Omit_media
     && live.answer_turn = None && live.selected_response = Some Server_text)

let test_draft_attempt_restart_keeps_the_settled_answer () =
  let settled =
    Draft.settle
      (Draft.append_text Draft.empty ~response:(observed 0) "The answer.")
      { Masc.Keeper_chat_events.reply = "The answer."
      ; turn_outcome = Masc.Keeper_turn_outcome.Visible_reply
      ; turn_ref = Ids.Turn_ref.make ~trace_id:"draft-reply" ~absolute_turn:1
      ; terminal_stream_scope = None
      }
  in
  let restarted =
    Draft.attempt_restarted
      (Draft.append_text settled ~response:(observed 1) "retired text")
  in
  check string "the retired attempt's text leaves the preview" ""
    (Draft.preview restarted);
  check string "the settled answer stays" "text: The answer."
    (draft_final restarted)

(* The timeline reads a reply's text from the answer row of this turn, so
   only a delivery of that answer may name it. *)
let test_draft_answer_turn_names_only_an_answer () =
  let turn = Ids.Turn_ref.make ~trace_id:"draft-answer" ~absolute_turn:2 in
  let settled turn_outcome =
    Draft.settle Draft.empty
      { Masc.Keeper_chat_events.reply = "The answer."
      ; turn_outcome
      ; turn_ref = turn
      ; terminal_stream_scope = None
      }
  in
  let turn_of draft = Option.map Ids.Turn_ref.to_string (delivered draft).answer_turn in
  check (option string) "an answer names its turn"
    (Some (Ids.Turn_ref.to_string turn))
    (turn_of (settled Masc.Keeper_turn_outcome.Visible_reply));
  check (option string) "a checkpoint status names none" None
    (turn_of (settled Masc.Keeper_turn_outcome.Continuation_checkpoint));
  check (option string) "text the server wrote unsettled names none" None
    (turn_of
       (Draft.append_text Draft.empty
          ~response:Masc.Keeper_chat_events.Server_text "Reconciliation needed."))

let test_visible_reply_names_the_answer_turn_only () =
  let answers ?(sends = true) events =
    let seen = ref [] in
    let sent () = if sends then Ok () else Error (Discord_rest_client.Network "refused") in
    ignore
      (run_adapter
         ~on_visible_reply:(fun ~answer _ ->
           seen := Option.map Ids.Turn_ref.to_string answer :: !seen)
         ~delete_message:(fun ~message_id:_ -> Ok ())
         events
         ~post_message:(fun ~nonce:_ ~content:_ ->
           Result.map (fun () -> "message") (sent ()))
         ~edit_message:(fun ~message_id:_ ~content:_ -> sent ())
         ~send_message:(fun ~content:_ -> sent ())
        : (unit, Discord_rest_client.error) result list);
    List.rev !seen
  in
  let start = Masc.Keeper_chat_events.Run_started { run_id = "run"; thread_id = "thread" } in
  let finish = Masc.Keeper_chat_events.Run_finished { run_id = "run" } in
  let turn = Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id:"discord-reply" ~absolute_turn:1) in
  check (list (option string)) "the answer names its turn" [ Some turn ]
    (answers [ start; reply_details "The answer."; finish ]);
  check (list (option string)) "an answer the channel refused names none" [ None ]
    (answers ~sends:false [ start; reply_details "The answer."; finish ]);
  check (list (option string)) "words before an approval name none" [ None ]
    (answers
       [ start
       ; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.Awaiting_gate_approval "held"
       ; finish
       ]);
  check (list (option string)) "an error notice names none" [ None ]
    (answers [ start; Masc.Keeper_chat_events.event_error "provider failed" ])

let not_sent = Masc.Keeper_chat_run_signal.answer_not_sent_notice

let run_reviewed ?(result = Ok ()) ?reply_to_message_id ?note_target release_reply events =
  let sent = ref [] and seen = ref [] and reviews = ref [] in
  let results =
    run_adapter ~real_clock:true ?reply_to_message_id ?note_target
      ~release_reply:(fun ~draft ->
        reviews := (draft, !sent) :: !reviews;
        release_reply ~draft)
      ~show_activity:(fun () -> fail "typing was visible before release")
      ~post_message:(fun ~nonce:_ ~content:_ -> fail "a draft was posted")
      ~edit_message:(fun ~message_id:_ ~content:_ -> fail "a draft was edited")
      ~send_message:(fun ~content -> sent := content :: !sent; result)
      ~send_embed:(fun ~reply_to_message_id:_ (embed : Discord_rest_client.embed) ->
        sent := embed.title :: !sent; Ok ())
      ~on_visible_reply:(fun ~answer result -> seen := (Option.is_some answer, Result.is_ok result) :: !seen)
      events
  in
  results, !reviews, List.rev !sent, !seen
;;

let reviewed_link title =
  Masc.Keeper_chat_events.Link_block
    { url = "https://example.org/hidden?sig=private-link"
    ; title; description = Some "Quarterly totals"; image = None }
;;

let test_one_review_before_the_whole_reply () =
  let samples = Masc_test_deps.first_text_previews Gate_connector_announce.discord in
  let module E = Masc.Keeper_chat_events in
  let restarted = E.Agent_core_runtime_attempt_started { runtime_id = Some "next"; attempt_index = Some 2 } in
  let answer = "Final report" in
  let results, reviews, sent, seen =
    run_reviewed (fun ~draft:_ -> Ok ())
      [ reply_started; said 1 "early draft "; reviewed_link "old link"; restarted
      ; tool_started 2 "private-work"; tool_ended 2 "private-work"
      ; reviewed_link "Chart"; reply_details answer; run_finished ]
  in
  check_single_ok "released once" results;
  check int "an answer withheld for review did not stream" 0 (samples ());
  check (list string) "only the answer and selected media" [answer; "Chart"] sent;
  check (list (pair bool bool)) "one confirmed answer" [true, true] seen;
  match reviews with
  | [draft, []] ->
    List.iter (fun word -> check bool word true (contains draft word))
      [ answer; "Chart"; "Quarterly totals"; "https://example.org/hidden?sig=[credential]" ];
    List.iter (fun word -> check bool word false (contains draft word))
      [ "old link"; "early draft"; "private-work"; "private-link" ]
  | _ -> fail "expected one review before any Discord request"
;;

let test_review_replaces_the_reply_with_a_notice () =
  let module E = Masc.Keeper_chat_events in
  let image = E.Image_block { url = "https://example.org/hidden"; caption = Some "Map" } in
  List.iter (fun release ->
    let outcomes, reviews, sent, seen =
      run_reviewed release
        [ reply_started; said 1 "draft "; reviewed_link "Chart"; image
        ; reply_details "Final report"; run_finished ]
    in
    check int "one review" 1 (List.length reviews);
    check bool "includes the image caption" true (contains (fst (List.hd reviews)) "Map");
    check (list string) "no reply or attachments" [not_sent] sent;
    check (list (pair bool bool)) "only the notice was received" [false, true] seen;
    match outcomes with
    | [ Error error ] ->
      check bool "review diagnostics stay private" false
        (contains (Format.asprintf "%a" Discord_rest_client.pp_error error) "sensitive")
    | _ -> fail "the withheld answer must settle once as a failure")
    [ (fun ~draft:_ -> Error "sensitive decision"); (fun ~draft:_ -> failwith "sensitive exception") ]
;;

let test_review_distinguishes_the_same_link_at_a_checkpoint () =
  let test outcome expected =
    let outcomes, reviews, sent, seen =
      run_reviewed (fun ~draft:_ -> Error "private refusal")
        [ reply_started; reviewed_link "private link"
        ; reply_details ~turn_outcome:outcome ""; run_finished ]
    in
    check int "one review" 1 (List.length reviews);
    check (list string) "only the stage-specific notice" [ expected ] sent;
    check (list (pair bool bool)) "no answer receipt" [ false, true ] seen;
    check bool "delivery failed" true
      (match outcomes with [ Error _ ] -> true | _ -> false)
  in
  let interim = Masc.Keeper_chat_run_signal.withheld_notice Intermediate in
  check bool "different outcomes" false (String.equal interim not_sent);
  test Masc.Keeper_turn_outcome.Continuation_checkpoint interim;
  test Masc.Keeper_turn_outcome.No_visible_reply not_sent
;;

let test_review_only_sees_releasable_content () =
  let events =
    [ [reply_started; reply_text "unsettled "; run_finished]
    ; [reply_started; reviewed_link "private"; reply_details
         ~turn_outcome:Masc.Keeper_turn_outcome.Terminal_effect_settled "elsewhere"; run_finished]
    ; [reply_started; reply_details
         ~turn_outcome:Masc.Keeper_turn_outcome.Continuation_checkpoint "checkpoint"; run_finished]
    ; [reply_started; reviewed_link "private"] ]
  in
  List.iter (fun events ->
    let results, reviews, sent, seen = run_reviewed (fun ~draft:_ -> Ok ()) events in
    check int "the terminal outcome settles once" 1 (List.length results);
    check int "no draft to review" 0 (List.length reviews);
    check (list string) "nothing reached the channel" [] sent;
    check int "no visible receipt" 0 (List.length seen)) events
;;

let test_reviewed_run_failure () =
  let module E = Masc.Keeper_chat_events in
  let targets = ref [] in
  let outcomes, reviews, sent, seen =
    run_reviewed ~reply_to_message_id:"203"
      ~note_target:(fun target -> targets := target :: !targets)
      (fun ~draft:_ -> fail "no draft to release")
      [reply_started; said 1 "unpublished "; reviewed_link "private";
       E.event_error ~issue:Masc.Keeper_chat_notice.uncertain "internal error"]
  in
  check (list (option string)) "original reply target once" [Some "203"] !targets;
  check (list string) "only the public failure" [Masc.Keeper_chat_notice.message Masc.Keeper_chat_notice.uncertain] sent;
  check int "no draft review" 0 (List.length reviews);
  check (list (pair bool bool)) "the notice is not the answer" [false, true] seen;
  check (list bool) "one failed settlement" [true] (List.map Result.is_error outcomes)
;;

let test_review_notice_unconfirmed () =
  let outcomes, _, sent, seen =
    run_reviewed ~result:(Error (Discord_rest_client.Network "unconfirmed"))
      (fun ~draft:_ -> Error "withheld") [reply_started; reply_details "draft"; run_finished]
  in
  check (list string) "an unconfirmed write is not retried" [not_sent] sent;
  check (list (pair bool bool)) "unconfirmed notice" [false, false] seen;
  check (list bool) "settled exactly once" [true] (List.map Result.is_error outcomes)
;;

let test_review_sees_safe_media_without_text () =
  let module E = Masc.Keeper_chat_events in
  let token = "private-token" in
  let audio = E.Audio_block { token; mime = "audio/mpeg"; message_text = "recording"; duration_sec = None } in
  let link = reviewed_link "Overview" in
  let outcome, reviews, sent, seen =
    run_reviewed (fun ~draft:_ -> Error "held")
      [ reply_started; link; audio; reply_details ~turn_outcome:Masc.Keeper_turn_outcome.No_visible_reply ""
      ; run_finished ]
  in
  check int "one terminal report" 1 (List.length outcome);
  check (list (pair bool bool)) "no visible answer" [false, true] seen;
  check (list string) "no standalone upload or link" [not_sent] sent;
  match reviews with
  | [draft, []] ->
    check bool "the link is described" true (contains draft "Overview");
    check bool "the audio is accounted for" true (contains draft "file_unavailable");
    check bool "no playback token" false (contains draft token)
  | _ -> fail "expected one approval for the entire media-only reply"
;;

let test_review_cancellation_propagates () =
  let interrupted ~draft:_ = raise (Eio.Cancel.Cancelled Exit) in
  match run_reviewed interrupted [ reply_started; reply_details "held"; run_finished ] with
  | exception Eio.Cancel.Cancelled Exit -> ()
  | _ -> fail "adapter swallowed cancellation of the review"
;;

let test_review_link_and_image () =
  let module E = Masc.Keeper_chat_events in
  let link = E.Link_block
    { url = "https://docs.example.org/work?d=project"
    ; title = "Project"; description = None
    ; image = Some "https://img.example.org/map.png?token=private-map" }
  in
  let private_image = E.Image_block
    { url = "https://files.example.org/api/v1/media/private-id"; caption = Some "Overview" }
  in
  let media_ref = "https://private.example.org/upload.png?signature=private-source" in
  let generated = E.Agent_core_media_delta
    { index = 0; media_type = "image/png"; media_ref
    ; source_type = Agent_core.Types.Base64_kind
    ; response = { response_generation = 0; response_scope = 0 } }
  in
  let _, reviews, _, _ =
    run_reviewed (fun ~draft:_ -> Error "held")
      [ reply_started; link; private_image; generated; reply_details ("Map " ^ media_ref); run_finished ]
  in
  match reviews with
  | [draft, []] ->
    List.iter (fun value -> check bool value true (contains draft value))
      [ "https://docs.example.org/work?d=project"; "https://img.example.org/map.png?token=[credential]" ];
    List.iter (fun value -> check bool value false (contains draft value))
      [ "private-map"; "files.example.org"; "private-id"; "private.example.org"; "private-source" ]
  | _ -> fail "expected the link and image to be reviewed in one draft"
;;

let test_retry_keeps_review_references () =
  let module E = Masc.Keeper_chat_events in
  let digest = String.make 64 'a' in
  let input = E.Attachment_emitted
    { attachment_id = Result.get_ok (Agent_core_sha256.of_hex digest); role = Attachment_user
    ; tool_call_id = None; caption = None }
  in
  let attempt index =
    E.Agent_core_runtime_attempt_started { runtime_id = None; attempt_index = Some index }
  in
  let previous = "https://files.example.org/public-chart.png" in
  let media_ref = "https://files.example.org/earlier-figure.png" in
  let generated media_ref = E.Agent_core_media_delta
    { index = 0; media_type = "image/png"; media_ref
    ; source_type = Agent_core.Types.Base64_kind
    ; response = { response_generation = 1; response_scope = 0 } }
  in
  let _, reviews, sent, _ =
    run_reviewed (fun ~draft:_ -> Error "held")
      [ E.Run_started { run_id = "earlier"; thread_id = "thread-post" }
      ; generated previous; reply_started; input; attempt 1
      ; generated media_ref; reviewed_link "old note"; attempt 2
      ; reply_details ("Revised report " ^ digest ^ " and " ^ media_ref ^ " vs " ^ previous)
      ; reply_finished ]
  in
  check (list string) "a refusal sends just the notice" [not_sent] sent;
  match reviews with
  | [draft, []] ->
    check bool "the current words remain" true (contains draft "Revised report");
    check bool "a previous run cannot mask a public link in this draft" true
      (contains draft previous);
    check bool "input stays private from before the first attempt" false (contains draft digest);
    check bool "an earlier output stays private" false (contains draft "earlier-figure");
    check bool "the old payload is gone" false (contains draft "old note")
  | _ -> fail "expected one review of the new answer before any request"
;;

let test_review_masks_confidential_text () =
  let module E = Masc.Keeper_chat_events in
  let id = Attachment_store.id_prefix ^ String.make 64 'd' in
  let other = Attachment_store.id_prefix ^ String.make 64 'e' in
  let alias = String.make 64 'f' in
  let msg =
    "Result " ^ id ^ " " ^ other ^ " ![[media:" ^ alias ^ "|chart]] "
    ^ "https://example.org/a?signature=secret-query&d=visible "
    ^ "<https://person:secret-pass@news.example.org/report?%73ig=signed-value|the report> "
    ^ "https://single-user@outside.example.org/x?client_secret=private-client&topic=public "
    ^ "https://example.org/go?next=https://example.org/in?token=private-nested "
    ^ "https://login.example.org/go?next=https%3A%2F%2Fexample.org%2Fin%3Ftoken%3Dghp_Zq81mmTPfk22 "
    ^ "https://login.example.org/get?url=https%3A%2F%2Fbuild%3AZq81mmTPfk22%40example.org%2Flog "
    ^ "https://login.example.org/go?next=https%3A%2F%2Fexample.org%2Fin%3Ftab%3D1%26token%3Dprivate-second "
    ^ "https://example.org/signed-in#access_token=private-fragment "
    ^ "https://example.org/b?token=[REDACTED] "
    ^ "[build log](https://example.org/logs/42?token=ghp_Zq81mmTPfk22) "
    ^ "https://example.org/logs/43?token=[REDACTED]에 있어요. 토큰 Bearer abc123def456 이 만료됐어요. "
    ^ "file:///private-file attachment://private-upload.png "
    ^ "https://masc.example.org/api/v1/attachments/private-download "
    ^ "https://masc.example.org/api%2Fv1%2Fvoice/audio/private-clip "
    ^ "/api/v1/media/private-media\nAuthorization: Bearer secret7header9"
  in
  let _, reviews, sent, _ =
    run_reviewed (fun ~draft:_ -> Error "held")
      [reply_started; E.Attachment_emitted { attachment_id = sha256_of id; role = Attachment_user
       ; tool_call_id = None; caption = None }; reply_details msg; run_finished]
  in
  check (list string) "no confidential material on refusal" [not_sent] sent;
  match reviews with
  | [draft, []] ->
    check bool "review has the answer" true (contains draft "Result");
    check bool "the media label remains" true (contains draft "chart");
    List.iter (fun secret -> check bool "no private values" false (contains draft secret))
      [ id; other; alias; "secret-query"; "secret7header9"; "person"; "secret-pass"
      ; "single-user"; "signed-value"; "private-client"; "private-nested"; "private-second"
      ; "private-fragment"; "private-file"; "private-upload"
      ; "masc.example.org"; "private-download"; "private-clip"; "private-media"
      ; "Zq81mmTPfk22"; "abc123def456" ];
    (* What the answer still carries is told apart from what was taken out of it. *)
    List.iter (fun visible -> check bool visible true (contains draft visible))
      [ "https://example.org/a?signature=[credential]&d=visible"
      ; "<https://news.example.org/report?sig=[credential]|the report>"
      ; "[credential] https://outside.example.org/x?client_secret=[credential]&topic=public"
      ; "https://example.org/go?next=https://example.org/in?token=[credential]"
      ; "https://login.example.org/go?next=https://example.org/in?token=[credential]"
      ; "https://login.example.org/get?url=https[credential]example.org/log"
      ; "https://login.example.org/go?next=https://example.org/in?tab=1%26token=[credential]"
      ; "https://example.org/signed-in#access_token=[credential]"
      ; "https://example.org/b?token=[REDACTED]"
      ; "[build log](https://example.org/logs/42?token=[REDACTED])"
      ; "https://example.org/logs/43?token=[REDACTED]"
      ; "토큰 Bearer [REDACTED] 이 만료됐어요." ]
  | _ -> fail "expected the selected answer once"
;;

let test_review_freezes_the_selected_files () =
  let module E = Masc.Keeper_chat_events in
  with_saved_media @@ fun ~base_path ~store:_ ~save ->
  let bytes = "private upload bytes" in
  let filename = "hidden-upload-name.txt" in
  let id = save Model_generated filename "text/plain" bytes in
  let attachment =
    E.Attachment_emitted { attachment_id = sha256_of id; role = Attachment_assistant
                         ; tool_call_id = None; caption = Some "Report attachment" }
  in
  let answer = "Please read this.\n\n```ocaml\nlet x = 7\n```" in
  let run ~allow ~authorized =
    let sent = ref [] and reviews = ref [] and live = ref true in
    let record value = sent := value :: !sent in
    let outcomes =
      run_adapter ~destination:{ base_path; keeper_name = "atlas" }
        ~authorize:(fun () -> Discord_rest_client.permission !live)
        ~release_reply:(fun ~draft ->
          reviews := draft :: !reviews;
          record "review";
          live := authorized;
          if allow then Ok () else Error "blocked")
        ~post_message:(fun ~nonce:_ ~content:_ -> fail "draft escaped")
        ~edit_message:(fun ~message_id:_ ~content:_ -> fail "draft edited")
        ~send_message:(fun ~content -> record content; Ok ())
        ~send_embed:(fun ~reply_to_message_id:_ _ -> record "embed"; Ok ())
        ~prepare_files:(fun ~reply_to_message_id:_ ~files:(first, rest) ->
          check int "one selected file" 0 (List.length rest);
          check string "delivery uses the original file" filename (Discord_rest_client.upload_filename first);
          record "prepare";
          Ok (fun () -> record "upload"; Ok "701"))
        [ reply_started; attachment; attachment; reply_details answer; run_finished ]
    in
    (match !reviews with
     | [draft] ->
       List.iter (fun value -> check bool "draft covers the reply" true (contains draft value))
         [ "Please read this."; "let x = 7"; "Report attachment"; "text/plain"; "embed" ];
       List.iter (fun value -> check bool "no raw material in review" false (contains draft value))
         [ id; filename; bytes ]
     | _ -> fail "one release for text, embed and deduplicated attachment");
    check (list string) "only the approved installation can write"
      (if not authorized then ["review"]
       else if allow then ["review"; answer; "embed"; "prepare"; "upload"]
       else ["review"; not_sent])
      (List.rev !sent);
    check (list bool) "one settlement" [allow && authorized] (List.map Result.is_ok outcomes)
  in
  run ~allow:true ~authorized:true;
  run ~allow:false ~authorized:true;
  run ~allow:false ~authorized:false;
  run ~allow:true ~authorized:false
;;

let () =
  run "keeper_chat_discord"
    [ ( "release"
      , [ test_case "review the selected reply and its rich content once" `Quick test_one_review_before_the_whole_reply
        ; test_case "refusal and reviewer errors send only a notice" `Quick test_review_replaces_the_reply_with_a_notice
        ; test_case "the same link may be a checkpoint or the final answer" `Quick
            test_review_distinguishes_the_same_link_at_a_checkpoint
        ; test_case "no review of drafts, statuses or failures" `Quick test_review_only_sees_releasable_content
        ; test_case "a failed run sends one public notice on the original reply" `Quick test_reviewed_run_failure
        ; test_case "no second notice after an unconfirmed write" `Quick test_review_notice_unconfirmed
        ; test_case "review standalone media" `Quick test_review_sees_safe_media_without_text
        ; test_case "review cancellation propagates" `Quick test_review_cancellation_propagates
        ; test_case "one review of files before sending to the same installation" `Quick test_review_freezes_the_selected_files
        ; test_case "show public destinations" `Quick test_review_link_and_image
        ; test_case "omit private values" `Quick test_review_masks_confidential_text
        ; test_case "a retry keeps private references and drops the old delivery" `Quick
            test_retry_keeps_review_references
        ] )
    ; ( "streaming-redaction"
      , [ test_case "holds back trailing token" `Quick
            test_streaming_holds_back_trailing_token
        ; test_case "redacts delimited secret" `Quick
            test_streaming_redacts_delimited_secret
        ; test_case "single word waits for final send" `Quick
            test_streaming_single_word_waits_for_final_send
        ] )
    ; ( "final-delivery"
      , [ test_case "typed multipart receipts" `Quick test_receipt_distinguishes_refusal_from_lost_confirmations
        ; test_case "draft and nonce evidence" `Quick test_receipt_preserves_nonce_and_draft_evidence
        ; test_case "refused preview stops until settlement" `Quick test_refused_preview_stops_until_settlement
        ; test_case "rate limit preserves the retry" `Quick test_rate_limit_preserves_preview_retry
        ; test_case "only the selected response supplies partial evidence" `Quick test_selected_response_prefix_receipt
        ; test_case "media receipts do not depend on cleanup" `Quick test_media_only_and_cleanup_receipts
        ; test_case "separate trail failure leaves the answer complete" `Quick test_trail_failure_keeps_complete_receipt
        ; test_case "preserves overflow" `Quick
            test_final_split_preserves_overflow
        ; test_case "redacts before chunking" `Quick
            test_final_split_redacts_before_chunking
        ; test_case "keeps the trail whole" `Quick
            test_final_split_keeps_the_trail_whole
        ; test_case "a live draft shortens text for the trail" `Quick
            test_live_draft_shortens_text_for_the_trail
        ; test_case "draft, activity and posts keep whole graphemes" `Quick
            test_draft_and_posts_keep_whole_graphemes
        ; test_case "callback once for fallback POST" `Quick
            test_terminal_callback_once_for_fallback_post
        ; test_case "stable prefix across chunk boundaries" `Quick
            test_stable_draft_is_independent_of_chunk_boundaries
        ; test_case "provider pause survives until final edit" `Quick
            test_stream_backoff_is_respected_at_settlement
        ; test_case "runtime retry drops stale text and keeps tool evidence" `Quick
            test_runtime_attempt_discards_unfinished_text_and_keeps_tool_trail
        ; test_case "streamed response ownership survives retry" `Quick
            test_streamed_response_owner_survives_retry
        ; test_case "empty terminal settles Ok ()" `Quick
            test_adapter_empty_terminal_settles_ok
        ; test_case "completed effect sends no duplicate reply" `Quick
            test_completed_external_effect_settles_without_duplicate_send
        ; test_case "callback reports final PATCH failure" `Quick
            test_terminal_callback_reports_final_patch_failure
        ; test_case "failed PATCH stops overflow" `Quick (test_overflow_stops_at 1)
        ; test_case "failed POST stops overflow" `Quick (test_overflow_stops_at 2)
        ; test_case "callback reports overflow failure" `Quick
            test_terminal_callback_reports_overflow_failure
        ; test_case "error reply callback exactly once" `Quick
            test_error_reply_callback_once
        ; test_case "private errors never reach channel" `Quick
            test_private_errors_never_reach_channel
        ; test_case "typed status replaces assistant preface" `Quick
            test_external_effect_status_replaces_assistant_preface
        ; test_case "tool activity uses native surface" `Quick
            test_tool_activity_uses_native_surface_without_messages
        ; test_case "failed stream edit re-arms the throttle" `Quick
            test_failed_stream_edit_rearms_the_throttle
        ; test_case "checkpoint outcome delivers its status" `Quick
            test_checkpoint_outcome_delivers_its_status
        ; test_case "unanswered POST is asked again with the reply nonce" `Quick
            test_unanswered_post_is_asked_again_with_the_reply_nonce
        ; test_case "one-shot POST keeps the reply target" `Quick
            test_single_post_preserves_the_reply_target
        ; test_case "a failed turn accounts for queued media without publishing it" `Quick
            test_failed_attempt_keeps_media_out_of_the_channel
        ; test_case "media waits for the selected attempt" `Quick test_rich_attempt_boundary
        ; test_case "tables, chart images and bounded fallback" `Quick test_discord_figures
        ; test_case "negative bars and areas retain zero" `Quick test_negative_chart_baseline
        ; test_case "tables reserve all figure text" `Quick test_combined_figure_lengths
        ; test_case "upload interruption preserves confirmed groups" `Quick test_discord_upload_interruption
        ; test_case "text failure reports withheld uploads" `Quick test_withheld_uploads_after_text_failure
        ; test_case "cancelled missing-file notice retains the confirmed answer" `Quick
            test_cancelled_file_notice_keeps_answer
        ; test_case "withdrawn draft deletion can be interrupted" `Quick
            test_cancelled_withdrawal_keeps_preview_evidence
        ; test_case "a failed turn reports a single unread file" `Quick
            test_failed_attempt_with_only_an_unread_file
        ; test_case "cancelled draft cleanup reports unsent media" `Quick
            test_cancelled_draft_cleanup_reports_unsent_media
        ; test_case "a missing-file notice cannot follow a reviewed answer" `Quick
            test_missing_file_after_review
        ; test_case "a review hides an image of this server" `Quick
            test_review_hides_an_image_of_this_server
        ; test_case "automatic uploads reuse requests and recheck ownership" `Quick test_upload_groups
        ; test_case "automatic uploads respect encoded bytes" `Quick test_group_upload_bytes
        ; test_case "a refused upload preserves its neighbors" `Quick test_refused_middle_upload
        ; test_case "table delivery tracks just its own batch" `Quick test_group_table_receipt
        ; test_case "a table file carries part of the answer" `Quick test_table_upload_is_part_of_answer
        ; test_case "a refused table file goes out as text" `Quick test_a_refused_table_file_goes_out_as_text
        ; test_case "settled chart uploads exactly once" `Quick test_chart_delivery_uses_the_settled_answer
        ; test_case "derived embed failure settles with the text receipt" `Quick
            test_final_derived_embed_affects_settlement
        ; test_case "mask generated labels with the final policy" `Quick
            test_labels_use_the_policy_at_settlement
        ; test_case "a masking failure withholds the file set" `Quick test_unavailable_file_labels
        ; test_case "voice recovery preserves order and byte refusals" `Quick
            test_recovered_voice_clip
        ; test_case "mask generated labels and verify stored metadata" `Quick
            test_generated_labels_and_metadata
        ; test_case "generated files stay scoped to the Keeper" `Quick
            test_uploads_resolve_at_the_keeper_boundary
        ; test_case "file description keeps the last complete syllable" `Quick
            test_upload_caption_boundary
        ; test_case "checkpoint uploads honor Keeper pins" `Quick test_checkpoint_respects_keeper_pins
        ; test_case "rich-only original reply reports delivery failure" `Quick
            test_rich_only_reply_reports_delivery_failure
        ; test_case "unanswered POSTs that all fail settle the final error"
            `Quick test_unanswered_posts_that_all_fail_settle_the_final_error
        ; test_case "answered retry writes its text over the returned message"
            `Quick test_answered_retry_writes_its_text_over_the_returned_message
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
        ; test_case "a new response replaces the preview" `Quick
            test_a_new_response_replaces_the_preview
        ; test_case "a settled external effect deletes the draft" `Quick
            test_a_settled_external_effect_deletes_the_draft
        ; test_case "a media-only turn deletes the draft" `Quick
            test_a_media_only_turn_deletes_the_draft
        ; test_case "a silent turn ends in the error notice" `Quick
            test_a_silent_turn_ends_in_the_error_notice
        ; test_case "a run without reply details deletes the draft" `Quick
            test_a_run_without_reply_details_deletes_the_draft
        ; test_case "a tool-only turn calls Discord never" `Quick
            test_a_tool_only_turn_calls_discord_never
        ; test_case "a long answer splits only its text" `Quick
            test_a_long_answer_splits_only_its_text
        ; test_case "a preview keeps the separator with its grapheme" `Quick
            test_delimiter_in_the_last_grapheme
        ; test_case "words before an approval stay" `Quick
            test_words_before_an_approval_stay
        ; test_case "an error replaces the draft" `Quick
            test_an_error_replaces_the_draft
        ; test_case "retirement skips the preview interval" `Quick
            test_shown_narration_leaves_without_local_wait
        ; test_case "retirement refusal preserves the provider deadline" `Quick
            test_refused_retirement_keeps_the_original_deadline
        ; test_case "a possibly applied PATCH needs retirement" `Quick
            test_ambiguous_patch_requires_retirement
        ; test_case "rebind during a provider wait" `Quick
            test_rebinding_retires_writes_after_a_wait
        ; test_case "a rebind takes back the draft" `Quick
            test_rebinding_takes_back_the_draft
        ; test_case "rebind after one reply part" `Quick
            test_rebinding_after_first_part_preserves_the_receipt
        ; test_case "draft and rich message POSTs share backoff" `Quick
            test_draft_and_rich_messages_share_backoff
        ; test_case "an image 429 cannot leave the answer as a draft" `Quick
            test_image_limit_cannot_leave_the_answer_as_a_draft
        ; test_case "the answer waits out a long pause" `Quick
            test_the_answer_waits_out_a_long_pause
        ; test_case "a fresh 429 on the final edit and upload" `Quick
            test_new_limit_on_terminal_write
        ; test_case "a fresh 429 on the final POST rechecks the binding" `Quick
            test_new_limit_rechecks_binding
        ; test_case "zero delay POST still batches previews" `Quick
            test_zero_delay_post_still_batches_preview
        ; test_case "narration never shown needs no edit" `Quick
            test_narration_never_shown_needs_no_edit
        ; test_case "a native tool start takes narration out" `Quick
            test_a_native_tool_start_takes_narration_out
        ; test_case "a restarted attempt takes its narration out" `Quick
            test_a_restarted_attempt_takes_its_narration_out
        ; test_case "a rate-limited final edit is sent again" `Quick
            test_a_rate_limited_final_edit_is_sent_again
        ; test_case "a checkpoint with a post receipt keeps its status" `Quick
            test_a_checkpoint_with_a_post_receipt_keeps_its_status
        ] )
    ; ( "reply-draft"
      , [ test_case "the same response extends, another replaces" `Quick
            test_draft_same_response_extends_another_replaces
        ; test_case "unsettled text is the answer only when the server wrote it"
            `Quick
            test_draft_unsettled_text_is_the_answer_only_when_the_server_wrote_it
        ; test_case "one delivery decision for every outcome" `Quick test_connector_delivery_decisions
        ; test_case "an attempt restart keeps the settled answer" `Quick
            test_draft_attempt_restart_keeps_the_settled_answer
        ; test_case "the answer turn names only an answer" `Quick
            test_draft_answer_turn_names_only_an_answer
        ; test_case "a visible reply names only the answer turn" `Quick
            test_visible_reply_names_the_answer_turn_only
        ] )
    ; ( "rich-blocks"
      , [ test_case "projects text links and images to embeds" `Quick
            test_rich_embeds_of_text_projects_links_and_images
        ; test_case "supports code and mermaid as embeds" `Quick
            test_rich_embeds_includes_code_and_mermaid
        ; test_case "cuts long Hangul code between characters" `Quick
            test_rich_embeds_cut_long_hangul_between_characters
        ; test_case "redacts text-derived image secrets" `Quick
            test_rich_embeds_redacts_text_derived_image_secrets
        ; test_case "suppresses credential URL embeds" `Quick
            test_rich_embeds_suppresses_credential_url
        ] )
    ]
