open Llm_provider
open Types
open Test_backend_openai_codec_fixture

module Parse = Backend_openai_parse

let check_float = Alcotest.(check (float 0.0001))

(* Symmetric to [parse_ok]: assert the fail-closed all-empty 200 path
   (agent-core boundary). Returns the [Empty_completion] payload, which preserves
   [stop_reason]/[usage]/[telemetry] for downstream inspection. *)
let parse_empty json : Parse.empty_completion =
  match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
  | Error (Parse.Empty_completion e) -> e
  | Error msg ->
    Alcotest.fail
      ("expected Empty_completion, got error: " ^ Parse.parse_error_to_string msg)
  | Ok _ -> Alcotest.fail "expected Empty_completion, got Ok"
;;

let parse_provider_error label body =
  match Parse.parse_openai_response_result body with
  | Error (Parse.Provider_error { message; error_type; provider_status; report = _ }) ->
    message, error_type, provider_status
  | Error (Parse.Unreadable_response reason) ->
    Alcotest.failf "%s: read as unreadable (%s)" label reason
  | Error (Parse.Empty_completion _) ->
    Alcotest.failf "%s: read as an empty completion" label
  | Ok _ -> Alcotest.failf "%s: read as a completed response" label
;;

let declared_status (provider_status : provider_status option) =
  Option.map (fun (declared : provider_status) -> declared.status) provider_status
;;

(* A 200 whose choice finished with "error" is the provider failing, not a
   stop reason (OpenRouter's normalized finish_reason vocabulary). *)
let test_parse_error_finish_is_a_provider_error () =
  let message, _, provider_status =
    parse_provider_error
      "choice error"
      {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"},"error":{"code":502,"message":"Provider disconnected"}}]}|}
  in
  check_string "message" "Provider disconnected" message;
  Alcotest.(check (option int)) "declared status" (Some 502) (declared_status provider_status);
  Alcotest.(check (option string))
    "the body is the choice's error object alone"
    (Some {|{"error":{"code":502,"message":"Provider disconnected"}}|})
    (Option.map (fun (declared : provider_status) -> declared.error_body) provider_status);
  let _, _, provider_status =
    parse_provider_error
      "no error object"
      {|{"id":"c","model":"m","choices":[{"index":0,"finish_reason":"error","message":{"content":"partial"}}]}|}
  in
  Alcotest.(check (option int)) "no status to read" None (declared_status provider_status)
;;

let test_parse_top_level_error_declares_status () =
  let message, error_type, provider_status =
    parse_provider_error
      "top-level error"
      {|{"error":{"code":429,"message":"rate limited","metadata":{"error_type":"rate_limit_exceeded"}}}|}
  in
  check_string "message" "rate limited" message;
  Alcotest.(check (option string))
    "OpenRouter's metadata error_type"
    (Some "rate_limit_exceeded")
    error_type;
  Alcotest.(check (option int)) "declared status" (Some 429) (declared_status provider_status);
  let message, _, provider_status =
    parse_provider_error "string code" {|{"error":{"code":"1261","message":"Prompt exceeds max length"}}|}
  in
  check_string "message" "Prompt exceeds max length" message;
  Alcotest.(check (option int))
    "a vendor code declares no status"
    None
    (declared_status provider_status);
  let _, _, provider_status =
    parse_provider_error "4xx code" {|{"error":{"code":403,"message":"moderation"}}|}
  in
  Alcotest.(check (option int))
    "a 4xx is not a provider condition"
    None
    (declared_status provider_status)
;;

(* Provider account charges must survive both full responses and the final
   usage-only SSE chunk, through event projection and final accumulation. *)
let test_reported_openai_cost_reaches_sync_and_stream_usage () =
  let cases =
    [ Some (`Float 0.0123), Some 0.0123
    ; Some (`Int 0), Some 0.0
    ; Some (`Int 2), Some 2.0
    ; Some (`Intlit "100000000000000000000"), Some 1e20
    ; Some (`Float (-1.0)), None
    ; Some (`String "0.0123"), None
    ; Some `Null, None
    ; None, None ] in
  let usage_fields cost =
    [ "prompt_tokens", `Int 12; "completion_tokens", `Int 4;
      "prompt_tokens_details", `Assoc ["cached_tokens", `Int 3] ]
    @ (match cost with None -> [] | Some value -> ["cost", value]) in
  List.iter (fun (cost, expected) ->
    let usage = `Assoc (usage_fields cost) in
    let response = `Assoc
      [ "id", `String "cost-proof"; "model", `String "gpt-4o-mini";
        "choices", `List [`Assoc ["message", `Assoc ["role", `String "assistant";
          "content", `String "ok"]; "finish_reason", `String "stop"]];
        "usage", usage ] in
    let sync = match Parse.parse_openai_response_result_json response with
      | Ok response -> Option.get response.usage
      | Error _ -> Alcotest.fail "actual synchronous response must parse" in
    Alcotest.(check (option (float 1e-9))) "sync retains the reported charge" expected sync.cost_usd;
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed raw =
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning raw in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events in
    feed {|{"id":"cost-proof","model":"gpt-4o-mini","choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}|};
    feed (Yojson.Safe.to_string (`Assoc ["id", `String "cost-proof";
      "model", `String "gpt-4o-mini"; "choices", `List []; "usage", usage]));
    (* A later usage delta omitting cost must not erase a reported charge. *)
    feed (Yojson.Safe.to_string (`Assoc ["id", `String "cost-proof";
      "model", `String "gpt-4o-mini"; "choices", `List [];
      "usage", `Assoc (usage_fields None)]));
    feed "[DONE]";
    let streamed = match Complete_stream_acc.finalize_stream_acc acc with
      | Ok response -> Option.get response.usage
      | Error _ -> Alcotest.fail "actual SSE event accumulation must complete" in
    Alcotest.(check (option (float 1e-9))) "stream retains the same charge" expected streamed.cost_usd;
    check_int "shared streaming usage parser keeps cached tokens" 3 streamed.cache_read_input_tokens;
    (match expected with
     | None -> ()
     | Some _ ->
       let source = Pricing.of_catalog ~catalog:None
           ~provider:(Model_catalog.Anonymous_wire OpenAI_compat) in
       let priced = Pricing.annotate_usage_cost ~source ~model_id:"gpt-4o-mini" streamed in
       Alcotest.(check (option (float 1e-9))) "catalog pricing cannot overwrite reported cost or zero"
         expected priced.cost_usd)) cases;
  List.iter (fun cost ->
    let usage = Option.get (Parse.usage_of_openai_json
      (`Assoc ["usage", `Assoc ["cost", `Float cost]])) in
    Alcotest.(check (option (float 0.))) "nonfinite charge remains unknown" None usage.cost_usd)
    [Float.nan; Float.infinity; Float.neg_infinity];
  check_bool "missing usage remains absent" true
    (Option.is_none (Parse.usage_of_openai_json (`Assoc [])))
;;

let test_raw_cache_read_withdrawal () =
  let verify label input write expected (response : Types.api_response) =
    let usage = Option.get response.usage in
    check_int (label ^ " input retained") input usage.input_tokens;
    Alcotest.(check (option int)) (label ^ " independent write") write
      (Types.reported_cache_creation_input_tokens response);
    Alcotest.(check (option int)) (label ^ " read") expected
      (Types.reported_cache_read_input_tokens response);
    Alcotest.(check (option int)) (label ^ " attributed read") expected
      (Types.attributed_cache_usage response).cache_read_input_tokens;
    Alcotest.(check (option bool)) (label ^ " hit") (Option.map (fun n -> n > 0) expected)
      (Types.cache_hit response)
  in
  let run label input write updates expected =
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed raw =
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning raw in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events
    in
    let packet fields = feed ({|{"id":"c","model":"m","choices":[],"usage":{|} ^ fields ^ "}}") in
    let writing = match write with
      | None -> ""
      | Some n -> Printf.sprintf {|,"cache_write_tokens":%d|} n
    in
    feed {|{"id":"c","model":"m","choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}|};
    packet (Printf.sprintf
      {|"prompt_tokens":%d,"completion_tokens":2,"cost":0.04,"prompt_tokens_details":{"cached_tokens":10%s}|}
      input writing);
    List.iter packet updates;
    feed "[DONE]";
    match Complete_stream_acc.finalize_stream_acc acc with
    | Error _ -> Alcotest.fail (label ^ " stream was lost")
    | Ok response ->
      verify label input write expected response;
      Alcotest.(check (option (float 1e-9))) (label ^ " independent charge")
        (Some 0.04) (Option.get response.usage).cost_usd
  in
  let omitted = {|"completion_tokens":4|} in
  let duplicate = {|"prompt_tokens_details":{"cached_tokens":10,"cached_tokens":10}|} in
  let conflict = {|"prompt_cache_hit_tokens":10,"prompt_tokens_details":{"cached_tokens":9}|} in
  run "omission alone" 10 None [ omitted ] (Some 10);
  run "duplicate after full hit" 10 None [ duplicate ] None;
  run "omission after withdrawal" 10 None [ duplicate; omitted ] None;
  run "ambiguous read preserves writes" 12 (Some 2) [ conflict; omitted ] None;
  run "explicit zero" 12 (Some 2) [ duplicate; omitted; {|"prompt_cache_hit_tokens":0|} ] (Some 0);
  run "explicit correction" 12 (Some 2) [ conflict; omitted; {|"prompt_tokens_details":{"cached_tokens":6}|} ] (Some 6);
  let state = Streaming.create_openai_stream_state () in
  let acc = Complete_stream_acc.create_stream_acc () in
  let feed name frame =
    let events, _ = Streaming.responses_sse_to_events state (Some name) frame in
    List.iter (Complete_stream_acc.accumulate_event acc) events
  in
  feed "response.created"
    {|{"type":"response.created","response":{"id":"resp_1","model":"m","status":"in_progress","usage":{"input_tokens":12,"output_tokens":2,"input_tokens_details":{"cached_tokens":10,"cache_write_tokens":2}}}}|};
  feed "response.output_text.delta"
    {|{"type":"response.output_text.delta","output_index":0,"content_index":0,"delta":"ok"}|};
  feed "response.completed"
    {|{"type":"response.completed","response":{"id":"resp_1","model":"m","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens_details":{"cached_tokens":10,"cached_tokens":4}}}}|};
  match Complete_stream_acc.finalize_stream_acc acc with
  | Error _ -> Alcotest.fail "Responses stream was lost"
  | Ok response -> verify "Responses input details" 12 (Some 2) None response
;;

(* Compare raw event replay with the cumulative HTTP observer on the same
   packets. A later lifetime update cannot repair a rejected write total. *)
let test_raw_cache_write_updates () =
  let module Usage = Provider_http_codec.Token_usage in
  let codec = Provider_http_codec.openai_chat in
  let run label ~input updates ~total ~allocation =
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let seen = ref Usage.empty in
    let feed raw =
      if raw <> "[DONE]" then seen := Usage.observe codec !seen (Yojson.Safe.from_string raw);
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning raw in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events
    in
    feed {|{"id":"c","model":"m","choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}|};
    feed (Printf.sprintf
      {|{"id":"c","model":"m","choices":[],"usage":{"prompt_tokens":%d,"completion_tokens":2,"cost":0.04,"prompt_tokens_details":{"cached_tokens":10,"cache_write_tokens":%d}}}|}
      input (input - 10));
    List.iter (fun fields ->
      feed ({|{"id":"c","model":"m","choices":[],"usage":{"prompt_tokens_details":{|} ^
            fields ^ "}}}")) updates;
    feed "[DONE]";
    let raw = match Complete_stream_acc.finalize_stream_acc acc with
      | Ok response -> response
      | Error _ -> Alcotest.fail (label ^ " stream was lost")
    in
    let http = Usage.attach codec !seen { raw with telemetry = None } in
    List.iter (fun (path, (response : Types.api_response)) ->
      let label = label ^ " " ^ path in
      let evidence = (Option.get response.telemetry).cache_write_breakdown in
      Alcotest.(check (option int)) (label ^ " reported write") total
        (Types.reported_cache_creation_input_tokens response);
      Alcotest.(check (option int)) (label ^ " independent read") (Some 10)
        (Types.reported_cache_read_input_tokens response);
      Alcotest.(check (option bool)) (label ^ " hit") (Option.map (fun _ -> true) total)
        (Types.cache_hit response);
      Alcotest.(check (option int)) (label ^ " attributed read") (Option.map (fun _ -> 10) total)
        (Types.attributed_cache_usage response).cache_read_input_tokens;
      Alcotest.(check bool) (label ^ " subtotal") (Option.is_some total)
        (Option.is_some (Usage.subtotal response));
      Alcotest.(check bool) (label ^ " lifetime evidence") true (evidence = allocation);
      Alcotest.(check (option (float 1e-9))) (label ^ " price")
        (Some 0.04) (Option.get response.usage).cost_usd
    ) [ "raw", raw; "HTTP", http ]
  in
  let buckets short extended rejected_fields =
    Some { provider_default_input_tokens = short; one_hour_input_tokens = 0
         ; twelve_hour_input_tokens = extended; rejected_fields }
  in
  let invalid = {|"cache_write_tokens":-1|} in
  let zero = {|"cache_write_tokens":0|} in
  let ttl members = {|"cache_write_tokens_details":{|} ^ members ^ "}" in
  let short n = ttl (Printf.sprintf {|"ttl_30m_tokens":%d|} n) in
  let extended n = ttl (Printf.sprintf {|"ttl_12h_tokens":%d|} n) in
  run "rejected total survives TTL refresh" ~input:10 [ invalid; short 0; "" ]
    ~total:None ~allocation:(buckets 0 0 [ Write_total ]);
  run "duplicate total survives nullable total" ~input:10
    [ zero ^ "," ^ zero; {|"cache_write_tokens":null|}; extended 0 ]
    ~total:None ~allocation:(buckets 0 0 [ Write_total ]);
  run "explicit zero repairs the total alone" ~input:10 [ invalid; ""; zero ]
    ~total:(Some 0) ~allocation:None;
  run "positive repair preserves both lifetimes" ~input:12
    [ short 1; invalid; extended 1; {|"cache_write_tokens":2|} ]
    ~total:(Some 2) ~allocation:(buckets 1 1 []);
  run "changing one lifetime keeps its rejected sibling" ~input:12
    [ short (-1); extended 2; {|"cache_write_tokens":2|} ]
    ~total:(Some 2) ~allocation:(buckets 0 2 [ Default_bucket ]);
  run "an explicit zero corrects just one lifetime" ~input:12
    [ short (-1); extended 2; short 0 ]
    ~total:(Some 2) ~allocation:(buckets 0 2 []);
  (* An older journal has no field list. Its explicit total rejection
     must survive even when it supplies a new allocation as a unit. *)
  let previous = { Types.empty_delta_usage with cache_creation_input_tokens = Some 0 } in
  let update previous allocation = Usage.overlay_cache_writes ~previous
      { Types.empty_delta_usage with cache_write_breakdown = allocation }
  in
  let rejected = update previous (buckets 0 0 [ Write_total ]) in
  let refreshed = update rejected (buckets 0 0 []) in
  Alcotest.(check (option int)) "legacy last report remains diagnostic" (Some 0)
    refreshed.cache_creation_input_tokens;
  Alcotest.(check bool) "legacy rejection survives the allocation" true
    (refreshed.cache_write_breakdown = buckets 0 0 [ Write_total ]);
  let repaired = Usage.overlay_cache_writes ~previous:refreshed previous in
  Alcotest.(check (option int)) "legacy zero is a real correction" (Some 0)
    repaired.cache_creation_input_tokens;
  Alcotest.(check bool) "only that rejection was lifted" true
    (repaired.cache_write_breakdown = buckets 0 0 [])
;;

let test_raw_response_cache_omission () =
  let run details update expected_write expected_read hit =
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed name frame =
      let events, _ = Streaming.responses_sse_to_events state (Some name) frame in
      List.iter (Complete_stream_acc.accumulate_event acc) events
    in
    feed "response.created"
      ({|{"type":"response.created","response":{"id":"resp","model":"m","status":"in_progress","usage":{"input_tokens":10,"output_tokens":2,"input_tokens_details":{|}
       ^ details ^ "}}}}");
    feed "response.output_text.delta"
      {|{"type":"response.output_text.delta","output_index":0,"content_index":0,"delta":"ok"}|};
    feed "response.completed"
      ({|{"type":"response.completed","response":{"id":"resp","model":"m","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens_details":{|}
       ^ update ^ "}}}}");
    match Complete_stream_acc.finalize_stream_acc acc with
    | Error _ -> Alcotest.fail "Responses stream was lost"
    | Ok response ->
      Alcotest.(check (option int)) "reported write" expected_write (Types.reported_cache_creation_input_tokens response);
      Alcotest.(check (option int)) "reported read" expected_read (Types.reported_cache_read_input_tokens response);
      Alcotest.(check (option bool)) "hit" hit (Types.cache_hit response)
  in
  run "" "" None None None;
  run {|"cached_tokens":0|} "" None (Some 0) (Some false);
  run {|"cache_write_tokens":0|} "" (Some 0) None None;
  run {|"cached_tokens":10,"cache_write_tokens":-1|}
    {|"cache_write_tokens_details":{"ttl_30m_tokens":0}|} None (Some 10) None;
  run {|"cached_tokens":10,"cache_write_tokens":-1|}
    {|"cache_write_tokens":0|} (Some 0) (Some 10) (Some true)
;;

let test_raw_usage_ambiguity () =
  let run label suffix output charge =
    let verify path (response : Types.api_response) =
      let check name test = Alcotest.check test (label ^ " " ^ path ^ " " ^ name) in
      let counts = Types.reported_tokens response in
      check "input" Alcotest.(option int) None counts.reported_input_tokens;
      check "output" Alcotest.(option int) output counts.reported_output_tokens;
      check "hit" Alcotest.(option bool) None (Types.cache_hit response);
      check "attribution" Alcotest.(option int) None
        (Types.attributed_cache_usage response).cache_read_input_tokens;
      check "charge" Alcotest.(option (float 1e-9)) charge
        (Option.bind response.usage (fun u -> u.cost_usd));
      check "charge-only record" Alcotest.bool (Option.is_some charge)
        (Option.is_some response.usage)
    in
    let full =
      {|{"id":"c","model":"m","choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],|}
      ^ suffix ^ "}"
    in
    (match Parse.parse_openai_response_result full with
     | Ok response -> verify "direct" response
     | Error _ -> Alcotest.fail "the answer must survive unusable counters");
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed raw =
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning raw in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events
    in
    feed {|{"id":"c","model":"m","choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":1,"prompt_tokens_details":{"cached_tokens":10}}}|};
    feed ({|{"id":"c","model":"m","choices":[],|} ^ suffix ^ "}");
    feed "[DONE]";
    match Complete_stream_acc.finalize_stream_acc acc with
    | Ok response -> verify "raw event replay" response
    | Error _ -> Alcotest.fail "the stream must survive unusable counters"
  in
  run "conflicting aliases"
    {|"usage":{"prompt_tokens":10,"input_tokens":11,"completion_tokens":2,"cost":0.04,"prompt_tokens_details":{"cached_tokens":10}}|}
    (Some 2) (Some 0.04);
  run "duplicated object" {|"usage":{"prompt_tokens":10,"cost":0.04},"usage":null|} None None;
  run "invalid object" {|"usage":false|} None None
;;

let test_partial_stream_usage_preserves_counter_presence () =
  let run ~terminal_usage updates =
    let state = Streaming.create_openai_stream_state () in
    let acc = Complete_stream_acc.create_stream_acc () in
    let feed raw =
      let parsed = Openai_wire.parse_openai_sse_chunk
          ~streaming_reasoning:Reasoning_dialect.No_streaming_reasoning raw in
      let events, _ = Streaming.openai_sse_parse_result_to_events state parsed in
      List.iter (Complete_stream_acc.accumulate_event acc) events
    in
    feed (Yojson.Safe.to_string (`Assoc ["id", `String "partial";
      "model", `String "fixture"; "choices", `List [`Assoc
        ["delta", `Assoc ["content", `String "ok"];
         "finish_reason", (if terminal_usage then `Null else `String "stop")]]]));
    List.iteri (fun i usage ->
      let choices = if terminal_usage && i = List.length updates - 1 then
        [`Assoc ["delta", `Assoc []; "finish_reason", `String "stop"]]
        else [] in
      feed (Yojson.Safe.to_string (`Assoc ["id", `String "partial";
        "model", `String "fixture"; "choices", `List choices; "usage", usage]))) updates;
    feed "[DONE]";
    match Complete_stream_acc.finalize_stream_acc acc with
    | Ok response -> Option.get response.usage
    | Error _ -> Alcotest.fail "partial usage stream must complete"
  in
  let initial = `Assoc ["prompt_tokens", `Int 12; "completion_tokens", `Int 4;
      "prompt_tokens_details", `Assoc ["cached_tokens", `Int 3]] in
  List.iter (fun terminal_usage ->
    let usage = run ~terminal_usage [initial; `Assoc ["cost", `Float 0.0123]] in
    check_int "charge-only update preserves input" 12 usage.input_tokens;
    check_int "charge-only update preserves output" 4 usage.output_tokens;
    check_int "charge-only update preserves cache" 3 usage.cache_read_input_tokens;
    Alcotest.(check (option (float 1e-9))) "charge retained" (Some 0.0123) usage.cost_usd;
    let usage = run ~terminal_usage
        [initial; `Assoc ["cost", `Int 0]; `Assoc ["output_tokens", `Int 0]] in
    check_int "explicit zero replaces output" 0 usage.output_tokens;
    check_int "output-only update preserves input" 12 usage.input_tokens;
    check_int "output-only update preserves cache" 3 usage.cache_read_input_tokens;
    Alcotest.(check (option (float 0.))) "absent charge preserves explicit zero" (Some 0.) usage.cost_usd
  ) [false; true];
  let delta = Option.get (Parse.delta_usage_of_openai_json
      (`Assoc ["usage", `Assoc ["input_tokens", `Int 7;
        "prompt_cache_hit_tokens", `Int 0]])) in
  Alcotest.(check (option int)) "input alias present" (Some 7) delta.input_tokens;
  Alcotest.(check (option int)) "cache zero present" (Some 0) delta.cache_read_input_tokens;
  Alcotest.(check (option int)) "missing output absent" None delta.output_tokens;
  Alcotest.(check (option int)) "unreported cache creation absent" None delta.cache_creation_input_tokens
;;

let test_usage_openai_fallbacks () =
  let usage =
    Parse.usage_of_openai_json
      (`Assoc
          [ ( "usage"
            , `Assoc
                [ "input_tokens", `Int 11
                ; "output_tokens", `Int 5
                ; "prompt_cache_hit_tokens", `Int 4
                ] )
          ])
  in
  (match usage with
   | Some u ->
     check_int "input" 11 u.input_tokens;
     check_int "output" 5 u.output_tokens;
     check_int "cache read" 4 u.cache_read_input_tokens
   | None -> Alcotest.fail "expected usage");
  let usage =
    Parse.usage_of_openai_json
      (`Assoc
          [ ( "usage"
            , `Assoc
                [ "prompt_tokens", `Int 7
                ; "completion_tokens", `Int 3
                ; "prompt_tokens_details", `Assoc [ "cached_tokens", `Int 2 ]
                ] )
          ])
  in
  match usage with
  | Some u ->
    check_int "prompt" 7 u.input_tokens;
    check_int "completion" 3 u.output_tokens;
    check_int "details cache" 2 u.cache_read_input_tokens
  | None -> Alcotest.fail "expected usage with details"
;;

let test_usage_cache_write_reasoning_and_upstream_provider () =
  let json =
    `Assoc
      [ "id", `String "gen-or-1"
      ; "model", `String "anthropic/claude-opus-5"
      ; "provider", `String "Anthropic"
      ; ( "choices"
        , `List
            [ `Assoc
                [ "finish_reason", `String "stop"
                ; "message", `Assoc [ "role", `String "assistant"; "content", `String "ok" ]
                ]
            ] )
      ; ( "usage"
        , `Assoc
            [ "prompt_tokens", `Int 1000
            ; "completion_tokens", `Int 250
            ; ( "prompt_tokens_details"
              , `Assoc [ "cached_tokens", `Int 600; "cache_write_tokens", `Int 300 ] )
            ; "completion_tokens_details", `Assoc [ "reasoning_tokens", `Int 120 ]
            ] )
      ]
  in
  (match Parse.delta_usage_of_openai_json json with
   | Some d ->
     Alcotest.(check (option int)) "delta input" (Some 1000) d.input_tokens;
     Alcotest.(check (option int)) "delta output" (Some 250) d.output_tokens;
     Alcotest.(check (option int)) "delta cache_read" (Some 600) d.cache_read_input_tokens;
     Alcotest.(check (option int))
       "delta cache_write"
       (Some 300)
       d.cache_creation_input_tokens;
     Alcotest.(check (option int)) "delta reasoning" (Some 120) d.reasoning_tokens
   | None -> Alcotest.fail "expected delta usage");
  let resp = parse_ok json in
  (match resp.usage with
   | Some u ->
     check_int "sync cache_write" 300 u.cache_creation_input_tokens;
     check_int "sync cache_read" 600 u.cache_read_input_tokens
   | None -> Alcotest.fail "expected sync usage");
  (match resp.telemetry with
   | Some tel ->
     Alcotest.(check (option int)) "sync reasoning_tokens" (Some 120) tel.reasoning_tokens;
     Alcotest.(check (option string))
       "sync upstream_provider"
       (Some "Anthropic")
       tel.upstream_provider
   | None -> Alcotest.fail "expected sync telemetry");
  (* Absent or blank top-level provider and absent details stay None without failing. *)
  let minimal =
    parse_ok
      (`Assoc
          [ "id", `String "chatcmpl-plain"
          ; "model", `String "gpt-5.5"
          ; "provider", `String "   "
          ; ( "choices"
            , `List
                [ `Assoc
                    [ "finish_reason", `String "stop"
                    ; "message", `Assoc [ "role", `String "assistant"; "content", `String "hi" ]
                    ]
                ] )
          ; "usage", `Assoc [ "prompt_tokens", `Int 10; "completion_tokens", `Int 4 ]
          ])
  in
  (match minimal.usage with
   | Some u -> check_int "absent cache_write defaults to 0" 0 u.cache_creation_input_tokens
   | None -> Alcotest.fail "expected minimal usage");
  match minimal.telemetry with
  | Some tel ->
    Alcotest.(check (option string)) "blank provider stays None" None tel.upstream_provider;
    Alcotest.(check (option int)) "absent reasoning stays None" None tel.reasoning_tokens
  | None -> ()
;;

let gateway_spend_testable = Alcotest.testable pp_reported_gateway_spend ( = )

let gateway_response opencode =
  `Assoc
    [ "id", `String "chatcmpl-gateway"
    ; "model", `String "deepseek-v4.1-flash"
    ; ( "choices"
      , `List
          [ `Assoc
              [ "finish_reason", `String "stop"
              ; "message", `Assoc [ "role", `String "assistant"; "content", `String "ok" ]
              ]
          ] )
    ; ( "usage"
      , `Assoc
          ([ "prompt_tokens", `Int 37; "completion_tokens", `Int 16; "cost", `Int 0 ]
           @ opencode) )
    ]
;;

let test_parse_gateway_reported_spend () =
  let spend opencode =
    (* Standard JSON cannot encode the non-finite amount tested below. *)
    match Parse.parse_openai_response_result_json (gateway_response opencode) with
    | Ok { telemetry = Some tel; _ } -> tel.reported_gateway_spend
    | Ok { telemetry = None; _ } -> None
    | Error error -> Alcotest.fail (Parse.parse_error_to_string error)
  in
  let expect label expected opencode =
    Alcotest.(check (option gateway_spend_testable)) label expected (spend opencode)
  in
  (* The shape the OpenCode Go gateway returned for one real request. *)
  expect
    "reported values are kept as the gateway sent them"
    (Some
       { Types.billing_source = Some "go-plus"
       ; list_cost_usd = Some 3.03e-05
       ; allowance_usd = Some 3.636e-05
       })
    [ ( "opencode"
      , `Assoc
          [ "billing_source", `String "go-plus"
          ; "list_cost", `Float 3.03e-05
          ; "allowance", `Float 3.636e-05
          ] )
    ];
  expect "no opencode object means no reported spend" None [];
  expect
    "a billing source label this code has never seen is kept as written"
    (Some
       { Types.billing_source = Some "future-plan"
       ; list_cost_usd = None
       ; allowance_usd = None
       })
    [ "opencode", `Assoc [ "billing_source", `String "future-plan" ] ];
  expect
    "a negative amount is dropped alone and the rest stays"
    (Some
       { Types.billing_source = Some "go"
       ; list_cost_usd = Some 0.5
       ; allowance_usd = None
       })
    [ ( "opencode"
      , `Assoc
          [ "billing_source", `String "go"
          ; "list_cost", `Float 0.5
          ; "allowance", `Float (-1.0)
          ] )
    ];
  expect
    "an object with nothing usable is no reported spend"
    None
    [ ( "opencode"
      , `Assoc
          [ "billing_source", `String "  "
          ; "list_cost", `String "x"
          ; "allowance", `Float Float.infinity
          ] )
    ];
  (* The streaming parser reads the same usage object. *)
  match
    Parse.delta_usage_of_openai_json
      (gateway_response [ "opencode", `Assoc [ "billing_source", `String "byok" ] ])
  with
  | Some d ->
    Alcotest.(check (option gateway_spend_testable))
      "the stream usage parser carries it too"
      (Some
         { Types.billing_source = Some "byok"
         ; list_cost_usd = None
         ; allowance_usd = None
         })
      d.gateway_spend
  | None -> Alcotest.fail "expected delta usage"
;;

let test_parse_text_list_reasoning_and_reported_telemetry () =
  let json =
    response_json
      ~content:
        (`List
            [ `Assoc [ "type", `String "text"; "text", `String "hello" ]
            ; `Assoc [ "type", `String "ignored" ]
            ; `String " raw"
            ])
      ~message_fields:[ "reasoning_content", `String "reported reasoning" ]
      ()
  in
  let json =
    match json with
    | `Assoc fields ->
      `Assoc
        (fields
         @ [ ( "usage"
             , `Assoc
                 [ "prompt_tokens", `Int 12
                 ; "completion_tokens", `Int 7
                 ; "completion_tokens_details", `Assoc [ "reasoning_tokens", `Int 5 ]
                 ] )
           ; ( "timings"
             , `Assoc
                 [ "prompt_n", `Int 12
                 ; "prompt_ms", `Float 20.5
                 ; "predicted_n", `Int 7
                 ; "predicted_per_second", `Float 14.0
                 ; "cache_n", `Int 2
                 ] )
           ; "system_fingerprint", `String "fp-test"
           ; "peak_memory_gb", `Float 1.25
           ])
    | _ -> json
  in
  let response = parse_ok json in
  (match response.content with
   | [ Thinking { content = "reported reasoning"; _ }; Text "hello raw" ] -> ()
   | _ -> Alcotest.fail "expected thinking + concatenated text");
  match response.telemetry with
  | Some
      { system_fingerprint = Some fp
      ; timings = Some timings
      ; reasoning_tokens = Some rt
      ; peak_memory_gb = Some peak
      ; _
      } ->
    check_string "fingerprint" "fp-test" fp;
    check_int "reasoning tokens" 5 rt;
    check_float "prompt ms" 20.5 (Option.get timings.prompt_ms);
    check_float "predicted per second" 14.0 (Option.get timings.predicted_per_second);
    check_int "cache_n" 2 (Option.get timings.cache_n);
    check_float "peak" 1.25 peak
  | _ -> Alcotest.fail "expected telemetry"
;;

let test_parse_error_default_message () =
  let json = `Assoc [ "error", `Assoc [] ] |> Yojson.Safe.to_string in
  match Parse.parse_openai_response_result json with
  | Error msg ->
    check_string "default error" "Unknown API error" (Parse.parse_error_to_string msg)
  | Ok _ -> Alcotest.fail "expected API error"
;;

let test_empty_context_overflow_keeps_recovery () =
  let empty =
    parse_empty
      (response_json ~content:(`String "")
         ~finish_reason:"model_context_window_exceeded" ())
  in
  check_bool "overflow reason survives empty classification" true
    (empty.stop_reason = ContextWindowExceeded);
  check_bool "existing recovery still receives context overflow" true
    (match Retry.verdict_of_empty_completion
             ~stop_reason:empty.stop_reason ~message:"controlled empty response" with
     | Retry.Empty_overflow _ -> true
     | Retry.Empty_attributed | Retry.Empty_unattributed _ -> false)
;;

let test_empty_unknown_stop_keeps_unattributed_failure () =
  let token = "new_provider_finish" in
  let empty = parse_empty (response_json ~content:(`String "") ~finish_reason:token ()) in
  check_bool "unknown token survives empty classification" true
    (empty.stop_reason = Unknown token);
  match Retry.verdict_of_empty_completion
          ~stop_reason:empty.stop_reason ~message:"controlled empty response" with
  | Retry.Empty_unattributed { token = actual } ->
    check_string "unattributed token remains visible" token actual
  | Retry.Empty_attributed | Retry.Empty_overflow _ ->
    Alcotest.fail "unknown empty turn must remain unattributed"
;;

let test_empty_unmatched_tools_keep_failure () =
  let empty =
    parse_empty (response_json ~content:(`String "") ~finish_reason:"tool_calls" ())
  in
  check_bool "missing tool blocks cannot become a successful empty turn" true
    (empty.stop_reason = UnmatchedToolCalls);
  check_bool "existing empty-turn classifier remains authoritative" true
    (Retry.verdict_of_empty_completion
       ~stop_reason:empty.stop_reason ~message:"controlled empty response"
     = Retry.Empty_attributed)
;;

let test_other_empty_stops_keep_failure () =
  List.iter (fun (finish_reason, expected) ->
    let empty = parse_empty (response_json ~content:(`String "") ~finish_reason ()) in
    check_bool "other empty stop remains classified" true (empty.stop_reason = expected))
    [ "stop", EndTurn; "stop_sequence", StopSequence
    ; "pause_turn", PauseTurn; "compaction", Compaction ]
;;

let test_content_free_policy_and_truncation_remain_responses () =
  List.iter (fun (finish_reason, expected) ->
    let response = parse_ok (response_json ~content:(`String "") ~finish_reason ()) in
    check_bool "authoritative policy or truncation stop is preserved" true
      (response.stop_reason = expected);
    check_int "no answer content invented" 0 (List.length response.content))
    [ "refusal", Refusal; "length", MaxTokens
    ; "content_filter", ContentFilter; "repetition_truncation", RepetitionTruncation ]
;;

let test_parse_edge_shapes_for_text_and_telemetry () =
  let invalid_fence =
    parse_ok (response_json ~content:(`String "```json\nnot-json\n```") ())
  in
  (match invalid_fence.content with
   | [ Text "```json\nnot-json\n```" ] -> ()
   | _ -> Alcotest.fail "invalid JSON fence should keep original text");
  (* Every content block is malformed (dropped) and whitespace-only
     reasoning_content yields no Thinking block, so the completion is
     all-empty and now fails closed as [Empty_completion] (agent-core boundary) instead
     of the old [Ok content=[]]. The fail-closed payload still carries the
     stop_reason. *)
  let no_text =
    parse_empty
      (response_json
         ~content:
           (`List
               [ `Assoc [ "text", `Int 1 ]; `Assoc [ "type", `String "ignored" ]; `Int 7 ])
         ~message_fields:[ "reasoning_content", `String "  " ]
         ())
  in
  (match no_text.stop_reason with
   | EndTurn -> ()
   | _ ->
     Alcotest.fail "empty completion should preserve the stop finish_reason as EndTurn");
  (* The content has no usable blocks, but the authoritative token cut and
     its telemetry remain a typed response rather than an empty completion. *)
  let telemetry =
    parse_ok
      (`Assoc
          [ "id", `String "chatcmpl-telemetry"
          ; "model", `String "provider-d-test"
          ; ( "choices"
            , `List
                [ `Assoc
                    [ "finish_reason", `String "length"
                    ; "message", `Assoc [ "content", `Assoc [ "unexpected", `Bool true ] ]
                    ]
                ] )
          ; ( "usage"
            , `Assoc
                [ "input_tokens", `Int 11
                ; "output_tokens", `Int 5
                ; "prompt_tps", `Int 22
                ; "generation_tps", `Int 50
                ; "peak_memory", `Int 3
                ] )
          ])
  in
  (match telemetry.stop_reason with
   | MaxTokens -> ()
   | _ -> Alcotest.fail "length should map to MaxTokens");
  match telemetry.telemetry with
  | Some { timings = Some t; peak_memory_gb = Some peak; _ } ->
    check_float "int prompt tps" 22.0 (Option.get t.prompt_per_second);
    check_float "int peak memory" 3.0 peak
  | _ -> Alcotest.fail "expected telemetry from integer rates"
;;

let suites =
  [ ( "usage and errors"
    , [ Alcotest.test_case "an error finish is a provider error" `Quick
            test_parse_error_finish_is_a_provider_error
      ; Alcotest.test_case "a top-level error declares its status" `Quick
            test_parse_top_level_error_declares_status
      ; Alcotest.test_case "reported cost survives sync and stream accounting" `Quick
            test_reported_openai_cost_reaches_sync_and_stream_usage
      ; Alcotest.test_case "raw reads can be withdrawn and restored independently" `Quick
            test_raw_cache_read_withdrawal
      ; Alcotest.test_case "write totals and lifetimes have independent updates" `Quick
            test_raw_cache_write_updates
      ; Alcotest.test_case "Responses preserves omitted cache counts and corrected writes" `Quick
            test_raw_response_cache_omission
      ; Alcotest.test_case "conflicting usage agrees in direct parsing and raw replay" `Quick
            test_raw_usage_ambiguity
      ; Alcotest.test_case "partial streaming usage preserves counter presence" `Quick
            test_partial_stream_usage_preserves_counter_presence
      ; Alcotest.test_case "usage fallbacks" `Quick test_usage_openai_fallbacks
      ; Alcotest.test_case
            "usage cache_write, reasoning_tokens, and upstream_provider"
            `Quick
            test_usage_cache_write_reasoning_and_upstream_provider
      ; Alcotest.test_case
            "gateway-reported spend in usage.opencode"
            `Quick
            test_parse_gateway_reported_spend
      ; Alcotest.test_case
            "text list reasoning and reported telemetry"
            `Quick
            test_parse_text_list_reasoning_and_reported_telemetry
      ; Alcotest.test_case
            "error default message"
            `Quick
            test_parse_error_default_message
      ; Alcotest.test_case "empty context overflow keeps recovery" `Quick
            test_empty_context_overflow_keeps_recovery
      ; Alcotest.test_case "empty unknown stop keeps unattributed failure" `Quick
            test_empty_unknown_stop_keeps_unattributed_failure
      ; Alcotest.test_case "empty unmatched tools keep failure" `Quick
            test_empty_unmatched_tools_keep_failure
      ; Alcotest.test_case "other empty stops keep failure" `Quick
            test_other_empty_stops_keep_failure
      ; Alcotest.test_case "content-free policy and truncation remain responses" `Quick
            test_content_free_policy_and_truncation_remain_responses
      ; Alcotest.test_case
            "edge text shapes and telemetry"
            `Quick
            test_parse_edge_shapes_for_text_and_telemetry
      ] )
  ]
