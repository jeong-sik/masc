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

(* The ledger writes an unreported cost as 0.0 and says so beside it. *)
let test_cost_parser_keeps_an_unreported_cost_unknown () =
  let cost ~source ~reason amount =
    match cost_entry ~model:"model" ~ts:(now_unix ()) () with
    | `Assoc fields ->
      let row = `Assoc
          (("cost_usd", `Float amount)
           :: ("cost_usd_source", `String source)
           :: ("cost_status_reason", `String reason)
           :: List.remove_assoc "cost_usd" fields) in
      (match Model_inference_metrics_parser.parse_cost_entry row ~since_unix:0.0 with
       | Ok entry -> entry.cost_usd
       | Error _ -> fail "cost row did not parse")
    | _ -> fail "cost entry must be an object"
  in
  check (option (float 0.)) "not reported" None
    (cost ~source:"agent_core_cost_unreported" ~reason:"agent_core_cost_unreported" 0.0);
  check (option (float 0.)) "reported as zero" (Some 0.0)
    (cost ~source:"reported_zero" ~reason:"agent_core_reported_cost" 0.0);
  check (option (float 0.)) "reported" (Some 0.02)
    (cost ~source:"computed" ~reason:"agent_core_reported_cost" 0.02);
  List.iter (fun (source, reason, amount) ->
    check (option (float 0.)) "inconsistent cost evidence stays unknown" None
      (cost ~source ~reason amount))
    [ "computed", "agent_core_reported_cost", -1.
    ; "computed", "agent_core_cost_unreported", 8.
    ; "reported_zero", "agent_core_reported_cost", 1.
    ; "reported_zero", "no_billable_tokens", 0.
    ; "missing_usage", "agent_core_reported_cost", 1. ]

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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let agg = compute ~base_path:base ~window_minutes:60 in
    check int "total_entries" 0 agg.total_entries;
    check int "total_error_entries" 0 agg.total_error_entries;
    check int "models count" 0 (List.length agg.models))

let test_single_model_success () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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

let test_recent_entries_ignore_file_order () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let path = make_keeper_dir base "recent-order" in
    let ts = now_unix () in
    write_decisions path (
      List.map (fun age ->
        success_entry ~model:"m1" ~ts:(ts -. Float.of_int (age * 10))
          ~input_tokens:(100 + age) ~output_tokens:50 ())
        [ 3; 0; 6; 1; 7; 4; 2; 5 ]);
    let agg = compute ~base_path:base ~window_minutes:60 in
    let s = List.hd agg.models in
    check (list (option int)) "the five newest, newest first"
      (List.init 5 (fun age -> Some (100 + age)))
      (List.map (fun (entry : M.recent_entry) -> entry.re_input_tokens) s.recent_entries))

let test_window_filter () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    check (option string) "recent outcome" (Some "success") recent.re_outcome;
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    check int "latency alone cannot certify a telemetry report" 0 s.telemetry_sample_count;
    check int "the absent flag is not an explicit denial" 0 s.telemetry_missing_count;
    check int "a ledger entry cannot certify success" 0 s.success_count;
    check int "a ledger entry cannot certify a rest" 0 s.rested_count;
    check int "no decision for this entry" 1 s.unobserved_outcome_count;
    let recent = List.hd s.recent_entries in
    check (option string) "no decision outcome" None recent.re_outcome;
    check (option bool) "no telemetry report flag" None recent.re_telemetry_reported;
    check (option string) "no inferred stage" None recent.re_coverage_stage)

let test_cost_model_field_is_not_rewritten_from_provider () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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

let test_control_stops_and_unobserved_outcomes () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let path = make_keeper_dir base "control" in
    let now = now_unix () -. 5. in
    let at n = now -. float_of_int n in
    let model = "control" in
    let decision n outer inner overrides =
      match success_entry ~model ~ts:(at n) ~cache_read_tokens:80 () with
      | `Assoc fields ->
        let telemetry = Yojson.Safe.Util.to_assoc (List.assoc "telemetry" fields) in
        let updates = ("outcome", `String inner) :: overrides in
        let telemetry = updates @ List.filter (fun (k, _) -> not (List.mem_assoc k updates)) telemetry in
        `Assoc (("outcome", `String outer) :: ("telemetry", `Assoc telemetry)
                :: List.remove_assoc "telemetry" fields)
      | _ -> fail "decision fixture"
    in
    let old_checkpoint = decision 1 "checkpoint" "success" [] in
    let pause = decision 2 "input_required" "input_required" [] in
    let pause_before_request =
      decision 3 "input_required" "success"
        [ "agent_core_turn_ordinal", `Null; "usage_reported", `Bool false
        ; "telemetry_reported", `Bool false; "input_tokens", `Null
        ; "output_tokens", `Null; "cache_read_tokens", `Null; "cost_usd", `Null ]
    in
    write_decisions path [old_checkpoint; pause; pause_before_request];
    write_costs base (List.map (fun n -> cost_entry ~model ~ts:(at n) ()) [1; 2; 4]);
    let stats =
      List.hd (compute_with_buckets ~base_path:base ~window_minutes:60 ~bucket_minutes:5).models
    in
    check int "only decisions with real ordinals join" 4 stats.entry_count;
    check int "a ledger reading cannot turn into a fourth decision" 3 stats.success_count;
    check int "no implicit rest" 0 stats.rested_count;
    check int "unjoined ledger reading remains visible" 1 stats.unobserved_outcome_count;
    check int "the bucket counts the same unjoined reading" 1
      (List.fold_left (fun n (b : M.bucket_metric) -> n + b.b_unobserved_outcome_count)
         0 stats.buckets);
    check (option int) "two controls and one ledger reading count once each"
      (Some 300) stats.total_input_tokens;
    check (list (option string)) "controls and the unknown ledger outcome"
      [ Some "checkpoint"; Some "input_required"; Some "input_required"; None ]
      (List.map (fun (e : M.recent_entry) -> e.re_outcome) stats.recent_entries);
    let rejected json =
      Result.is_error (Model_inference_metrics_parser.parse_telemetry_entry ~since_unix:0. json)
    in
    check bool "conflicting decisions are refused" true
      (rejected (decision 5 "error" "checkpoint" []));
    check bool "a duplicate ordinal cannot join a cost" true
      (rejected (decision 6 "checkpoint" "checkpoint"
                   [ "agent_core_turn_ordinal", `Int 0; "agent_core_turn_ordinal", `Int 1 ])))
;;

let test_measurements_dont_infer_coverage () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let ts = now_unix () -. 1. and model = "coverage" in
    let path = make_keeper_dir base "coverage" in
    let decision =
      match success_entry ~model ~ts ~cache_read_tokens:99 () with
      | `Assoc fields ->
        let before = Yojson.Safe.Util.to_assoc (List.assoc "telemetry" fields) in
        let flags =
          [ "usage_reported", `Bool false; "telemetry_reported", `Bool false
          ; "usage_trust", `String "missing" ]
        in
        let fields' = flags @ List.filter (fun (k, _) -> not (List.mem_assoc k flags)) before in
        `Assoc (("telemetry", `Assoc fields') :: List.remove_assoc "telemetry" fields)
      | _ -> fail "decision fixture"
    in
    let other = success_entry ~model ~ts:(ts -. 1.) ~cache_read_tokens:90 ~cache_creation_tokens:11 () in
    write_decisions path [decision; other];
    write_costs base [cost_entry ~model ~ts ~latency_ms:30 ()];
    let s = List.hd (compute ~base_path:base ~window_minutes:60).models in
    check int "only the explicit report counts" 1 s.usage_sample_count;
    check int "a latency does not override a denied report" 1 s.telemetry_sample_count;
    check int "one missing telemetry report" 1 s.telemetry_missing_count;
    check bool "denied and internally impossible cache pairs are excluded"
      true (Option.is_none s.cached_input);
    let r = List.hd s.recent_entries in
    check (option bool) "the decision keeps its own telemetry flag" (Some false) r.re_telemetry_reported;
    check (option string) "the decision keeps its own trust" (Some "missing") r.re_usage_trust;
    check (option string) "no invented producer stage" None r.re_coverage_stage)
;;

let test_exact_identity_merges_decision_and_cost () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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

let test_manual_counter_presence () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    let now = now_unix () -. 10. in
    let model = "manual-presence" in
    let sample n input output price =
      Cost_ledger.manual_json ~agent:"manual" ~task_id:None ~model
        ~ts_unix:(now -. float_of_int n) { input; output; price } |> Result.get_ok
    in
    write_costs dir [
      sample 1 None None (Some 0.25);
      sample 2 (Some 0) None None;
      sample 3 None (Some 3) None;
      sample 4 (Some 0) (Some 0) (Some 0.);
    ];
    let stats = List.hd (compute ~base_path:dir ~window_minutes:60).models in
    check int "only a complete manual pair covers usage" 1 stats.usage_sample_count;
    check (list (triple (option int) (option int) (option (float 0.))))
      "manual amount and each counter keep their independent presence"
      [None, None, Some 0.25; Some 0, None, None; None, Some 3, None; Some 0, Some 0, Some 0.]
      (List.map (fun (e : M.recent_entry) ->
         e.re_input_tokens, e.re_output_tokens, e.re_cost_usd) stats.recent_entries);
    check (list (option string)) "a manual pair has no provider trust claim"
      [Some "missing"; Some "partial"; Some "partial"; None]
      (List.map (fun (e : M.recent_entry) -> e.re_usage_trust) stats.recent_entries))
;;

let test_cache_claims_and_observations () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    let path = make_keeper_dir dir "cache_claims" in
    let model = "same-sample" and now = recent_hour_bucket_timestamp () in
    let at n = now -. float_of_int n in
    let decision n extra =
      let row = success_entry ~model ~ts:(at n) ~cache_read_tokens:100 () in
      let fields = Yojson.Safe.Util.to_assoc row in
      let values = Yojson.Safe.Util.to_assoc (List.assoc "telemetry" fields) in
      let rest = List.filter (fun (key, _) -> not (List.mem_assoc key extra)) values in
      `Assoc (("telemetry", `Assoc (extra @ rest)) :: List.remove_assoc "telemetry" fields)
    in
    let cost n extra =
      let row = cost_entry ~model ~ts:(at n) () in
      `Assoc (extra @ Yojson.Safe.Util.to_assoc row)
    in
    let trusted = "usage_trust", `String "trusted" in
    write_decisions path [
      success_entry ~model ~ts:(at 1) ~cache_read_tokens:20 ();
      success_entry ~model ~ts:(at 2) ~cache_read_tokens:0 ~usage_trust:"trusted" ();
      decision 3 [trusted; "usage_anomaly", `Bool true];
      decision 4 [trusted; "usage_trust", `String "missing"];
      decision 5 ["cache_creation_tokens", `String "0"];
      decision 6 ["cache_read_tokens", `Int 100; "cache_read_tokens", `Int 0];
      decision 7 ["usage_trust", `String "partial"];
      decision 8 [trusted; "usage_anomaly_reasons", `List [`String "provider_reset"]];
      decision 9 [trusted; "cache_creation_tokens", `Int 1];
      decision 10 ["usage_trust", `String "untrusted"];
    ];
    write_costs dir [
      cost 11 ["cache_read_tokens", `Int 10];
      cost 12 ["cache_read_tokens", `Int 100; "usage_trust", `String "missing"];
      cost 13 ["cache_read_tokens", `Int 100; "cache_creation_tokens", `Bool false];
    ];
    let agg = compute_with_buckets ~base_path:dir ~window_minutes:60 ~bucket_minutes:60 in
    check int "all observations remain visible" 13 agg.total_entries;
    let stats = List.hd agg.models in
    check (list (option string)) "numbers alone do not imply a trust verdict"
      [None; Some "trusted"; Some "untrusted"; Some "untrusted"; Some "untrusted"]
      (List.map (fun (e : M.recent_entry) -> e.re_usage_trust) stats.recent_entries);
    let check_counts label sample =
      let counts = Option.map (fun (p : M.cached_input) ->
        p.ci_input_tokens, p.ci_cache_read_tokens, p.ci_sample_count) sample in
      check (option (triple int int int)) label (Some (300, 30, 3)) counts
    in
    check_counts "only valid readings, including an explicit zero" stats.cached_input;
    let bucket = List.hd stats.buckets in
    check_counts "same population in the bucket" bucket.b_cached_input;
    check (option (float 1e-8)) "bucket cache share" (Some 0.1) bucket.b_cache_hit_ratio)
;;

let test_paired_cache_aggregate_excludes_missing_reports () =
  let dir = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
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
    rested_count = 0;
    unobserved_outcome_count = 0;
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

let test_raw_measurements_without_report_flags () =
  let entry : Model_inference_metrics_entry.raw_entry =
    { model = "runtime"
    ; executed_runtime_id = None
    ; inference_key = None
    ; ledger_row = Model_inference_metrics_entry.Own_ledger_row
    ; ts_unix = 0.0
    ; outcome = Some Keeper_decision_outcome.Success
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
    ; usage_trust = Usage_counter_evidence.Not_assessed
    ; coverage_reason = None
    ; coverage_stage = None
    ; streaming_ttfrc_ms = None
    ; streaming_inter_chunk_count = None
    ; streaming_inter_chunk_avg_ms = None
    }
  in
  let aggregate inputs = List.hd (Model_inference_metrics_aggregate.aggregate_by_model inputs) in
  let cache_only = { entry with cost_usd = None; cache_creation_tokens = Some 1 } in
  let measured = aggregate [ entry; cache_only ] in
  check (option int) "cache evidence survives" (Some 1) measured.total_cache_creation_tokens;
  check int "price and cache leave reporting unconfirmed" 0 measured.usage_sample_count;
  check int "an unknown report is not an explicit omission" 0 measured.usage_missing_count;
  check (option string) "an unknown report has no reason" None measured.primary_coverage_reason;
  let counted n =
    { entry with usage_reported = Some true; input_tokens = Some n
               ; cache_read_tokens = Some n; cache_creation_tokens = Some 0 }
  in
  let overflow = aggregate [ counted max_int; counted 1 ] in
  check (option int) "an overflowing input sum stays unknown" None overflow.total_input_tokens;
  check bool "an overflowing pair cannot give a cache ratio" true (Option.is_none overflow.cached_input)
;;

(* ── Runner ──────────────────────────────────────── *)

module Kept = Model_inference_metrics_kept

let day_minutes = 1440

let history_of reading = M.runtime_history ~bucket_minutes:60 reading

(* The day's history from a read that keeps nothing. *)
let read_history base =
  let _, reading =
    Kept.refresh ~base_path:base ~now:(now_unix ()) ~window_minutes:day_minutes Kept.empty in
  history_of reading

let complete : M.runtime_history -> M.runtime_history_ready = function
  | Runtime_history_ready ready -> ready
  | Runtime_history_unavailable _ -> fail "the history is not complete"

let refused : M.runtime_history -> M.decision_read_error = function
  | Runtime_history_unavailable error -> error
  | Runtime_history_ready _ -> fail "partial samples read as a complete history"

let runtime_row id (ready : M.runtime_history_ready) =
  List.find (fun (row : M.runtime_history_row) -> String.equal row.rh_stats.model_id id)
    ready.rh_runtimes

let cached (stats : M.model_stats) =
  match stats.cached_input with
  | Some cached -> cached
  | None -> fail "the runtime reported cache reads"

(* A sum only of known counts: one that was not reported leaves it unknown. *)
let sum_known counts =
  List.fold_left
    (fun total count -> Option.bind total (fun total -> Option.map (( + ) total) count))
    (Some 0) counts

let test_runtime_history_keeps_account_attribution () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    let history = complete (read_history base) in
    check int "two account rows, no API-name join" 2 (List.length history.rh_runtimes);
    check int "unattributed decision remains explicit" 1 history.rh_unattributed_entries;
    let one = (runtime_row "account-one.model" history).rh_stats
    and two = (runtime_row "account-two.model" history).rh_stats in
    check int "exact cost merge preserves executed identity and one sample" 1 one.entry_count;
    check int "paired usage uses normalized decision" 100 (cached one).ci_input_tokens;
    check int "account one cache only" 25 (cached one).ci_cache_read_tokens;
    check int "account two cache only" 100 (cached two).ci_cache_read_tokens;
    check (float 0.001) "recent success belongs to selected account"
      (floor (now -. 10.)) (List.hd one.recent_entries).re_ts_unix)

let test_runtime_history_unreadable_decision_file () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    check bool "one unreadable file prevents a complete history" true
      (refused (read_history base) = M.Decision_files_unreadable 1);
    Unix.rmdir broken;
    let recovered = complete (read_history base) in
    check int "readable account is counted after recovery" 1
      (List.hd recovered.rh_runtimes).rh_stats.success_count)

let test_runtime_history_dangling_decision_file () =
  let base = test_dir () in
  let broken = make_keeper_dir base "dangling-history" in
  Fun.protect ~finally:(fun () ->
    (try Unix.unlink broken with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
    Fs_compat.remove_tree base) (fun () ->
    Unix.symlink (Filename.concat base "missing-target") broken;
    let check_failed () =
      check bool "an enumerated broken link is not an empty readable file" true
        (refused (read_history base) = M.Decision_files_unreadable 1) in
    check_failed ();
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Fun.protect ~finally:Fs_compat.clear_fs check_failed);
    Unix.unlink broken;
    check int "removed broken entry leaves a genuinely empty store" 0
      (List.length (complete (read_history base)).rh_runtimes))

let test_runtime_history_invalid_decision_rows () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let path = make_keeper_dir base "invalid-history" in
    let now = now_unix () in
    let valid = success_entry ~model:"model" ~ts:now () in
    let schema_invalid = `Assoc ["ts_unix", `Float now; "telemetry", `Assoc []] in
    let ignored = [`Assoc ["ts_unix", `Float (now -. 172800.); "telemetry", `Assoc []];
      `Assoc ["ts_unix", `Float now; "event", `String "keeper_started"]] in
    write_decisions path (valid :: ignored);
    ignore (complete (read_history base) : M.runtime_history_ready);
    let malformed = "{broken json\n" in
    List.iter (fun (rows, raw, malformed_rows, schema_violation_rows) ->
      write_decisions path rows;
      Out_channel.with_open_gen [Open_append; Open_binary] 0o600 path (fun channel ->
        output_string channel raw);
      check bool "dropped rows refuse the history and are counted by kind" true
        (refused (read_history base)
         = M.Decision_rows_invalid { malformed_rows; schema_violation_rows }))
      [[], malformed, 1, 0; [schema_invalid], "", 0, 1;
       valid :: schema_invalid :: ignored, malformed, 1, 1];
    write_decisions path [valid];
    ignore (complete (read_history base) : M.runtime_history_ready))

let test_runtime_history_directory_read_failure () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    check int "missing store is genuinely empty" 0
      (List.length (complete (read_history base)).rh_runtimes);
    let directory = Filename.dirname (make_keeper_dir base "unused") in
    Unix.rmdir directory;
    write_decisions directory [];
    check bool "unreadable directory is not empty history" true
      (refused (read_history base) = M.Decision_directory_unavailable))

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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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

let test_runtime_history_keeps_non_error_outcomes () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    let stats = (List.hd (complete (read_history base)).rh_runtimes).rh_stats in
    check int "all three supported non-error outcomes count" 3 stats.success_count;
    check (list (option string)) "recent records retain yielded outcome identity" (List.map Option.some outcomes)
      (List.map (fun (entry : M.recent_entry) -> entry.re_outcome) stats.recent_entries))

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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    let history = complete (read_history base) in
    let main_row = runtime_row lane history in
    let main = main_row.rh_stats and other = (runtime_row fallback history).rh_stats in
    check int "three turns ran on the lane" 3 main.entry_count;
    check int "two answered" 2 main.success_count;
    check int "one failed" 1 main.error_count;
    check int "five readings beside the answers" 5 main_row.rh_reading_count;
    check (option int) "every request's input, once"
      (Some (1000 + 1200 + 1500 + 500 + 600 + 900)) main.total_input_tokens;
    check (option int) "every request's output, once"
      (Some (10 + 20 + 30 + 5 + 6 + 9)) main.total_output_tokens;
    check (option int) "every request's cache reads, once"
      (Some (800 + 1000 + 1400 + 0 + 300 + 600)) main.total_cache_read_tokens;
    check int "cache pairs from every request" 6 (cached main).ci_sample_count;
    check int "the answers are the recent turns" 2 (List.length main.recent_entries);
    check int "the failed attempt's runtime ran no turn" 0 other.entry_count;
    check (option int) "its reading counts for it" (Some 700) other.total_input_tokens;
    check int "turns" 3 history.rh_attributed_entries;
    check int "readings" 6 history.rh_attributed_readings;
    check int "nothing unattributed" 0 history.rh_unattributed_entries;
    let raw_input = List.fold_left (fun total row ->
      total + Yojson.Safe.Util.(row |> member "input_tokens" |> to_int)) 0 raw_rows in
    check (option int) "the runtime rows add up to the raw provider rows" (Some raw_input)
      (sum_known [ main.total_input_tokens; other.total_input_tokens ]))

(* A turn of three requests settles ten minutes into the last hour: its
   decision, its turn row and its two earlier readings are written then. Two
   readings of another turn were settled an hour before by a later
   execution, with no decision of their own in the window. Each hour's
   bucket holds what settled in it, and the buckets add up to the row. *)
let test_runtime_buckets_hold_what_settled_in_each_hour () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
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
    let stats = (runtime_row lane (complete (read_history base))).rh_stats in
    match stats.buckets with
    | [ earlier; later ] ->
      check (float 0.) "the earlier bucket starts on its hour" (this_hour -. (2. *. hour))
        earlier.b_ts_start;
      check int "no turn settled in the earlier hour" 0 earlier.b_entry_count;
      check (option int) "its readings' input" (Some (500 + 600)) earlier.b_input_tokens;
      check (option int) "its readings' output" (Some (5 + 6)) earlier.b_output_tokens;
      check (option int) "its readings' cache reads" (Some (0 + 300)) earlier.b_cache_read_tokens;
      check bool "readings add no cost" true (Option.is_none earlier.b_total_cost_usd);
      check (float 0.) "the later bucket starts on its hour" (this_hour -. hour) later.b_ts_start;
      check int "one turn settled in the later hour" 1 later.b_entry_count;
      check (option int) "every request of that turn" (Some (1000 + 1200 + 1500))
        later.b_input_tokens;
      check (option int) "and their output" (Some (10 + 20 + 30)) later.b_output_tokens;
      check (option int) "and their cache reads" (Some (800 + 1000 + 1400))
        later.b_cache_read_tokens;
      check (option int) "the buckets add up to the row" stats.total_input_tokens
        (sum_known [ earlier.b_input_tokens; later.b_input_tokens ])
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
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let path = make_keeper_dir base "invalid-outcome" in
    write_decisions path [with_telemetry_outcome (Some (`String "bogus"))];
    check_projection_failures base
      (M.Decision_rows_invalid { malformed_rows = 0; schema_violation_rows = 1 }))

let test_unrenderable_decision_timestamp () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let path = make_keeper_dir base "invalid-time" in
    (* Start from a valid row: its identity is real, only the observed epoch is corrupt. *)
    let row = match success_entry ~model:"model" ~ts:(now_unix ()) () with
      | `Assoc fields -> `Assoc (("ts_unix", `Float 1e300) :: List.remove_assoc "ts_unix" fields)
      | _ -> fail "expected object" in
    write_decisions path [row];
    check_projection_failures base (M.Decision_rows_invalid {malformed_rows=0; schema_violation_rows=1});
    check bool "invalid epoch makes runtime history incomplete" true
      (refused (read_history base)
       = M.Decision_rows_invalid { malformed_rows = 0; schema_violation_rows = 1 }))

let append_decisions path entries =
  Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary ] 0o644 path (fun oc ->
    List.iter (fun json ->
      output_string oc (Yojson.Safe.to_string json);
      output_char oc '\n') entries)

let attributed runtime json = match json with
  | `Assoc fields -> `Assoc (("provider_context", `Assoc [
      "executed_runtime_id", `String runtime]) :: fields)
  | _ -> fail "fixture is not an object"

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
    Fs_compat.remove_tree base) (fun () ->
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
      check bool label true (history_of fresh = history_of reading);
      kept in
    append_decisions path
      [row (now -. 30.); `Assoc ["ts_unix", `Float now; "telemetry", `Assoc []]];
    write_costs base [cost_entry ~model:"model" ~ts:(now -. 20.) ~identity_seed:"cost-only" ()];
    let kept = continue_and_compare "appended rows read as a whole read does" kept in
    Masc.Keeper_types_support.append_jsonl_line path (row (now -. 10.));
    ignore (continue_and_compare "a rotated log reads as a whole read does" kept))

(* A kept row stops counting once it leaves the window, with no write; the
   earliest such instant is the next change. *)
let test_runtime_history_rows_leave_the_window () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let path = make_keeper_dir base "leaving.history" in
    let now = now_unix () in
    let window_s = 1440. *. 60. in
    let leaving_ts = now -. window_s +. 100. in
    write_decisions path [
      attributed "account.model" (success_entry ~model:"model" ~ts:leaving_ts ());
      `Assoc ["ts_unix", `Float (leaving_ts +. 50.); "telemetry", `Assoc []] ];
    let kept, reading = Kept.refresh ~base_path:base ~now ~window_minutes:1440 Kept.empty in
    check bool "a schema-invalid row in the window keeps the history incomplete" true
      (refused (history_of reading)
       = M.Decision_rows_invalid { malformed_rows = 0; schema_violation_rows = 1 });
    check (option (float 0.)) "the valid row leaves first"
      (Some (Float.succ (leaving_ts +. window_s)))
      (Kept.next_change kept ~window_minutes:1440 ~after:now);
    let later = leaving_ts +. 50. +. window_s +. 1. in
    let kept, reading = Kept.refresh ~base_path:base ~now:later ~window_minutes:1440 kept in
    check int "once both rows left, the history is complete and empty" 0
      (List.length (complete (history_of reading)).rh_runtimes);
    check (option (float 0.)) "nothing kept is left to leave" None
      (Kept.next_change kept ~window_minutes:1440 ~after:later))

let decision_read_text = function
  | Ok () -> "complete"
  | Error Model_inference_metrics_entry.Decision_directory_unavailable -> "no directory"
  | Error (Model_inference_metrics_entry.Decision_files_unreadable files) ->
    Printf.sprintf "%d unreadable" files
  | Error (Model_inference_metrics_entry.Decision_rows_invalid { malformed_rows; schema_violation_rows }) ->
    Printf.sprintf "%d malformed, %d invalid" malformed_rows schema_violation_rows

let append_text path text =
  Out_channel.with_open_gen [ Open_append; Open_creat; Open_binary ] 0o644 path (fun oc ->
    output_string oc text)

(* A decision log last written before the window starts holds no row of the
   window, so neither reader opens it: a broken row in it does not count, and
   doubling the number of such logs leaves both readings as they were. Once
   one is written again, both readers read it from its start, and its broken
   rows count until the window passes its new write time. *)
let test_decision_logs_written_before_the_window_are_not_opened () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let now = now_unix () in
    let window_minutes = 60 in
    let window_s = Float.of_int window_minutes *. 60. in
    let row at = attributed "account.model" (success_entry ~model:"model" ~ts:at ()) in
    write_decisions (make_keeper_dir base "live.window") [ row (now -. 30.) ];
    let idle_at = now -. window_s -. 600. in
    let add_idle_logs ~first ~count =
      List.init count (fun i ->
        let path = make_keeper_dir base (Printf.sprintf "idle-%d.window" (first + i)) in
        write_decisions path [ row (idle_at -. 60.) ];
        append_text path "{not json\n";
        Unix.utimes path idle_at idle_at;
        path)
    in
    let both label ~now ?(kept = Kept.empty) () =
      let kept, reading = Kept.refresh ~base_path:base ~now ~window_minutes kept in
      let one_pass_entries, _, one_pass_read =
        Model_inference_metrics_reader.read_all_entries ~base_path:base
          ~since_unix:(now -. window_s)
      in
      check string (label ^ ": kept and one-pass readings agree")
        (decision_read_text one_pass_read) (decision_read_text reading.decision_read);
      check int (label ^ ": kept and one-pass rows agree")
        (List.length one_pass_entries) (List.length reading.entries);
      kept, reading
    in
    let first = add_idle_logs ~first:0 ~count:2 in
    let _, two = both "two idle logs" ~now () in
    check string "the broken rows of idle logs do not count" "complete"
      (decision_read_text two.decision_read);
    check int "only the live row counts" 1 (List.length two.entries);
    ignore (add_idle_logs ~first:2 ~count:2);
    let kept, four = both "four idle logs" ~now () in
    check string "twice the idle logs read the same" (decision_read_text two.decision_read)
      (decision_read_text four.decision_read);
    check int "twice the idle logs count the same rows" (List.length two.entries)
      (List.length four.entries);
    let revived = List.hd first in
    append_text revived "{also not json\n";
    Unix.utimes revived (now -. 100.) (now -. 100.);
    (* [utimes] keeps whole microseconds; the readers see what lstat reads. *)
    let revived_at = (Unix.lstat revived).Unix.st_mtime in
    let kept, again = both "an idle log written again" ~now ~kept () in
    check string "a log written again is read from its start" "2 malformed, 0 invalid"
      (decision_read_text again.decision_read);
    check (option (float 0.)) "its broken rows leave with its write time"
      (Some (Float.succ (revived_at +. window_s)))
      (Kept.next_change kept ~window_minutes ~after:now);
    let later = revived_at +. window_s +. 1. in
    let _, after = both "after the window passed it" ~now:later ~kept () in
    check string "once the window passed its write time, it is shut again" "complete"
      (decision_read_text after.decision_read);
    check int "the live row still counts" 1 (List.length after.entries))

(* A log that does not read keeps the reading unreadable only until the
   window passes its write time; that instant is a next change. *)
let test_an_unread_log_leaves_with_its_write_time () =
  let base = test_dir () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) (fun () ->
    let now = now_unix () in
    let window_minutes = 60 in
    let window_s = Float.of_int window_minutes *. 60. in
    let path = make_keeper_dir base "unfinished.window" in
    append_text path "{\"ts_unix\": 1";
    Unix.utimes path (now -. 100.) (now -. 100.);
    let written_at = (Unix.lstat path).Unix.st_mtime in
    let kept, reading = Kept.refresh ~base_path:base ~now ~window_minutes Kept.empty in
    check string "an unfinished last row leaves the log unread" "1 unreadable"
      (decision_read_text reading.decision_read);
    check (option (float 0.)) "the unread log leaves with its write time"
      (Some (Float.succ (written_at +. window_s)))
      (Kept.next_change kept ~window_minutes ~after:now);
    let later = written_at +. window_s +. 1. in
    let _, after = Kept.refresh ~base_path:base ~now:later ~window_minutes kept in
    check string "once the window passed it, the reading is complete" "complete"
      (decision_read_text after.decision_read))

let test_runtime_history_reads_rotated_decisions () =
  let base = test_dir () in
  let before = List.map (fun name -> name, Sys.getenv_opt name)
    ["MASC_KEEPER_METRICS_MAX_BYTES"; "MASC_KEEPER_METRICS_MAX_ROTATED"] in
  Fun.protect ~finally:(fun () ->
    List.iter (fun (name, value) -> match value with
      | Some value -> Unix.putenv name value | None -> Unix.unsetenv name) before;
    Fs_compat.remove_tree base) (fun () ->
    Unix.putenv "MASC_KEEPER_METRICS_MAX_BYTES" "1";
    Unix.putenv "MASC_KEEPER_METRICS_MAX_ROTATED" "2";
    let path = make_keeper_dir base "rotated.history" in
    let now = now_unix () in
    let row at = match success_entry ~model:"model" ~ts:at () with
      | `Assoc fields -> `Assoc (("provider_context", `Assoc [
          "executed_runtime_id", `String "account.model"]) :: fields)
      | _ -> fail "expected object" in
    write_decisions path [row (now -. 90000.); row (now -. 30.)];
    Masc.Keeper_types_support.append_jsonl_line path (row (now -. 20.));
    Masc.Keeper_types_support.append_jsonl_line path (row (now -. 10.));
    (* Noncanonical suffixes are not producer-owned retained logs. *)
    write_decisions (path ^ ".backup") [row (now -. 1.)];
    let stats = (List.hd (complete (read_history base)).rh_runtimes).rh_stats in
    check int "all in-window rotations count, old and unrelated files excluded" 3
      stats.entry_count;
    check int "recent list includes retained rotated samples" 3
      (List.length stats.recent_entries))

let () =
  run "Model_inference_metrics" [
    "basics", [
      test_case "existing projections propagate incomplete decision reads" `Quick test_existing_projections_refuse_partial_decisions;
      test_case "runtime history preserves yielded non-error outcomes" `Quick test_runtime_history_keeps_non_error_outcomes;
      test_case "runtime history counts every reading" `Quick test_runtime_history_counts_every_reading;
      test_case "runtime buckets hold what settled in each hour" `Quick test_runtime_buckets_hold_what_settled_in_each_hour;
      test_case "decision outcome validation" `Quick test_decision_outcome_validation;
      test_case "unrenderable timestamp is a typed invalid row" `Quick test_unrenderable_decision_timestamp;
      test_case "runtime history includes retained rotated logs" `Quick test_runtime_history_reads_rotated_decisions;
      test_case "runtime history kept reads match a whole read" `Quick test_runtime_history_kept_reads_match_one_pass;
      test_case "runtime history rows leave the window" `Quick test_runtime_history_rows_leave_the_window;
      test_case "decision logs written before the window are not opened" `Quick
        test_decision_logs_written_before_the_window_are_not_opened;
      test_case "an unread log leaves with its write time" `Quick
        test_an_unread_log_leaves_with_its_write_time;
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
      test_case "recent entries in any file order" `Quick test_recent_entries_ignore_file_order;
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
      test_case "an unreported cost stays unknown" `Quick
        test_cost_parser_keeps_an_unreported_cost_unknown;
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
      test_case "control stops join exactly while cost-only outcomes stay unknown" `Quick
        test_control_stops_and_unobserved_outcomes;
      test_case "fields and cost rows do not override the reporting contract" `Quick
        test_measurements_dont_infer_coverage;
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
      test_case "manual omitted counters stay absent" `Quick test_manual_counter_presence;
      test_case "cache claims are separate from observations" `Quick test_cache_claims_and_observations;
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
      test_case "raw measurements preserve unknown coverage and check overflow" `Quick
        test_raw_measurements_without_report_flags;
    ];
  ]
