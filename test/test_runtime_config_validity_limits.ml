open Alcotest
open Test_runtime_config_validity_fixture

let test_runtime_toml_parses_optional_max_concurrent () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     max-concurrent = 7\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse optional max-concurrent:\n%s" rendered
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "explicit max-concurrent opt-in" (Some 7)
         binding.Runtime_schema.max_concurrent
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* return-progress is a step's opt-in (like keep-alive /
   num-ctx) that asks an OpenAI-compat server to stream prompt_progress chunks
   during prefill. Omitted must stay None — only an explicit declaration may
   put the field on the wire. *)
let test_runtime_toml_parses_optional_return_progress () =
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", return-progress = true }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse optional return-progress:\n%s" rendered
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option bool) "explicit return-progress opt-in" (Some true)
         binding.Runtime_schema.return_progress
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* An R1-style reasoning model can restate the same thought until the turn
   dies, and Ollama's own control for that is repeat_penalty over
   repeat_last_n tokens. Neither could be declared at all, so the remedy was
   unreachable from configuration. A step states them, as it does keep-alive
   and num-ctx: both are Ollama options rather than a portable sampling knob. *)
let test_runtime_toml_parses_repetition_samplers () =
  let content =
    "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-penalty = 1.15, repeat-last-n = 1024 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (err : Runtime_toml.parse_error) ->
        Printf.sprintf "%s: %s" err.path err.message)
      |> String.concat "\n"
    in
    failf "runtime TOML should parse the repetition samplers:\n%s" rendered
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "explicit repeat-last-n" (Some 1024)
         binding.Runtime_schema.repeat_last_n;
       (match binding.Runtime_schema.repeat_penalty with
        | Some value -> check bool "explicit repeat-penalty" true (Float.equal value 1.15)
        | None -> failf "repeat-penalty should be declared")
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_toml_omitted_repetition_samplers_stay_none () =
  let content = "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n" in
  match Runtime_toml.parse_string content with
  | Error _ -> failf "runtime TOML without the samplers should still parse"
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "omitted repeat-last-n stays None" None
         binding.Runtime_schema.repeat_last_n;
       check bool "omitted repeat-penalty stays None" true
         (Option.is_none binding.Runtime_schema.repeat_penalty)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* 0 and below would silence the sampler while reading as "configured", so the
   declaration is rejected instead of being carried onto the wire. *)
let test_runtime_toml_rejects_non_positive_repeat_penalty () =
  let content = "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-penalty = 0.0 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n" in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "repeat-penalty = 0.0 should be rejected"
  | Error errs ->
    check bool "names the offending key" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
           String.equal err.path "runtime.orders.main.steps.1.repeat-penalty")
         errs)

let test_standalone_lanes_admission_classes () =
  check
    (list (pair string string))
    "admission class per lane"
    [ "librarian_exact", "background"
    ; "hitl_auto_judge", "standard"
    ; "board_attention_exact", "standard"
    ; "verifier_exact", "standard"
    ; "candle_appraiser", "standard"
    ; "librarian_memory", "background"
    ; "workspace_memory_curator", "background"
    ]
    (List.map
       (fun lane ->
          ( Standalone_lane.to_id lane
          , Llm_provider.Admission_class.to_string (Standalone_lane.admission_class lane) ))
       Standalone_lane.all)
;;

(* -1 is Ollama's "the whole context"; anything below it has no meaning. *)
let test_runtime_toml_rejects_repeat_last_n_below_minus_one () =
  let content = "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-last-n = -2 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n" in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "repeat-last-n = -2 should be rejected"
  | Error errs ->
    check bool "names the offending key" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
           String.equal err.path "runtime.orders.main.steps.1.repeat-last-n")
         errs)

(* The samplers above are Ollama /api/chat [options] fields. Declared against a
   provider that speaks anything else there is no request field to carry them,
   and before this Gate the value was accepted, dropped, and never reported --
   so a deployment could "configure" the repetition remedy on an
   OpenAI-compatible lane and watch the loop continue. Probed 2026-08-25 against
   ollama.com/v1 with deepseek-v4-flash:0731 at seed 7: repeat_penalty=1.15
   returned 65 completion tokens against a 63-token baseline, i.e. ignored. *)
let test_runtime_toml_rejects_repetition_samplers_off_the_ollama_wire () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\", repeat-penalty = 1.15, repeat-last-n = 1024 }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ ->
    failf "repetition samplers on an OpenAI-compatible provider should be rejected"
  | Error errs ->
    let named path =
      List.exists
        (fun (err : Runtime_toml.parse_error) -> String.equal err.path path)
        errs
    in
    check bool "names repeat-penalty" true
      (named "runtime.orders.main.steps.1.repeat-penalty");
    check bool "names repeat-last-n" true
      (named "runtime.orders.main.steps.1.repeat-last-n")

(* The same declaration on the wire that does carry it must keep parsing, so the
   Gate above is about the wire and not about the keys. *)
let test_runtime_toml_keeps_repetition_samplers_on_the_ollama_wire () =
  let content =
    "[providers.local]\n\
     protocol = \"ollama-http\"\n\
     endpoint = \"http://127.0.0.1:11434\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\", repeat-penalty = 1.15 }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error _ -> failf "ollama-http must still accept the samplers"
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check bool "sampler survives" true
         (Option.is_some binding.Runtime_schema.repeat_penalty)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* Measured 2026-08-25 over 1516 turns on ollama_cloud deepseek-v4-flash:0731:
   output_tokens <= 2048 on 1392 turns, 2048..8192 on 38, then exactly 65536 on
   86 -- the provider's own cap, reached only by generations that had collapsed
   into single-token repetition. Nothing at all landed in 8192..65535. Without a
   declared budget AGENT_CORE omits the wire field and every collapse runs to that
   cap, so a step has to be able to declare the value. *)
let test_runtime_toml_parses_max_tokens () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\", max-tokens = 16384 }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1048576\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error errs ->
    failf
      "max-tokens should parse: %s"
      (String.concat
         "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "declared max-tokens" (Some 16384)
         binding.Runtime_schema.max_tokens;
       (* The declaration is worthless unless it survives into the config the
          request builder reads, which is the step that was missing entirely. *)
       (match provider_config_for_binding cfg binding with
        | Error reason -> failf "provider_config should build: %s" reason
        | Ok provider_config ->
          check (option int) "reaches Provider_config" (Some 16384)
            provider_config.Llm_provider.Provider_config.max_tokens)
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

let test_runtime_toml_omitted_max_tokens_stays_none () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\" }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Error _ -> failf "a step without max-tokens must still parse"
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       check (option int) "omitted max-tokens stays None" None
         binding.Runtime_schema.max_tokens
     | bindings -> failf "expected one binding, got %d" (List.length bindings))

(* 0 reads as "configured" while asking for no output at all. Reject it here
   rather than letting each envelope fail differently at dispatch. *)
let test_runtime_toml_rejects_non_positive_max_tokens () =
  let content =
    "[providers.cloud]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"https://example.invalid/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"cloud\", model = \"sample\", max-tokens = 0 }]\n\
     \n\
     [runtime.services.cloud.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "max-tokens = 0 should be rejected"
  | Error errs ->
    check bool "names the offending key" true
      (List.exists
         (fun (err : Runtime_toml.parse_error) ->
           String.equal err.path "runtime.orders.main.steps.1.max-tokens")
         errs)

(* Two models of one account, so both share one admission identity. *)
let two_model_allowance_content ?(provider = "") ~endpoint ~max_concurrent () =
  Printf.sprintf
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = %S\n\
     max-concurrent = %d\n%s\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"sample\" }]\n\
     \n\
     [runtime.orders.lane]\n\
     steps = [{ service = \"local\", model = \"lane\" }]\n\
     \n\
     [runtime.services.local.models.sample]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.local.models.lane]\n\
     max-context = 1024\n\
     tools-support = false\n"
    endpoint
    max_concurrent
    provider
;;

let published_provider_config id =
  match
    List.find_opt
      (fun (runtime : Runtime_instance.t) -> String.equal runtime.id id)
      (Runtime.get_runtimes ())
  with
  | None -> failf "%s should be published" id
  | Some runtime -> agent_core_provider_config runtime
;;

let admitted_permits config =
  match Llm_provider.Provider_admission.snapshot_for ~config with
  | Some snapshot -> snapshot.max_slots
  | None -> fail "the account should have an admission scheduler"
;;

(* Saves [first] to a temporary runtime.toml and admits one request on
   local.sample, so the running process holds a scheduler for the account.
   [f] gets the file and the config that request was admitted with. *)
let with_admitted_account ~first f =
  with_config_save_model_catalog @@ fun () ->
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "admitted_allowance_" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       (match Runtime_config_commit.save_config_text ~runtime_config_path:path first with
        | Ok _receipt -> ()
        | Error detail -> failf "the first save should apply: %s" detail);
       let admitted = published_provider_config "local.sample" in
       Eio_main.run (fun _env ->
         Llm_provider.Provider_admission.with_admission ~config:admitted (fun () -> ()));
       f ~path ~admitted)
;;

(* A save that changes an admitted account's allowance applies to the
   running scheduler, and a request built from the earlier config runs
   under the new allowance. *)
let test_a_save_changes_an_admitted_allowance_live () =
  let content =
    two_model_allowance_content ~endpoint:"http://127.0.0.1:1/live-allowance/v1"
  in
  with_admitted_account ~first:(content ~max_concurrent:2 ())
  @@ fun ~path ~admitted ->
  (match
     Runtime_config_commit.save_config_text
       ~runtime_config_path:path
       (content ~provider:"admission-priority-run-limit = 3\n" ~max_concurrent:3 ())
   with
   | Ok _receipt -> ()
   | Error detail -> failf "a save that changes the allowance should apply: %s" detail);
  let saved = published_provider_config "local.sample" in
  check (option int) "the new runtime declares the new limit" (Some 3)
    saved.admission_priority_run_limit;
  check int "the running scheduler takes the new permit count" 3 (admitted_permits saved);
  check
    int
    "a request from the earlier config is admitted"
    1
    (Eio_main.run (fun _env ->
       Llm_provider.Provider_admission.with_admission ~config:admitted (fun () -> 1)))
;;

(* A save with no change loads the file on disk; a hand edit of an admitted
   account's allowance applies there too. *)
let test_a_hand_edit_changes_an_admitted_allowance_live () =
  let content =
    two_model_allowance_content ~endpoint:"http://127.0.0.1:1/edited-allowance/v1"
  in
  with_admitted_account ~first:(content ~max_concurrent:2 ())
  @@ fun ~path ~admitted ->
  let edited = content ~max_concurrent:4 () in
  Out_channel.with_open_bin path (fun oc -> output_string oc edited);
  let expected_source_revision =
    Runtime_config_projection.config_source_revision_to_string
      (Runtime_config_projection.config_observation ~path edited).source_revision
  in
  (match Runtime_models_commit.edit_models ~runtime_config_path:path ~expected_source_revision [] with
   | Ok (_ : Runtime_models_commit.models_edit) -> ()
   | Error (Runtime_models_commit.Models_edit_failed detail) -> failf "the file should load: %s" detail
   | Error (Runtime_models_commit.Models_refused _) -> fail "a save with no change was refused"
   | Error (Runtime_models_commit.Models_source_conflict _) -> fail "the file changed under the save");
  check int "the running scheduler takes the new permit count" 4 (admitted_permits admitted)
;;

(* Two provider tables that name one endpoint and one key are one account, and
   its runtimes must declare one allowance; a file that gives them different
   values is refused at save and at load, and names each runtime with what it
   declares. *)
let test_runtimes_on_one_account_that_disagree_are_refused () =
  with_config_save_model_catalog @@ fun () ->
  let provider name max_concurrent =
    Printf.sprintf
      "[providers.%s]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"http://127.0.0.1:1/disagreeing-allowance/v1\"\n\
       max-concurrent = %d\n\
       \n\
       [runtime.services.%s.models.sample]\n\
       max-context = 1024\n\
       tools-support = false\n\
       \n"
      name
      max_concurrent
      name
  in
  let content =
    provider "local" 2
    ^ provider "mirror" 3
    ^ "[runtime]\n\
       default = \"main\"\n\
       \n\
       [runtime.orders.main]\n\
       steps = [{ service = \"local\", model = \"sample\" }, { service = \"mirror\", model = \"sample\" }]\n"
  in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let path = Filename.temp_file "disagreeing_allowance_" ".toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      try Sys.remove path with
      | Sys_error _ -> ())
    (fun () ->
       let names_both label detail =
         List.iter
           (fun needle ->
              check bool (label ^ " names " ^ needle) true
                (String_util.contains_substring detail needle))
           [ "local.sample: max-concurrent = 2"; "mirror.sample: max-concurrent = 3" ]
       in
       (match Runtime_config_commit.save_config_text ~runtime_config_path:path content with
        | Ok _receipt -> fail "a save with two allowances on one account should be refused"
        | Error detail -> names_both "the save" detail);
       let oc = open_out path in
       output_string oc content;
       close_out oc;
       match Runtime.init_default_degraded_report ~config_path:path with
       | Ok _ -> fail "a load with two allowances on one account should be refused"
       | Error error -> names_both "the load" error)
;;

let run_limit_error_paths content =
  match Runtime_toml.parse_string content with
  | Ok _ -> failf "the run limit declaration should be refused"
  | Error errs -> List.map (fun (err : Runtime_toml.parse_error) -> err.path) errs
;;

let test_runtime_toml_parses_the_provider_priority_run_limit () =
  match
    Runtime_toml.parse_string
      (run_limit_config ~run_limit:"3" ~max_concurrent:"max-concurrent = 2")
  with
  | Error errs ->
    failf "a run limit beside max-concurrent should parse:\n%s"
      (render_parse_errors errs)
  | Ok cfg ->
    (match cfg.Runtime_schema.providers with
     | [ provider ] ->
       check (option int) "the provider carries the run limit" (Some 3)
         provider.Runtime_schema.admission_priority_run_limit
     | providers -> failf "expected one provider, got %d" (List.length providers))
;;

let test_runtime_toml_rejects_a_priority_run_limit_below_one () =
  check bool "names the offending key" true
    (List.exists
       (String.ends_with ~suffix:".admission-priority-run-limit")
       (run_limit_error_paths
          (run_limit_config ~run_limit:"0" ~max_concurrent:"max-concurrent = 2")))
;;

let test_runtime_toml_rejects_a_priority_run_limit_no_binding_can_use () =
  check (list string) "names the provider's key"
    [ "providers.local.admission-priority-run-limit" ]
    (run_limit_error_paths (run_limit_config ~run_limit:"3" ~max_concurrent:""))
;;

let test_runtime_toml_rejects_a_priority_run_limit_on_an_official_client () =
  check (list string) "names the provider's key"
    [ "providers.subscription.admission-priority-run-limit" ]
    (run_limit_error_paths
       "[providers.subscription]\n\
        protocol = \"claude-code\"\n\
        command = \"/usr/bin/true\"\n\
        admission-priority-run-limit = 3\n\
        max-concurrent = 2\n\
        \n\
        [runtime]\n\
        default = \"main\"\n\
        \n\
        [runtime.orders.main]\n\
        steps = [{ service = \"claude-code\", model = \"seeded\" }]\n\
        \n\
        [runtime.services.claude-code.models.seeded]\n\
        max-context = 1024\n")
;;

(* The accepted keys are the keys the parsers read, so a step, its account and
   its model that declare them load and each value lands in its field. A read
   placed after the unknown-key check would refuse its own key and fail here. *)
let test_runtime_toml_accepts_every_binding_key_it_reads () =
  (* The Ollama options (repeat-penalty, repeat-last-n) load only on an
     ollama-http provider, so the step calls one. *)
  let toml =
    {|[providers.local]
protocol = "ollama-http"
endpoint = "http://127.0.0.1:11434"
enabled = true
max-concurrent = 2

[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "local", model = "sample", disable-parallel-tool-use = true, max-tokens = 128, keep-alive = "5m", num-ctx = 4096, repeat-penalty = 1.1, repeat-last-n = 64, return-progress = true },
]

[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
price-input = 0.5
price-output = 1.5
|}
  in
  match Runtime_toml.parse_string toml with
  | Error errs ->
    fail
      (String.concat "; "
         (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs))
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ (b : Runtime_schema.binding) ] ->
       check (option int) "max-concurrent" (Some 2) b.max_concurrent;
       check bool "disable-parallel-tool-use" true b.disable_parallel_tool_use;
       check (option int) "max-tokens" (Some 128) b.max_tokens;
       check (option (float 1e-9)) "price-input" (Some 0.5) b.price_input;
       check (option (float 1e-9)) "price-output" (Some 1.5) b.price_output;
       check (option string) "keep-alive" (Some "5m") b.keep_alive;
       check (option int) "num-ctx" (Some 4096) b.num_ctx;
       check (option (float 1e-9)) "repeat-penalty" (Some 1.1) b.repeat_penalty;
       check (option int) "repeat-last-n" (Some 64) b.repeat_last_n;
       check (option bool) "return-progress" (Some true) b.return_progress
     | _ -> fail "exactly one binding must parse")
;;

let test_runtime_toml_rejects_non_positive_max_concurrent () =
  let template n =
    Printf.sprintf
      "[providers.local]\n\
       protocol = \"openai-compatible-http\"\n\
       endpoint = \"http://127.0.0.1:1/v1\"\n\
       max-concurrent = %d\n\
       \n\
       [runtime]\n\
       default = \"main\"\n\
       \n\
       [runtime.orders.main]\n\
       steps = [{ service = \"local\", model = \"sample\" }]\n\
       \n\
       [runtime.services.local.models.sample]\n\
       max-context = 1024\n\
       tools-support = false\n"
      n
  in
  List.iter
    (fun n ->
       match Runtime_toml.parse_string (template n) with
       | Ok _ -> failf "max-concurrent = %d should be rejected" n
       | Error errs ->
         let rendered =
           errs
           |> List.map (fun (err : Runtime_toml.parse_error) ->
             Printf.sprintf "%s: %s" err.path err.message)
           |> String.concat "\n"
         in
         check bool (Printf.sprintf "error mentions max-concurrent for %d" n) true
           (String_util.contains_substring rendered "max-concurrent"))
    [ 0; -1 ]

let test_http_admission_account_parses_and_stays_out_of_person_credentials () =
  with_config_save_model_catalog @@ fun () ->
  let config value =
    let content =
      run_limit_config ~run_limit:"3" ~max_concurrent:"max-concurrent = 2" in
    String.concat "\n" (List.concat_map (function
      | "[providers.local]" as header -> [ header; "admission-account = " ^ value ]
      | line -> [ line ]) (String.split_on_char '\n' content))
  in
  List.iter (fun invalid ->
    check (list string) "malformed name points to the TOML key"
      [ "providers.local.admission-account" ] (run_limit_error_paths (config invalid)))
    [ "42"; "\"\""; "\" shared\""; "\"one\\ntwo\"" ];
  with_temp_runtime_toml (config "\"shared-plan\"") @@ fun path ->
  match load_list_text ~config_path:path with
  | Error detail -> failf "cannot materialize named account: %s" detail
  | Ok (runtimes, _, _, _, _) ->
    let runtime = List.find (fun (rt : Runtime_instance.t) -> String.equal rt.id "local.sample") runtimes in
    let host = agent_core_provider_config runtime in
    check (option string) "host calls carry the declared account" (Some "shared-plan")
      (Option.map Llm_provider.Provider_config.Admission_account.to_string host.admission_account);
    let owner = match Authz_types.Provider_account_id.of_string "personal-test-account" with
      | Ok id -> id | Error _ -> fail "invalid test account id" in
    let personal = Runtime_account_access.seal_person_api ~provider_account_id:owner host in
    check bool "the personal runtime has its own credential scope" true
      (Option.is_none (Runtime_account_access.api_declaration personal).admission_account);
    check bool "no host occupancy is attributed to a personal key" true
      (Option.is_none (Runtime_account_access.api_admission_snapshot personal))
;;

let test_runtime_toml_max_concurrent_flows_to_provider_config () =
  with_fake_runtime_model_catalog @@ fun () ->
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [providers.limited]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     max-concurrent = 5\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"no-cap\" }]\n\
     \n\
     [runtime.orders.capped]\n\
     steps = [{ service = \"limited\", model = \"capped\" }]\n\
     \n\
     [runtime.services.local.models.no-cap]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.limited.models.capped]\n\
     max-context = 1024\n\
     tools-support = false\n"
  in
  with_temp_runtime_toml content (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "runtime TOML should materialize: %s" msg
    | Ok
        ( runtimes
        , _default
        , _assignments
        , _media
        , _lanes ) ->
      let expect id expected =
        match
          List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes
        with
        | None -> failf "expected runtime %s" id
        | Some rt ->
          check
            (option int)
            (Printf.sprintf "%s binding max_concurrent" id)
            expected
            rt.Runtime_instance.binding.max_concurrent;
          check
            (option int)
            (Printf.sprintf "%s provider_config max_concurrent_requests" id)
            expected
            (agent_core_provider_config rt).max_concurrent_requests;
          let selected_provider_config = agent_core_provider_config rt in
          check
            (option int)
            (Printf.sprintf "%s selected provider config admission" id)
            expected
            selected_provider_config.max_concurrent_requests
      in
      expect "local.no-cap" None;
      expect "limited.capped" (Some 5))

(* Under the Reasoning_effort dialect the wire field comes from the declared
   effort, not from enable_thinking, so the effort a step names has to reach
   the materialized provider config. It did not: only the official-client path
   read it, which left an HTTP model whose endpoint honours the control
   reasoning as it liked on every turn with no way to say otherwise. *)
let test_runtime_toml_reasoning_effort_flows_to_provider_config () =
  with_fake_runtime_model_catalog @@ fun () ->
  let content =
    "[providers.local]\n\
     protocol = \"openai-compatible-http\"\n\
     endpoint = \"http://127.0.0.1:1/v1\"\n\
     \n\
     [runtime]\n\
     default = \"main\"\n\
     \n\
     [runtime.orders.main]\n\
     steps = [{ service = \"local\", model = \"undeclared\" }]\n\
     \n\
     [runtime.orders.quiet]\n\
     steps = [{ service = \"local\", model = \"quiet\", effort = \"low\" }]\n\
     \n\
     [runtime.services.local.models.undeclared]\n\
     max-context = 1024\n\
     tools-support = false\n\
     \n\
     [runtime.services.local.models.quiet]\n\
     max-context = 1024\n\
     tools-support = false\n\
     thinking-support = true\n\
     \n\
     [runtime.services.local.models.quiet.capabilities]\n\
     thinking-control-format = \"reasoning-effort\"\n\
     accepted-reasoning-efforts = [\"low\", \"high\"]\n"
  in
  with_temp_runtime_toml content (fun path ->
    match load_list_text ~config_path:path with
    | Error msg -> failf "runtime TOML should materialize: %s" msg
    | Ok (runtimes, _default, _assignments, _media, _lanes) ->
      let effort id =
        match
          List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes
        with
        | None -> failf "expected runtime %s" id
        | Some rt ->
          Option.map
            Llm_provider.Reasoning_effort.to_string
            (agent_core_provider_config rt).reasoning_effort
      in
      check (option string) "declared effort reaches the provider config"
        (Some "low") (effort "local.quiet-low");
      check (option string) "omitted effort stays absent" None
        (effort "local.undeclared"))

let suites =
  [ ( "limits and samplers"
    , [ test_case "max-concurrent is optional opt-in" `Quick
            test_runtime_toml_parses_optional_max_concurrent
      ; test_case "every binding key the parser reads is accepted" `Quick
            test_runtime_toml_accepts_every_binding_key_it_reads
      ; test_case "non-positive max-concurrent is rejected" `Quick
            test_runtime_toml_rejects_non_positive_max_concurrent
      ; test_case "max-concurrent flows from binding to provider config" `Quick
            test_runtime_toml_max_concurrent_flows_to_provider_config
      ; test_case "effort flows from step to provider config" `Quick
            test_runtime_toml_reasoning_effort_flows_to_provider_config
      ; test_case "return-progress is optional opt-in" `Quick
            test_runtime_toml_parses_optional_return_progress
      ; test_case "repetition samplers are optional opt-in" `Quick
            test_runtime_toml_parses_repetition_samplers
      ; test_case "omitted repetition samplers stay None" `Quick
            test_runtime_toml_omitted_repetition_samplers_stay_none
      ; test_case "non-positive repeat-penalty is rejected" `Quick
            test_runtime_toml_rejects_non_positive_repeat_penalty
      ; test_case "repeat-last-n below -1 is rejected" `Quick
            test_runtime_toml_rejects_repeat_last_n_below_minus_one
      ; test_case "HTTP admission-account reaches hosted calls and is cleared for personal keys" `Quick
            test_http_admission_account_parses_and_stays_out_of_person_credentials
      ; test_case "the provider priority run limit parses" `Quick
            test_runtime_toml_parses_the_provider_priority_run_limit
      ; test_case "a priority run limit below one is rejected" `Quick
            test_runtime_toml_rejects_a_priority_run_limit_below_one
      ; test_case "a priority run limit no binding can use is rejected" `Quick
            test_runtime_toml_rejects_a_priority_run_limit_no_binding_can_use
      ; test_case "a priority run limit on an official client is rejected" `Quick
            test_runtime_toml_rejects_a_priority_run_limit_on_an_official_client
      ; test_case "a save changes an admitted allowance live" `Quick
            test_a_save_changes_an_admitted_allowance_live
      ; test_case "a hand edit changes an admitted allowance live" `Quick
            test_a_hand_edit_changes_an_admitted_allowance_live
      ; test_case "runtimes on one account that disagree are refused" `Quick
            test_runtimes_on_one_account_that_disagree_are_refused
      ; test_case "standalone lanes use standard/background while chat reserves priority" `Quick
            test_standalone_lanes_admission_classes
      ; test_case "repetition samplers off the ollama wire are rejected" `Quick
            test_runtime_toml_rejects_repetition_samplers_off_the_ollama_wire
      ; test_case "repetition samplers on the ollama wire still parse" `Quick
            test_runtime_toml_keeps_repetition_samplers_on_the_ollama_wire
      ; test_case "max-tokens parses and reaches Provider_config" `Quick
            test_runtime_toml_parses_max_tokens
      ; test_case "omitted max-tokens stays None" `Quick
            test_runtime_toml_omitted_max_tokens_stays_none
      ; test_case "non-positive max-tokens is rejected" `Quick
            test_runtime_toml_rejects_non_positive_max_tokens
      ] )
  ]
