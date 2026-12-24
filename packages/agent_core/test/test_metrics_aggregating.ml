(** Tests for Llm_provider.Metrics.Aggregating — per-provider counter accumulation.

    @since 0.188.0 *)

open Alcotest
open Llm_provider
module M = Metrics
module Agg = M.Aggregating

let test_aggregating_create_empty () =
  let agg = Agg.create () in
  let snap = Agg.snapshot agg in
  check int "empty snapshot" 0 (List.length snap)
;;

let test_aggregating_on_request_start () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  hooks.on_request_start ~provider:"openai" ~model_id:"test-model";
  let snap = Agg.snapshot agg in
  check int "one entry" 1 (List.length snap);
  let entry = List.hd snap in
  check int "request_total" 1 entry.M.request_total;
  check string "provider" "openai" entry.M.provider;
  check string "model_id" "test-model" entry.M.model_id
;;

let test_aggregating_on_retry () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  hooks.on_retry ~provider:"openai" ~model_id:"gpt-4" ~attempt:1;
  hooks.on_retry ~provider:"openai" ~model_id:"gpt-4" ~attempt:2;
  let snap = Agg.snapshot agg in
  check int "one entry" 1 (List.length snap);
  let entry = List.hd snap in
  check int "retry_total" 2 entry.M.retry_total;
  check string "provider" "openai" entry.M.provider;
  check string "model_id" "gpt-4" entry.M.model_id
;;

let test_aggregating_on_token_usage () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  M.report_token_usage hooks
    ~provider:"anthropic"
    ~model_id:"claude-3"
    ~input_tokens:(Some 100)
    ~output_tokens:(Some 50);
  M.report_token_usage hooks
    ~provider:"anthropic"
    ~model_id:"claude-3"
    ~input_tokens:(Some 200)
    ~output_tokens:(Some 75);
  let snap = Agg.snapshot agg in
  let entry = List.hd snap in
  check int "input_tokens_total" 300 entry.M.input_tokens_total;
  check int "output_tokens_total" 125 entry.M.output_tokens_total
;;

let test_token_evidence_through_aggregation () =
  let observed = ref [] in
  let inner =
    { M.noop with
      on_token_usage = (fun { input_tokens; output_tokens; _ } ->
        observed := (input_tokens, output_tokens) :: !observed)
    }
  in
  let agg = Agg.create ~inner () in
  let record = M.report_token_usage (Agg.to_hooks agg) ~provider:"test" in
  record ~model_id:"invalid" ~input_tokens:(Some (-1)) ~output_tokens:(Some (-2));
  record ~model_id:"partial" ~input_tokens:(Some (-3)) ~output_tokens:(Some 4);
  record ~model_id:"partial" ~input_tokens:(Some 0) ~output_tokens:(Some 0);
  record ~model_id:"partial" ~input_tokens:(Some 0) ~output_tokens:None;
  check (list (pair (option int) (option int))) "the inner sink retains token evidence"
    [ Some (-1), Some (-2); Some (-3), Some 4; Some 0, Some 0; Some 0, None ] (List.rev !observed);
  check (list (triple string int int)) "valid directions accumulate independently"
    [ "partial", 0, 4 ]
    (List.map (fun s -> s.M.model_id, s.M.input_tokens_total, s.M.output_tokens_total)
       (Agg.snapshot agg))
;;

let test_aggregating_on_tool_calls () =
  let observations = ref [] in
  let inner =
    { M.noop with
      on_tool_calls = (fun ~provider:_ ~model_id:_ ~count ->
        observations := count :: !observations)
    }
  in
  let agg = Agg.create ~inner () in
  let hooks = Agg.to_hooks agg in
  hooks.on_tool_calls ~provider:"other" ~model_id:"invalid" ~count:(-1);
  hooks.on_tool_calls ~provider:"ollama" ~model_id:"qwen3:8b" ~count:2;
  hooks.on_tool_calls ~provider:"ollama" ~model_id:"qwen3:8b" ~count:3;
  let snap = Agg.snapshot agg in
  check (list int) "delegated counts" [ -1; 2; 3 ] (List.rev !observations);
  check int "only positive calls create an entry" 1 (List.length snap);
  let entry = List.hd snap in
  check int "tool_call_total" 5 entry.M.tool_call_total
;;

let test_aggregating_on_error () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  hooks.on_error ~provider:"openai" ~model_id:"bad-model" ~message:"timeout" ~reason:M.Timeout;
  let snap = Agg.snapshot agg in
  let entry = List.hd snap in
  check int "error_total" 1 entry.M.error_total
;;

let test_aggregating_on_request_end_latency () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  hooks.on_request_start ~provider:"openai" ~model_id:"lat-model";
  hooks.on_request_end ~provider:"openai" ~model_id:"lat-model" ~latency_ms:(Some 100);
  hooks.on_request_end ~provider:"openai" ~model_id:"lat-model" ~latency_ms:(Some 200);
  let snap = Agg.snapshot agg in
  let entry = List.hd snap in
  check int "latency_ms_sum" 300 entry.M.latency_ms_sum;
  check int "latency_ms_count" 2 entry.M.latency_ms_count
;;

let test_aggregating_unknown_latency_does_not_add_sample () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  hooks.on_request_start ~provider:"openai" ~model_id:"lat-model";
  hooks.on_request_end ~provider:"openai" ~model_id:"lat-model" ~latency_ms:None;
  let snap = Agg.snapshot agg in
  let entry = List.hd snap in
  check int "request_total" 1 entry.M.request_total;
  check int "latency_ms_sum" 0 entry.M.latency_ms_sum;
  check int "latency_ms_count" 0 entry.M.latency_ms_count
;;

let test_aggregating_on_streaming_latency () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  hooks.on_streaming_first_chunk ~provider:"anthropic" ~model_id:"claude" ~ttfrc_ms:12.5;
  hooks.on_streaming_chunk
    ~provider:"anthropic"
    ~model_id:"claude"
    ~chunk_index:1
    ~inter_chunk_ms:4.25;
  hooks.on_streaming_chunk
    ~provider:"anthropic"
    ~model_id:"claude"
    ~chunk_index:2
    ~inter_chunk_ms:5.75;
  let snap = Agg.snapshot agg in
  check int "one entry" 1 (List.length snap);
  let entry = List.hd snap in
  check string "provider" "anthropic" entry.M.provider;
  check string "model_id" "claude" entry.M.model_id;
  check (float 0.001) "ttfrc_ms_sum" 12.5 entry.M.ttfrc_ms_sum;
  check int "ttfrc_ms_count" 1 entry.M.ttfrc_ms_count;
  check (float 0.001) "inter_chunk_ms_sum" 10.0 entry.M.inter_chunk_ms_sum;
  check int "inter_chunk_ms_count" 2 entry.M.inter_chunk_ms_count
;;

let test_duration_samples () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  let provider = "p" and model_id = "m" in
  List.iter (fun latency_ms -> hooks.on_request_end ~provider ~model_id ~latency_ms)
    [ None; Some (-1); Some 0; Some 3 ];
  List.iteri
    (fun chunk_index ms ->
      hooks.on_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:ms;
      hooks.on_streaming_chunk ~provider ~model_id ~chunk_index ~inter_chunk_ms:ms)
    [ Float.nan; Float.infinity; Float.neg_infinity; -1.; 0.; 2.5 ];
  let row = List.hd (Agg.snapshot agg) in
  check (pair int int) "measured request sum and count" (3, 2)
    (row.latency_ms_sum, row.latency_ms_count);
  let measured = check (pair (float 0.) int) in
  measured "first sum and count" (2.5, 2) (row.ttfrc_ms_sum, row.ttfrc_ms_count);
  measured "gap sum and count" (2.5, 2) (row.inter_chunk_ms_sum, row.inter_chunk_ms_count);
  List.iter
    (fun _ ->
      hooks.on_streaming_first_chunk ~provider ~model_id ~ttfrc_ms:Float.max_float;
      hooks.on_streaming_chunk ~provider ~model_id ~chunk_index:7 ~inter_chunk_ms:Float.max_float)
    [ (); () ];
  let row = List.hd (Agg.snapshot agg) in
  measured "saturated first sum" (Float.max_float, 4) (row.ttfrc_ms_sum, row.ttfrc_ms_count);
  measured "saturated gap sum" (Float.max_float, 4) (row.inter_chunk_ms_sum, row.inter_chunk_ms_count)
;;

let test_aggregating_qualified_names () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  let report ~provider ~model_id count =
    hooks.on_tool_calls ~provider ~model_id ~count;
    hooks.on_retry ~provider ~model_id ~attempt:1
  in
  let worker = Domain.spawn (fun () -> report ~provider:"team/openai" ~model_id:"same" 2) in
  report ~provider:"team" ~model_id:"openai/same" 3;
  Domain.join worker;
  let rows =
    Agg.snapshot agg
    |> List.map (fun (s : M.provider_snapshot) ->
      (s.provider, s.model_id), (s.tool_call_total, s.retry_total))
    |> List.sort compare
  in
  check
    (list (pair (pair string string) (pair int int)))
    "same spelling across a label boundary keeps distinct counters"
    [ ("team", "openai/same"), (3, 1); ("team/openai", "same"), (2, 1) ]
    rows
;;

let test_aggregating_multiple_providers () =
  let agg = Agg.create () in
  let hooks = Agg.to_hooks agg in
  hooks.on_retry ~provider:"openai" ~model_id:"gpt-4" ~attempt:1;
  M.report_token_usage hooks
    ~provider:"anthropic"
    ~model_id:"claude"
    ~input_tokens:(Some 50)
    ~output_tokens:(Some 25);
  hooks.on_request_start ~provider:"openai" ~model_id:"local";
  let snap = Agg.snapshot agg in
  check int "three entries" 3 (List.length snap)
;;

let test_aggregate_survives_inner_failure () =
  let inner : M.t =
    { M.noop with
      on_request_end = (fun ~provider:_ ~model_id:_ ~latency_ms:_ -> failwith "offline") }
  in
  let agg = Agg.create ~inner () in
  let hooks = Agg.to_hooks agg in
  hooks.on_request_end ~provider:"p" ~model_id:"m" ~latency_ms:(Some 3);
  match Agg.snapshot agg with
  | [ snapshot ] -> check int "measured despite exporter failure" 3 snapshot.latency_ms_sum
  | _ -> fail "expected independent local measurement"
;;

let test_aggregating_inner_delegation () =
  let inner_request_start_called = ref false in
  let inner : M.t =
    { M.noop with
      on_request_start = (fun ~provider:_ ~model_id:_ -> inner_request_start_called := true)
    }
  in
  let agg = Agg.create ~inner () in
  let hooks = Agg.to_hooks agg in
  hooks.on_request_start ~provider:"openai" ~model_id:"test";
  check bool "inner on_request_start called" true !inner_request_start_called;
  let snap = Agg.snapshot agg in
  check int "aggregator also counted" 1 (List.length snap)
;;

let () =
  (* This suite intentionally stays outside [Eio_main.run]. Aggregating is part
     of the public exporter/test surface and must remain safe from ordinary
     synchronous callers. *)
  run
    "Metrics.Aggregating"
    [ "create", [ test_case "empty snapshot" `Quick test_aggregating_create_empty ]
    ; ( "counters"
      , [ test_case "on_request_start" `Quick test_aggregating_on_request_start
        ; test_case "duration sample validity" `Quick test_duration_samples
        ; test_case "on_retry" `Quick test_aggregating_on_retry
        ; test_case "on_token_usage" `Quick test_aggregating_on_token_usage
        ; test_case "token evidence survives aggregation" `Quick test_token_evidence_through_aggregation
        ; test_case "on_tool_calls" `Quick test_aggregating_on_tool_calls
        ; test_case "on_error" `Quick test_aggregating_on_error
        ; test_case
            "on_request_end latency"
            `Quick
            test_aggregating_on_request_end_latency
        ; test_case
            "unknown request latency is not sampled"
            `Quick
            test_aggregating_unknown_latency_does_not_add_sample
        ; test_case
            "streaming latency callbacks"
            `Quick
            test_aggregating_on_streaming_latency
        ] )
    ; ( "lifecycle"
      , [ test_case "qualified names" `Quick test_aggregating_qualified_names
        ; test_case "multiple providers" `Quick test_aggregating_multiple_providers
        ; test_case "inner failure" `Quick test_aggregate_survives_inner_failure
        ; test_case "inner delegation" `Quick test_aggregating_inner_delegation
        ] )
    ]
;;
