(** Tests for Model_inference_metrics — per-model aggregate inference stats. *)

module M = Model_inference_metrics

open Alcotest

let read_ok = function
  | Ok value -> value
  | Error error -> fail (M.read_error_to_string error)
let compute ~base_path ~window_minutes = M.compute ~base_path ~window_minutes |> read_ok
let compute_with_buckets ~base_path ~window_minutes ~bucket_minutes =
  M.compute_with_buckets ~base_path ~window_minutes ~bucket_minutes |> read_ok
let compute_cost_latency_json ~base_path ~window_minutes =
  M.compute_cost_latency_json ~base_path ~window_minutes |> read_ok

(* ── Helpers ─────────────────────────────────────── *)

let test_dir () =
  let tmp = Filename.temp_file "masc_model_metrics" "" in
  Sys.remove tmp;
  Unix.mkdir tmp 0o755;
  tmp

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Sys.readdir path |> Array.iter (fun f -> rm (Filename.concat path f));
        Unix.rmdir path
      end else
        Sys.remove path
  in
  rm dir

let make_keeper_dir base name =
  let keepers = Filename.concat base ".masc/keepers" in
  let rec mkdir_p dir =
    if not (Sys.file_exists dir) then begin
      mkdir_p (Filename.dirname dir);
      Unix.mkdir dir 0o755
    end
  in
  mkdir_p keepers;
  Filename.concat keepers (name ^ ".decisions.jsonl")

let write_decisions path entries =
  let oc = open_out path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () ->
    List.iter (fun json ->
      output_string oc (Yojson.Safe.to_string json);
      output_char oc '\n'
    ) entries
  )

let iso_of_unix ts =
  let tm = Unix.gmtime ts in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ"
    (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
    tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec

let inference_identity_values ?identity_seed ~model ~ts () =
  let seed =
    match identity_seed with
    | Some seed -> seed
    | None -> Printf.sprintf "%s|%.6f" model ts
  in
  "trace-" ^ Digest.to_hex (Digest.string seed), 1, 0

let write_costs base entries =
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at
         (Dated_jsonl.Store.root_of_masc_dir (Filename.concat base ".masc"))
         Costs)
  in
  List.iter (Dated_jsonl.append store) entries

let cost_day_file base =
  let costs_dir = Filename.concat base ".masc/costs" in
  let rec jsonl_files path =
    if Sys.is_directory path
    then
      Sys.readdir path
      |> Array.to_list
      |> List.concat_map (fun name -> jsonl_files (Filename.concat path name))
    else if Filename.check_suffix path ".jsonl"
    then [ path ]
    else []
  in
  match jsonl_files costs_dir with
  | [ path ] -> path
  | paths ->
    failf "expected one cost day file, found %d" (List.length paths)

let append_raw_line path line =
  let oc = open_out_gen [ Open_append ] 0o644 path in
  Fun.protect
    ~finally:(fun () -> close_out oc)
    (fun () ->
       output_string oc line;
       output_char oc '\n')

let now_unix () = Unix.gettimeofday ()

let recent_hour_bucket_timestamp () =
  let now = now_unix () in
  let hour_sec = 3600.0 in
  let hour_start = floor (now /. hour_sec) *. hour_sec in
  if now -. hour_start >= 120.0 then now -. 60.0 else hour_start -. 60.0

let runtime_lane_label_for_test model_key =
  "runtime_lane_" ^ String.sub (Digest.to_hex (Digest.string model_key)) 0 12

let success_entry ~model ~ts ?identity_seed ?(input_tokens=100) ?(output_tokens=50)
    ?(cache_read_tokens=0) ?(cache_creation_tokens=0)
    ?(latency_ms=500) ?prompt_per_second ?peak_memory_gb
    ?provider_kind ?usage_trust ?(usage_anomaly_reasons=[])
    ?(cost_usd=0.01) ?(tools_used=[]) () =
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ?identity_seed ~model ~ts ()
  in
  let extra_telemetry_fields =
    (match prompt_per_second with
     | Some v -> [("prompt_per_second", `Float v)]
     | None -> [])
    @
    (match peak_memory_gb with
     | Some v -> [("peak_memory_gb", `Float v)]
     | None -> [])
    @
    (match provider_kind with
     | Some v -> [("provider_kind", `String v)]
     | None -> [])
    @
    (match usage_trust with
     | Some v -> [("usage_trust", `String v)]
     | None -> [])
    @
    (match usage_anomaly_reasons with
     | [] -> []
     | reasons ->
         [
           ( "usage_anomaly_reasons",
             `List (List.map (fun reason -> `String reason) reasons) );
         ])
  in
  `Assoc [
    ("ts_unix", `Float ts);
    ("trace_id", `String trace_id);
    ("turn_id", `Int keeper_turn_id);
    ("tool_call_count", `Int (List.length tools_used));
    ("tools_used", `List (List.map (fun s -> `String s) tools_used));
    ("telemetry", `Assoc ([
      ("model_used", `String model);
      ("outcome", `String "success");
      ("turn_count", `Int 1);
      ("agent_core_turn_ordinal", `Int agent_core_turn_ordinal);
      ("usage_reported", `Bool true);
      ("telemetry_reported", `Bool true);
      ("tokens_per_second", `Float (Float.of_int output_tokens /. (Float.of_int latency_ms /. 1000.0)));
      ("request_latency_ms", `Int latency_ms);
      ("input_tokens", `Int input_tokens);
      ("output_tokens", `Int output_tokens);
      ("cache_read_tokens", `Int cache_read_tokens);
      ("cache_creation_tokens", `Int cache_creation_tokens);
      ("reasoning_tokens", `Int 0);
      ("cost_usd", `Float cost_usd);
    ] @ extra_telemetry_fields));
  ]

let cost_entry ~model ~ts ?identity_seed ?(input_tokens=100) ?(output_tokens=50)
    ?(latency_ms=500) ?tokens_per_second
    ?(provider_kind="ollama") () =
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ?identity_seed ~model ~ts ()
  in
  let tok_fields =
    match tokens_per_second with
    | Some v -> [("tokens_per_second", `Float v)]
    | None -> []
  in
  `Assoc ([
    ("timestamp", `String (iso_of_unix ts));
    ("agent", `String "keeper");
    ("task_id", `Null);
    ("provider_kind", `String provider_kind);
    ("model", `String model);
    ("input_tokens", `Int input_tokens);
    ("output_tokens", `Int output_tokens);
    ("cost_usd", `Float 0.0);
    ("usage_missing", `Bool false);
    ("usage_projection", `String "resolved_delta");
    ("source", `String "auto_trajectory");
    ("trace_id", `String trace_id);
    ("keeper_turn_id", `Int keeper_turn_id);
    ("agent_core_turn_ordinal", `Int agent_core_turn_ordinal);
    ("request_latency_ms", `Int latency_ms);
  ] @ tok_fields)

(* The decision record's [provider_context]: the assigned lane, and the
   runtime that answered ([`Not_observed] writes [null], as the producer does
   for a turn with no answerer; [`Field_absent] leaves the field out;
   [`Malformed v] writes a value that is neither). *)
let provider_context_json ~runtime_id ~answerer =
  let answerer_fields =
    match answerer with
    | `Answered executed_runtime_id ->
      [ ("executed_runtime_id", `String executed_runtime_id) ]
    | `Not_observed -> [ ("executed_runtime_id", `Null) ]
    | `Field_absent -> []
    | `Malformed value -> [ ("executed_runtime_id", value) ]
  in
  `Assoc
    (("runtime_id", `String runtime_id)
     :: ("selected_model", `Null)
     :: answerer_fields)

let error_entry ~runtime_id ~answerer ~ts () =
  `Assoc [
    ("ts_unix", `Float ts);
    ("tool_call_count", `Int 0);
    ("tools_used", `List []);
    ("provider_context", provider_context_json ~runtime_id ~answerer);
    ("telemetry", `Assoc [
      ("error_category", `String "timeout");
      ("outcome", `String "error");
      ("usage_reported", `Bool false);
      ("telemetry_reported", `Bool false);
    ]);
  ]

let success_entry_without_usage ~model ~ts
    ?(telemetry_reported = false)
    ?(coverage_reason = "missing_usage_and_inference")
    ?(coverage_stage = "agent_core")
    ?turn_lane
    ?stop_reason
    () =
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ~model ~ts ()
  in
  let diag_fields =
    [ ("usage_reported", `Bool false)
    ; ("telemetry_reported", `Bool telemetry_reported)
    ; ("coverage_reason", `String coverage_reason)
    ; ("coverage_stage", `String coverage_stage)
    ]
    @
    (match turn_lane with
     | Some value -> [ ("turn_lane", `String value) ]
     | None -> [])
    @
    (match stop_reason with
     | Some value -> [ ("stop_reason", `String value) ]
     | None -> [])
  in
  `Assoc [
    ("ts_unix", `Float ts);
    ("trace_id", `String trace_id);
    ("turn_id", `Int keeper_turn_id);
    ("tool_call_count", `Int 0);
    ("tools_used", `List []);
    ("telemetry", `Assoc ([
      ("model_used", `String model);
      ("outcome", `String "success");
      ("turn_count", `Int 1);
      ("agent_core_turn_ordinal", `Int agent_core_turn_ordinal);
    ] @ diag_fields));
  ]

let success_entry_without_model ~runtime_id ~answerer ~ts ?(tool_count = 1) () =
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ~model:runtime_id ~ts ()
  in
  `Assoc [
    ("ts_unix", `Float ts);
    ("trace_id", `String trace_id);
    ("turn_id", `Int keeper_turn_id);
    ("tool_call_count", `Int tool_count);
    ("tools_used", `List [ `String "masc_board_comment" ]);
    ("provider_context", provider_context_json ~runtime_id ~answerer);
    ( "telemetry",
      `Assoc [
        ("model_used", `Null);
        ("selected_model", `Null);
        ("outcome", `String "success");
        ("turn_count", `Int 1);
        ("agent_core_turn_ordinal", `Int agent_core_turn_ordinal);
        ("stop_reason", `String "completed");
        ("usage_reported", `Bool false);
        ("telemetry_reported", `Bool false);
        ("coverage_stage", `String "agent_core");
        ("coverage_reason", `String "missing_usage_and_inference");
      ] );
  ]

let sparse_provider_context_entry ~outcome ~runtime_id ~answerer ~ts () =
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ~model:runtime_id ~ts ()
  in
  let identity_fields =
    if String.equal outcome "success"
    then
      [ "turn_count", `Int 1
      ; "agent_core_turn_ordinal", `Int agent_core_turn_ordinal
      ]
    else []
  in
  `Assoc [
    ("ts_unix", `Float ts);
    ("trace_id", `String trace_id);
    ("turn_id", `Int keeper_turn_id);
    ("outcome", `String outcome);
    ("tool_call_count", `Int 0);
    ("tools_used", `List []);
    ("provider_context", provider_context_json ~runtime_id ~answerer);
    ( "telemetry",
      `Assoc ([
        ("outcome", `String outcome);
        ("model_used", `Null);
        ("selected_model", `Null);
        ("usage_reported", `Bool false);
        ("telemetry_reported", `Bool false);
        ( "coverage_stage",
          `String (if String.equal outcome "error" then "unknown" else "agent_core") );
        ( "coverage_reason",
          `String
            (if String.equal outcome "error"
             then "error_turn"
             else "missing_usage_and_inference") );
      ] @ identity_fields) );
  ]

let check_hw_decode_field ~name json expected =
  match
    Model_inference_metrics_parser.parse_telemetry_entry json ~since_unix:0.0
  with
  | Ok entry ->
    check (option (float 0.001)) name expected entry.hw_decode_tok_per_sec
  | Error _ -> fail (name ^ ": telemetry row did not parse")
;;

let test_hw_decode_parser_reads_current_field () =
  let ts = now_unix () in
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ~model:"model" ~ts ()
  in
  let row key =
    `Assoc
      [ "ts_unix", `Float ts
      ; "trace_id", `String trace_id
      ; "turn_id", `Int keeper_turn_id
      ; "tool_call_count", `Int 0
      ; "tools_used", `List []
      ; ( "telemetry"
        , `Assoc
            [ "model_used", `String "model"
            ; "outcome", `String "success"
            ; "turn_count", `Int 1
            ; "agent_core_turn_ordinal", `Int agent_core_turn_ordinal
            ; "usage_reported", `Bool false
            ; "telemetry_reported", `Bool true
            ; key, `Float 42.0
            ] )
      ]
  in
  check_hw_decode_field
    ~name:"current field"
    (row "hw_decode_tokens_per_second")
    (Some 42.0)
;;

let test_cost_parser_reads_current_hw_decode_field () =
  let ts = now_unix () in
  let row key =
    match cost_entry ~model:"model" ~ts () with
    | `Assoc fields -> `Assoc ((key, `Float 42.0) :: fields)
    | _ -> fail "cost entry must be an object"
  in
  let parse name json expected =
    match Model_inference_metrics_parser.parse_cost_entry json ~since_unix:0.0 with
    | Ok entry ->
      check (option (float 0.001)) name expected entry.hw_decode_tok_per_sec
    | Error _ -> fail (name ^ ": cost row did not parse")
  in
  parse "current cost field" (row "hw_decode_tokens_per_second") (Some 42.0)
;;

let test_cost_parser_requires_usage_missing () =
  let ts = now_unix () in
  let row =
    match cost_entry ~model:"model" ~ts () with
    | `Assoc fields ->
      `Assoc (List.filter (fun (key, _) -> not (String.equal key "usage_missing")) fields)
    | _ -> fail "cost entry must be an object"
  in
  match Model_inference_metrics_parser.parse_cost_entry row ~since_unix:0.0 with
  | Error (Model_inference_metrics_entry.Invalid_current_cost_row _) -> ()
  | Error error ->
    fail
      ("wrong parse error: "
       ^ Model_inference_metrics_entry.parse_error_label error)
  | Ok _ -> fail "cost row without usage_missing must be rejected"
;;

(* ── Tests ───────────────────────────────────────── *)

let test_empty_dir () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "total_entries" 0 agg.total_entries;
    check int "total_error_entries" 0 agg.total_error_entries;
    check int "models count" 0 (List.length agg.models))

let test_single_model_success () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "luna" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"claude-sonnet" ~ts:(ts -. 10.0)
        ~input_tokens:200 ~output_tokens:100 ~latency_ms:1000
        ~cost_usd:0.005
        ~tools_used:["shell"; "read"] ();
      success_entry ~model:"claude-sonnet" ~ts:(ts -. 5.0)
        ~input_tokens:150 ~output_tokens:80 ~latency_ms:800
        ~cost_usd:0.003 ~tools_used:["shell"] ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "total_entries" 2 agg.total_entries;
    check int "total_error_entries" 0 agg.total_error_entries;
    check int "models" 1 (List.length agg.models);
    let s = List.hd agg.models in
    check string "model_id" "claude-sonnet" s.model_id;
    check int "entry_count" 2 s.entry_count;
    check int "success_count" 2 s.success_count;
    check int "error_count" 0 s.error_count;
    check (option int) "total_input_tokens" (Some 350) s.total_input_tokens;
    check (option int) "total_output_tokens" (Some 180) s.total_output_tokens;
    check int "usage samples" 2 s.usage_sample_count;
    check int "telemetry samples" 2 s.telemetry_sample_count;
    check string "coverage status" "full" (M.coverage_status_to_string s.coverage_status);
    check int "total_tool_calls" 3 s.total_tool_calls;
    check bool "cost > 0" true
      (Option.value ~default:0.0 s.total_cost_usd > 0.0);
    check bool "avg_tool_calls > 0" true (s.avg_tool_calls_per_turn > 0.0);
    check bool "latency > 0" true
      (Option.value ~default:0.0 s.avg_latency_ms > 0.0);
    check bool "tok/s > 0" true
      (Option.value ~default:0.0 s.avg_tok_per_sec > 0.0))

let test_provider_kind_is_not_reconstructed () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "kinded" in
    let ts = now_unix () in
    let provider_kind = "kimi_cli" in
    write_decisions path [
      success_entry ~model:"kimi-k2.6" ~ts:(ts -. 5.0)
        ~provider_kind ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "total_entries" 1 agg.total_entries;
    let s = List.hd agg.models in
    check string "model stays bare" "kimi-k2.6" s.model_id;
    ())

let test_usage_labels_never_suppress_raw_aggregates () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "meter" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"llama:qwen3.5-27b" ~ts:(ts -. 10.0)
        ~input_tokens:100 ~output_tokens:20 ~latency_ms:1000 ();
      success_entry ~model:"llama:qwen3.5-27b" ~ts:(ts -. 5.0)
        ~input_tokens:1_721_506 ~output_tokens:900 ~latency_ms:1000
        ~usage_trust:"untrusted"
        ~usage_anomaly_reasons:["input_tokens_gt_1m"] ();
      success_entry ~model:"llama:qwen3.5-27b" ~ts:(ts -. 2.0)
        ~input_tokens:0 ~output_tokens:0 ~latency_ms:1000 ();
      success_entry ~model:"llama:qwen3.5-27b" ~ts:(ts -. 1.0)
        ~input_tokens:(-7) ~output_tokens:5 ~latency_ms:1000 ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "total entries retained for diagnosis" 4 agg.total_entries;
    check int "models" 1 (List.length agg.models);
    let s = List.hd agg.models in
    check (option int) "raw input total" (Some 1_721_599)
      s.total_input_tokens;
    check (option int) "raw output total" (Some 925)
      s.total_output_tokens;
    check int "all reported usage samples count" 4 s.usage_sample_count;
    check int "invalidity is not missing usage" 0 s.usage_missing_count;
    check (option (float 0.001)) "all reported tok/s observations remain"
      (Some 231.25) s.avg_tok_per_sec;
    check (option (float 0.001)) "cost is not suppressed by usage label"
      (Some 0.04) s.total_cost_usd;
    let large =
      List.find
        (fun (recent : M.recent_entry) ->
          recent.re_input_tokens = Some 1_721_506)
        s.recent_entries
    in
    check (option string) "trust label retained as provenance"
      (Some "untrusted") large.re_usage_trust;
    check (option int) "large input remains visible" (Some 1_721_506)
      large.re_input_tokens;
    check (list string) "anomaly reason retained as provenance"
      ["input_tokens_gt_1m"] large.re_usage_anomaly_reasons;
    let negative =
      List.find
        (fun (recent : M.recent_entry) -> recent.re_input_tokens = Some (-7))
        s.recent_entries
    in
    check (option string) "negative input is explicitly invalid"
      (Some "untrusted") negative.re_usage_trust;
    check (list string) "negative reason is explicit"
      ["negative_input_tokens"] negative.re_usage_anomaly_reasons)

let test_error_turns_counted () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "alice" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"qwen-35b" ~ts:(ts -. 20.0) ();
      error_entry ~runtime_id:"local_only" ~answerer:(`Answered "local_only")
        ~ts:(ts -. 10.0) ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "total_entries" 2 agg.total_entries;
    check int "total_error_entries" 1 agg.total_error_entries;
    (* Error attributed to the runtime that answered *)
    let error_model = List.find_opt (fun (s : M.model_stats) ->
      s.model_id = "local_only (runtime)") agg.models in
    check bool "error model found" true (Option.is_some error_model);
    let em = Option.get error_model in
    check int "error_count" 1 em.error_count;
    check int "success_count" 0 em.success_count;
    (* No successful turn leaves nothing missing, so the error-only arm has
       to come before the full one. *)
    check string "error-only coverage" "error_only"
      (M.coverage_status_to_string em.coverage_status);
    check (option (float 0.001)) "error model latency unknown" None em.avg_latency_ms;
    check (option int) "error model input unknown" None em.total_input_tokens;
    check (option (float 0.001)) "error model cost unknown" None em.total_cost_usd)

let test_multi_model () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "multi" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"claude-sonnet" ~ts:(ts -. 30.0)
        ~tools_used:["read"; "write"] ();
      success_entry ~model:"gpt" ~ts:(ts -. 20.0)
        ~tools_used:["search"] ();
      success_entry ~model:"claude-sonnet" ~ts:(ts -. 10.0)
        ~tools_used:["read"] ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "total_entries" 3 agg.total_entries;
    check int "models" 2 (List.length agg.models);
    (* claude-sonnet has 2 entries, should be first (sorted by entry_count desc) *)
    let first = List.hd agg.models in
    check string "first model" "claude-sonnet" first.model_id;
    check int "first entry_count" 2 first.entry_count)

let test_top_tools_per_model () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "tooler" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"m1" ~ts:(ts -. 30.0)
        ~tools_used:["shell"; "shell"; "read"] ();
      success_entry ~model:"m1" ~ts:(ts -. 20.0)
        ~tools_used:["shell"; "write"] ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check bool "has top_tools" true (List.length s.top_tools > 0);
    (* shell should be #1 with count 3 *)
    let (top_tool, top_count) = List.hd s.top_tools in
    check string "top tool" "shell" top_tool;
    check int "top count" 3 top_count)

let test_recent_entries () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "recent" in
    let ts = now_unix () in
    write_decisions path (
      List.init 8 (fun i ->
        success_entry ~model:"m1" ~ts:(ts -. Float.of_int (i * 10))
          ~input_tokens:(100 + i * 10) ~output_tokens:50
          ~cache_read_tokens:(if i = 0 then 32 else 0)
          ~cache_creation_tokens:(if i = 0 then 8 else 0)
          ~latency_ms:500 ~cost_usd:0.01 ())
    );
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check int "recent_entries capped at 5" 5 (List.length s.recent_entries);
    (* First recent entry should be the most recent (highest ts_unix) *)
    let first_re = List.hd s.recent_entries in
    check bool "most recent first" true (first_re.re_ts_unix >= (ts -. 1.0));
    check (option int) "recent cache read" (Some 32)
      first_re.re_cache_read_tokens;
    check (option int) "recent cache creation" (Some 8)
      first_re.re_cache_creation_tokens)

let test_window_filter () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "window" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"m1" ~ts:(ts -. 30.0) ();       (* within 1 min *)
      success_entry ~model:"m1" ~ts:(ts -. 120.0) ();      (* outside 1 min *)
    ];
    let agg = compute ~base_path:base ~window_minutes:1 in
    check int "only recent entry" 1 agg.total_entries)

let test_json_roundtrip () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "json" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"test-model" ~ts:(ts -. 10.0)
        ~cache_read_tokens:21
        ~cache_creation_tokens:7
        ~tools_used:["t1"] ~cost_usd:0.05 ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let json = M.to_json agg in
    let open Yojson.Safe.Util in
    let models = json |> member "models" |> to_list in
    check bool "has models" true (List.length models > 0);
    let m = List.hd models in
    check string "model id redacted" (runtime_lane_label_for_test "test-model")
      (m |> member "model_id" |> to_string);
    check int "success_count" 1 (m |> member "success_count" |> to_int);
    check int "usage_sample_count" 1
      (m |> member "usage_sample_count" |> to_int);
    check bool "total_cost_usd = 0.05" true
      (Float.abs (m |> member "total_cost_usd" |> to_float) -. 0.05 < 0.001);
    check bool "has top_tools list" true
      (match m |> member "top_tools" with `List _ -> true | _ -> false);
    check bool "has recent_entries list" true
      (match m |> member "recent_entries" with `List _ -> true | _ -> false);
    let recent = m |> member "recent_entries" |> to_list |> List.hd in
    check int "recent cache_read_tokens" 21
      (recent |> member "cache_read_tokens" |> to_int);
    check int "recent cache_creation_tokens" 7
      (recent |> member "cache_creation_tokens" |> to_int);
    check int "total_error_entries" 0
      (json |> member "total_error_entries" |> to_int))

let test_prompt_tps_and_peak_memory_aggregates () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "mlx_vlm" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"mlx-vlm" ~ts:(ts -. 15.0)
        ~prompt_per_second:1200.0 ~peak_memory_gb:18.5 ();
      success_entry ~model:"mlx-vlm" ~ts:(ts -. 5.0)
        ~prompt_per_second:1500.0 ~peak_memory_gb:20.25 ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check bool "prompt avg present" true (Option.is_some s.prompt_avg_tok_per_sec);
    check (float 0.001) "prompt avg" 1350.0
      (Option.value ~default:0.0 s.prompt_avg_tok_per_sec);
    check (float 0.001) "prompt p50" 1350.0
      (Option.value ~default:0.0 s.prompt_p50_tok_per_sec);
    check (float 0.001) "prompt p95" 1485.0
      (Option.value ~default:0.0 s.prompt_p95_tok_per_sec);
    check (float 0.001) "max peak mem" 20.25
      (Option.value ~default:0.0 s.max_peak_memory_gb);
    let first_recent = List.hd s.recent_entries in
    check (float 0.001) "recent prompt tok/s" 1500.0
      (Option.value ~default:0.0 first_recent.re_prompt_tok_per_sec);
    check (float 0.001) "recent peak memory" 20.25
      (Option.value ~default:0.0 first_recent.re_peak_memory_gb);
    let json = M.to_json agg in
    let open Yojson.Safe.Util in
    let m = json |> member "models" |> to_list |> List.hd in
    check (float 0.001) "prompt avg json" 1350.0
      (m |> member "prompt_avg_tok_per_sec" |> to_float);
    check (float 0.001) "max peak mem json" 20.25
      (m |> member "max_peak_memory_gb" |> to_float);
    let recent = m |> member "recent_entries" |> to_list |> List.hd in
    check (float 0.001) "recent prompt json" 1500.0
      (recent |> member "prompt_tok_per_sec" |> to_float);
    check (float 0.001) "recent peak mem json" 20.25
      (recent |> member "peak_memory_gb" |> to_float))

let test_missing_usage_serializes_unknowns () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "missing_usage" in
    let ts = now_unix () in
    write_decisions path [
      success_entry_without_usage ~model:"kimi-for-coding" ~ts:(ts -. 5.0) ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check int "success_count" 1 s.success_count;
    check int "usage samples" 0 s.usage_sample_count;
    check int "telemetry samples" 0 s.telemetry_sample_count;
    check (option int) "input unknown" None s.total_input_tokens;
    check (option (float 0.001)) "latency unknown" None s.avg_latency_ms;
    check (option (float 0.001)) "cost unknown" None s.total_cost_usd;
    let recent = List.hd s.recent_entries in
    check (option int) "recent input unknown" None recent.re_input_tokens;
    check (option int) "recent cache read unknown" None
      recent.re_cache_read_tokens;
    check (option int) "recent cache creation unknown" None
      recent.re_cache_creation_tokens;
    check (option (float 0.001)) "recent latency unknown" None recent.re_latency_ms;
    let json = M.to_json agg in
    let open Yojson.Safe.Util in
    let m = json |> member "models" |> to_list |> List.hd in
    check bool "json input null" true
      (match m |> member "total_input_tokens" with `Null -> true | _ -> false);
    check bool "json latency null" true
      (match m |> member "avg_latency_ms" with `Null -> true | _ -> false);
    let recent_json = m |> member "recent_entries" |> to_list |> List.hd in
    check bool "recent json input null" true
      (match recent_json |> member "input_tokens" with `Null -> true | _ -> false);
    check bool "recent json cache read null" true
      (match recent_json |> member "cache_read_tokens" with `Null -> true | _ -> false);
    check bool "recent json cache creation null" true
      (match recent_json |> member "cache_creation_tokens" with
       | `Null -> true
       | _ -> false))

let test_coverage_diagnostics_survive_aggregation () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "coverage_diag" in
    let ts = now_unix () in
    write_decisions path [
      success_entry_without_usage ~model:"glm-coding:glm-5"
        ~ts:(ts -. 5.0)
        ~turn_lane:"text_only"
        ~stop_reason:"completed"
        ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check string "coverage status" "none" (M.coverage_status_to_string s.coverage_status);
    check int "usage missing count" 1 s.usage_missing_count;
    check int "telemetry missing count" 1 s.telemetry_missing_count;
    check (option string) "primary coverage reason"
      (Some "missing_usage_and_inference")
      s.primary_coverage_reason;
    check (option string) "primary coverage stage"
      (Some "agent_core")
      s.primary_coverage_stage;
    check int "coverage reason counts" 1 (List.length s.coverage_reason_counts);
    let recent = List.hd s.recent_entries in
    check string "recent outcome" "success" recent.re_outcome;
    check (option string) "recent stop reason"
      (Some "completed")
      recent.re_stop_reason;
    check (option string) "recent turn lane"
      (Some "text_only")
      recent.re_turn_lane;
    check (option bool) "recent usage_reported"
      (Some false) recent.re_usage_reported;
    check (option bool) "recent telemetry_reported"
      (Some false) recent.re_telemetry_reported;
    check (option string) "recent coverage reason"
      (Some "missing_usage_and_inference")
      recent.re_coverage_reason;
    check (option string) "recent coverage stage"
      (Some "agent_core")
      recent.re_coverage_stage;
    let json = M.to_json agg in
    let open Yojson.Safe.Util in
    let m = json |> member "models" |> to_list |> List.hd in
    check string "json coverage status" "none"
      (m |> member "coverage_status" |> to_string);
    check int "json usage missing count" 1
      (m |> member "usage_missing_count" |> to_int);
    check int "json telemetry missing count" 1
      (m |> member "telemetry_missing_count" |> to_int);
    check string "json primary coverage reason"
      "missing_usage_and_inference"
      (m |> member "primary_coverage_reason" |> to_string);
    check string "json primary coverage stage"
      "agent_core"
      (m |> member "primary_coverage_stage" |> to_string);
    let reason_counts = m |> member "coverage_reason_counts" |> to_list in
    check int "json reason count length" 1 (List.length reason_counts);
    check string "json reason count reason"
      "missing_usage_and_inference"
      (List.hd reason_counts |> member "reason" |> to_string);
    let recent_json = m |> member "recent_entries" |> to_list |> List.hd in
    check string "recent json outcome" "success"
      (recent_json |> member "outcome" |> to_string);
    check string "recent json stage" "agent_core"
      (recent_json |> member "coverage_stage" |> to_string))

let test_success_without_model_names_the_answering_runtime () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "null_model" in
    let ts = now_unix () in
    write_decisions path [
      success_entry_without_model ~runtime_id:"runtime.glm-coding"
        ~answerer:(`Answered "runtime.glm-coding-with-spark")
        ~ts:(ts -. 5.0) ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "null-model row retained" 1 agg.total_entries;
    check int "one attributed bucket" 1 (List.length agg.models);
    let s = List.hd agg.models in
    check string "runtime attribution"
      "runtime.glm-coding-with-spark (runtime)"
      s.model_id;
    check int "success count" 1 s.success_count;
    check int "tool calls preserved" 1 s.total_tool_calls;
    check (option string) "coverage reason retained"
      (Some "missing_usage_and_inference")
      s.primary_coverage_reason)

let test_provider_context_attribution_survives_sparse_telemetry () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "provider_context_sparse" in
    let ts = now_unix () in
    write_decisions path [
      sparse_provider_context_entry ~outcome:"success"
        ~runtime_id:"runtime.coding_plan" ~answerer:(`Answered "runtime.coding_plan")
        ~ts:(ts -. 5.0) ();
      sparse_provider_context_entry ~outcome:"error"
        ~runtime_id:"runtime.coding_plan" ~answerer:(`Answered "runtime.coding_plan")
        ~ts:(ts -. 10.0) ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "sparse rows retained" 2 agg.total_entries;
    check int "error row counted" 1 agg.total_error_entries;
    check int "one attributed bucket" 1 (List.length agg.models);
    let s = List.hd agg.models in
    check string "provider_context runtime attribution"
      "runtime.coding_plan (runtime)"
      s.model_id;
    check int "success count" 1 s.success_count;
    check int "error count" 1 s.error_count)

(* #35043: one lane, two candidates. The lane id is what the turn was
   budgeted under; the error belongs to whoever answered. Attributing by lane
   filed 162 payment-required errors against a provider that was serving
   normally, and made the fleet's second-worst runtime out of a healthy one. *)
let test_error_attribution_names_the_candidate_not_the_lane () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "executed_runtime" in
    let ts = now_unix () in
    write_decisions path [
      sparse_provider_context_entry ~outcome:"error"
        ~runtime_id:"glm-coding.glm-5.3"
        ~answerer:(`Answered "claude_code.claude-sonnet-5")
        ~ts:(ts -. 5.0) ();
      sparse_provider_context_entry ~outcome:"error"
        ~runtime_id:"glm-coding.glm-5.3"
        ~answerer:(`Answered "deepseek.deepseek-v4-flash")
        ~ts:(ts -. 10.0) ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "both rows retained" 2 agg.total_entries;
    let named =
      List.sort compare (List.map (fun (s : M.model_stats) -> s.model_id) agg.models)
    in
    check (list string) "attributed to the answering candidates"
      [ "claude_code.claude-sonnet-5 (runtime)"
      ; "deepseek.deepseek-v4-flash (runtime)"
      ]
      named)

(* #38570: a turn with no answering runtime carries the same unobserved
   label as the turn-latency counter's [runtime_profile], for errors and for
   successes that surfaced no model. The assigned lane never stands in; a row
   that does not record the answerer at all is refused, typed. *)
let test_unobserved_answerer_is_not_the_lane () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "unobserved_runtime" in
    let ts = now_unix () in
    write_decisions path [
      error_entry ~runtime_id:"glm-coding.glm-5.3" ~answerer:`Not_observed
        ~ts:(ts -. 5.0) ();
      success_entry_without_model ~runtime_id:"glm-coding.glm-5.3"
        ~answerer:`Not_observed ~ts:(ts -. 10.0) ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "both rows retained" 2 agg.total_entries;
    check (list string) "one bucket, shared with the latency label"
      [ Runtime_answerer.to_label Runtime_answerer.Not_observed ^ " (runtime)" ]
      (List.map (fun (s : M.model_stats) -> s.model_id) agg.models);
    let refusal row =
      match
        Model_inference_metrics_parser.parse_telemetry_entry row ~since_unix:0.0
      with
      | Ok _ -> "accepted"
      | Error error -> Model_inference_metrics_entry.parse_error_label error
    in
    check string "an error row with only the lane is refused"
      "missing_error_model_attribution"
      (refusal
         (error_entry ~runtime_id:"glm-coding.glm-5.3" ~answerer:`Field_absent
            ~ts ()));
    check string "a model-less success row with only the lane is refused"
      "missing_success_model"
      (refusal
         (success_entry_without_model ~runtime_id:"glm-coding.glm-5.3"
            ~answerer:`Field_absent ~ts ()));
    List.iter
      (fun (label, value) ->
         check string (label ^ ": a malformed answerer is refused as such, not as absent")
           "invalid_executed_runtime_id"
           (refusal
              (error_entry ~runtime_id:"glm-coding.glm-5.3"
                 ~answerer:(`Malformed value) ~ts ())))
      [ "a number", `Int 5; "a blank string", `String "  " ])

let test_cost_ledger_backfills_wall_tok_per_sec () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let ts = now_unix () in
    write_costs base [
      cost_entry ~model:"qwen3.6:27b-coding-nvfp4" ~ts
        ~input_tokens:100 ~output_tokens:50 ~latency_ms:250 ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check string "cost model" "qwen3.6:27b-coding-nvfp4" s.model_id;
    check int "one cost entry" 1 s.entry_count;
    check (option (float 0.001)) "wall tok/sec from cost latency"
      (Some 200.0) s.avg_tok_per_sec;
    check int "usage sample" 1 s.usage_sample_count;
    check int "telemetry sample" 1 s.telemetry_sample_count)

let test_cost_model_field_is_not_rewritten_from_provider () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let ts = now_unix () in
    write_costs base [
      cost_entry ~model:"shared-model" ~provider_kind:"ollama" ~ts
        ~input_tokens:10 ~output_tokens:5 ();
      cost_entry ~model:"shared-model" ~provider_kind:"anthropic" ~ts:(ts -. 1.0)
        ~input_tokens:20 ~output_tokens:10 ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "one model bucket" 1 (List.length agg.models);
    let stats = List.hd agg.models in
    check string "model field remains authoritative" "shared-model" stats.model_id;
    check int "both rows retained" 2 stats.entry_count;
    check (option int) "tokens aggregate without provider rewrite" (Some 30)
      stats.total_input_tokens)

let test_cost_ledger_zero_latency_is_missing () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let ts = now_unix () in
    write_costs base [
      cost_entry ~model:"qwen3.6:27b-coding-nvfp4" ~ts
        ~input_tokens:100 ~output_tokens:50 ~latency_ms:0 ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check int "one cost entry" 1 s.entry_count;
    check (option (float 0.001)) "zero latency not averaged"
      None s.avg_latency_ms;
    check (option (float 0.001)) "zero latency not p50"
      None s.p50_latency_ms;
    check (option (float 0.001)) "zero latency does not derive tok/sec"
      None s.avg_tok_per_sec;
    check int "usage sample preserved" 1 s.usage_sample_count;
    check int "telemetry sample absent" 0 s.telemetry_sample_count;
    let recent = List.hd s.recent_entries in
    check (option (float 0.001)) "recent latency unknown"
      None recent.re_latency_ms;
    let bucket_total =
      List.fold_left
        (fun acc (bucket : M.latency_bucket) -> acc + bucket.count)
        0 agg.latency_buckets
    in
    check int "zero latency skipped from buckets" 0 bucket_total)

let test_exact_identity_merges_decision_and_cost () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "dedupe" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"ollama:qwen3.6:27b-coding-nvfp4" ~ts
        ~input_tokens:100 ~output_tokens:50 ~latency_ms:500 ();
    ];
    write_costs base [
      cost_entry ~model:"ollama:qwen3.6:27b-coding-nvfp4" ~ts
        ~input_tokens:100 ~output_tokens:50 ~latency_ms:250 ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check int "exactly matching rows merged" 1 s.entry_count;
    check (option (float 0.001)) "cost observation supplies wall tok/sec"
      (Some 200.0) s.avg_tok_per_sec;
    check int "decision tool fields survive merge" 0 s.total_tool_calls)
;;

let test_nearby_equal_usage_without_identity_match_stays_distinct () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "nearby-distinct" in
    let ts = now_unix () in
    write_decisions
      path
      [ success_entry
          ~model:"same-model"
          ~ts
          ~input_tokens:100
          ~output_tokens:50
          () ];
    write_costs
      base
      [ cost_entry
          ~model:"same-model"
          ~ts:(ts -. 1.0)
          ~input_tokens:100
          ~output_tokens:50
          () ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let stats = List.hd agg.models in
    check int "both exact identities remain" 2 stats.entry_count)
;;

let test_duplicate_exact_identity_is_excluded_and_diagnosed () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "identity-conflict" in
    let ts = now_unix () in
    write_decisions
      path
      [ success_entry
          ~model:"same-model"
          ~ts
          ~identity_seed:"duplicate-identity"
          () ];
    write_costs
      base
      [ cost_entry
          ~model:"same-model"
          ~ts
          ~identity_seed:"duplicate-identity"
          ()
      ; cost_entry
          ~model:"same-model"
          ~ts:(ts -. 1.0)
          ~identity_seed:"duplicate-identity"
          ()
      ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "conflicting identity is excluded" 0 agg.total_entries;
    check int "conflicting identity creates no aggregate" 0
      (List.length agg.models);
    match agg.cost_read with
    | Error error ->
      failf "cost store read failed: %s" (Dated_jsonl.read_error_to_string error)
    | Ok diagnostics ->
      check int "all conflicting rows diagnosed" 3
        diagnostics.identity_conflict_rows)
;;

(* A failed first attempt and the winning one land in the same turn and may
   share an ordinal. The winner's settlement pairs with the decision; the
   loser's reading is its own spend and is counted, not dropped as a
   conflict. *)
let test_an_attempt_reading_beside_the_turn_is_not_a_conflict () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "attempt-reading" in
    let ts = now_unix () in
    write_decisions
      path
      [ success_entry ~model:"same-model" ~ts ~identity_seed:"attempt-turn" () ];
    let attempt_row =
      match cost_entry ~model:"same-model" ~ts:(ts -. 1.0) ~identity_seed:"attempt-turn" () with
      | `Assoc fields ->
        `Assoc
          (("usage_projection", `String "resolved_attempt_delta")
           :: ("routing_run_id", `String "run-of-the-failed-attempt")
           :: ("lane_attempt_index", `Int 0)
           :: ("runtime_id", `String "runtime-of-the-failed-attempt")
           :: ("reading_index", `Int 0)
           :: List.remove_assoc "usage_projection" fields)
      | json -> json
    in
    write_costs
      base
      [ cost_entry ~model:"same-model" ~ts ~identity_seed:"attempt-turn" (); attempt_row ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "the paired turn and the attempt reading" 2 agg.total_entries;
    match agg.cost_read with
    | Error error ->
      failf "cost store read failed: %s" (Dated_jsonl.read_error_to_string error)
    | Ok diagnostics -> check int "no conflict" 0 diagnostics.identity_conflict_rows)
;;

let test_cost_read_diagnostics_reach_api () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let ts = now_unix () in
    write_costs
      base
      [ cost_entry ~model:"valid" ~ts ()
      ; `String "schema-invalid"
      ];
    append_raw_line (cost_day_file base) "{";
    let json = compute ~base_path:base ~window_minutes:60 |> M.to_json in
    let diagnostics = Yojson.Safe.Util.member "cost_ledger_read" json in
    check string "cost read state" "available"
      Yojson.Safe.Util.(diagnostics |> member "state" |> to_string);
    check int "malformed rows" 1
      Yojson.Safe.Util.(diagnostics |> member "malformed_rows" |> to_int);
    check int "schema violation rows" 1
      Yojson.Safe.Util.(diagnostics |> member "schema_violation_rows" |> to_int);
    check int "identity conflicts" 0
      Yojson.Safe.Util.(diagnostics |> member "identity_conflict_rows" |> to_int))
;;

let test_cost_read_failure_is_not_empty_success () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let keeper_path = make_keeper_dir base "decision-survives-cost-error" in
    write_decisions
      keeper_path
      [ success_entry ~model:"decision-model" ~ts:(now_unix ()) () ];
    let costs_dir = Filename.concat base ".masc/costs" in
    (* A read failure must surface as [unavailable], not empty success:
       [.masc/costs] as a regular file is present but not listable. *)
    let masc_dir = Filename.concat base ".masc" in
    if not (Sys.file_exists masc_dir) then Unix.mkdir masc_dir 0o755;
    let oc = open_out costs_dir in
    Fun.protect
      ~finally:(fun () -> close_out_noerr oc)
      (fun () -> output_string oc "{}");
    let json = compute ~base_path:base ~window_minutes:60 |> M.to_json in
    check int "decision metrics remain available" 1
      Yojson.Safe.Util.(json |> member "total_entries" |> to_int);
    let diagnostics = Yojson.Safe.Util.member "cost_ledger_read" json in
    check string "cost read state" "unavailable"
      Yojson.Safe.Util.(diagnostics |> member "state" |> to_string);
    let detail = Yojson.Safe.Util.(diagnostics |> member "detail" |> to_string) in
    check bool "typed read detail is surfaced" true
      (String_util.contains_substring detail costs_dir))
;;

let test_cost_latency_json_composes_axes_and_percentiles () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "cost_latency" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"claude-sonnet"
        ~ts:(ts -. 30.0)
        ~input_tokens:100 ~output_tokens:50 ~latency_ms:100
        ~cost_usd:0.03 ();
      success_entry ~model:"claude-sonnet"
        ~ts:(ts -. 20.0)
        ~input_tokens:10 ~output_tokens:5 ~latency_ms:200
        ~cost_usd:0.02 ();
      success_entry ~model:"gpt"
        ~ts:(ts -. 10.0)
        ~input_tokens:20 ~output_tokens:10 ~latency_ms:1000
        ~cost_usd:0.01 ();
    ];
    let json = compute_cost_latency_json ~base_path:base ~window_minutes:60 in
    let open Yojson.Safe.Util in
    let per_agent = json |> member "perAgent" |> to_list in
    check int "perAgent row count" 2 (List.length per_agent);
    let first = List.hd per_agent in
    check string "highest cost first redacted"
      (runtime_lane_label_for_test "claude-sonnet")
      (first |> member "agent" |> to_string);
    check int "input tokens summed" 110
      (first |> member "in_tok" |> to_int);
    check int "output tokens summed" 55
      (first |> member "out_tok" |> to_int);
    check (float 0.001) "cost summed" 0.05
      (first |> member "cost" |> to_float);

    let matrix = json |> member "matrix" in
    check (list string) "provider axis redacted"
      ["runtime"]
      (matrix |> member "providers" |> to_list |> List.map to_string);
    check (list string) "model axis redacted"
      [
        runtime_lane_label_for_test "claude-sonnet";
        runtime_lane_label_for_test "gpt";
      ]
      (matrix |> member "models" |> to_list |> List.map to_string);
    let grid = matrix |> member "grid" |> to_list in
    let row0 = List.nth grid 0 |> to_list |> List.map to_float in
    check (list (float 0.001)) "runtime row costs" [0.05; 0.01] row0;

    check (float 0.001) "global p50" 200.0
      (json |> member "p50" |> to_float);
    check (float 0.001) "global p95" 920.0
      (json |> member "p95" |> to_float);
    check (float 0.001) "global cost" 0.06
      (json |> member "total_cost_usd" |> to_float);
    check int "window" 60
      (json |> member "window_minutes" |> to_int);
    let buckets = json |> member "latencyBuckets" |> to_list in
    check int "bucket count" 4 (List.length buckets);
    check int "sub-second bucket count" 2
      (List.hd buckets |> member "n" |> to_int);
    check int "1s-4s bucket count" 1
      (List.nth buckets 1 |> member "n" |> to_int))

let test_public_runtime_lane_label_is_stable_across_windows () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "stable_lane" in
    let ts = now_unix () in
    write_decisions path [
      success_entry ~model:"old-busier-model" ~ts:(ts -. 120.0)
        ~input_tokens:10 ();
      success_entry ~model:"old-busier-model" ~ts:(ts -. 130.0)
        ~input_tokens:10 ();
      success_entry ~model:"stable-model" ~ts:(ts -. 10.0)
        ~input_tokens:300 ();
    ];
    let label_with_input expected_input json =
      let open Yojson.Safe.Util in
      json
      |> member "models"
      |> to_list
      |> List.find_map (fun model_json ->
        if model_json |> member "total_input_tokens" |> to_int = expected_input then
          Some (model_json |> member "model_id" |> to_string)
        else
          None)
    in
    let full =
      compute ~base_path:base ~window_minutes:60 |> M.to_json
      |> label_with_input 300
    in
    let short =
      compute ~base_path:base ~window_minutes:1 |> M.to_json
      |> label_with_input 300
    in
    let expected = Some (runtime_lane_label_for_test "stable-model") in
    check (option string) "full window label" expected full;
    check (option string) "short window label" expected short)

let test_cost_latency_json_preserves_unreported_usage_and_cost () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let decisions_file = make_keeper_dir base "cost_latency_absence" in
    let ts = now_unix () in
    let omit fields = function
      | `Assoc top -> `Assoc (List.map (function
          | "telemetry", `Assoc telemetry ->
            "telemetry", `Assoc (List.filter (fun (key, _) -> not (List.mem key fields)) telemetry)
          | field -> field) top)
      | _ -> fail "decision fixture must be an object" in
    write_decisions decisions_file [
      success_entry ~model:"cost-only" ~ts:(ts -. 10.) ~cost_usd:0.03 ()
        |> omit ["input_tokens"; "output_tokens"];
      success_entry ~model:"tokens-only" ~ts:(ts -. 9.) () |> omit ["cost_usd"];
      success_entry ~model:"reported-zero" ~ts:(ts -. 8.)
        ~input_tokens:0 ~output_tokens:0 ~cost_usd:0. () ;
      success_entry ~model:"partial" ~ts:(ts -. 7.) ~cost_usd:0.02 ();
      success_entry ~model:"partial" ~ts:(ts -. 6.) ()
        |> omit ["cost_usd"; "output_tokens"];
    ];
    let open Yojson.Safe.Util in
    let json = compute_cost_latency_json ~base_path:base ~window_minutes:60 in
    let rows = json |> member "perAgent" |> to_list in
    let row model = List.find (fun row -> member "agent" row =
      `String (runtime_lane_label_for_test model)) rows in
    let null label value = check bool label true (value = `Null) in
    null "cost-only input is unreported" (row "cost-only" |> member "in_tok");
    null "cost-only output is unreported" (row "cost-only" |> member "out_tok");
    check (float 0.001) "reported cost survives" 0.03 (row "cost-only" |> member "cost" |> to_float);
    null "tokens-only cost is unreported" (row "tokens-only" |> member "cost");
    check int "reported token count survives" 100 (row "tokens-only" |> member "in_tok" |> to_int);
    check int "explicit zero usage row survives" 0 (row "reported-zero" |> member "in_tok" |> to_int);
    check (float 0.) "explicit zero cost survives" 0. (row "reported-zero" |> member "cost" |> to_float);
    null "partial cost is not a complete total" (row "partial" |> member "cost");
    null "partial output is not a complete total" (row "partial" |> member "out_tok");
    check int "fully reported field still sums" 200 (row "partial" |> member "in_tok" |> to_int);
    null "incomplete global cost stays unknown" (member "total_cost_usd" json);
    let matrix = member "matrix" json in
    let models = member "models" matrix |> to_list in
    let costs = member "grid" matrix |> to_list |> List.hd |> to_list in
    List.iter2 (fun model cost ->
      if model = `String (runtime_lane_label_for_test "tokens-only")
         || model = `String (runtime_lane_label_for_test "partial")
      then null "matrix preserves unreported or partial cost" cost) models costs;
    write_decisions decisions_file [success_entry ~model:"reported-zero" ~ts ~input_tokens:0 ~output_tokens:0 ~cost_usd:0. ()];
    check (float 0.) "complete explicit zero global cost stays zero" 0.
      (compute_cost_latency_json ~base_path:base ~window_minutes:60 |> member "total_cost_usd" |> to_float))
;;

let test_cost_latency_json_preserves_missing_latency_as_null () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "cost_latency_missing" in
    let ts = now_unix () in
    let row_ts = ts -. 10.0 in
    let trace_id, keeper_turn_id, agent_core_turn_ordinal =
      inference_identity_values ~model:"unlatenced-model" ~ts:row_ts ()
    in
    write_decisions path [
      `Assoc [
        ("ts_unix", `Float row_ts);
        ("trace_id", `String trace_id);
        ("turn_id", `Int keeper_turn_id);
        ("tool_call_count", `Int 0);
        ("tools_used", `List []);
        ("telemetry", `Assoc [
          ("model_used", `String "unlatenced-model");
          ("outcome", `String "success");
          ("turn_count", `Int 1);
          ("agent_core_turn_ordinal", `Int agent_core_turn_ordinal);
          ("usage_reported", `Bool true);
          ("telemetry_reported", `Bool false);
          ("input_tokens", `Int 100);
          ("output_tokens", `Int 50);
          ("cost_usd", `Float 0.01);
        ]);
      ];
    ];
    let json = compute_cost_latency_json ~base_path:base ~window_minutes:60 in
    let open Yojson.Safe.Util in
    let per_agent = json |> member "perAgent" |> to_list in
    check int "perAgent row count" 1 (List.length per_agent);
    let row = List.hd per_agent in
    check bool "per-agent p50 missing is null" true
      (match row |> member "p50_ms" with `Null -> true | _ -> false);
    check bool "per-agent p95 missing is null" true
      (match row |> member "p95_ms" with `Null -> true | _ -> false);
    check bool "global p50 missing is null" true
      (match json |> member "p50" with `Null -> true | _ -> false);
    check bool "global p95 missing is null" true
      (match json |> member "p95" with `Null -> true | _ -> false))

(* ── thinking_fraction tests ─────────────────────── *)


let success_entry_with_thinking ~model ~ts ~thinking_enabled () =
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ~model ~ts ()
  in
  let thinking_field = match thinking_enabled with
    | Some b -> [("thinking_enabled", `Bool b)]
    | None -> []
  in
  `Assoc [
    ("ts_unix", `Float ts);
    ("trace_id", `String trace_id);
    ("turn_id", `Int keeper_turn_id);
    ("tool_call_count", `Int 0);
    ("tools_used", `List []);
    ("telemetry", `Assoc ([
      ("model_used", `String model);
      ("outcome", `String "success");
      ("turn_count", `Int 1);
      ("agent_core_turn_ordinal", `Int agent_core_turn_ordinal);
      ("usage_reported", `Bool true);
      ("telemetry_reported", `Bool true);
      ("tokens_per_second", `Float 10.0);
      ("request_latency_ms", `Int 500);
      ("input_tokens", `Int 100);
      ("output_tokens", `Int 50);
      ("cache_read_tokens", `Int 0);
      ("reasoning_tokens", `Int 0);
      ("cost_usd", `Float 0.01);
    ] @ thinking_field));
  ]

let test_thinking_fraction_mixed () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "thinking_mixed" in
    let ts = now_unix () in
    (* 3 true + 5 false reported, 2 missing. fraction = 3 / (3+5) = 0.375 *)
    let entries =
      List.init 3 (fun i ->
        success_entry_with_thinking ~model:"m1"
          ~ts:(ts -. Float.of_int (i * 5))
          ~thinking_enabled:(Some true) ())
      @ List.init 5 (fun i ->
        success_entry_with_thinking ~model:"m1"
          ~ts:(ts -. Float.of_int ((i + 3) * 5))
          ~thinking_enabled:(Some false) ())
      @ List.init 2 (fun i ->
        success_entry_with_thinking ~model:"m1"
          ~ts:(ts -. Float.of_int ((i + 8) * 5))
          ~thinking_enabled:None ())
    in
    write_decisions path entries;
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check int "entry_count" 10 s.entry_count;
    check bool "thinking_fraction present" true
      (Option.is_some s.thinking_fraction);
    let f = Option.get s.thinking_fraction in
    check (float 0.001) "thinking_fraction = 3/8" 0.375 f)

let test_thinking_fraction_all_missing () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "thinking_missing" in
    let ts = now_unix () in
    write_decisions path [
      success_entry_with_thinking ~model:"m1" ~ts:(ts -. 5.0)
        ~thinking_enabled:None ();
      success_entry_with_thinking ~model:"m1" ~ts:(ts -. 10.0)
        ~thinking_enabled:None ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check bool "thinking_fraction None" true
      (Option.is_none s.thinking_fraction))

let test_thinking_fraction_json_serialization () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "thinking_json" in
    let ts = now_unix () in
    write_decisions path [
      success_entry_with_thinking ~model:"m1" ~ts:(ts -. 5.0)
        ~thinking_enabled:(Some true) ();
      success_entry_with_thinking ~model:"m1" ~ts:(ts -. 10.0)
        ~thinking_enabled:(Some false) ();
    ];
    let agg = compute ~base_path:base ~window_minutes:60 in
    let json = M.to_json agg in
    let open Yojson.Safe.Util in
    let models = json |> member "models" |> to_list in
    let m = List.hd models in
    check (float 0.001) "thinking_fraction in JSON"
      0.5 (m |> member "thinking_fraction" |> to_float))

(* ── Bucket tests ───────────────────────────────── *)

let success_entry_with_cache ~model ~ts ?(input_tokens=100) ~cache_read () =
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    inference_identity_values ~model ~ts ()
  in
  `Assoc [
    ("ts_unix", `Float ts);
    ("trace_id", `String trace_id);
    ("turn_id", `Int keeper_turn_id);
    ("tool_call_count", `Int 0);
    ("tools_used", `List []);
    ("telemetry", `Assoc [
      ("model_used", `String model);
      ("outcome", `String "success");
      ("turn_count", `Int 1);
      ("agent_core_turn_ordinal", `Int agent_core_turn_ordinal);
      ("usage_reported", `Bool true);
      ("telemetry_reported", `Bool true);
      ("tokens_per_second", `Float 10.0);
      ("request_latency_ms", `Int 500);
      ("input_tokens", `Int input_tokens);
      ("output_tokens", `Int 50);
      ("cache_read_tokens", `Int cache_read);
      ("reasoning_tokens", `Int 0);
      ("cost_usd", `Float 0.01);
    ]);
  ]

let bucket_models = function
  | Ok (models, _diagnostics) -> models
  | Error error ->
    failf "metrics read failed: %s" (M.read_error_to_string error)

let test_buckets_empty_dir () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let result =
      M.aggregate_buckets ~base_path:dir ~window_min:60 ~bucket_min:5
      |> bucket_models
    in
    check int "empty → no models" 0 (List.length result))

let test_buckets_single_bucket () =
  let dir = test_dir () in
  let path = make_keeper_dir dir "single_bucket" in
  let now = recent_hour_bucket_timestamp () in
  write_decisions path [
    success_entry ~model:"claude" ~ts:now ();
    success_entry ~model:"claude" ~ts:(now -. 30.0) ();
  ];
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let result =
      M.aggregate_buckets ~base_path:dir ~window_min:60 ~bucket_min:60
      |> bucket_models
    in
    check int "one model" 1 (List.length result);
    let m = List.hd result in
    check string "model_id" "claude" m.mb_model_id;
    check int "one bucket (60min window, 60min bucket)" 1 (List.length m.mb_buckets))

let test_cost_totals_require_complete_coverage () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let path = make_keeper_dir dir "cost_coverage" in
    let now = recent_hour_bucket_timestamp () in
    let without_cost = function
      | `Assoc fields ->
        `Assoc (List.map (function
          | "telemetry", `Assoc telemetry ->
            "telemetry", `Assoc (List.remove_assoc "cost_usd" telemetry)
          | field -> field) fields)
      | other -> other
    in
    let failed = function
      | `Assoc fields ->
        let fields =
          List.map (function
            | "telemetry", `Assoc telemetry ->
              "telemetry", `Assoc
                (List.map (function
                   | "outcome", _ -> "outcome", `String "error"
                   | field -> field)
                   telemetry)
            | field -> field) fields
        in
        `Assoc
          (("provider_context",
            provider_context_json ~runtime_id:"coverage"
              ~answerer:(`Answered "coverage"))
           :: fields)
      | other -> other
    in
    let write entries = write_decisions path entries in
    let stats () = compute ~base_path:dir ~window_minutes:60 |> fun agg -> List.hd agg.models in
    let bucket () =
      let models =
        M.aggregate_buckets ~base_path:dir ~window_min:60 ~bucket_min:60 |> bucket_models
      in
      (List.hd models).mb_buckets |> List.hd
    in
    write [
      success_entry ~model:"coverage" ~ts:now ~cost_usd:0.03 ();
      success_entry ~model:"coverage" ~ts:(now -. 1.) () |> without_cost;
    ];
    check (option (float 0.001)) "model partial cost is unknown" None (stats ()).total_cost_usd;
    check (option (float 0.001)) "bucket partial cost is unknown" None (bucket ()).b_total_cost_usd;
    write [
      success_entry ~model:"coverage (runtime)" ~ts:now ~cost_usd:0.03 ();
      success_entry ~model:"coverage (runtime)" ~ts:(now -. 1.) () |> without_cost |> failed;
    ];
    check (option (float 0.001)) "unreported failed cost does not erase known model cost" (Some 0.03)
      (stats ()).total_cost_usd;
    check (option (float 0.001)) "the bucket reads an unreported failed cost as the model does"
      (Some 0.03) (bucket ()).b_total_cost_usd;
    let charged_failure =
      success_entry ~model:"coverage (runtime)" ~ts:(now -. 1.) ~cost_usd:0.02 () |> failed
    in
    write [success_entry ~model:"coverage (runtime)" ~ts:now ~cost_usd:0.03 (); charged_failure];
    check (option (float 0.001)) "the mixed model includes the failed charge" (Some 0.05)
      (stats ()).total_cost_usd;
    write [charged_failure];
    let aggregate = compute ~base_path:dir ~window_minutes:60 in
    let failed_stats = List.hd aggregate.models in
    check int "the charged failed-only model has no successes" 0 failed_stats.success_count;
    check (option (float 0.001)) "the failed-only model reports the charge" (Some 0.02)
      failed_stats.total_cost_usd;
    let model_json = Yojson.Safe.Util.(M.to_json aggregate |> member "models" |> to_list |> List.hd) in
    check (float 0.001) "the metrics response carries the charge" 0.02
      Yojson.Safe.Util.(member "total_cost_usd" model_json |> to_float);
    write [
      success_entry ~model:"coverage" ~ts:now ~cost_usd:0.01 ();
      success_entry ~model:"coverage" ~ts:(now -. 1.) ~cost_usd:0.02 ();
    ];
    check (option (float 0.001)) "complete model sum" (Some 0.03) (stats ()).total_cost_usd;
    check (option (float 0.001)) "complete bucket sum" (Some 0.03) (bucket ()).b_total_cost_usd;
    write [
      success_entry ~model:"coverage" ~ts:now ~cost_usd:0. ();
      success_entry ~model:"coverage" ~ts:(now -. 1.) ~cost_usd:0. ();
    ];
    check (option (float 0.)) "reported zero model total remains known" (Some 0.)
      (stats ()).total_cost_usd;
    check (option (float 0.)) "reported zero bucket total remains known" (Some 0.)
      (bucket ()).b_total_cost_usd)

let test_buckets_sparse () =
  let dir = test_dir () in
  let path = make_keeper_dir dir "sparse" in
  let now = now_unix () in
  write_decisions path [
    success_entry ~model:"model-b" ~ts:now ();
    success_entry ~model:"model-b" ~ts:(now -. 600.0) ();
  ];
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let result =
      M.aggregate_buckets ~base_path:dir ~window_min:60 ~bucket_min:5
      |> bucket_models
    in
    check int "one model" 1 (List.length result);
    let m = List.hd result in
    check bool "sparse → 2 distinct buckets (10min apart, 5min width)"
      true (List.length m.mb_buckets >= 2))

let test_buckets_cache_hit_ratio_uses_inclusive_input () =
  List.iter (fun (input_tokens, cache_read, expected_ratio, expected_paired) ->
    let dir = test_dir () in
    let path = make_keeper_dir dir "cache_ratio" in
    write_decisions path [
      success_entry_with_cache ~model:"kimi-k2.6" ~ts:(now_unix ())
        ~input_tokens ~cache_read ();
    ];
    Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
      let result =
        M.aggregate_buckets ~base_path:dir ~window_min:60 ~bucket_min:60
        |> bucket_models
      in
      let bucket = (List.hd result).mb_buckets |> List.hd in
      check (option (float 0.001)) "cached input is part of reported input"
        expected_ratio bucket.b_cache_hit_ratio;
      let paired = Option.map (fun (value : M.cached_input) ->
        value.ci_input_tokens, value.ci_cache_read_tokens, value.ci_sample_count)
        bucket.b_cached_input in
      check (option (triple int int int)) "bucket retains paired totals"
        expected_paired paired))
    [ 1000, 900, Some 0.9, Some (1000, 900, 1)
    ; 1000, 0, Some 0.0, Some (1000, 0, 1)
    ; 0, 0, None, None ]

let test_paired_cache_aggregate_excludes_missing_reports () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let path = make_keeper_dir dir "paired_cache" in
    let now = now_unix () in
    let without_field field = function
      | `Assoc fields -> `Assoc (List.map (function
          | "telemetry", `Assoc telemetry ->
            "telemetry", `Assoc (List.remove_assoc field telemetry)
          | other -> other) fields)
      | other -> other in
    write_decisions path [
      success_entry ~model:"paired" ~ts:now ~input_tokens:1000 ~cache_read_tokens:900 ();
      success_entry ~model:"paired" ~ts:(now -. 1.) ~input_tokens:1000 ()
        |> without_field "cache_read_tokens";
      success_entry ~model:"paired" ~ts:(now -. 2.) ~cache_read_tokens:50 ()
        |> without_field "input_tokens";
    ];
    let aggregate = compute_with_buckets ~base_path:dir ~window_minutes:60 ~bucket_minutes:60 in
    let stats = List.hd aggregate.models in
    check (option int) "standalone input total" (Some 2000) stats.total_input_tokens;
    check (option int) "standalone cache total" (Some 950) stats.total_cache_read_tokens;
    (match stats.cached_input with
     | None -> fail "paired report missing"
     | Some paired ->
       check int "paired input" 1000 paired.ci_input_tokens;
       check int "paired cache" 900 paired.ci_cache_read_tokens;
       check int "paired sample count" 1 paired.ci_sample_count);
    (match (List.hd stats.buckets).b_cached_input with
     | None -> fail "bucket paired report missing"
     | Some paired ->
       check int "bucket paired input" 1000 paired.ci_input_tokens;
       check int "bucket paired cache" 900 paired.ci_cache_read_tokens;
       check int "bucket paired sample count" 1 paired.ci_sample_count);
    let open Yojson.Safe.Util in
    let model_json = M.to_json aggregate |> member "models" |> to_list |> List.hd in
    let paired_json = model_json |> member "cached_input" in
    check int "JSON paired input" 1000 (paired_json |> member "input_tokens" |> to_int);
    check int "JSON paired cache" 900 (paired_json |> member "cache_read_tokens" |> to_int);
    check int "JSON sample coverage" 1 (paired_json |> member "sample_count" |> to_int);
    let bucket_paired_json = model_json |> member "buckets" |> to_list |> List.hd |> member "cached_input" in
    check int "JSON bucket paired input" 1000 (bucket_paired_json |> member "input_tokens" |> to_int);
    check int "JSON bucket paired cache" 900 (bucket_paired_json |> member "cache_read_tokens" |> to_int);
    check int "JSON bucket sample coverage" 1 (bucket_paired_json |> member "sample_count" |> to_int))

let test_buckets_with_compute () =
  let dir = test_dir () in
  let path = make_keeper_dir dir "bucketed_compute" in
  let now = now_unix () in
  write_decisions path [
    success_entry ~model:"model-x" ~ts:now ();
  ];
  Fun.protect ~finally:(fun () -> cleanup_dir dir) (fun () ->
    let agg = compute_with_buckets ~base_path:dir ~window_minutes:60 ~bucket_minutes:5 in
    check int "bucket_minutes populated" 5 agg.bucket_minutes;
    let m = List.hd agg.models in
    check bool "model_stats.buckets non-empty" true (List.length m.buckets > 0);
    let b = List.hd m.buckets in
    check int "bucket entry_count" 1 b.b_entry_count)

(* ── Hand-built aggregate fixtures ────────────── *)

(* Built by hand instead of going through [M.compute] so the assertions
   below do not depend on the jsonl parser, and stay robust to future
   changes in the decisions.jsonl shape. *)

let zero_model_stats (model_id : string) ~entry_count
    : M.model_stats =
  {
    model_id;
    entry_count;
    avg_tok_per_sec = None;
    p50_tok_per_sec = None;
    p95_tok_per_sec = None;
    prompt_avg_tok_per_sec = None;
    prompt_p50_tok_per_sec = None;
    prompt_p95_tok_per_sec = None;
    hw_decode_avg_tok_per_sec = None;
    hw_decode_p50_tok_per_sec = None;
    hw_decode_p95_tok_per_sec = None;
    max_peak_memory_gb = None;
    thinking_fraction = None;
    avg_latency_ms = None;
    p50_latency_ms = None;
    p95_latency_ms = None;
    total_input_tokens = None;
    total_output_tokens = None;
    total_cache_read_tokens = None;
    cached_input = None;
    total_cache_creation_tokens = None;
    total_reasoning_tokens = None;
    usage_sample_count = entry_count;
    telemetry_sample_count = entry_count;
    usage_missing_count = 0;
    telemetry_missing_count = 0;
    coverage_status = M.Coverage_full;
    primary_coverage_stage = None;
    primary_coverage_reason = None;
    coverage_reason_counts = [];
    success_count = entry_count;
    error_count = 0;
    total_cost_usd = None;
    avg_tool_calls_per_turn = 0.0;
    total_tool_calls = 0;
    top_tools = [];
    recent_entries = [];
    buckets = [];
  }

let successful_cost_read : M.cost_read_result =
  Ok
    { malformed_rows = 0
    ; schema_violation_rows = 0
    ; identity_conflict_rows = 0
    }

let test_prompt_feedback_empty_aggregate () =
  let agg : M.aggregate =
    { window_minutes = 60
    ; bucket_minutes = 0
    ; models = []
    ; total_entries = 0
    ; total_error_entries = 0
    ; latency_buckets = []
    ; cost_read = successful_cost_read
    }
  in
  check string "empty aggregate renders empty prompt block" ""
    (M.render_keeper_prompt_feedback agg)

let test_prompt_feedback_redacts_provider_model_identity () =
  let raw_model = "openrouter:secret-model" in
  let lane = runtime_lane_label_for_test raw_model in
  let stats =
    { (zero_model_stats raw_model ~entry_count:10)
      with success_count = 7
         ; error_count = 3
         ; p95_latency_ms = Some 130_000.0
         ; avg_tok_per_sec = Some 12.5
         ; total_input_tokens = Some 1000
         ; total_output_tokens = Some 250
         ; usage_missing_count = 1
         ; telemetry_missing_count = 1
         ; coverage_status = M.Coverage_partial
    }
  in
  let agg : M.aggregate =
    { window_minutes = 120
    ; bucket_minutes = 0
    ; models = [ stats ]
    ; total_entries = 10
    ; total_error_entries = 3
    ; latency_buckets = []
    ; cost_read = successful_cost_read
    }
  in
  let text = M.render_keeper_prompt_feedback agg in
  check bool "contains redacted lane label" true (String_util.contains_substring text lane);
  check bool "contains total turns" true (String_util.contains_substring text "total_turns=10");
  check bool "contains error rate" true (String_util.contains_substring text "error_rate=30.0%");
  check bool "contains coverage" true (String_util.contains_substring text "coverage=partial");
  check bool "does not expose provider" false (String_util.contains_substring text "openrouter");
  check bool "does not expose raw model" false (String_util.contains_substring text "secret-model")

let test_prompt_feedback_is_cost_independent () =
  let render total_cost_usd =
    let stats =
      { (zero_model_stats "runtime:test" ~entry_count:1) with
        total_cost_usd
      }
    in
    M.render_keeper_prompt_feedback
      { window_minutes = 30
      ; bucket_minutes = 0
      ; models = [ stats ]
      ; total_entries = 1
      ; total_error_entries = 0
      ; latency_buckets = []
      ; cost_read = successful_cost_read
      }
  in
  let baseline = render None in
  List.iter
    (fun total_cost_usd ->
       check string "cost does not alter planning feedback" baseline
         (render total_cost_usd))
    [ Some 0.0; Some 1234.5678 ];
  List.iter
    (fun forbidden ->
       check bool ("planning feedback excludes " ^ forbidden) false
         (String_util.contains_substring baseline forbidden))
    [ "cost="; "cost_usd"; "$" ]

let test_usage_signal_uses_tokens_not_cost () =
  let entry : Model_inference_metrics_entry.raw_entry =
    { model = "runtime"
    ; executed_runtime_id = None
    ; inference_key = None
    ; ledger_row = Model_inference_metrics_entry.Own_ledger_row
    ; ts_unix = 0.0
    ; outcome = Keeper_decision_outcome.Success
    ; stop_reason = None
    ; turn_lane = None
    ; tok_per_sec = None
    ; prompt_tok_per_sec = None
    ; hw_decode_tok_per_sec = None
    ; peak_memory_gb = None
    ; thinking_enabled = None
    ; latency_ms = None
    ; input_tokens = None
    ; output_tokens = None
    ; cache_read_tokens = None
    ; cache_creation_tokens = None
    ; reasoning_tokens = None
    ; cost_usd = Some 12.34
    ; tool_call_count = 0
    ; tools_used = []
    ; usage_reported = None
    ; telemetry_reported = None
    ; usage_trust = None
    ; usage_anomaly_reasons = []
    ; coverage_reason = None
    ; coverage_stage = None
    ; streaming_ttfrc_ms = None
    ; streaming_inter_chunk_count = None
    ; streaming_inter_chunk_avg_ms = None
    }
  in
  check bool "billing alone is not usage evidence" false
    (Model_inference_metrics_reader.usage_signal_present entry);
  let cache_creation_only =
    { entry with cost_usd = None; cache_creation_tokens = Some 1 }
  in
  check bool "cache creation is usage evidence" true
    (Model_inference_metrics_reader.usage_signal_present cache_creation_only)

(* ── Runner ──────────────────────────────────────── *)

let test_runtime_history_keeps_account_attribution () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "runtime-history" in
    let now = now_unix () in
    let observed runtime json = match json with
      | `Assoc fields -> `Assoc (("provider_context", `Assoc [
          "runtime_id", `String "shared-lane";
          "executed_runtime_id", `String runtime]) :: fields)
      | _ -> fail "fixture is not an object" in
    write_decisions path [
      observed "account-one.model" (success_entry ~model:"same-api-model" ~ts:(now -. 10.)
        ~identity_seed:"first-account" ~input_tokens:100 ~cache_read_tokens:25 ());
      observed "account-two.model" (success_entry ~model:"same-api-model" ~ts:(now -. 5.)
        ~identity_seed:"second-account" ~input_tokens:200 ~cache_read_tokens:100 ());
      success_entry ~model:"same-api-model" ~ts:(now -. 2.) ~input_tokens:9000 ();
      observed "account-one.model" (success_entry ~model:"same-api-model" ~ts:(now -. 90000.) ())
    ];
    (* Each account's turn has its own ledger row: a decision without one adds
       no usage (test_runtime_history_counts_every_reading). *)
    write_costs base [
      cost_entry ~model:"cost-model-name" ~ts:(now -. 10.)
        ~identity_seed:"first-account" ~input_tokens:999 ();
      cost_entry ~model:"cost-model-name" ~ts:(now -. 5.)
        ~identity_seed:"second-account" ~input_tokens:999 ();
    ];
    let open Yojson.Safe.Util in
    let json = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    let runtimes = json |> member "runtimes" |> to_list in
    check int "two account rows, no API-name join" 2 (List.length runtimes);
    check int "unattributed decision remains explicit" 1 (json |> member "unattributed_entries" |> to_int);
    let row id = List.find (fun json -> json |> member "runtime_id" = `String id) runtimes in
    let one = row "account-one.model" and two = row "account-two.model" in
    check int "exact cost merge preserves executed identity and one sample" 1 (one |> member "entry_count" |> to_int);
    check int "paired usage uses normalized decision" 100 (one |> member "cached_input" |> member "input_tokens" |> to_int);
    check int "account one cache only" 25 (one |> member "cached_input" |> member "cache_read_tokens" |> to_int);
    check int "account two cache only" 100 (two |> member "cached_input" |> member "cache_read_tokens" |> to_int);
    check (float 0.001) "recent success belongs to selected account"
      (floor (now -. 10.)) (one |> member "recent_entries" |> to_list |> List.hd |> member "ts_unix" |> to_float))

let test_runtime_history_unreadable_decision_file () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let good = make_keeper_dir base "readable-history" in
    let broken = make_keeper_dir base "unreadable-history" in
    let row = success_entry ~model:"model" ~ts:(now_unix ()) () in
    let row = match row with
      | `Assoc fields -> `Assoc (("provider_context", `Assoc [
          "executed_runtime_id", `String "account.model"]) :: fields)
      | _ -> fail "fixture is not an object" in
    write_decisions good [row];
    (* A directory where a JSONL file was expected reliably fails the read,
       including under root; chmod-based fixtures can silently remain readable. *)
    Unix.mkdir broken 0o700;
    let open Yojson.Safe.Util in
    let failed = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check string "one unreadable file prevents a complete history" "unavailable"
      (failed |> member "state" |> to_string);
    check string "file failure has a typed cause" "files_unreadable"
      (failed |> member "decision_read" |> member "cause" |> to_string);
    check int "unreadable file counted" 1
      (failed |> member "decision_read" |> member "unreadable_files" |> to_int);
    check bool "partial samples never look like complete runtime totals" true
      (failed |> member "runtimes" = `Null);
    Unix.rmdir broken;
    let recovered = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check string "a subsequent successful read recovers" "ready"
      (recovered |> member "state" |> to_string);
    check int "readable account is counted after recovery" 1
      (recovered |> member "runtimes" |> to_list |> List.hd |> member "success_count" |> to_int))

let test_runtime_history_dangling_decision_file () =
  let base = test_dir () in
  let broken = make_keeper_dir base "dangling-history" in
  Fun.protect ~finally:(fun () ->
    (try Unix.unlink broken with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
    cleanup_dir base) (fun () ->
    Unix.symlink (Filename.concat base "missing-target") broken;
    let open Yojson.Safe.Util in
    let check_failed () =
      let failed = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
      check string "enumerated broken link is not an empty readable file" "unavailable"
        (failed |> member "state" |> to_string);
      check string "broken link reports file failure" "files_unreadable"
        (failed |> member "decision_read" |> member "cause" |> to_string);
      check int "broken link is counted" 1
        (failed |> member "decision_read" |> member "unreadable_files" |> to_int) in
    check_failed ();
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:Fs_compat.clear_fs check_failed);
    Unix.unlink broken;
    let recovered = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check string "removed broken entry leaves a genuinely empty store" "ready"
      (recovered |> member "state" |> to_string))

let test_runtime_history_invalid_decision_rows () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "invalid-history" in
    let now = now_unix () in
    let valid = success_entry ~model:"model" ~ts:now () in
    let schema_invalid = `Assoc ["ts_unix", `Float now; "telemetry", `Assoc []] in
    let ignored = [`Assoc ["ts_unix", `Float (now -. 172800.); "telemetry", `Assoc []];
      `Assoc ["ts_unix", `Float now; "event", `String "keeper_started"]] in
    let member = Yojson.Safe.Util.member
    and to_string = Yojson.Safe.Util.to_string
    and to_int = Yojson.Safe.Util.to_int in
    let read () = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    write_decisions path (valid :: ignored);
    check string "outside-window and valid non-inference rows do not degrade history"
      "ready" (read () |> member "state" |> to_string);
    let malformed = "{broken json\n" in
    List.iter (fun (rows, raw, malformed_count, invalid_count) ->
      write_decisions path rows;
      Out_channel.with_open_gen [Open_append; Open_binary] 0o600 path (fun channel ->
        output_string channel raw);
      let history = read () in
      check string "dropped decision evidence cannot confirm complete history"
        "unavailable" (history |> member "state" |> to_string);
      let diagnostics = history |> member "decision_read" in
      check string "dropped rows have a typed cause" "rows_invalid"
        (diagnostics |> member "cause" |> to_string);
      check int "malformed rows counted" malformed_count
        (diagnostics |> member "malformed_rows" |> to_int);
      check int "schema-invalid rows counted" invalid_count
        (diagnostics |> member "schema_violation_rows" |> to_int);
      check bool "partial totals are not exposed as authoritative" true
        (history |> member "runtimes" = `Null))
      [[], malformed, 1, 0; [schema_invalid], "", 0, 1;
       valid :: schema_invalid :: ignored, malformed, 1, 1];
    write_decisions path [valid];
    check string "repair restores readable history" "ready"
      (read () |> member "state" |> to_string))

let test_runtime_history_directory_read_failure () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let open Yojson.Safe.Util in
    let empty = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check string "missing store is genuinely empty" "ready" (empty |> member "state" |> to_string);
    let directory = Filename.dirname (make_keeper_dir base "unused") in
    Unix.rmdir directory;
    write_decisions directory [];
    let failed = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check string "unreadable directory is not empty history" "unavailable" (failed |> member "state" |> to_string);
    check string "directory failure has a typed cause" "directory_unavailable"
      (failed |> member "decision_read" |> member "cause" |> to_string))

let require_decision_failure expected result =
  match result with
  | Error (M.Decisions_unavailable failure) ->
      check bool "typed decision failure propagates" true (failure = expected)
  | Error error -> fail ("wrong read failure: " ^ M.read_error_to_string error)
  | Ok _ -> fail "partial metrics must not be published as a successful read"

let check_projection_failures base expected =
  require_decision_failure expected (M.compute ~base_path:base ~window_minutes:60);
  require_decision_failure expected
    (M.compute_with_buckets ~base_path:base ~window_minutes:60 ~bucket_minutes:5);
  require_decision_failure expected
    (M.aggregate_buckets ~base_path:base ~window_min:60 ~bucket_min:5);
  require_decision_failure expected
    (M.compute_cost_latency_json ~base_path:base ~window_minutes:60)

let test_existing_projections_refuse_partial_decisions () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "history" in
    let now = now_unix () in
    write_decisions path [success_entry ~model:"decision" ~ts:(now -. 10.) ()];
    write_costs base [cost_entry ~model:"unpaired-cost" ~ts:(now -. 5.) ()];
    check int "initial complete read includes both sources" 2
      (compute ~base_path:base ~window_minutes:60).total_entries;
    let broken = make_keeper_dir base "unreadable" in
    Unix.mkdir broken 0o700;
    check_projection_failures base (M.Decision_files_unreadable 1);
    Unix.rmdir broken;
    append_raw_line path "{malformed";
    check_projection_failures base (M.Decision_rows_invalid {malformed_rows=1; schema_violation_rows=0});
    let directory = Filename.dirname path in
    Unix.rename directory (directory ^ ".saved");
    write_decisions directory [];
    check_projection_failures base M.Decision_directory_unavailable)

let test_metrics_cache_retains_last_good () =
  Eio_main.run (fun _env ->
    let module Cache = Server_dashboard_json_cache in
    let base = test_dir () in
    Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
      let path = make_keeper_dir base "cached" in
      write_decisions path [success_entry ~model:"decision" ~ts:(now_unix ()) ()];
      let cache = Cache.create () and clock = ref 100. in
      let read () = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () -> !clock) ~sync_first:true ~sw
          ~cache ~key:"test" ~placeholder:(`Assoc ["state", `String "loading"])
          ~compute:(fun () -> M.compute ~base_path:base ~window_minutes:60
            |> Result.map M.to_json |> Result.map_error M.read_error_to_string)) in
      let member = Yojson.Safe.Util.member
      and to_int = Yojson.Safe.Util.to_int
      and to_string = Yojson.Safe.Util.to_string in
      (* `open` would shadow the local `path` binding with Yojson.Safe.Util.path. *)
      let first = read () in
      check int "complete initial cache" 1 (first |> member "total_entries" |> to_int);
      let broken = make_keeper_dir base "unreadable" in
      Unix.mkdir broken 0o700;
      clock := 200.;
      ignore (read () : Yojson.Safe.t);
      let failed = read () in
      check int "refresh failure retains previous metrics" 1 (failed |> member "total_entries" |> to_int);
      check bool "refresh failure is visible beside stale data" true
        (failed |> member "cache" |> member "last_error" <> `Null);
      check string "failed refresh never renews freshness" "stale_refreshing"
        (failed |> member "cache" |> member "state" |> to_string);
      Unix.rmdir broken;
      write_decisions path [];
      clock := 300.;
      ignore (read () : Yojson.Safe.t);
      let recovered = read () in
      check int "successful refresh replaces stale metrics" 0 (recovered |> member "total_entries" |> to_int);
      check bool "recovery clears the failure" true
        (recovered |> member "cache" |> member "last_error" = `Null)))

(* The cold fill is the read the request waits on; the
   refresh forked for a stale entry is not, so it must not take the read
   pool. No pool is set here, so compute runs inline and sees its lane. *)
let test_metrics_cache_refresh_runs_as_background () =
  Eio_main.run (fun _env ->
    let module Cache = Server_dashboard_json_cache in
    let cache = Cache.create () and clock = ref 100. and lanes = ref [] in
    let compute () = lanes := Pool_lane.current () :: !lanes; Ok (`Assoc []) in
    let read () = Eio.Switch.run (fun sw -> Pool_lane.with_read (fun () ->
      Cache.read_result ~now:(fun () -> !clock) ~sync_first:true ~sw
        ~cache ~key:"lane" ~placeholder:(`Assoc ["state", `String "loading"]) ~compute)) in
    ignore (read () : Yojson.Safe.t);
    clock := 200.;
    ignore (read () : Yojson.Safe.t);
    check (list string) "cold fill reads, stale refresh is background"
      ["read"; "background"] (List.rev_map Pool_lane.to_string !lanes))

let test_metrics_cache_cancelled_cold_fill_recovers () =
  Eio_main.run (fun _env ->
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      let module Cache = Server_dashboard_json_cache in
      let cache = Cache.create () in
      let placeholder = `Assoc ["state", `String "loading"] in
      let entered, signal_entered = Eio.Promise.create () in
      let blocked, _ = Eio.Promise.create () in
      let cancellation_seen = ref false and computes = ref 0 in
      let outcome =
        Eio.Fiber.first
          (fun () -> Eio.Switch.run (fun sw ->
            try
              ignore (Cache.read_result ~now:(fun () -> 100.) ~sync_first:true
                ~sw ~cache ~key:"cancelled-cold" ~placeholder
                ~compute:(fun () ->
                  incr computes;
                  Eio.Promise.resolve signal_entered ();
                  Eio.Promise.await blocked) : Yojson.Safe.t);
              `Returned
            with Eio.Cancel.Cancelled _ as exn ->
              cancellation_seen := true;
              raise exn))
          (fun () -> Eio.Promise.await entered; `Cancelled_request)
      in
      (match outcome with
       | `Cancelled_request -> ()
       | `Returned -> fail "cold compute returned before cancellation");
      check bool "cached cold fill propagates request cancellation" true !cancellation_seen;
      let recovered = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () -> 100.) ~sync_first:true ~sw ~cache
          ~key:"cancelled-cold" ~placeholder
          ~compute:(fun () -> incr computes; Ok (`Assoc ["measurement", `Int 2]))) in
      let open Yojson.Safe.Util in
      check int "same key computes again after cancellation" 2 !computes;
      check int "recovery publishes the new measurement" 2
        (recovered |> member "measurement" |> to_int);
      check string "recovery is fresh" "fresh"
        (recovered |> member "cache" |> member "state" |> to_string);
      check bool "cancellation is not cached as a refresh failure" true
        (recovered |> member "cache" |> member "last_error" = `Null)))

let test_metrics_cache_cancelled_switch_does_not_reserve_refresh () =
  Eio_main.run (fun _env ->
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      let module Cache = Server_dashboard_json_cache in
      let cache = Cache.create () in
      let placeholder = `Assoc ["state", `String "loading"] in
      let cancellation_seen = ref false and computes = ref 0 in
      let exception Cancel_metrics_scope in
      (try
         Eio.Switch.run (fun sw ->
           Eio.Switch.fail sw Cancel_metrics_scope;
           (* Protect the caller so refusal must inspect the supplied switch,
              rather than rely on an incidental cancellation point. *)
           Eio.Cancel.protect (fun () ->
             try
               ignore (Cache.read_result ~now:(fun () -> 100.) ~sync_first:false
                 ~sw ~cache ~key:"cancelled-switch" ~placeholder
                 ~compute:(fun () -> incr computes; Ok (`Assoc [])) : Yojson.Safe.t)
             with Eio.Cancel.Cancelled _ -> cancellation_seen := true));
         fail "the failed refresh scope returned"
       with Cancel_metrics_scope -> ());
      check bool "an already-cancelled refresh switch is refused" true !cancellation_seen;
      check int "no compute was started on the cancelled switch" 0 !computes;
      let recovered = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () -> 100.) ~sync_first:true ~sw ~cache
          ~key:"cancelled-switch" ~placeholder
          ~compute:(fun () -> incr computes; Ok (`Assoc ["measurement", `Int 1]))) in
      let open Yojson.Safe.Util in
      check int "a live scope can acquire the same cache key" 1 !computes;
      check int "the live scope publishes its measurement" 1
        (recovered |> member "measurement" |> to_int);
      check string "the rejected reservation leaves no warming tombstone" "fresh"
        (recovered |> member "cache" |> member "state" |> to_string)))

let test_metrics_cache_cancelled_admission_preserves_oldest () =
  Eio_main.run (fun _env ->
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      let module Cache = Server_dashboard_json_cache in
      let cache = Cache.create () in
      let placeholder = `Assoc ["state", `String "loading"] in
      let open Yojson.Safe.Util in
      Eio.Switch.run (fun sw ->
        ignore (Cache.read_result ~now:(fun () -> 100.) ~sync_first:true
          ~sw ~cache ~key:"oldest-retained" ~placeholder
          ~compute:(fun () -> Ok (`Assoc ["measurement", `Int 1])) : Yojson.Safe.t);
        (* This fills the public capacity exactly. The retained key has a
           uniquely older successful timestamp, so a new admission would
           evict it without depending on equal-age hash-table ordering. *)
        for index = 1 to Cache.max_entries - 1 do
          ignore (Cache.read_result ~now:(fun () -> 101.) ~sync_first:true
            ~sw ~cache ~key:(Printf.sprintf "admission-fill-%d" index)
            ~placeholder
            ~compute:(fun () -> Ok (`Assoc ["entry", `Int index])) : Yojson.Safe.t)
        done);
      let cancellation_seen = ref false and computes = ref 0 in
      let exception Cancel_admission_scope in
      (try
         Eio.Switch.run (fun sw ->
           (* The clock cancels after the read's initial switch check.
              Protect this caller so refusal must inspect the supplied
              switch before cache admission, rather than wait for a yield. *)
           Eio.Cancel.protect (fun () ->
             try
               ignore (Cache.read_result
                 ~now:(fun () -> Eio.Switch.fail sw Cancel_admission_scope; 102.)
                 ~sync_first:false ~sw ~cache ~key:"cancelled-admission"
                 ~placeholder
                 ~compute:(fun () -> incr computes; Ok (`Assoc [])) : Yojson.Safe.t)
             with Eio.Cancel.Cancelled _ -> cancellation_seen := true));
         fail "the cancelled admission scope returned"
       with Cancel_admission_scope -> ());
      check bool "cancellation after the clock is propagated" true !cancellation_seen;
      check int "cancelled admission starts no compute" 0 !computes;
      let retained = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () -> 102.) ~sync_first:true ~sw ~cache
          ~key:"oldest-retained" ~placeholder
          ~compute:(fun () -> fail "cancelled admission evicted retained data")) in
      check int "cancelled admission retains the oldest measurement" 1
        (retained |> member "measurement" |> to_int);
      check string "the retained measurement remains fresh" "fresh"
        (retained |> member "cache" |> member "state" |> to_string);
      let recovered = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () -> 102.) ~sync_first:true ~sw ~cache
          ~key:"cancelled-admission" ~placeholder
          ~compute:(fun () -> incr computes; Ok (`Assoc ["measurement", `Int 2]))) in
      check int "a live scope acquires the refused key" 1 !computes;
      check int "the live scope publishes the new measurement" 2
        (recovered |> member "measurement" |> to_int);
      check string "the refused key leaves no warming reservation" "fresh"
        (recovered |> member "cache" |> member "state" |> to_string)))


let test_metrics_cache_eviction_ignores_late_refresh () =
  Eio_main.run (fun _env ->
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      let module Cache = Server_dashboard_json_cache in
      let cache = Cache.create () in
      let placeholder = `Assoc ["state", `String "loading"] in
      let entered, signal_entered = Eio.Promise.create () in
      let release_old, finish_old = Eio.Promise.create () in
      let read ~sw ~sync_first ~key ~compute =
        Cache.read_result ~now:(fun () -> 100.) ~sync_first ~sw ~cache ~key
          ~placeholder ~compute
      in
      let open Yojson.Safe.Util in
      Eio.Switch.run (fun sw ->
        let first = read ~sw ~sync_first:false ~key:"evicted-owner"
          ~compute:(fun () ->
            Eio.Promise.resolve signal_entered ();
            Eio.Promise.await release_old;
            Ok (`Assoc ["measurement", `Int 1])) in
        check string "the original async fill starts cold" "warming"
          (first |> member "cache" |> member "state" |> to_string);
        Eio.Promise.await entered;
        (* The held cold entry has never been refreshed. Every completed fill
           has a newer timestamp, so the capacity boundary evicts that entry
           without relying on hash-table order among equal timestamps. *)
        for index = 1 to Cache.max_entries do
          ignore (read ~sw ~sync_first:true
            ~key:(Printf.sprintf "eviction-fill-%d" index)
            ~compute:(fun () -> Ok (`Assoc ["entry", `Int index])) : Yojson.Safe.t)
        done;
        let replacement = read ~sw ~sync_first:true ~key:"evicted-owner"
          ~compute:(fun () -> Ok (`Assoc ["measurement", `Int 2])) in
        check int "the evicted key admits a replacement fill" 2
          (replacement |> member "measurement" |> to_int);
        Eio.Promise.resolve finish_old ());
      (* The owning switch waits for the released old worker to finish, so
         this read observes its completed settlement rather than its compute. *)
      let after = Eio.Switch.run (fun sw ->
        read ~sw ~sync_first:true ~key:"evicted-owner"
          ~compute:(fun () -> fail "late refresh removed the fresh replacement")) in
      check int "late completion cannot overwrite the replacement incarnation" 2
        (after |> member "measurement" |> to_int);
      check string "the replacement remains fresh" "fresh"
        (after |> member "cache" |> member "state" |> to_string)))

let test_metrics_cache_sync_cold_failure_and_clock_rollback () =
  Eio_main.run (fun _env ->
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      let module Cache = Server_dashboard_json_cache in
      let cache = Cache.create () in
      let placeholder = `Assoc ["state", `String "loading"] in
      let clock = ref 100. in
      let open Yojson.Safe.Util in
      let cold_failed = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () ->
          let t = !clock in
          clock := t +. 3.;
          t)
          ~sync_first:true ~sw ~cache ~key:"cold-failure-and-rollback"
          ~placeholder
          ~compute:(fun () -> Error "cold-compute-boom")) in
      check string "failed cold fill stays warming" "warming"
        (cold_failed |> member "cache" |> member "state" |> to_string);
      check string "failed cold fill immediately surfaces last_error"
        "cold-compute-boom"
        (cold_failed |> member "cache" |> member "last_error" |> to_string);
      check (float 0.0001) "failed cold fill uses post-compute timestamp"
        103.
        (cold_failed |> member "cache" |> member "generated_at" |> to_float);
      clock := 200.;
      let warm = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () -> !clock) ~sync_first:true ~sw ~cache
          ~key:"cold-failure-and-rollback" ~placeholder
          ~compute:(fun () -> Ok (`Assoc ["measurement", `Int 10]))) in
      check int "subsequent fill succeeds" 10
        (warm |> member "measurement" |> to_int);
      (* Step wall-clock backward below updated_at = 200. *)
      clock := 150.;
      let refreshed = ref 0 in
      let rolled_back = Eio.Switch.run (fun sw ->
        Cache.read_result ~now:(fun () -> !clock) ~sync_first:false ~sw ~cache
          ~key:"cold-failure-and-rollback" ~placeholder
          ~compute:(fun () -> incr refreshed; Ok (`Assoc ["measurement", `Int 11]))) in
      check string "clock rollback triggers stale refresh instead of negative-age fresh"
        "stale_refreshing"
        (rolled_back |> member "cache" |> member "state" |> to_string);
      check (float 0.0001) "clock rollback clamps age_s to 0.0"
        0.0
        (rolled_back |> member "cache" |> member "age_s" |> to_float);
      check int "clock rollback scheduled background refresh" 1 !refreshed))

let test_runtime_history_keeps_non_error_outcomes () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "outcomes" in
    let now = now_unix () in
    let outcomes = ["success"; "checkpoint"; "input_required"] in
    write_decisions path (List.mapi (fun index outcome ->
      match success_entry ~model:"model" ~ts:(now -. float_of_int index) () with
      | `Assoc fields ->
        let telemetry = match List.assoc "telemetry" fields with
          | `Assoc fields -> `Assoc (("outcome", `String outcome) :: List.remove_assoc "outcome" fields)
          | _ -> fail "expected telemetry" in
        `Assoc (("provider_context", `Assoc ["executed_runtime_id", `String "account.model"])
          :: ("telemetry", telemetry) :: List.remove_assoc "telemetry" fields)
      | _ -> fail "expected object") outcomes);
    let open Yojson.Safe.Util in
    let row = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60
      |> member "runtimes" |> to_list |> List.hd in
    check int "all three supported non-error outcomes count" 3 (row |> member "success_count" |> to_int);
    check (list string) "recent records retain yielded outcome identity" outcomes
      (row |> member "recent_entries" |> to_list |> List.map (fun row -> row |> member "outcome" |> to_string)))

(* One ledger row as the Keeper writes it, with the cache reads the
   runtime reported. *)
let ledger_row ~trace_id ~keeper_turn_id ~ordinal ~ts ~input ~output ~cache_read
    usage_projection =
  Cost_ledger.to_json
    ~extra_fields:[ "cache_read_tokens", `Int cache_read ]
    { Cost_ledger.agent = "keeper"
    ; task_id = None
    ; model = "runtime_lane_fixture"
    ; usage =
        Cost_ledger.Usage_reported
          { input_tokens = input; output_tokens = output; cost_usd = 0.0 }
    ; usage_projection
    ; timestamp = iso_of_unix ts
    ; ts_unix = ts
    ; source =
        Cost_ledger.Auto_trajectory
          { trace_id; keeper_turn_id; agent_core_turn_ordinal = ordinal }
    }

let attempt_reading ~run ~lane ~runtime ~reading =
  Cost_ledger.Resolved_attempt_delta
    { routing_run_id = run; lane_attempt_index = lane; runtime_id = runtime
    ; reading_index = reading }

(* A turn first tries one runtime, which fails after one request, then a
   second runtime that answers on its third request. A later turn fails on
   the second runtime after two requests. A third turn answers in one
   request, but its turn row never reached the ledger, so the next execution
   settled that request as a reading. A turn's last request pairs with its
   decision; every other request is a reading of the runtime that sent it.
   The runtime rows add up to the raw provider rows, count three turns, and
   count the third turn's request once. *)
let test_runtime_history_counts_every_reading () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "readings" in
    let now = now_unix () in
    let lane = "agent-core.lane" and fallback = "fallback.lane" in
    let answered = function
      | `Assoc fields -> `Assoc (("provider_context", `Assoc [
          "runtime_id", `String lane;
          "executed_runtime_id", `String lane]) :: fields)
      | _ -> fail "fixture is not an object" in
    let seed = "three-requests" in
    let trace_id, keeper_turn_id, ordinal =
      inference_identity_values ~identity_seed:seed ~model:"unused" ~ts:0. () in
    let ts = now -. 60. in
    let rowless_seed = "turn-row-never-appended" in
    let rowless_trace, rowless_turn, _ =
      inference_identity_values ~identity_seed:rowless_seed ~model:"unused" ~ts:0. () in
    write_decisions path [
      answered (success_entry ~model:"model" ~ts ~identity_seed:seed
        ~input_tokens:1500 ~output_tokens:30 ~cache_read_tokens:1400 ());
      error_entry ~runtime_id:lane ~answerer:(`Answered lane) ~ts:(now -. 30.) ();
      answered (success_entry ~model:"model" ~ts:(now -. 20.) ~identity_seed:rowless_seed
        ~input_tokens:900 ~output_tokens:9 ~cache_read_tokens:600 ()) ];
    (* (runtime, run, lane, reading, turn, input, output, cache read) of
       each request that no decision describes. *)
    let readings = [
      fallback, "run-a", 0, 0, (trace_id, keeper_turn_id), 700, 7, 0;
      lane, "run-a", 1, 0, (trace_id, keeper_turn_id), 1000, 10, 800;
      lane, "run-a", 1, 1, (trace_id, keeper_turn_id), 1200, 20, 1000;
      lane, "run-b", 0, 0, ("trace-failed", 2), 500, 5, 0;
      lane, "run-b", 0, 1, ("trace-failed", 2), 600, 6, 300;
      lane, "run-c", 0, 0, (rowless_trace, rowless_turn), 900, 9, 600 ] in
    let reading_rows = List.map
      (fun (runtime, run, lane_index, reading, (trace_id, keeper_turn_id), input, output,
            cache_read) ->
        ledger_row ~trace_id ~keeper_turn_id ~ordinal:reading ~ts:(now -. 40.)
          ~input ~output ~cache_read
          (attempt_reading ~run ~lane:lane_index ~runtime ~reading)) readings in
    let turn_row =
      ledger_row ~trace_id ~keeper_turn_id ~ordinal ~ts ~input:1500 ~output:30
        ~cache_read:1400 Cost_ledger.Resolved_delta in
    let raw_rows = List.map
      (fun (_, _, _, reading, (trace_id, keeper_turn_id), input, output, cache_read) ->
        ledger_row ~trace_id ~keeper_turn_id ~ordinal:reading ~ts:(now -. 40.)
          ~input ~output ~cache_read
          (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request)) readings
      @ [ ledger_row ~trace_id ~keeper_turn_id ~ordinal ~ts ~input:1500 ~output:30
            ~cache_read:1400 (Cost_ledger.Raw_observation Runtime_usage_scope.Per_request) ] in
    write_costs base (turn_row :: reading_rows @ raw_rows);
    let open Yojson.Safe.Util in
    let json = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    let row id = json |> member "runtimes" |> to_list
      |> List.find (fun row -> row |> member "runtime_id" = `String id) in
    let int_of key row = row |> member key |> to_int in
    let main = row lane and other = row fallback in
    check int "three turns ran on the lane" 3 (int_of "entry_count" main);
    check int "two answered" 2 (int_of "success_count" main);
    check int "one failed" 1 (int_of "error_count" main);
    check int "five readings beside the answers" 5 (int_of "reading_count" main);
    check int "every request's input, once" (1000 + 1200 + 1500 + 500 + 600 + 900)
      (int_of "total_input_tokens" main);
    check int "every request's output, once" (10 + 20 + 30 + 5 + 6 + 9)
      (int_of "total_output_tokens" main);
    check int "every request's cache reads, once" (800 + 1000 + 1400 + 0 + 300 + 600)
      (int_of "total_cache_read_tokens" main);
    check int "cache pairs from every request" 6
      (main |> member "cached_input" |> int_of "sample_count");
    check int "the answers are the recent turns" 2
      (main |> member "recent_entries" |> to_list |> List.length);
    check int "the failed attempt's runtime ran no turn" 0 (int_of "entry_count" other);
    check int "its reading counts for it" 700 (int_of "total_input_tokens" other);
    check int "turns" 3 (int_of "attributed_entries" json);
    check int "readings" 6 (int_of "attributed_readings" json);
    check int "nothing unattributed" 0 (int_of "unattributed_entries" json);
    let raw_input = List.fold_left (fun total row ->
      total + (row |> member "input_tokens" |> to_int)) 0 raw_rows in
    check int "the runtime rows add up to the raw provider rows" raw_input
      (int_of "total_input_tokens" main + int_of "total_input_tokens" other))

(* A turn of three requests settles ten minutes into the last hour: its
   decision, its turn row and its two earlier readings are written then. Two
   readings of another turn were settled an hour before by a later
   execution, with no decision of their own in the window. Each hour's
   bucket holds what settled in it, and the buckets add up to the row. *)
let test_runtime_buckets_hold_what_settled_in_each_hour () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "hourly" in
    let now = now_unix () in
    let hour = Float.of_int 3600 in
    let this_hour = Float.floor (now /. hour) *. hour in
    let settled = this_hour -. hour +. 600. in
    let settled_earlier = this_hour -. (2. *. hour) +. 600. in
    let lane = "agent-core.lane" in
    let answered = function
      | `Assoc fields -> `Assoc (("provider_context", `Assoc [
          "runtime_id", `String lane;
          "executed_runtime_id", `String lane]) :: fields)
      | _ -> fail "fixture is not an object" in
    let seed = "three-requests-in-one-hour" in
    let trace_id, keeper_turn_id, ordinal =
      inference_identity_values ~identity_seed:seed ~model:"unused" ~ts:0. () in
    write_decisions path [
      answered (success_entry ~model:"model" ~ts:settled ~identity_seed:seed
        ~input_tokens:1500 ~output_tokens:30 ~cache_read_tokens:1400 ()) ];
    let reading ~ts ~turn:(trace_id, keeper_turn_id) ~run ~index ~input ~output ~cache_read =
      ledger_row ~trace_id ~keeper_turn_id ~ordinal:index ~ts ~input ~output ~cache_read
        (attempt_reading ~run ~lane:0 ~runtime:lane ~reading:index) in
    write_costs base [
      reading ~ts:settled_earlier ~turn:("trace-settled-later", 7) ~run:"run-b" ~index:0
        ~input:500 ~output:5 ~cache_read:0;
      reading ~ts:settled_earlier ~turn:("trace-settled-later", 7) ~run:"run-b" ~index:1
        ~input:600 ~output:6 ~cache_read:300;
      reading ~ts:settled ~turn:(trace_id, keeper_turn_id) ~run:"run-a" ~index:0
        ~input:1000 ~output:10 ~cache_read:800;
      reading ~ts:settled ~turn:(trace_id, keeper_turn_id) ~run:"run-a" ~index:1
        ~input:1200 ~output:20 ~cache_read:1000;
      ledger_row ~trace_id ~keeper_turn_id ~ordinal ~ts:settled ~input:1500 ~output:30
        ~cache_read:1400 Cost_ledger.Resolved_delta ];
    let open Yojson.Safe.Util in
    let json =
      M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check int "an hour per bucket" 60 (json |> member "bucket_minutes" |> to_int);
    let row = json |> member "runtimes" |> to_list
      |> List.find (fun row -> row |> member "runtime_id" = `String lane) in
    let int_of key bucket = bucket |> member key |> to_int in
    match row |> member "buckets" |> to_list with
    | [ earlier; later ] ->
      check (float 0.) "the earlier bucket starts on its hour" (this_hour -. (2. *. hour))
        (earlier |> member "ts_start" |> to_number);
      check int "no turn settled in the earlier hour" 0 (int_of "entry_count" earlier);
      check int "its readings' input" (500 + 600) (int_of "input_tokens" earlier);
      check int "its readings' output" (5 + 6) (int_of "output_tokens" earlier);
      check int "its readings' cache reads" (0 + 300) (int_of "cache_read_tokens" earlier);
      check bool "readings add no cost" true (earlier |> member "total_cost_usd" = `Null);
      check (float 0.) "the later bucket starts on its hour" (this_hour -. hour)
        (later |> member "ts_start" |> to_number);
      check int "one turn settled in the later hour" 1 (int_of "entry_count" later);
      check int "every request of that turn" (1000 + 1200 + 1500) (int_of "input_tokens" later);
      check int "and their output" (10 + 20 + 30) (int_of "output_tokens" later);
      check int "and their cache reads" (800 + 1000 + 1400) (int_of "cache_read_tokens" later);
      check int "the buckets add up to the row"
        (row |> member "total_input_tokens" |> to_int)
        (int_of "input_tokens" earlier + int_of "input_tokens" later)
    | buckets -> failf "expected two hourly buckets, got %d" (List.length buckets))

let test_decision_outcome_validation () =
  let now = now_unix () in
  let with_telemetry_outcome outcome_field =
    match success_entry ~model:"model" ~ts:now () with
    | `Assoc fields ->
      let telemetry = match List.assoc "telemetry" fields with
        | `Assoc tfields ->
          let without = List.remove_assoc "outcome" tfields in
          `Assoc (match outcome_field with
            | None -> without
            | Some value -> ("outcome", value) :: without)
        | _ -> fail "expected telemetry"
      in
      `Assoc (("telemetry", telemetry) :: List.remove_assoc "telemetry" fields)
    | _ -> fail "expected object"
  in
  let refusal row =
    match Model_inference_metrics_parser.parse_telemetry_entry row ~since_unix:0.0 with
    | Ok _ -> "accepted"
    | Error error -> Model_inference_metrics_entry.parse_error_label error
  in
  check string "absent outcome is missing_outcome" "missing_outcome"
    (refusal (with_telemetry_outcome None));
  check string "null outcome is missing_outcome" "missing_outcome"
    (refusal (with_telemetry_outcome (Some `Null)));
  check string "blank outcome is missing_outcome" "missing_outcome"
    (refusal (with_telemetry_outcome (Some (`String "   "))));
  check string "unknown outcome string is invalid_outcome" "invalid_outcome"
    (refusal (with_telemetry_outcome (Some (`String "bogus"))));
  check string "padded outcome string is invalid_outcome" "invalid_outcome"
    (refusal (with_telemetry_outcome (Some (`String " success "))));
  check string "non-string outcome is invalid_outcome" "invalid_outcome"
    (refusal (with_telemetry_outcome (Some (`Int 1))));
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "invalid-outcome" in
    write_decisions path [with_telemetry_outcome (Some (`String "bogus"))];
    check_projection_failures base
      (M.Decision_rows_invalid { malformed_rows = 0; schema_violation_rows = 1 }))

let test_unrenderable_decision_timestamp () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "invalid-time" in
    (* Start from a valid row: its identity is real, only the observed epoch is corrupt. *)
    let row = match success_entry ~model:"model" ~ts:(now_unix ()) () with
      | `Assoc fields -> `Assoc (("ts_unix", `Float 1e300) :: List.remove_assoc "ts_unix" fields)
      | _ -> fail "expected object" in
    write_decisions path [row];
    check_projection_failures base (M.Decision_rows_invalid {malformed_rows=0; schema_violation_rows=1});
    let json = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check string "invalid epoch makes runtime history incomplete" "unavailable"
      Yojson.Safe.Util.(json |> member "state" |> to_string))

module Kept = Model_inference_metrics_kept

let append_decisions path entries =
  Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary ] 0o644 path (fun oc ->
    List.iter (fun json ->
      output_string oc (Yojson.Safe.to_string json);
      output_char oc '\n') entries)

let attributed runtime json = match json with
  | `Assoc fields -> `Assoc (("provider_context", `Assoc [
      "executed_runtime_id", `String runtime]) :: fields)
  | _ -> fail "fixture is not an object"

let history_text ~now reading =
  Yojson.Safe.to_string (M.runtime_metrics_json ~observed_at:now ~window_minutes:1440 ~bucket_minutes:60 reading)

(* A kept read that continues from an earlier one answers what a read from
   nothing gives at the same moment: through rows appended to the decision log
   and the cost ledger, a schema-invalid row, and a rotation of the log. *)
let test_runtime_history_kept_reads_match_one_pass () =
  let base = test_dir () in
  let before = List.map (fun name -> name, Sys.getenv_opt name)
    ["MASC_KEEPER_METRICS_MAX_BYTES"; "MASC_KEEPER_METRICS_MAX_ROTATED"] in
  Fun.protect ~finally:(fun () ->
    List.iter (fun (name, value) -> match value with
      | Some value -> Unix.putenv name value | None -> Unix.unsetenv name) before;
    cleanup_dir base) (fun () ->
    Unix.putenv "MASC_KEEPER_METRICS_MAX_BYTES" "1";
    Unix.putenv "MASC_KEEPER_METRICS_MAX_ROTATED" "2";
    let path = make_keeper_dir base "kept.history" in
    let now = now_unix () in
    let row ?identity_seed at =
      attributed "account.model" (success_entry ~model:"model" ~ts:at ?identity_seed ()) in
    write_decisions path [row (now -. 90000.); row ~identity_seed:"paired" (now -. 60.)];
    write_costs base [cost_entry ~model:"model" ~ts:(now -. 60.) ~identity_seed:"paired" ()];
    let kept, _ = Kept.refresh ~base_path:base ~now ~window_minutes:1440 Kept.empty in
    let continue_and_compare label kept =
      let now = now_unix () in
      let kept, reading = Kept.refresh ~base_path:base ~now ~window_minutes:1440 kept in
      let _, fresh = Kept.refresh ~base_path:base ~now ~window_minutes:1440 Kept.empty in
      check string label (history_text ~now fresh) (history_text ~now reading);
      kept in
    append_decisions path
      [row (now -. 30.); `Assoc ["ts_unix", `Float now; "telemetry", `Assoc []]];
    write_costs base [cost_entry ~model:"model" ~ts:(now -. 20.) ~identity_seed:"cost-only" ()];
    let kept = continue_and_compare "appended rows read as a whole read does" kept in
    Masc.Keeper_types_support.maybe_rotate_file path;
    append_decisions path [row (now -. 10.)];
    ignore (continue_and_compare "a rotated log reads as a whole read does" kept))

(* A kept row stops counting once it leaves the window, with no write; the
   earliest such instant is the next change. *)
let test_runtime_history_rows_leave_the_window () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) (fun () ->
    let path = make_keeper_dir base "leaving.history" in
    let now = now_unix () in
    let window_s = 1440. *. 60. in
    let leaving_ts = now -. window_s +. 100. in
    write_decisions path [
      attributed "account.model" (success_entry ~model:"model" ~ts:leaving_ts ());
      `Assoc ["ts_unix", `Float (leaving_ts +. 50.); "telemetry", `Assoc []] ];
    let state ~now reading =
      M.runtime_metrics_json ~observed_at:now ~window_minutes:1440 ~bucket_minutes:60 reading
      |> Yojson.Safe.Util.member "state" |> Yojson.Safe.Util.to_string in
    let kept, reading = Kept.refresh ~base_path:base ~now ~window_minutes:1440 Kept.empty in
    check string "a schema-invalid row in the window keeps the history incomplete"
      "unavailable" (state ~now reading);
    check (option (float 0.)) "the valid row leaves first"
      (Some (Float.succ (leaving_ts +. window_s)))
      (Kept.next_change kept ~window_minutes:1440 ~after:now);
    let later = leaving_ts +. 50. +. window_s +. 1. in
    let kept, reading = Kept.refresh ~base_path:base ~now:later ~window_minutes:1440 kept in
    check string "once both rows left, the history is complete" "ready" (state ~now:later reading);
    check (option (float 0.)) "nothing kept is left to leave" None
      (Kept.next_change kept ~window_minutes:1440 ~after:later))

let test_runtime_history_reads_rotated_decisions () =
  let base = test_dir () in
  let before = List.map (fun name -> name, Sys.getenv_opt name)
    ["MASC_KEEPER_METRICS_MAX_BYTES"; "MASC_KEEPER_METRICS_MAX_ROTATED"] in
  Fun.protect ~finally:(fun () ->
    List.iter (fun (name, value) -> match value with
      | Some value -> Unix.putenv name value | None -> Unix.unsetenv name) before;
    cleanup_dir base) (fun () ->
    Unix.putenv "MASC_KEEPER_METRICS_MAX_BYTES" "1";
    Unix.putenv "MASC_KEEPER_METRICS_MAX_ROTATED" "2";
    let path = make_keeper_dir base "rotated.history" in
    let now = now_unix () in
    let row at = match success_entry ~model:"model" ~ts:at () with
      | `Assoc fields -> `Assoc (("provider_context", `Assoc [
          "executed_runtime_id", `String "account.model"]) :: fields)
      | _ -> fail "expected object" in
    write_decisions path [row (now -. 90000.); row (now -. 30.)];
    Masc.Keeper_types_support.maybe_rotate_file path;
    write_decisions path [row (now -. 20.)];
    Masc.Keeper_types_support.maybe_rotate_file path;
    write_decisions path [row (now -. 10.)];
    (* Noncanonical suffixes are not producer-owned retained logs. *)
    write_decisions (path ^ ".backup") [row (now -. 1.)];
    let open Yojson.Safe.Util in
    let json = M.compute_runtime_metrics_json ~base_path:base ~window_minutes:1440 ~bucket_minutes:60 in
    check string "current and numbered logs form a complete history" "ready"
      (json |> member "state" |> to_string);
    let runtime = json |> member "runtimes" |> to_list |> List.hd in
    check int "all in-window rotations count, old and unrelated files excluded" 3
      (runtime |> member "entry_count" |> to_int);
    check int "recent list includes retained rotated samples" 3
      (runtime |> member "recent_entries" |> to_list |> List.length))

let () =
  run "Model_inference_metrics" [
    "basics", [
      test_case "existing projections propagate incomplete decision reads" `Quick test_existing_projections_refuse_partial_decisions;
      test_case "metrics cache preserves last-good data on a failed refresh" `Quick test_metrics_cache_retains_last_good;
      test_case "metrics cache refresh runs as background work" `Quick test_metrics_cache_refresh_runs_as_background;
      test_case "cancelled cold cache fill can be retried" `Quick test_metrics_cache_cancelled_cold_fill_recovers;
      test_case "cancelled switch cannot reserve a cache refresh" `Quick test_metrics_cache_cancelled_switch_does_not_reserve_refresh;
      test_case "cancelled cache admission preserves the oldest cached value" `Quick test_metrics_cache_cancelled_admission_preserves_oldest;
      test_case "evicted refresh cannot overwrite its replacement" `Quick test_metrics_cache_eviction_ignores_late_refresh;
      test_case "cold sync failure and clock rollback cache semantics" `Quick test_metrics_cache_sync_cold_failure_and_clock_rollback;
      test_case "runtime history preserves yielded non-error outcomes" `Quick test_runtime_history_keeps_non_error_outcomes;
      test_case "runtime history counts every reading" `Quick test_runtime_history_counts_every_reading;
      test_case "runtime buckets hold what settled in each hour" `Quick test_runtime_buckets_hold_what_settled_in_each_hour;
      test_case "decision outcome validation" `Quick test_decision_outcome_validation;
      test_case "unrenderable timestamp is a typed invalid row" `Quick test_unrenderable_decision_timestamp;
      test_case "runtime history includes retained rotated logs" `Quick test_runtime_history_reads_rotated_decisions;
      test_case "runtime history kept reads match a whole read" `Quick test_runtime_history_kept_reads_match_one_pass;
      test_case "runtime history rows leave the window" `Quick test_runtime_history_rows_leave_the_window;
      test_case "empty dir" `Quick test_empty_dir;
      test_case "single model success" `Quick test_single_model_success;
      test_case "provider_kind is not reconstructed" `Quick
        test_provider_kind_is_not_reconstructed;
      test_case "usage labels never suppress raw aggregates" `Quick
        test_usage_labels_never_suppress_raw_aggregates;
      test_case "error turns counted" `Quick test_error_turns_counted;
      test_case "multi model sorted" `Quick test_multi_model;
      test_case "window filter" `Quick test_window_filter;
    ];
    "enrichment", [
      test_case "top tools per model" `Quick test_top_tools_per_model;
      test_case "recent entries capped" `Quick test_recent_entries;
      test_case "prompt tps and peak memory aggregates" `Quick test_prompt_tps_and_peak_memory_aggregates;
      test_case "missing usage serializes unknowns" `Quick test_missing_usage_serializes_unknowns;
      test_case "coverage diagnostics survive aggregation" `Quick test_coverage_diagnostics_survive_aggregation;
      test_case "success without model names the answering runtime" `Quick
        test_success_without_model_names_the_answering_runtime;
      test_case "provider_context attribution survives sparse telemetry" `Quick
        test_provider_context_attribution_survives_sparse_telemetry;
      test_case "error attribution names the candidate not the lane" `Quick
        test_error_attribution_names_the_candidate_not_the_lane;
      test_case "unobserved answerer is not the lane" `Quick
        test_unobserved_answerer_is_not_the_lane;
      test_case "decision parser reads current hw-decode field" `Quick
        test_hw_decode_parser_reads_current_field;
      test_case "cost parser reads current hw-decode field" `Quick
        test_cost_parser_reads_current_hw_decode_field;
      test_case "cost parser requires usage_missing" `Quick
        test_cost_parser_requires_usage_missing;
      test_case "cost ledger backfills wall tok/sec" `Quick
        test_cost_ledger_backfills_wall_tok_per_sec;
      test_case "cost model field is not rewritten from provider" `Quick
        test_cost_model_field_is_not_rewritten_from_provider;
      test_case "cost ledger zero latency stays missing" `Quick
        test_cost_ledger_zero_latency_is_missing;
      test_case "exact identity merges decision and cost" `Quick
        test_exact_identity_merges_decision_and_cost;
      test_case "nearby equal usage stays distinct" `Quick
        test_nearby_equal_usage_without_identity_match_stays_distinct;
      test_case "duplicate exact identity is excluded" `Quick
        test_duplicate_exact_identity_is_excluded_and_diagnosed;
      test_case "an attempt reading beside the turn is not a conflict" `Quick
        test_an_attempt_reading_beside_the_turn_is_not_a_conflict;
      test_case "cost read diagnostics reach API" `Quick
        test_cost_read_diagnostics_reach_api;
      test_case "cost read failure is not empty success" `Quick
        test_cost_read_failure_is_not_empty_success;
      test_case "cost latency json composes axes and percentiles" `Quick test_cost_latency_json_composes_axes_and_percentiles;
      test_case "public runtime lane label is stable across windows" `Quick
        test_public_runtime_lane_label_is_stable_across_windows;
      test_case "cost latency preserves absent, partial and explicit zero readings" `Quick
        test_cost_latency_json_preserves_unreported_usage_and_cost;
      test_case "cost latency json preserves missing latency nulls" `Quick test_cost_latency_json_preserves_missing_latency_as_null;
      test_case "json roundtrip" `Quick test_json_roundtrip;
      test_case "runtime history keeps account attribution" `Quick test_runtime_history_keeps_account_attribution;
      test_case "runtime history refuses partial decision reads and recovers" `Quick test_runtime_history_unreadable_decision_file;
      test_case "runtime history reports dangling decision files" `Quick test_runtime_history_dangling_decision_file;
      test_case "runtime history reports malformed and schema-invalid rows" `Quick test_runtime_history_invalid_decision_rows;
      test_case "runtime history distinguishes missing and unreadable store" `Quick test_runtime_history_directory_read_failure;
    ];
    "thinking_fraction", [
      test_case "mixed reported yields fraction" `Quick test_thinking_fraction_mixed;
      test_case "all missing yields None" `Quick test_thinking_fraction_all_missing;
      test_case "json serialization" `Quick test_thinking_fraction_json_serialization;
    ];
    "buckets", [
      test_case "empty dir → no buckets" `Quick test_buckets_empty_dir;
      test_case "single bucket window" `Quick test_buckets_single_bucket;
      test_case "cost totals require complete coverage" `Quick test_cost_totals_require_complete_coverage;
      test_case "sparse entries → distinct buckets" `Quick test_buckets_sparse;
      test_case "paired cache reports survive aggregation and JSON" `Quick test_paired_cache_aggregate_excludes_missing_reports;
      test_case "cache share of inclusive input" `Quick test_buckets_cache_hit_ratio_uses_inclusive_input;
      test_case "compute_with_buckets integration" `Quick test_buckets_with_compute;
    ];
    "prompt_feedback", [
      test_case "empty aggregate renders empty" `Quick
        test_prompt_feedback_empty_aggregate;
      test_case "redacts provider and model identity" `Quick
        test_prompt_feedback_redacts_provider_model_identity;
    ];
    "pricing_firewall", [
      test_case "prompt feedback is cost independent" `Quick
        test_prompt_feedback_is_cost_independent;
      test_case "usage signal uses tokens, not cost" `Quick
        test_usage_signal_uses_tokens_not_cost;
    ];
  ]
