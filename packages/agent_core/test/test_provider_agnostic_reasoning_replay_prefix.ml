open Llm_provider
open Types
open Test_provider_agnostic_reasoning_replay_fixture

let round_one_fixtures () =
  let config = anthropic_build_config () in
  let tools = [ prefix_test_tool_schema ] in
  let carrier = message User [ Text "trigger"; Text "extra context block" ] in
  let response_content =
    [ Thinking { content = "round one reasoning"; signature = Some "sig-round-one" }
    ; Text "round one text"
    ; ToolUse { id = "call-1"; name = "inspect"; input = `Assoc [] }
    ]
  in
  let assistant =
    stamped_assistant ~config ~request_messages:[ carrier ] ~tools response_content
  in
  config, tools, carrier, assistant
;;

let test_prefix_binding_keeps_thinking_on_a_stable_prefix () =
  let config, tools, carrier, assistant = round_one_fixtures () in
  let round_two = [ carrier; assistant; message Tool [ tool_result "call-1" ] ] in
  let body = Backend_anthropic.build_request ~config ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_int "three wire messages" 3 (List.length types);
  check_bool
    "round one's thinking replays verbatim"
    true
    (List.mem "thinking" (List.nth types 1));
  check_bool
    "round one's text still rides"
    true
    (List.mem "text" (List.nth types 1))
;;

let test_prefix_binding_drops_thinking_when_the_carrier_block_is_gone () =
  let config, tools, _carrier, assistant = round_one_fixtures () in
  (* The post-tool round drops the extra-context block the signature was
     bound to: the live 400 shape. *)
  let round_two =
    [ message User [ Text "trigger" ]; assistant; message Tool [ tool_result "call-1" ] ]
  in
  let body = Backend_anthropic.build_request ~config ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_int "three wire messages" 3 (List.length types);
  check_bool
    "the stale thinking block is dropped instead of failing the request"
    false
    (List.mem "thinking" (List.nth types 1));
  check_bool "the answer text still rides" true (List.mem "text" (List.nth types 1));
  check_bool
    "the tool call still rides"
    true
    (List.mem "tool_use" (List.nth types 1))
;;

let test_prefix_binding_drops_thinking_edited_in_place () =
  let config, tools, carrier, assistant = round_one_fixtures () in
  let edited =
    { assistant with
      content =
        List.map
          (function
            | Thinking thinking -> Thinking { thinking with content = "edited reasoning" }
            | block -> block)
          assistant.content
    }
  in
  let round_two = [ carrier; edited; message Tool [ tool_result "call-1" ] ] in
  let body = Backend_anthropic.build_request ~config ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_bool
    "edited thinking fails the message digest"
    false
    (List.mem "thinking" (List.nth types 1))
;;

let test_prefix_binding_drops_legacy_thinking_without_a_digest () =
  let config = anthropic_build_config () in
  let tools = [ prefix_test_tool_schema ] in
  let source = source_for_config config in
  let assistant =
    with_source
      source
      Assistant
      [ Thinking { content = "legacy reasoning"; signature = Some "sig-legacy" }
      ; ToolUse { id = "call-1"; name = "inspect"; input = `Assoc [] }
      ]
  in
  let round_two =
    [ message User [ Text "trigger" ]; assistant; message Tool [ tool_result "call-1" ] ]
  in
  let body = Backend_anthropic.build_request ~config ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_bool
    "a stamp without a digest fails closed"
    false
    (List.mem "thinking" (List.nth types 1))
;;

let duplicate_prefix_entries =
  let entry = Types.Reasoning_prefix.entry valid_prefix_for_tag_tests in
  [ entry; entry ]
;;

let test_prefix_entry_round_trip_and_classification () =
  let prefix = valid_prefix_for_tag_tests in
  (match Types.Reasoning_prefix.classify (Types.Reasoning_prefix.metadata prefix) with
   | Present { Types.Reasoning_prefix.request_digest; message_digest } ->
     check_bool
       "metadata round-trip"
       true
       (Agent_core_sha256.equal request_digest prefix.request_digest
        && Agent_core_sha256.equal message_digest prefix.message_digest)
   | Absent | Invalid | Duplicate -> Alcotest.fail "expected a present prefix");
  (match Types.Reasoning_prefix.classify [] with
   | Absent -> ()
   | Present _ | Invalid | Duplicate -> Alcotest.fail "expected absent prefix");
  (match Types.Reasoning_prefix.classify invalid_prefix_entries with
   | Invalid -> ()
   | Absent | Present _ | Duplicate -> Alcotest.fail "expected an invalid prefix");
  (match Types.Reasoning_prefix.classify duplicate_prefix_entries with
   | Duplicate -> ()
   | Absent | Present _ | Invalid -> Alcotest.fail "expected a duplicate prefix")
;;

let test_prefix_unreadable_entry_drops_with_its_own_cause () =
  let config = anthropic_build_config () in
  let thinking = [ Thinking { content = "t"; signature = Some "s" } ] in
  List.iter
    (fun (label, entries, cause) ->
       let verdict =
         fold ~head:[] [ assistant_with_prefix_entries ~config entries thinking ]
       in
       Alcotest.(check (list drop_testable))
         (label ^ ": the drop names its message and cause")
         [ { Reasoning_history_projection.message_index = 0
           ; cause
           ; stored_message_digest = None
           }
         ]
         verdict.prefix_drops;
       check_int (label ^ ": one message entered the fold with reasoning") 1
         verdict.reasoning_message_count;
       check_bool
         (label ^ ": the reasoning block is not in the verdict")
         false
         (List.exists
            (fun (m : message) -> content_has_reasoning m.content)
            verdict.messages))
    [ ( "invalid tag"
      , invalid_prefix_entries
      , Reasoning_history_projection.Prefix_entry_invalid )
    ; ( "duplicate tag"
      , duplicate_prefix_entries
      , Reasoning_history_projection.Prefix_entry_duplicate )
    ]
;;

(* A corrupted tag sits in stored history, so a request that refused it would
   refuse again on every later request while the message stays in the window.
   The request is built without that block, and a block created after the
   corruption was already being dropped still replays. *)
let test_a_corrupted_tag_in_history_does_not_block_requests () =
  let preserve_always =
    { (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
      reasoning_replay_override = Capabilities.Force_preserve_always
    }
  in
  let config = anthropic_build_config_variant ~cap_override:preserve_always () in
  let tools = [ prefix_test_tool_schema ] in
  let thinking_blocks ~call_id reasoning signature =
    [ Thinking { content = reasoning; signature = Some signature }
    ; Text (reasoning ^ " text")
    ; ToolUse { id = call_id; name = "inspect"; input = `Assoc [] }
    ]
  in
  List.iter
    (fun (label, entries) ->
       let u1 = message User [ Text "one" ] in
       let corrupted =
         assistant_with_prefix_entries
           ~config
           entries
           (thinking_blocks ~call_id:"call-1" "corrupted reasoning" "sig-corrupted")
       in
       let t1 = message Tool [ tool_result "call-1" ] in
       let u2 = message User [ Text "two" ] in
       let later =
         stamped_assistant
           ~config
           ~request_messages:[ u1; corrupted; t1; u2 ]
           ~tools
           (thinking_blocks ~call_id:"call-2" "later reasoning" "sig-later")
       in
       let t2 = message Tool [ tool_result "call-2" ] in
       let history = [ u1; corrupted; t1; u2; later; t2 ] in
       let assert_wire body =
         let types = wire_content_types body in
         check_int (label ^ ": six distinct wire messages") 6 (List.length types);
         check_bool
           (label ^ ": the corrupted block is not sent")
           false
           (List.mem "thinking" (List.nth types 1));
         check_bool
           (label ^ ": its text still rides")
           true
           (List.mem "text" (List.nth types 1));
         check_bool
           (label ^ ": the block created after the corruption replays")
           true
           (List.mem "thinking" (List.nth types 4))
       in
       assert_wire (Backend_anthropic.build_request ~config ~messages:history ~tools ());
       (* Token counting shares the payload builder and had the same refusal. *)
       assert_wire
         (Backend_anthropic.build_count_tokens_request ~config ~messages:history ~tools ()))
    [ "invalid tag", invalid_prefix_entries
    ; "duplicate tag", duplicate_prefix_entries
    ]
;;

let prefix_reuse_content =
  [ Thinking { content = "line\000\n"; signature = Some "sig" }
  ; Text "한글"
  ; ToolUse
      { id = "call"
      ; name = "inspect"
      ; input = `Assoc [ "a", `List [ `Int 1; `String "quote\"" ]; "z", `Bool true ]
      }
  ]
;;

let observe_prefix_encodings ~head messages =
  let encoded = ref [] in
  let verdict =
    Reasoning_history_projection.verify_prefix_binding
      ~head
      ~encode_block:(fun block ->
        encoded := block :: !encoded;
        Api_common.content_block_to_json block)
      ~message_header:(fun (message : message) ->
        [ "role", `String (fold_role_tag message.role) ])
      messages
  in
  verdict, List.rev !encoded
;;

let test_prefix_binding_reuses_accepted_message_bytes () =
  let head = [ "system", `String "fixture" ] in
  let user = message User [ Text "start" ] in
  let assistant = stamp_over ~head ~request_messages:[ user ] prefix_reuse_content in
  let verdict, encoded = observe_prefix_encodings ~head [ user; assistant ] in
  Alcotest.(check (list drop_testable)) "the signed message is retained" [] verdict.prefix_drops;
  check_bool "every admitted block was encoded once"
    true (encoded = user.content @ prefix_reuse_content);
  check_bool "messages and metadata remain intact"
    true (verdict.messages = [ user; assistant ]);
  (* SHA-256 over explicitly framed native JSON, including NUL, newline,
     UTF-8 and ordered tool input; independently calculated with hashlib. *)
  Alcotest.(check string) "content framing is unchanged"
    "5358f2906c78ff0cbe072f90fb709e41b7478905f9518d3c3d46961a66b9be91"
    (Agent_core_sha256.to_hex (stored_message_digest_exn assistant));
  Alcotest.(check string) "request-chain framing is unchanged"
    "2d14835382c3a16f5e14ab0c41a805f36bb69723a94f3bc15559763ee95aaa8c"
    (Agent_core_sha256.to_hex verdict.final_digest)
;;

let test_prefix_binding_content_mismatch_keeps_retained_encoding_order () =
  let head = [] in
  let user = message User [ Text "start" ] in
  let original = stamp_over ~head ~request_messages:[ user ] prefix_reuse_content in
  let replay =
    [ { Response_replay.kind = Reasoning; content_count = 1 }
    ; { Response_replay.kind = Message Final_answer; content_count = 1 }
    ; { Response_replay.kind = Function_call; content_count = 1 }
    ]
  in
  let retained = List.tl prefix_reuse_content in
  let changed =
    { original with
      content = Thinking { content = "changed"; signature = Some "sig" } :: retained
    ; metadata = original.metadata @ [ Response_replay.metadata replay ]
    }
  in
  let verdict, encoded = observe_prefix_encodings ~head [ user; changed ] in
  Alcotest.(check (list drop_testable)) "edited reasoning fails its own binding"
    [ { Reasoning_history_projection.message_index = 1
      ; cause = Reasoning_history_projection.Prefix_reasoning_mismatch
      ; stored_message_digest = Some (stored_message_digest_exn original)
      }
    ]
    verdict.prefix_drops;
  check_bool "failed binding encodes its retained blocks after verification"
    true (encoded = user.content @ changed.content @ retained);
  match verdict.messages with
  | [ actual_user; assistant ] ->
    check_bool "user remains intact" true (actual_user = user);
    check_bool "only reasoning was removed" true (assistant.content = retained);
    (match Response_replay.of_metadata ~content:assistant.content assistant.metadata with
     | Ok (Some groups) ->
       check_bool "retained indices preserve replay groups" true (groups = List.tl replay)
     | Ok None -> Alcotest.fail "replay grouping was lost"
     | Error detail -> Alcotest.fail detail)
  | [] | [ _ ] | _ :: _ :: _ :: _ -> Alcotest.fail "message positions changed"
;;

let test_prefix_binding_preserves_encoding_error_order () =
  let head = [] in
  let signed = stamp_over ~head ~request_messages:[] prefix_reuse_content in
  let verify messages =
    Reasoning_history_projection.verify_prefix_binding
      ~head
      ~encode_block:(fun _ -> failwith "encode")
      ~message_header:(fun _ -> failwith "header")
      messages
  in
  Alcotest.check_raises "nonreasoning header is checked first" (Failure "header")
    (fun () -> ignore (verify [ message User [ Text "text" ] ]));
  Alcotest.check_raises "eligible reasoning is encoded before its header" (Failure "encode")
    (fun () -> ignore (verify [ signed ]));
  let absent_source = message Assistant [ Thinking { content = "unbound"; signature = Some "s" } ] in
  let removed = verify [ absent_source ] in
  check_bool "an emptied assistant reaches neither callback" true (removed.messages = []);
  Alcotest.(check (list int)) "the removed source position remains visible"
    [ 0 ] removed.removed_empty_assistant_indices
;;

let hex_head_12 digest = String.sub (Agent_core_sha256.to_hex digest) 0 12

let test_a_cut_counts_once_per_request_and_later_blocks_survive () =
  let head_one = [ "system", `String "one" ] in
  let head_two = [ "system", `String "two" ] in
  let reasoning label = [ Thinking { content = label; signature = Some ("sig-" ^ label) }; Text label ] in
  let u1 = message User [ Text "u1" ] in
  let a = stamp_over ~head:head_one ~request_messages:[ u1 ] (reasoning "a") in
  let u2 = message User [ Text "u2" ] in
  let b = stamp_over ~head:head_one ~request_messages:[ u1; a; u2 ] (reasoning "b") in
  let history = [ u1; a; u2; b ] in
  let stable = fold ~head:head_one history in
  Alcotest.(check (list drop_testable)) "the creating head drops nothing" [] stable.prefix_drops;
  check_int "both blocks entered" 2 stable.reasoning_message_count;
  let changed = fold ~head:head_two history in
  let digest_a = stored_message_digest_exn a in
  let digest_b = stored_message_digest_exn b in
  Alcotest.(check (list drop_testable))
    "the first mismatch is the cut; the later block is its cascade"
    [ { Reasoning_history_projection.message_index = 1
      ; cause = Reasoning_history_projection.Prefix_request_mismatch
      ; stored_message_digest = Some digest_a
      }
    ; { Reasoning_history_projection.message_index = 3
      ; cause = Reasoning_history_projection.Prefix_chain_broken_upstream
      ; stored_message_digest = Some digest_b
      }
    ]
    changed.prefix_drops;
  (* A block stamped after the cut was already in effect chains over the
     stripped history, so it verifies and is not a drop. *)
  let u3 = message User [ Text "u3" ] in
  let c =
    stamp_over ~head:head_two ~request_messages:[ u1; a; u2; b; u3 ] (reasoning "c")
  in
  let later = fold ~head:head_two [ u1; a; u2; b; u3; c ] in
  Alcotest.(check (list drop_testable))
    "only the two stale blocks are cut; the block created afterwards replays"
    changed.prefix_drops
    later.prefix_drops;
  check_int "three blocks entered" 3 later.reasoning_message_count;
  let snapshot =
    Reasoning_history_projection.prefix_snapshot_json
      ~component:"test"
      ~stream:false
      changed
  in
  let open Yojson.Safe.Util in
  let int_field name = snapshot |> member name |> to_int in
  check_int "snapshot: entering" 2 (int_field "reasoning_messages");
  check_int "snapshot: replayed" 0 (int_field "reasoning_messages_replayed");
  check_int "snapshot: dropped" 2 (int_field "reasoning_messages_dropped");
  check_int "snapshot: one root mismatch" 1 (int_field "request_mismatch");
  check_int "snapshot: one cascade" 1 (int_field "chain_broken_upstream");
  check_int "snapshot: no tag corruption" 0 (int_field "entry_invalid");
  Alcotest.(check (list string))
    "snapshot names blocks by the head of their stored digest"
    [ hex_head_12 digest_a; hex_head_12 digest_b ]
    (snapshot |> member "dropped_block_ids" |> to_list |> List.map to_string)
;;

let test_prefix_binding_drops_thinking_when_the_request_head_changes () =
  let _config, tools, carrier, assistant = round_one_fixtures () in
  let changed = anthropic_build_config_variant ~system:"a different system prompt" () in
  let round_two = [ carrier; assistant; message Tool [ tool_result "call-1" ] ] in
  let body = Backend_anthropic.build_request ~config:changed ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_bool
    "a new system prompt fails the request digest"
    false
    (List.mem "thinking" (List.nth types 1))
;;

let test_prefix_binding_keeps_thinking_when_only_sampling_changes () =
  let _config, tools, carrier, assistant = round_one_fixtures () in
  let resampled = anthropic_build_config_variant ~temperature:0.7 () in
  let round_two = [ carrier; assistant; message Tool [ tool_result "call-1" ] ] in
  let body = Backend_anthropic.build_request ~config:resampled ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_bool
    "temperature steers decoding, not conversation identity"
    true
    (List.mem "thinking" (List.nth types 1))
;;

let test_prefix_binding_keeps_thinking_when_tool_choice_changes () =
  let _config, tools, carrier, assistant = round_one_fixtures () in
  (* [tool_choice] is not part of the API's prefix check, so the head must
     not hash it: dropping here would discard thinking the API accepts. *)
  let rechosen = anthropic_build_config_variant ~tool_choice:Types.Any () in
  let round_two = [ carrier; assistant; message Tool [ tool_result "call-1" ] ] in
  let body = Backend_anthropic.build_request ~config:rechosen ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_bool
    "a tool_choice change keeps thinking"
    true
    (List.mem "thinking" (List.nth types 1))
;;

(* Turning [cache_system_prompt] on moves the system prompt from a string to a
   list of text blocks. The API documents no equality between the two forms, so
   the head treats the change as an edit and drops. *)
let test_prefix_binding_drops_thinking_when_the_system_form_changes () =
  let _config, tools, carrier, assistant = round_one_fixtures () in
  let cached = anthropic_build_config_variant ~cache_system_prompt:true () in
  let round_two = [ carrier; assistant; message Tool [ tool_result "call-1" ] ] in
  let body = Backend_anthropic.build_request ~config:cached ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_bool
    "a string system prompt that becomes a block list drops thinking"
    false
    (List.mem "thinking" (List.nth types 1))
;;

(* The [cache_control] marker on the system block is not part of the check, and
   the same form on both sides keeps thinking. *)
let test_prefix_binding_keeps_thinking_when_the_cached_system_form_is_unchanged () =
  let cached = anthropic_build_config_variant ~cache_system_prompt:true () in
  let tools = [ prefix_test_tool_schema ] in
  let carrier = message User [ Text "trigger"; Text "extra context block" ] in
  let assistant =
    stamped_assistant
      ~config:cached
      ~request_messages:[ carrier ]
      ~tools
      [ Thinking { content = "cached reasoning"; signature = Some "sig-cached" }
      ; Text "cached text"
      ; ToolUse { id = "call-1"; name = "inspect"; input = `Assoc [] }
      ]
  in
  let round_two = [ carrier; assistant; message Tool [ tool_result "call-1" ] ] in
  let body = Backend_anthropic.build_request ~config:cached ~messages:round_two ~tools () in
  let types = wire_content_types body in
  check_bool
    "a block-list system prompt on both requests keeps thinking"
    true
    (List.mem "thinking" (List.nth types 1))
;;

let test_prefix_binding_tracks_split_system_blocks () =
  let unsplit = anthropic_build_config_variant
      ~system:"고정 지침\n\nGoal observation" ~cache_system_prompt:true () in
  let split = {unsplit with Provider_config.system_prompt_cache_prefix = Some "고정 지침"} in
  let tools = [prefix_test_tool_schema] in
  let carrier = message User [Text "trigger"] in
  let assistant config = stamped_assistant ~config ~request_messages:[carrier] ~tools
      [Thinking {content = "reasoning"; signature = Some "sig"};
       ToolUse {id = "call-1"; name = "inspect"; input = `Assoc []}] in
  let replays produced current =
    let messages = [carrier; assistant produced; message Tool [tool_result "call-1"]] in
    let body = Backend_anthropic.build_request ~config:current ~messages ~tools () in
    List.mem "thinking" (List.nth (wire_content_types body) 1) in
  check_bool "a new System block boundary invalidates the prior signed prefix"
    false (replays unsplit split);
  check_bool "the same split System retains valid signed thinking"
    true (replays split split);
  check_bool "changing only cache TTL preserves the signed prefix"
    true (replays split {split with cache_extended_ttl = true})
;;

let test_prefix_binding_keeps_thinking_across_chained_rounds () =
  let preserve_always =
    { (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
      reasoning_replay_override = Capabilities.Force_preserve_always
    }
  in
  let config = anthropic_build_config_variant ~cap_override:preserve_always () in
  let tools = [ prefix_test_tool_schema ] in
  let thinking ~call_id reasoning signature =
    [ Thinking { content = reasoning; signature = Some signature }
    ; Text (reasoning ^ " text")
    ; ToolUse { id = call_id; name = "inspect"; input = `Assoc [] }
    ]
  in
  let u1 = message User [ Text "one" ] in
  let asst1 =
    stamped_assistant
      ~config
      ~request_messages:[ u1 ]
      ~tools
      (thinking ~call_id:"call-1" "round one reasoning" "sig-one")
  in
  let t1 = message Tool [ tool_result "call-1" ] in
  let u2 = message User [ Text "two" ] in
  let asst2 =
    stamped_assistant
      ~config
      ~request_messages:[ u1; asst1; t1; u2 ]
      ~tools
      (thinking ~call_id:"call-2" "round two reasoning" "sig-two")
  in
  let t2 = message Tool [ tool_result "call-2" ] in
  let body =
    Backend_anthropic.build_request
      ~config
      ~messages:[ u1; asst1; t1; u2; asst2; t2 ]
      ~tools
      ()
  in
  (* Genuine caller messages remain distinct from tool-result messages.
     Both assistants keep their thinking at their original wire positions. *)
  let types = wire_content_types body in
  check_int "six distinct wire messages" 6 (List.length types);
  check_bool
    "round one thinking survives round three"
    true
    (List.mem "thinking" (List.nth types 1));
  check_bool
    "round two thinking survives round three"
    true
    (List.mem "thinking" (List.nth types 4))
;;

(* The projection validates reasoning provenance across the whole list it is
   handed, so a caller that hands it a keeper's entire checkpoint inherits a
   failure mode the serializer never had: one malformed tag anywhere aborts the
   projection, including tags on messages far outside any transmission window.
   Pinned here so a caller knows this is a refusal it has to absorb rather than
   propagate. *)
let test_a_malformed_tag_anywhere_refuses_the_projection () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:non_replaying_capabilities
      ()
  in
  let source = source_for_config config in
  (* Reasoning provenance on a User message: the tag says a role carried
     reasoning that cannot have produced it. *)
  let messages =
    [ with_source source User [ Text "first request" ]
    ; message Assistant [ Text "answer" ]
    ]
  in
  match Complete_common.transmitted_history ~config messages with
  | Ok _ -> Alcotest.fail "expected the malformed tag to refuse the projection"
  | Error _ -> ()
;;

(* One request is serialized twice: exact-output planning runs with
   [stream:false], then admission runs with the transport's real flag. Both
   project the same history, so this summary fires twice with what used to be
   byte-identical payloads -- a pair that said nothing about which stage
   produced it (#28636). The flag is what tells them apart. *)
let test_drop_summary_names_its_serialization () =
  let config =
    Provider_config.make
      ~kind:OpenAI_compat
      ~model_id:"model-a"
      ~base_url:"https://provider.example"
      ~model_capabilities_override:non_replaying_capabilities
      ()
  in
  let messages = history_with_reasoning (source_for_config config) in
  let captured = ref [] in
  Diag.set_sink (fun _level ~ctx:_ line -> captured := line :: !captured);
  let build stream =
    ignore (Backend_openai.build_request ~stream ~config ~messages ~tools:[] () : string)
  in
  build false;
  build true;
  Diag.set_sink (fun _ ~ctx:_ _ -> ());
  let drop_payloads =
    !captured
    |> List.filter (fun line ->
      match String.index_opt line '{' with
      | None -> false
      | Some i ->
        (match Yojson.Safe.from_string (String.sub line i (String.length line - i)) with
         | `Assoc fields ->
           List.assoc_opt "event" fields = Some (`String "reasoning_replay_dropped")
         | _ | (exception _) -> false))
  in
  check_int "both serializations reported a drop" 2 (List.length drop_payloads);
  let stream_flags =
    drop_payloads
    |> List.filter_map (fun line ->
      let i = String.index line '{' in
      match Yojson.Safe.from_string (String.sub line i (String.length line - i)) with
      | `Assoc fields -> List.assoc_opt "stream" fields
      | _ | (exception _) -> None)
    |> List.sort compare
  in
  check_bool
    "the pair is distinguishable by its stream flag"
    true
    (stream_flags = [ `Bool false; `Bool true ])
;;

let test_document_projection_binds_the_transmitted_reasoning_prefix () =
  List.iter (fun supported ->
    let caps =
      { (Capabilities.capabilities_of_kind Provider_config.Anthropic) with
        supports_document_input = supported;
        reasoning_replay_override = Capabilities.Force_latest_user_turn_tool_calls }
    in
    let config = anthropic_build_config_variant ~cap_override:caps () in
    let tools = [prefix_test_tool_schema] in
    let carrier data = message User
      [Text "read this"; Document {media_type="application/pdf"; source=Base64 data}] in
    let assistant = stamped_assistant ~config ~request_messages:[carrier "UERG"] ~tools
      [Thinking {content="document reasoning"; signature=Some "sig-document"};
       ToolUse {id="call-doc"; name="inspect"; input=`Assoc []}] in
    List.iter (fun (data, expected) ->
      let messages = [carrier data; assistant; message Tool [tool_result "call-doc"]] in
      let body = Backend_anthropic.build_request ~config ~messages ~tools () in
      check_bool "thinking follows the actual document wire prefix" expected
        (List.exists (List.mem "thinking") (wire_content_types body)))
      ["UERG", true; "RElGRg==", not supported]) [false; true]
;;

let suites =
  [ ( "prefix binding"
    , [ Alcotest.test_case
            "prefix binding keeps thinking on a stable prefix"
            `Quick
            test_prefix_binding_keeps_thinking_on_a_stable_prefix
      ; Alcotest.test_case
            "prefix binding drops thinking when the carrier block is gone"
            `Quick
            test_prefix_binding_drops_thinking_when_the_carrier_block_is_gone
      ; Alcotest.test_case
            "prefix binding drops thinking edited in place"
            `Quick
            test_prefix_binding_drops_thinking_edited_in_place
      ; Alcotest.test_case
            "prefix binding drops legacy thinking without a digest"
            `Quick
            test_prefix_binding_drops_legacy_thinking_without_a_digest
      ; Alcotest.test_case
            "prefix entry round-trip and classification"
            `Quick
            test_prefix_entry_round_trip_and_classification
      ; Alcotest.test_case
            "prefix unreadable entry drops with its own cause"
            `Quick
            test_prefix_unreadable_entry_drops_with_its_own_cause
      ; Alcotest.test_case
            "a corrupted tag in history does not block requests"
            `Quick
            test_a_corrupted_tag_in_history_does_not_block_requests
      ; Alcotest.test_case
            "prefix binding reuses accepted message bytes"
            `Quick
            test_prefix_binding_reuses_accepted_message_bytes
      ; Alcotest.test_case
            "prefix content mismatch keeps retained encoding order"
            `Quick
            test_prefix_binding_content_mismatch_keeps_retained_encoding_order
      ; Alcotest.test_case
            "prefix binding preserves encoding error order"
            `Quick
            test_prefix_binding_preserves_encoding_error_order
      ; Alcotest.test_case
            "a cut counts once per request and later blocks survive"
            `Quick
            test_a_cut_counts_once_per_request_and_later_blocks_survive
      ; Alcotest.test_case
            "prefix binding drops thinking when the request head changes"
            `Quick
            test_prefix_binding_drops_thinking_when_the_request_head_changes
      ; Alcotest.test_case
            "prefix binding keeps thinking when only sampling changes"
            `Quick
            test_prefix_binding_keeps_thinking_when_only_sampling_changes
      ; Alcotest.test_case
            "prefix binding keeps thinking when tool choice changes"
            `Quick
            test_prefix_binding_keeps_thinking_when_tool_choice_changes
      ; Alcotest.test_case
            "prefix binding drops thinking when the system form changes"
            `Quick
            test_prefix_binding_drops_thinking_when_the_system_form_changes
      ; Alcotest.test_case
            "prefix binding keeps thinking when the cached system form is unchanged"
            `Quick
            test_prefix_binding_keeps_thinking_when_the_cached_system_form_is_unchanged
      ; Alcotest.test_case
            "prefix binding tracks split System blocks"
            `Quick
            test_prefix_binding_tracks_split_system_blocks
      ; Alcotest.test_case
            "prefix binding keeps thinking across chained rounds"
            `Quick
            test_prefix_binding_keeps_thinking_across_chained_rounds
      ; Alcotest.test_case
            "document projection binds the transmitted reasoning prefix"
            `Quick
            test_document_projection_binds_the_transmitted_reasoning_prefix
      ; Alcotest.test_case
            "a malformed tag anywhere refuses the projection"
            `Quick
            test_a_malformed_tag_anywhere_refuses_the_projection
      ; Alcotest.test_case
            "the drop summary names its serialization"
            `Quick
            test_drop_summary_names_its_serialization
      ] )
  ]
