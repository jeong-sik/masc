open Alcotest

let check_float_close label expected actual =
  check bool label true (Float.abs (expected -. actual) < 0.001)

let test_ollama_ps_parser_extracts_loaded_models () =
  let json =
    Yojson.Safe.from_string
      {|{"models":[{"name":"qwen3.5:35b-a3b-coding-nvfp4","model":"qwen3.5:35b-a3b-coding-nvfp4","size_vram":21474836480,"context_length":262144,"expires_at":"2026-04-10T00:00:00Z"}]}|}
  in
  let models = Masc.Tool_local_runtime_probe.ollama_loaded_models_of_ps_json json in
  let open Yojson.Safe.Util in
  check int "one loaded model" 1 (List.length models);
  let model = List.hd models in
  check (option string) "name extracted"
    (Some "qwen3.5:35b-a3b-coding-nvfp4")
    (model |> member "name" |> to_string_option);
  check (option int) "context length extracted" (Some 262144)
    (match model |> member "context_length" with
    | `Int value -> Some value
    | _ -> None)

let test_ollama_generate_parser_computes_tok_per_second () =
  let json =
    Yojson.Safe.from_string
      {|{"response":"READY","done":true,"done_reason":"stop","total_duration":9104952708,"load_duration":3338399458,"prompt_eval_count":20,"prompt_eval_duration":337442459,"eval_count":311,"eval_duration":5428288000,"thinking":"hidden"}|}
  in
  let run_json =
    Masc.Tool_local_runtime_probe.ollama_probe_run_of_generate_json ~run_index:1
      ~http_status:(Some 200) ~wall_clock_ms:9120 json
  in
  let prompt_tps =
    Option.value ~default:(-1.0) run_json.prompt_tokens_per_second
  in
  let generation_tps =
    Option.value ~default:(-1.0) run_json.generation_tokens_per_second
  in
  check_float_close "prompt tok/sec computed" 59.2693642029203 prompt_tps;
  check_float_close "generation tok/sec computed" 57.2924649539597
    generation_tps;
  check bool "thinking detected" true run_json.thinking_present;
  check (option string) "response preview kept" (Some "READY")
    run_json.response_preview

let test_request_body_omits_keep_alive_by_default () =
  let json =
    Masc.Tool_local_runtime_probe.request_body_json
      ~think_enabled:false ~keep_alive:None
      ~model_id:"qwen3.5:35b-a3b-coding-nvfp4" ~prompt:"READY" ~max_tokens:8
    |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  check (option string) "keep_alive omitted"
    None
    (json |> member "keep_alive" |> to_string_option);
  check bool "thinking disabled by default" false
    (json |> member "think" |> to_bool)

let test_request_body_can_enable_thinking () =
  let json =
    Masc.Tool_local_runtime_probe.request_body_json ~think_enabled:true
      ~keep_alive:None ~model_id:"qwen3.5:35b-a3b-coding-nvfp4" ~prompt:"READY"
      ~max_tokens:8
    |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  check bool "thinking can be requested" true
    (json |> member "think" |> to_bool)

let test_request_body_keeps_explicit_keep_alive () =
  let json =
    Masc.Tool_local_runtime_probe.request_body_json
      ~think_enabled:false ~keep_alive:(Some "90s")
      ~model_id:"qwen3.5:35b-a3b-coding-nvfp4" ~prompt:"READY" ~max_tokens:8
    |> Yojson.Safe.from_string
  in
  let open Yojson.Safe.Util in
  check (option string) "keep_alive included"
    (Some "90s")
    (json |> member "keep_alive" |> to_string_option)

let test_think_mode_parses_adaptive_policy () =
  let parse raw =
    Masc.Tool_local_runtime_probe.ollama_probe_think_mode_of_string raw
    |> Option.map
         Masc.Tool_local_runtime_probe.ollama_probe_think_mode_to_string
  in
  check (option string) "auto parsed" (Some "auto") (parse " auto ");
  check (option string) "disabled alias parsed" (Some "disabled")
    (parse "off");
  check (option string) "enabled alias parsed" (Some "enabled")
    (parse "YES");
  check (option string) "invalid rejected" None (parse "maybe")

let test_auto_think_policy_prioritizes_response () =
  check bool "auto disables thinking for readiness" false
    (Masc.Tool_local_runtime_probe.effective_think_enabled
       Masc.Tool_local_runtime_probe.Think_auto);
  check bool "enabled opts into thinking" true
    (Masc.Tool_local_runtime_probe.effective_think_enabled
       Masc.Tool_local_runtime_probe.Think_enabled)

let test_runtime_probe_reports_effective_think_mode () =
  let open Yojson.Safe.Util in
  let run mode =
    Eio_main.run @@ fun _env ->
    Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
      ~server_url:"http://127.0.0.1:1" ~model:"dummy-probe-model" ~think_mode:mode
      ~timeout_sec:3 ~ps_timeout_sec:1 ()
  in
  let auto = run Masc.Tool_local_runtime_probe.Think_auto in
  check string "auto mode reported" "auto"
    (auto |> member "think_mode" |> to_string);
  check bool "auto effective think false" false
    (auto |> member "think" |> to_bool);
  let enabled = run Masc.Tool_local_runtime_probe.Think_enabled in
  check string "enabled mode reported" "enabled"
    (enabled |> member "think_mode" |> to_string);
  check bool "enabled effective think true" true
    (enabled |> member "think" |> to_bool)

let test_runtime_probe_status_only_skip_reports_reason () =
  let json =
    Eio_main.run @@ fun _env ->
    Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
      ~server_url:"http://127.0.0.1:1" ~model:"dummy-probe-model" ~run_generate:false
      ~timeout_sec:3 ~ps_timeout_sec:1 ()
  in
  let open Yojson.Safe.Util in
  check string "skip reason reported" "status_only"
    (json |> member "generate_skip_reason" |> to_string);
  check bool "status-only flag reported" false
    (json |> member "run_generate" |> to_bool)

let test_runtime_probe_preserves_positive_timeout () =
  let timeout_of requested =
    Eio_main.run @@ fun _env ->
    Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
      ~server_url:"http://127.0.0.1:1"
      ~model:"dummy-probe-model"
      ~run_generate:false
      ~timeout_sec:requested
      ~ps_timeout_sec:1
      ()
    |> Yojson.Safe.Util.member "timeout_sec"
    |> Yojson.Safe.Util.to_int
  in
  check int "below old floor is unchanged" 1 (timeout_of 1);
  check int "above old cap is unchanged" 301 (timeout_of 301)

let test_runtime_probe_rejects_nonpositive_timeout () =
  check_raises
    "zero timeout is rejected before I/O"
    (Invalid_argument "timeout_sec must be a positive integer (got 0)")
    (fun () ->
      ignore
        (Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
           ~server_url:"http://127.0.0.1:1"
           ~timeout_sec:0
           ()))

let test_dispatch_rejects_invalid_timeout_before_authorization () =
  let authorization_calls = ref 0 in
  let authorize_external_effect ~operation:_ ~input:_ ~continue:_ =
    incr authorization_calls;
    fail "invalid input must not reach authorization"
  in
  let context : Masc.Tool_local_runtime_core.context =
    {
      config = Masc.Workspace.default_config "/tmp";
      agent_name = "probe-timeout-test";
      caller = Masc.Lane_addon_sources.Operator_configuration;
      authorize_external_effect = Some authorize_external_effect;
    }
  in
  let expect_rejection label timeout_json =
    match
      Masc.Tool_local_runtime.dispatch context
        ~name:"masc_runtime_ollama_probe"
        ~args:(`Assoc [ ("timeout_sec", timeout_json) ])
    with
    | None -> fail "Ollama probe handler was not selected"
    | Some result ->
        check bool (label ^ " failed") true (Tool_result.is_failed result);
        check
          bool
          (label ^ " is a typed workflow rejection")
          true
          (Tool_result.failure_class result
           = Some Tool_result.Workflow_rejection)
  in
  expect_rejection "non-positive timeout" (`Int 0);
  expect_rejection "wrong-shape timeout" (`String "301");
  check int "authorization was not invoked" 0 !authorization_calls

(* #24851 stopped timeout_sec from quietly rewriting operator intent. The
   knobs beside it kept doing it: probe_runs 10 ran 4 times and reported ok,
   and ps_timeout_sec was declared on the function but never read from the
   tool arguments at all, so it was pinned at its default. #25006 brings the
   three in line -- same rejection shape, same place, before the Gate. *)
let test_bounded_knobs_are_rejected_not_rewritten () =
  let cases =
    [ ("probe_runs above range", "probe_runs must be an integer in [1, 4] (got 10)",
       fun () ->
         Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
           ~server_url:"http://127.0.0.1:1" ~probe_runs:10 ())
    ; ("probe_runs below range", "probe_runs must be an integer in [1, 4] (got 0)",
       fun () ->
         Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
           ~server_url:"http://127.0.0.1:1" ~probe_runs:0 ())
    ; ("max_tokens above range", "max_tokens must be an integer in [1, 128] (got 129)",
       fun () ->
         Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
           ~server_url:"http://127.0.0.1:1" ~max_tokens:129 ())
    ; ("ps_timeout_sec above range",
       "ps_timeout_sec must be an integer in [1, 30] (got 31)",
       fun () ->
         Masc.Tool_local_runtime_probe.runtime_ollama_probe_json
           ~server_url:"http://127.0.0.1:1" ~ps_timeout_sec:31 ())
    ]
  in
  List.iter
    (fun (label, message, run) ->
      check_raises label (Invalid_argument message) (fun () -> ignore (run ())))
    cases

let test_dispatch_rejects_bounded_knobs_before_authorization () =
  let authorization_calls = ref 0 in
  let authorize_external_effect ~operation:_ ~input:_ ~continue:_ =
    incr authorization_calls;
    fail "out-of-range input must not reach authorization"
  in
  let context : Masc.Tool_local_runtime_core.context =
    {
      config = Masc.Workspace.default_config "/tmp";
      agent_name = "probe-bounds-test";
      caller = Masc.Lane_addon_sources.Operator_configuration;
      authorize_external_effect = Some authorize_external_effect;
    }
  in
  let expect_rejection label args =
    match
      Masc.Tool_local_runtime.dispatch context
        ~name:"masc_runtime_ollama_probe"
        ~args:(`Assoc args)
    with
    | None -> fail "Ollama probe handler was not selected"
    | Some result ->
        check bool (label ^ " failed") true (Tool_result.is_failed result);
        check bool
          (label ^ " is a typed workflow rejection")
          true
          (Tool_result.failure_class result = Some Tool_result.Workflow_rejection)
  in
  expect_rejection "probe_runs above range" [ ("probe_runs", `Int 10) ];
  expect_rejection "max_tokens above range" [ ("max_tokens", `Int 500) ];
  expect_rejection "ps_timeout_sec above range" [ ("ps_timeout_sec", `Int 60) ];
  (* A string where an integer belongs used to read back as the default and
     run a probe the caller never asked for. *)
  expect_rejection "wrong-shape probe_runs" [ ("probe_runs", `String "2") ];
  expect_rejection "wrong-shape max_tokens" [ ("max_tokens", `Bool true) ];
  (* Every other argument follows the same rule: a string where a boolean
     belongs is refused, not read as the default. *)
  expect_rejection "wrong-shape run_generate" [ ("run_generate", `String "false") ];
  expect_rejection "wrong-shape generate_when_unloaded"
    [ ("generate_when_unloaded", `Int 0) ];
  expect_rejection "wrong-shape think" [ ("think", `String "no") ];
  expect_rejection "unknown think_mode" [ ("think_mode", `String "sometimes") ];
  expect_rejection "wrong-shape think_mode" [ ("think_mode", `Bool true) ];
  expect_rejection "wrong-shape server_url" [ ("server_url", `Int 11434) ];
  expect_rejection "wrong-shape model" [ ("model", `List []) ];
  expect_rejection "wrong-shape prompt" [ ("prompt", `Bool false) ];
  expect_rejection "wrong-shape keep_alive" [ ("keep_alive", `Int 5) ];
  check int "authorization was not invoked" 0 !authorization_calls

(* Arguments that match their declared types pass the parse and reach the
   Gate. The stand-in authorizer answers without running the probe. *)
let test_dispatch_forwards_well_formed_arguments_to_authorization () =
  let authorization_calls = ref 0 in
  let authorize_external_effect ~operation ~input:_ ~continue:_ =
    incr authorization_calls;
    Tool_result.ok
      ~tool_name:operation
      ~start_time:(Tool_timing.start ())
      {|{"ok":true,"effect":"intercepted"}|}
  in
  let context : Masc.Tool_local_runtime_core.context =
    {
      config = Masc.Workspace.default_config "/tmp";
      agent_name = "probe-well-formed-test";
      caller = Masc.Lane_addon_sources.Operator_configuration;
      authorize_external_effect = Some authorize_external_effect;
    }
  in
  let reaches_authorization label args =
    match
      Masc.Tool_local_runtime.dispatch context
        ~name:"masc_runtime_ollama_probe"
        ~args:(`Assoc args)
    with
    | None -> fail "Ollama probe handler was not selected"
    | Some result ->
        check bool (label ^ " was not rejected") false
          (Tool_result.is_failed result)
  in
  reaches_authorization "no arguments" [];
  reaches_authorization "every argument well-formed"
    [ ("server_url", `String "http://127.0.0.1:1")
    ; ("model", `String "probe-model")
    ; ("prompt", `String "ping")
    ; ("keep_alive", `String "1m")
    ; ("probe_runs", `Int 1)
    ; ("max_tokens", `Int 4)
    ; ("ps_timeout_sec", `Int 1)
    ; ("timeout_sec", `Int 3)
    ; ("think_mode", `String "disabled")
    ; ("generate_when_unloaded", `Bool false)
    ; ("run_generate", `Bool false)
    ];
  reaches_authorization "think shorthand" [ ("think", `Bool true) ];
  check int "authorization was invoked once per call" 3 !authorization_calls

let test_normalize_server_url_strips_trailing_slashes () =
  check string "normalizes trailing slash" "http://127.0.0.1:11434"
    (Masc.Tool_local_runtime_probe.normalize_ollama_server_url
       " http://127.0.0.1:11434/// ")

let test_endpoint_urls_use_normalized_base () =
  check string "ps endpoint normalized" "http://127.0.0.1:11434/api/ps"
    (Masc.Tool_local_runtime_probe.ollama_ps_url
       "http://127.0.0.1:11434/");
  check string "generate endpoint normalized"
    "http://127.0.0.1:11434/api/generate"
    (Masc.Tool_local_runtime_probe.ollama_generate_url
       "http://127.0.0.1:11434///")

(* SystemOne joins Ollama's /v1/systemone to the endpoint runtime.toml
   declares. The local Ollama's endpoint is its root; Ollama Cloud's already
   ends in /v1, which the join must not repeat. *)
let test_systemone_url_joins_the_declared_endpoint () =
  check string "local Ollama root" "http://127.0.0.1:11434/v1/systemone"
    (Masc.Tool_local_runtime_systemone.url_of_endpoint "http://127.0.0.1:11434");
  check string "Ollama Cloud endpoint carrying /v1" "https://ollama.com/v1/systemone"
    (Masc.Tool_local_runtime_systemone.url_of_endpoint "https://ollama.com/v1")

(* A model reads the cause, never the URL it sent: a bare "curl" left a
   Keeper retrying one unresolvable host 16 times. A code without a named
   cause is still reported by number. *)
let test_transport_failure_names_its_cause () =
  let module H = Masc.Tool_local_runtime_http in
  check string "unresolvable host" "curl exit 6 (could not resolve host)"
    (H.transport_failure_cause (H.Curl_exited 6));
  check string "timeout" "curl exit 28 (timed out)"
    (H.transport_failure_cause (H.Curl_exited 28));
  check string "unnamed code keeps its number" "curl exit 99"
    (H.transport_failure_cause (H.Curl_exited 99));
  check string "a signal is named without OCaml's number"
    "curl was killed by a signal"
    (H.transport_failure_cause (H.Curl_signaled Sys.sigkill));
  (* The runner's own budget usually stops curl first and reports a
     synthesized exit; that is a timeout, not curl's code 124. *)
  check bool "the runner's timeout is a timeout" true
    (H.transport_failure_of_status Process_eio.timed_out_status = Some H.Timed_out);
  check string "timeout cause" "timed out before curl answered"
    (H.transport_failure_cause H.Timed_out);
  check bool "curl's own exit keeps its code" true
    (H.transport_failure_of_status (Unix.WEXITED 6) = Some (H.Curl_exited 6));
  check bool "success is no failure" true
    (H.transport_failure_of_status (Unix.WEXITED 0) = None);
  check string "operator text keeps the url" "curl exit code 6 for https://example.invalid/"
    (H.transport_failure_to_string ~url:"https://example.invalid/" (H.Curl_exited 6))

let test_response_with_headers_splits_status_headers_and_body () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  (match
     split
       "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nMcp-Session-Id: sess-1\r\n\r\nevent: message\ndata: {}\n\n"
   with
   | Some r ->
       check int "status" 200 r.status;
       check (option string) "header keeps the name as written" (Some "sess-1")
         (List.assoc_opt "Mcp-Session-Id" r.headers);
       check (option string) "content type" (Some "text/event-stream")
         (List.assoc_opt "Content-Type" r.headers);
       (* The blank line inside an event stream belongs to the body. *)
       check string "body is everything after the first blank line"
         "event: message\ndata: {}\n\n" r.body
   | None -> fail "expected a response");
  (match split "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\n\r\n" with
   | Some r ->
       check int "no-body status" 202 r.status;
       check string "no body" "" r.body
   | None -> fail "expected a response for an empty body");
  (* Bare LF, as a proxy or a fixture may write. *)
  (match split "HTTP/1.1 200 OK\nX-A: b\n\n{\"ok\":true}" with
   | Some r -> check string "bare lf body" "{\"ok\":true}" r.body
   | None -> fail "expected a response for bare lf")

let test_response_with_headers_tolerates_odd_framing () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  (match split "HTTP/1.1  200  OK\r\nX-A: b\r\n\r\nbody" with
   | Some r -> check int "two spaces" 200 r.status
   | None -> fail "expected a response with two spaces in the status line");
  (match split "\r\nHTTP/1.1 200 OK\r\n\r\nbody" with
   | Some r -> check string "leading blank line" "body" r.body
   | None -> fail "expected a response after a leading blank line");
  (* Read in one pass: 40k interim blocks and then a response. *)
  let interim = Buffer.create (40_000 * 27) in
  for _ = 1 to 40_000 do
    Buffer.add_string interim "HTTP/1.1 100 Continue\r\n\r\n"
  done;
  Buffer.add_string interim "HTTP/1.1 200 OK\r\n\r\nx";
  (match split (Buffer.contents interim) with
   | Some r ->
       check int "final status" 200 r.status;
       check string "body" "x" r.body
   | None -> fail "expected a response after many interim blocks")

let test_response_with_headers_skips_an_interim_block () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  (match split "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nX-A: b\r\n\r\nbody" with
   | Some r ->
       check int "the final status, not the interim one" 200 r.status;
       check string "body" "body" r.body
   | None -> fail "expected a response after the interim block")

let test_response_with_headers_refuses_what_is_not_a_response () =
  let split = Masc.Tool_local_runtime_http.split_http_response_with_headers in
  check bool "plain text" true (split "not http\r\n\r\nbody" = None);
  check bool "no end of header block" true (split "HTTP/1.1 200 OK\r\nX-A: b" = None);
  check bool "empty" true (split "" = None)

let test_curl_post_response_argv_includes_headers_and_one_content_type () =
  let headers =
    [ ("Authorization", "Bearer " ^ "k"); ("Accept", "application/json, text/event-stream") ]
  in
  let body_json = "{\"a\":1}" in
  let argv =
    Masc.Tool_local_runtime_http.curl_post_json_response_argv_for_test ~timeout_sec:7
      ~headers ~url:"https://example.invalid/mcp" ~body_json ()
  in
  let config =
    Masc.Tool_local_runtime_http.curl_post_json_config_for_test ~headers ~body_json
  in
  check string "argv0" "curl" (List.hd argv);
  check string "-q first so ~/.curlrc is not read" "-q" (List.nth argv 1);
  check bool "-g disables URL globbing" true (List.mem "-g" argv);
  check bool "reads config from stdin" true
    (List.exists2 (fun a b -> String.equal a "-K" && String.equal b "-")
       (List.filteri (fun i _ -> i < List.length argv - 1) argv) (List.tl argv));
  check bool "response headers are asked for" true (List.mem "-i" argv);
  (* Through an HTTPS proxy curl would print the CONNECT block first. *)
  check bool "no proxy CONNECT block in the output" true
    (List.mem "--suppress-connect-headers" argv);
  check bool "no write-out: the status line carries the status" false (List.mem "-w" argv);
  check bool "headers stay out of argv" false (List.mem "-H" argv);
  check bool "credentials stay out of argv" false
    (List.exists (fun a -> String_util.contains_substring a "Authorization") argv);
  check bool "body stays out of argv" false (List.mem "-d" argv);
  check bool "-- precedes url" true
    (List.exists2
       (fun a b -> String.equal a "--" && String.equal b "https://example.invalid/mcp")
       (List.filteri (fun i _ -> i < List.length argv - 1) argv) (List.tl argv));
  check string "url last" "https://example.invalid/mcp" (List.nth argv (List.length argv - 1));
  let config_lines = String.split_on_char '\n' config in
  check int "one content type in stdin config" 1
    (List.length
       (List.filter
          (fun line -> String.equal line "header = \"Content-Type: application/json\"")
          config_lines));
  check bool "auth header in stdin config" true
    (List.mem ("header = \"Authorization: Bearer " ^ "k\"") config_lines);
  check bool "body passed via data-raw in stdin config" true
    (List.mem "data-raw = \"{\\\"a\\\":1}\"" config_lines)

let test_curl_get_argv_keeps_curl_as_executable_with_headers () =
  let headers =
    [
      ("User-Agent", "Mozilla/5.0 (compatible; MASC-FetchWeb/1.0)");
      ("Accept-Language", "en-US,en;q=0.8");
    ]
  in
  let argv =
    Masc.Tool_local_runtime_http.curl_get_argv_for_test
      ~timeout_sec:30
      ~headers
      ~follow_redirects:true
      ~max_redirects:3
      ~compressed:true
      ~max_response_bytes:2_000_000
      "https://example.com/page"
  in
  let config = Masc.Tool_local_runtime_http.curl_get_config_for_test ~headers in
  check string "argv0 remains curl" "curl" (List.hd argv);
  check string "-q disables ~/.curlrc and must come first" "-q" (List.nth argv 1);
  check bool "-g disables URL globbing" true (List.mem "-g" argv);
  check bool "headers passed via stdin config, not -H in argv" false (List.mem "-H" argv);
  check bool "-K - present when headers supplied" true (List.mem "-K" argv);
  check bool "stdin config carries header lines" true
    (match config with
     | Some text -> String_util.contains_substring text "header = \"Accept-Language: en-US,en;q=0.8\""
     | None -> false);
  check bool "-- precedes url" true (List.mem "--" argv);
  check bool "redirect arg present" true (List.mem "--location" argv);
  check bool "compression arg present" true (List.mem "--compressed" argv);
  check bool "body cap arg present" true (List.mem "--max-filesize" argv);
  check bool "body cap does not force range response" false (List.mem "--range" argv);
  check bool "curl emits structured metadata" true
    (List.exists
       (fun arg ->
         String_util.contains_substring arg "%{url_effective}"
         && String_util.contains_substring arg "%{content_type}")
       argv);
  check bool "curl is not repeated after headers" false (List.mem "curl" (List.tl argv))

let test_ollama_ps_non_200_is_reported_as_error () =
  check string "ps non-200 surfaced" "ollama ps returned http 503"
    (Masc.Tool_local_runtime_probe.ollama_http_error "ps" (Some 503))

let test_kv_cache_assessment_detects_repeat_improvement () =
  let runs =
    [
      `Assoc
        [
          ("run_index", `Int 1);
          ("prompt_eval_duration_ms", `Float 500.0);
        ];
      `Assoc
        [
          ("run_index", `Int 2);
          ("prompt_eval_duration_ms", `Float 260.0);
        ];
      `Assoc
        [
          ("run_index", `Int 3);
          ("prompt_eval_duration_ms", `Float 280.0);
        ];
    ]
  in
  let assessment = Masc.Tool_local_runtime_probe.kv_cache_assessment_json runs in
  let open Yojson.Safe.Util in
  check string "likely reuse" "likely_reused"
    (assessment |> member "signal" |> to_string);
  check (option int) "best repeat run"
    (Some 2)
    (match assessment |> member "best_repeat_run_index" with
    | `Int value -> Some value
    | _ -> None)

let test_kv_cache_assessment_requires_two_successful_runs () =
  let assessment =
    Masc.Tool_local_runtime_probe.kv_cache_assessment_json
      [ `Assoc [ ("run_index", `Int 1) ] ]
  in
  let open Yojson.Safe.Util in
  check string "insufficient data" "insufficient_data"
    (assessment |> member "signal" |> to_string)

let test_generate_probe_decision_reports_typed_reasons () =
  let decision ?(effective_model = Some "qwen3") ?before_status
      ?before_error ?(run_generate = true) ?(generate_when_unloaded = true)
      ?(effective_model_loaded_before = false) () =
    Masc.Tool_local_runtime_probe.decide_generate_probe ~effective_model
      ~before_status ~before_error ~run_generate ~generate_when_unloaded
      ~effective_model_loaded_before
    |> Masc.Tool_local_runtime_probe.generate_probe_decision_to_string
  in
  check string "no model reason" "no_effective_model"
    (decision ~effective_model:None ());
  check string "status-only reason" "status_only"
    (decision ~run_generate:false ());
  check string "preflight error reason" "ps_error"
    (decision ~before_status:200 ~before_error:"curl exit code 28" ());
  check string "cold model skip reason" "model_unloaded"
    (decision ~before_status:200 ~generate_when_unloaded:false ());
  check string "unknown preflight skip reason" "policy_skip"
    (decision ~generate_when_unloaded:false ());
  check string "default path with no status runs when enabled" "run_generate"
    (decision ());
  check string "loaded model runs even with cold-load disabled" "run_generate"
    (decision ~before_status:200 ~generate_when_unloaded:false
       ~effective_model_loaded_before:true ())

let required_runtime_metadata name =
  match Tool_catalog.registered_metadata name with
  | Some metadata -> metadata
  | None -> failf "missing runtime metadata for %s" name
;;

let test_runtime_tool_authority_matches_effects () =
  let verify = required_runtime_metadata "masc_runtime_verify" in
  check bool "verify requires operator authority" true
    (verify.required_permission = Masc_domain.CanAdmin);
  check (option bool) "verify is not read-only" (Some false) verify.readonly;
  check (option bool) "verify is not idempotent" (Some false) verify.idempotent;
  let probe = required_runtime_metadata "masc_runtime_ollama_probe" in
  check bool "probe requires operator authority" true
    (probe.required_permission = Masc_domain.CanAdmin);
  check (option bool) "probe is not read-only" (Some false) probe.readonly;
  check (option bool) "probe is not idempotent" (Some false) probe.idempotent;
  List.iter
    (fun tool_name ->
      (match
         Auth.authorize_tool_for_principal
           ~agent_name:"runtime-probe-worker"
           ~pat_binding:Authz_types.Pat_binding.Not_pat
           ~role:Masc_domain.Worker
           ~narrowing:Auth.Unnarrowed
           ~tool_name
       with
       | Error (Masc_domain.Auth (Masc_domain.Auth_error.Forbidden _)) -> ()
       | Ok () -> failf "Worker must not invoke operator tool %s" tool_name
       | Error error ->
         failf "unexpected Worker authorization error: %s"
           (Masc_domain.masc_error_to_string error));
      match
        Auth.authorize_tool_for_principal
          ~agent_name:"runtime-probe-admin"
          ~pat_binding:Authz_types.Pat_binding.Not_pat
          ~role:Masc_domain.Admin
          ~narrowing:Auth.Unnarrowed
          ~tool_name
      with
      | Ok () -> ()
      | Error error ->
        failf "Admin must retain %s access: %s" tool_name
          (Masc_domain.masc_error_to_string error))
    [ "masc_runtime_verify"; "masc_runtime_ollama_probe" ]
;;

let test_runtime_verify_pool_selection_fails_closed () =
  let select ?runtime_pool () =
    Masc.Tool_local_runtime_verify.For_testing.select_endpoint_urls_for_pool
      ?runtime_pool
      [ "http://127.0.0.1:19001"; "http://127.0.0.1:19002" ]
  in
  check (option (list string)) "default selects the discovered pool"
    (Some [ "http://127.0.0.1:19001"; "http://127.0.0.1:19002" ])
    (select ());
  check (option (list string)) "runtime id selects one endpoint"
    (Some [ "http://127.0.0.1:19002" ])
    (select ~runtime_pool:"local-19002" ());
  check (option (list string)) "unknown explicit pool selects nothing"
    None
    (select ~runtime_pool:"missing-pool" ())
;;

let test_runtime_verify_requests_external_effect_authorization () =
  let calls = ref [] in
  let authorize_external_effect ~operation ~input ~continue:_ =
    calls := (operation, input) :: !calls;
    Tool_result.ok
      ~tool_name:operation
      ~start_time:(Tool_timing.start ())
      {|{"ok":true,"effect":"intercepted"}|}
  in
  let args = `Assoc [ "runtime_pool", `String "local-19002" ] in
  let context : Masc.Tool_local_runtime_core.context =
    { config = Masc.Workspace.default_config "/tmp"
    ; agent_name = "runtime-verify-effect-test"
    ; caller = Masc.Lane_addon_sources.Operator_configuration
    ; authorize_external_effect = Some authorize_external_effect
    }
  in
  (match
     Masc.Tool_local_runtime.dispatch context ~name:"masc_runtime_verify" ~args
   with
   | Some result ->
     check bool "authorizer intercepts before completion" true
       (Tool_result.is_success result)
   | None -> fail "runtime verify handler was not selected");
  match !calls with
  | [ operation, input ] ->
    check string "exact operation" "masc_runtime_verify" operation;
    check string "complete input"
      (Yojson.Safe.to_string args)
      (Yojson.Safe.to_string input)
  | calls -> failf "expected one authorization request, got %d" (List.length calls)
;;

(* A verification that drops an expectation reports success for a check that
   never ran. An expectation the tool cannot read is refused before the Gate,
   and one that is not a positive integer is refused rather than rewritten. *)
let test_dispatch_rejects_unreadable_verify_expectations_before_authorization () =
  let authorization_calls = ref 0 in
  let authorize_external_effect ~operation:_ ~input:_ ~continue:_ =
    incr authorization_calls;
    fail "unreadable expectation must not reach authorization"
  in
  let context : Masc.Tool_local_runtime_core.context =
    {
      config = Masc.Workspace.default_config "/tmp";
      agent_name = "verify-expectation-test";
      caller = Masc.Lane_addon_sources.Operator_configuration;
      authorize_external_effect = Some authorize_external_effect;
    }
  in
  let expect_rejection label args =
    match
      Masc.Tool_local_runtime.dispatch context
        ~name:"masc_runtime_verify"
        ~args:(`Assoc args)
    with
    | None -> fail "runtime verify handler was not selected"
    | Some result ->
        check bool (label ^ " failed") true (Tool_result.is_failed result);
        check bool
          (label ^ " is a typed workflow rejection")
          true
          (Tool_result.failure_class result = Some Tool_result.Workflow_rejection)
  in
  expect_rejection "string expected_slots" [ ("expected_slots", `String "4") ];
  expect_rejection "zero expected_slots" [ ("expected_slots", `Int 0) ];
  expect_rejection "negative expected_slots" [ ("expected_slots", `Int (-3)) ];
  expect_rejection "null expected_slots" [ ("expected_slots", `Null) ];
  expect_rejection "float expected_ctx" [ ("expected_ctx", `Float 4096.5) ];
  expect_rejection "zero expected_ctx" [ ("expected_ctx", `Int 0) ];
  expect_rejection "numeric expected_model" [ ("expected_model", `Int 7) ];
  expect_rejection "boolean runtime_pool" [ ("runtime_pool", `Bool false) ];
  check int "authorization was not invoked" 0 !authorization_calls

let test_dispatch_forwards_well_formed_verify_arguments_to_authorization () =
  let calls = ref [] in
  let authorize_external_effect ~operation ~input ~continue:_ =
    calls := input :: !calls;
    Tool_result.ok
      ~tool_name:operation
      ~start_time:(Tool_timing.start ())
      {|{"ok":true,"effect":"intercepted"}|}
  in
  let context : Masc.Tool_local_runtime_core.context =
    {
      config = Masc.Workspace.default_config "/tmp";
      agent_name = "verify-well-formed-test";
      caller = Masc.Lane_addon_sources.Operator_configuration;
      authorize_external_effect = Some authorize_external_effect;
    }
  in
  let reaches_authorization label args =
    match
      Masc.Tool_local_runtime.dispatch context
        ~name:"masc_runtime_verify"
        ~args
    with
    | None -> fail "runtime verify handler was not selected"
    | Some result ->
        check bool (label ^ " was not rejected") false
          (Tool_result.is_failed result)
  in
  let complete =
    `Assoc
      [ ("runtime_pool", `String "local-19002")
      ; ("expected_model", `String "probe-model")
      ; ("expected_slots", `Int 2)
      ; ("expected_ctx", `Int 4096)
      ]
  in
  reaches_authorization "no arguments" (`Assoc []);
  reaches_authorization "every argument well-formed" complete;
  check int "authorization was invoked once per call" 2 (List.length !calls);
  check string "authorizer saw the complete input"
    (Yojson.Safe.to_string complete)
    (Yojson.Safe.to_string (List.hd !calls))

let test_validate_ollama_server_url_accepts_valid_targets () =
  List.iter
    (fun (raw, expected) ->
      match Masc.Tool_local_runtime_probe.validate_ollama_server_url raw with
      | Ok normalized -> check string raw expected normalized
      | Error err -> failf "expected %S to be valid, got error: %s" raw err)
    [ ("http://127.0.0.1:11434", "http://127.0.0.1:11434")
    ; (" http://localhost:11434/// ", "http://localhost:11434")
    ; ("http://[::1]:11434", "http://[::1]:11434")
    ; ("http://192.168.1.50:11434", "http://192.168.1.50:11434")
    ; ("https://ollama-01.internal:11434", "https://ollama-01.internal:11434")
    ; ("http://gpu1.local.:11434", "http://gpu1.local.:11434")
    ]

let test_validate_ollama_server_url_rejects_ssrf_and_numeric_bypasses () =
  List.iter
    (fun raw ->
      match Masc.Tool_local_runtime_probe.validate_ollama_server_url raw with
      | Error _ -> ()
      | Ok accepted -> failf "expected %S to be rejected, got Ok %S" raw accepted)
    [ (* Non-canonical numeric/hex/octal/shorthand IPv4 bypasses for 169.254.169.254 *)
      "http://2852039166/"
    ; "http://0xa9fea9fe/"
    ; "http://0xA9FEA9FE/"
    ; "http://0251.0376.0251.0376/"
    ; "http://169.254.43518/"
    ; "http://0xa9.0xfe.0xa9.0xfe/"
    ; "http://127.1/"
    ; "http://0/"
    ; "http://0x0/"
    ; (* Canonical link-local, unspecified, NAT64, IPv4-mapped, IMDS, metadata *)
      "http://169.254.169.254/"
    ; "http://169.254.169.254./"
    ; "http://169.254.169.254../"
    ; "http://0.0.0.0:11434/"
    ; "http://0.1.2.3:11434/"
    ; "http://[::ffff:169.254.169.254]/"
    ; "http://[64:ff9b::169.254.169.254]/"
    ; "http://[fe80::1]/"
    ; "http://[fe80::1%25eth0]/"
    ; "http://[fd00:ec2::254]/"
    ; "http://[::]/"
    ; "http://metadata.google.internal/"
    ; "http://metadata.goog/"
    ; (* Percent-encoded authority, non-HTTP schemes, userinfo, query, fragment, traversal *)
      "http://%31%36%39.254.169.254/"
    ; "file:///etc/passwd"
    ; "gopher://127.0.0.1:11434/"
    ; "http://user:pass@127.0.0.1:11434"
    ; "http://127.0.0.1:11434?a=1"
    ; "http://127.0.0.1:11434#frag"
    ; "http://127.0.0.1:11434/../secret"
    ]

let test_dispatch_rejects_disallowed_server_url_before_authorization () =
  let authorization_calls = ref 0 in
  let authorize_external_effect ~operation:_ ~input:_ ~continue:_ =
    incr authorization_calls;
    fail "disallowed server_url must not reach authorization"
  in
  let context : Masc.Tool_local_runtime_core.context =
    { config = Masc.Workspace.default_config "/tmp"
    ; agent_name = "probe-ssrf-test"
    ; caller = Masc.Lane_addon_sources.Operator_configuration
    ; authorize_external_effect = Some authorize_external_effect
    }
  in
  List.iter
    (fun url ->
      match
        Masc.Tool_local_runtime.dispatch context
          ~name:"masc_runtime_ollama_probe"
          ~args:(`Assoc [ ("server_url", `String url) ])
      with
      | None -> fail "Ollama probe handler was not selected"
      | Some result ->
          check bool (url ^ " failed") true (Tool_result.is_failed result);
          check bool (url ^ " is a typed workflow rejection") true
            (Tool_result.failure_class result = Some Tool_result.Workflow_rejection))
    [ "http://2852039166/"
    ; "http://0xa9fea9fe/"
    ; "http://0251.0376.0251.0376/"
    ; "http://169.254.43518/"
    ; "file:///etc/passwd"
    ];
  check int "authorization was not invoked" 0 !authorization_calls

let test_ollama_resolution_pinning_rejects_disallowed_dns_and_pins_curl () =
  let module P = Masc.Tool_local_runtime_probe.For_testing in
  let module H = Masc.Tool_local_runtime_http in
  let ip raw = Ipaddr.of_string_exn raw in
  (* IP literal skips resolver and returns Ok None. *)
  let resolver_called = ref false in
  (match
     P.pin_ollama_resolution
       ~resolve:(fun ~host:_ ~port:_ -> resolver_called := true; Ok [ ip "127.0.0.1" ])
       "http://127.0.0.1:11434"
   with
   | Ok None -> check bool "resolver skipped for IP literal" false !resolver_called
   | Ok (Some _) -> fail "unexpected pinned resolution for IP literal"
   | Error err -> fail ("unexpected error for IP literal: " ^ err));
  (* Any disallowed resolved IP causes rejection. *)
  List.iter
    (fun (label, ips) ->
      match
        P.pin_ollama_resolution
          ~resolve:(fun ~host:_ ~port:_ -> Ok ips)
          "http://rebind.local:11434"
      with
      | Error _ -> ()
      | Ok _ -> failf "expected DNS result (%s) to be rejected" label)
    [ ("link-local v4", [ ip "169.254.169.254" ])
    ; ("mixed allowed and link-local", [ ip "127.0.0.1"; ip "169.254.169.254" ])
    ; ("link-local v6", [ ip "fe80::1" ])
    ; ("aws imds v6", [ ip "fd00:ec2::254" ])
    ; ("v4-mapped link-local", [ ip "::ffff:169.254.169.254" ])
    ; ("nat64 link-local", [ ip "64:ff9b::169.254.169.254" ])
    ; ("unspecified v4", [ ip "0.0.0.0" ])
    ; ("empty resolution", [])
    ];
  (* Allowed DNS resolution pins curl --resolve and disables proxies. *)
  match
    P.pin_ollama_resolution
      ~resolve:(fun ~host:_ ~port:_ -> Ok [ ip "127.0.0.1"; ip "::1" ])
      "http://ollama.local:11434"
  with
  | Error err -> fail ("expected valid resolution to pin: " ^ err)
  | Ok None -> fail "expected pinned resolution for hostname"
  | Ok (Some pinned) ->
      let argv =
        H.curl_post_json_argv_for_test ~timeout_sec:5 ~pinned_resolution:pinned
          ~url:"http://ollama.local:11434/api/generate" ()
      in
      let rec values flag = function
        | name :: value :: rest when String.equal name flag ->
            value :: values flag rest
        | _ :: rest -> values flag rest
        | [] -> []
      in
      check (list string) "proto restricted" [ "=http,https" ] (values "--proto" argv);
      check (list string) "proto-redir restricted" [ "=http,https" ]
        (values "--proto-redir" argv);
      check (list string) "noproxy set when pinned" [ "*" ] (values "--noproxy" argv);
      check (list string) "resolve pins admitted addresses"
        [ "ollama.local:11434:127.0.0.1,[::1]" ]
        (values "--resolve" argv)

let () =
  run "tool_local_runtime_probe"
    [
      ( "url_validation",
        [
          test_case "accepts valid local and LAN Ollama URLs" `Quick
            test_validate_ollama_server_url_accepts_valid_targets;
          test_case "rejects SSRF and non-canonical numeric/hex/octal/shorthand hosts" `Quick
            test_validate_ollama_server_url_rejects_ssrf_and_numeric_bypasses;
          test_case "dispatch rejects disallowed server_url before authorization" `Quick
            test_dispatch_rejects_disallowed_server_url_before_authorization;
          test_case "resolution pinning rejects disallowed DNS and pins curl" `Quick
            test_ollama_resolution_pinning_rejects_disallowed_dns_and_pins_curl;
        ] );
      ( "ps",
        [
          test_case "extracts loaded models" `Quick
            test_ollama_ps_parser_extracts_loaded_models;
        ] );
      ( "generate",
        [
          test_case "normalizes server url before endpoint join" `Quick
            test_normalize_server_url_strips_trailing_slashes;
          test_case "builds normalized endpoint urls" `Quick
            test_endpoint_urls_use_normalized_base;
          test_case "SystemOne joins its path to the declared endpoint" `Quick
            test_systemone_url_joins_the_declared_endpoint;
          test_case "response with headers splits status, headers and body" `Quick
            test_response_with_headers_splits_status_headers_and_body;
          test_case "response with headers skips an interim block" `Quick
            test_response_with_headers_skips_an_interim_block;
          test_case "response with headers tolerates odd framing" `Quick
            test_response_with_headers_tolerates_odd_framing;
          test_case "response with headers refuses what is not a response" `Quick
            test_response_with_headers_refuses_what_is_not_a_response;
          test_case "curl post response argv asks for headers, one content type" `Quick
            test_curl_post_response_argv_includes_headers_and_one_content_type;
          test_case "curl argv keeps executable before headers" `Quick
            test_curl_get_argv_keeps_curl_as_executable_with_headers;
          test_case "transport failure names its cause" `Quick
            test_transport_failure_names_its_cause;
          test_case "reports ps non-200 as error" `Quick
            test_ollama_ps_non_200_is_reported_as_error;
          test_case "omits keep_alive by default" `Quick
            test_request_body_omits_keep_alive_by_default;
          test_case "can enable thinking explicitly" `Quick
            test_request_body_can_enable_thinking;
          test_case "keeps explicit keep_alive when requested" `Quick
            test_request_body_keeps_explicit_keep_alive;
          test_case "parses adaptive think policy" `Quick
            test_think_mode_parses_adaptive_policy;
          test_case "auto think policy prioritizes response" `Quick
            test_auto_think_policy_prioritizes_response;
          test_case "runtime probe reports effective think mode" `Quick
            test_runtime_probe_reports_effective_think_mode;
          test_case "status-only skip reports reason" `Quick
            test_runtime_probe_status_only_skip_reports_reason;
          test_case "preserves every positive explicit timeout" `Quick
            test_runtime_probe_preserves_positive_timeout;
          test_case "rejects non-positive timeout before I/O" `Quick
            test_runtime_probe_rejects_nonpositive_timeout;
          test_case "rejects invalid timeout before authorization" `Quick
            test_dispatch_rejects_invalid_timeout_before_authorization;
          test_case "computes tok per second from generate response" `Quick
            test_ollama_generate_parser_computes_tok_per_second;
        ] );
      ( "kv_assessment",
        [
          test_case "detects likely reuse from repeated prompt eval drop" `Quick
            test_kv_cache_assessment_detects_repeat_improvement;
          test_case "needs at least two successful runs" `Quick
            test_kv_cache_assessment_requires_two_successful_runs;
          test_case "generate probe decision reports typed reasons" `Quick
            test_generate_probe_decision_reports_typed_reasons;
        ] );
      ( "policy",
        [
          test_case "authority and execution policy match effects" `Quick
            test_runtime_tool_authority_matches_effects;
          test_case "explicit runtime pool selection fails closed" `Quick
            test_runtime_verify_pool_selection_fails_closed;
          test_case "runtime verify requests external effect authorization" `Quick
            test_runtime_verify_requests_external_effect_authorization;
        ] );
      ( "verify_expectations",
        [
          test_case "unreadable expectations are rejected before authorization" `Quick
            test_dispatch_rejects_unreadable_verify_expectations_before_authorization;
          test_case "well-formed arguments reach authorization" `Quick
            test_dispatch_forwards_well_formed_verify_arguments_to_authorization;
        ] );
      ( "bounded_knobs",
        [
          test_case "out-of-range knobs are rejected, not rewritten" `Quick
            test_bounded_knobs_are_rejected_not_rewritten;
          test_case "dispatch rejects them before authorization" `Quick
            test_dispatch_rejects_bounded_knobs_before_authorization;
          test_case "dispatch forwards well-formed arguments to authorization" `Quick
            test_dispatch_forwards_well_formed_arguments_to_authorization;
        ] );
    ]
