open Alcotest
open Masc

(* The value of a KEEPER_ATTACHMENT frame; any other frame fails the test
   with [description]. *)
let attachment_payload description (event : Ag_ui.event) =
  match (event :> Keeper_chat_wire.Keeper_chat_wire_t.frame) with
  | Custom { name = Keeper_attachment; value; _ } -> value
  | Custom _ | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _
  | Text_message_content _ | Text_message_end _ | Reasoning_start _
  | Reasoning_message_start _ | Reasoning_message_content _ | Reasoning_message_end _
  | Reasoning_end _ | Tool_call_start _ | Tool_call_args _
  | Tool_call_end _ | Messages_snapshot _ -> fail description

let sample_png =
  (* Minimal valid 2x1 PNG header + trailer (real magic bytes & IHDR dims). *)
  String.concat ""
    [ "\x89PNG\r\n\x1a\n"
    ; "\x00\x00\x00\x0d"
    ; "IHDR"
    ; "\x00\x00\x00\x02"
    ; "\x00\x00\x00\x01"
    ; "\x08\x06\x00\x00\x00"
    ; "\x72\xb6\x0d\x24"
    ; "sk-ant-api03-BINARYPAYLOADMUSTNOTBEREDACTED0000"
    ]

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)

let parse_and_materialize_all toml =
  match Runtime_toml.parse_string toml with
  | Error errs ->
    let msg =
      List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errs
      |> String.concat "; "
    in
    failf "runtime.toml parse failed: %s" msg
  | Ok cfg ->
    let runtimes, dropped = Runtime_instance.partition_bindings cfg cfg.bindings in
    if dropped <> [] then
      failf "unexpected dropped bindings: %s"
        (List.map (fun (id, r) -> id ^ ":" ^ Runtime_config_error.string_of_drop_reason r) dropped
         |> String.concat ", ");
    cfg, runtimes

let find_runtime runtimes id =
  match List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) runtimes with
  | Some rt -> rt
  | None -> failf "missing materialized runtime %s" id

let json_member key json = Yojson.Safe.Util.member key json
let json_string key json = json_member key json |> Yojson.Safe.Util.to_string
let json_int key json = json_member key json |> Yojson.Safe.Util.to_int

(* 1. Unified Capability Authority *)

let test_unified_capability_derivation_and_acp_probe () =
  with_temp_dir "vision-cap-" @@ fun _dir ->
  let toml =
    Printf.sprintf
      {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "openai", model = "gpt-4o" }]

[runtime.orders.others]
steps = [
  { service = "openai", model = "text-only" },
  { service = "openai", model = "gpt-image-2" },
  { service = "claude-code", model = "default" },
  { service = "codex", model = "default" },
  { service = "antigravity", model = "default" },
  { service = "kimi_code", model = "default" },
]

[runtime.media]
vision_reader = { service = "openai", model = "gpt-4o" }
image_generator = { service = "openai", model = "gpt-image-2" }

[providers.openai]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
[providers.openai.credentials]
type = "inline"
value = "fixture-openai-key"

[providers.claude]
protocol = "claude-code"
command = "claude"

[providers.codex]
protocol = "codex-app-server"
command = "codex"

[providers.agy_acp]
protocol = "acp"
driver = "antigravity"
command = "/fake/bin/agy-probe-test"

[providers.acp_forced_off]
protocol = "acp"
driver = "kimi_code"
command = "/fake/bin/kimi-probe-test"

[runtime.services.openai.models.gpt-4o]
max-context = 128000
tools-support = false
[runtime.services.openai.models.gpt-4o.capabilities]
supports-image-input = true

[runtime.services.openai.models.text-only]
max-context = 32000
tools-support = false
[runtime.services.openai.models.text-only.capabilities]
supports-image-input = false

[runtime.services.openai.models.gpt-image-2]
max-context = 32000
tools-support = false
[runtime.services.openai.models.gpt-image-2.capabilities]
supports-image-output = true

[runtime.services.claude-code.models.default]
max-context = 200000

[runtime.services.codex.models.default]
max-context = 200000

[runtime.services.antigravity.models.default]
max-context = 200000

[runtime.services.kimi_code.models.default]
max-context = 200000
[runtime.services.kimi_code.models.default.capabilities]
supports-image-input = false
|}
  in
  let cfg, runtimes = parse_and_materialize_all toml in
  check (option string) "media.vision_reader parsed" (Some "openai.gpt-4o")
    cfg.media.vision_reader;
  check (option string) "media.image_generator parsed" (Some "openai.gpt-image-2")
    cfg.media.image_generator;

  let rt_vision = find_runtime runtimes "openai.gpt-4o" in
  let rt_text = find_runtime runtimes "openai.text-only" in
  let rt_img = find_runtime runtimes "openai.gpt-image-2" in
  let rt_claude = find_runtime runtimes "claude.default" in
  let rt_codex = find_runtime runtimes "codex.default" in
  let rt_agy_acp = find_runtime runtimes "agy_acp.default" in
  let rt_acp_forced_off = find_runtime runtimes "acp_forced_off.default" in

  check bool "HTTP vision runtime accepts image input" true
    (Runtime_agent.runtime_accepts_image_input ~runtime:rt_vision);
  check bool "HTTP text-only runtime rejects image input" false
    (Runtime_agent.runtime_accepts_image_input ~runtime:rt_text);
  check bool "HTTP image-output override activates image output" true
    (Runtime_agent.runtime_supports_image_output ~runtime:rt_img);
  check bool "Claude Code natively accepts image input" true
    (Runtime_agent.runtime_accepts_image_input ~runtime:rt_claude);
  check bool "Codex natively accepts image input" true
    (Runtime_agent.runtime_accepts_image_input ~runtime:rt_codex);
  check bool "Codex advertises in-turn image generation output" true
    (Runtime_agent.runtime_supports_image_output ~runtime:rt_codex);
  check (option string) "a personal binding with direct HTTP image output can draw memories"
    (Some rt_img.id) (Option.map Runtime_agent.image_generator_target_label
                       (Keeper_generate_image.private_image_target rt_img));
  check bool "an official client cannot draw private memories through host tools" true
    (Option.is_none (Keeper_generate_image.private_image_target rt_codex));

  (* Live ACP promptCapabilities.image probe refines effective_media_capabilities *)
  let parsed_caps_true =
    Runtime_acp_session_update.parse_capabilities
      (`Assoc
         [ "agentCapabilities",
           `Assoc [ "promptCapabilities", `Assoc [ "image", `Bool true ] ]
         ])
  in
  let parsed_caps_false =
    Runtime_acp_session_update.parse_capabilities
      (`Assoc
         [ "agentCapabilities",
           `Assoc [ "promptCapabilities", `Assoc [ "image", `Bool false ] ]
         ])
  in
  check bool "ACP parse_capabilities reads image=true" true parsed_caps_true.image_prompt;
  check bool "ACP parse_capabilities reads image=false" false parsed_caps_false.image_prompt;

  Runtime_acp_client.record_observed_image_prompt
    ~driver:Runtime_acp_driver.Antigravity ~cli_path:"/fake/bin/agy-probe-test" false;
  check (option bool) "observed ACP image_prompt false" (Some false)
    (Runtime_acp_client.observed_image_prompt
       ~driver:Runtime_acp_driver.Antigravity ~cli_path:"/fake/bin/agy-probe-test");
  check bool "ACP probe=false turns effective vision input off" false
    (Runtime_agent.runtime_accepts_image_input ~runtime:rt_agy_acp);

  Runtime_acp_client.record_observed_image_prompt
    ~driver:Runtime_acp_driver.Antigravity ~cli_path:"/fake/bin/agy-probe-test" true;
  check bool "ACP probe=true enables effective vision input" true
    (Runtime_agent.runtime_accepts_image_input ~runtime:rt_agy_acp);

  (* Explicit TOML supports-image-input = false cannot be overridden by live ACP probe *)
  Runtime_acp_client.record_observed_image_prompt
    ~driver:Runtime_acp_driver.Kimi_code ~cli_path:"/fake/bin/kimi-probe-test" true;
  check bool "explicit TOML supports-image-input=false wins over live probe" false
    (Runtime_agent.runtime_accepts_image_input ~runtime:rt_acp_forced_off)

(* 2. Natural Vision Routing, Tool Gating & Non-Eviction *)

let test_natural_vision_routing_and_tool_gating () =
  let desc_of name =
    match Keeper_tool_descriptor.descriptors_for_internal name with
    | d :: _ -> d
    | [] -> failf "missing descriptor %s" name
  in
  let read_img = desc_of "keeper_image_read" in
  let analyze_img = desc_of "keeper_analyze_image" in
  let gen_img = desc_of "keeper_generate_image" in

  (* Vision-capable runtime: keeper_image_read admitted, keeper_analyze_image hidden *)
  check bool "keeper_image_read admitted on vision runtime" true
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:false Image_input_admitted read_img);
  check bool "keeper_analyze_image hidden on vision runtime" false
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:false Image_input_admitted analyze_img);

  (* Text-only runtime: keeper_image_read hidden, keeper_analyze_image admitted *)
  check bool "keeper_image_read hidden on text-only runtime" false
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:false Image_input_unavailable read_img);
  check bool "keeper_analyze_image admitted on text-only runtime" true
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:false Image_input_unavailable analyze_img);

  (* Image generation gated independently on generator availability *)
  check bool "keeper_generate_image admitted when generator exists" true
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:false
       ~image_generation_admitted:true Image_input_unavailable gen_img);
  check bool "keeper_generate_image hidden when no generator exists" false
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:false
       ~image_generation_admitted:false Image_input_admitted gen_img);

  (* The document reader is offered only beside a tool of an attached service,
     whatever the runtime does with images *)
  let identity_resource = desc_of "keeper_identity_resource" in
  check bool "keeper_identity_resource hidden when no attached service tool is offered" false
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:false Image_input_admitted identity_resource);
  check bool "keeper_identity_resource offered beside an attached service tool" true
    (Keeper_tools_agent_core.descriptor_admitted ~attached_service:true Image_input_unavailable identity_resource);

  (* A REST read needs a key and no attached service, so its tool is offered
     with one and without *)
  let identity_rest = desc_of "keeper_identity_rest" in
  List.iter
    (fun attached_service ->
       check bool
         (Printf.sprintf "keeper_identity_rest offered, attached service tool offered: %b" attached_service)
         true
         (Keeper_tools_agent_core.descriptor_admitted ~attached_service Image_input_admitted identity_rest))
    [ false; true ];

  (* PreToolUse admission hook enforces both directions *)
  let check_hook ~accepts_image_input ~tool_name ~expect_skip =
    let dummy_tool =
      Agent_core.Tool.create ~name:tool_name ~description:"fixture" ~parameters:[]
        (fun _ -> Ok { Agent_core.Types.content = ""; content_blocks = None; _meta = None })
    in
    let invocation =
      Agent_core.Tool_contract.Invocation.create
        ~tool_use_id:"tu-1"
        ~turn:1
        ~schedule:
          { planned_index = 0
          ; batch_index = 0
          ; batch_size = 1
          ; execution_mode = Agent_core.Tool_contract.Serial
          }
        ~completion:(Agent_core.Tool.completion dummy_tool)
    in
    let ev =
      Agent_core.Hooks.PreToolUse
        { invocation
        ; tool_name
        ; input = `Assoc []
        ; usage = None
        }
    in
    match Keeper_image_read.admission_hook ~accepts_image_input ev with
    | Agent_core.Hooks.Continue ->
      if expect_skip then failf "%s should have been blocked when accepts=%b" tool_name accepts_image_input
    | Agent_core.Hooks.Block _ ->
      if not expect_skip then failf "%s should have been admitted when accepts=%b" tool_name accepts_image_input
    | _ -> fail "unexpected hook decision"
  in
  check_hook ~accepts_image_input:true ~tool_name:"keeper_image_read" ~expect_skip:false;
  check_hook ~accepts_image_input:true ~tool_name:"keeper_analyze_image" ~expect_skip:true;
  check_hook ~accepts_image_input:false ~tool_name:"keeper_image_read" ~expect_skip:true;
  check_hook ~accepts_image_input:false ~tool_name:"keeper_analyze_image" ~expect_skip:false

let test_checkpoint_preserves_images_without_eviction () =
  Eio_main.run @@ fun _ ->
  with_temp_dir "vision-no-evict-" @@ fun base_dir ->
  let media_store = Agent_core.History.Memory_store.create () in
  let stored =
    match media_store.put ~media_type:"image/png" ~raw:sample_png with
    | Ok s -> s
    | Error err -> fail (Agent_core.Error.to_string (Agent_core.Error.Media err))
  in
  let session = Keeper_context_core.create_session ~session_id:"trace-no-evict" ~base_dir in
  let ctx = Keeper_context_core.create ~eio:false ~system_prompt:"system" in
  let user_msg : Agent_core.Types.message =
    { (Agent_core.Types.user_msg "") with
      content =
        [ Agent_core.Types.Text "inspect screenshot"
        ; Agent_core.Types.image_block ~media_type:"image/png"
            ~source:(Agent_core.Types.Stored stored)
        ]
    }
  in
  let ctx = Keeper_context_core.append ctx user_msg in
  let saved =
    match
      Keeper_context_core.save_agent_core_checkpoint
        ~keeper_name:"alpha"
        ~session
        ~agent_name:"alpha"
        ~ctx
    with
    | Ok cp -> cp
    | Error err ->
      fail (Keeper_context_core.checkpoint_write_error_to_string ~persistence_error_to_string:Fun.id err)
  in
  let has_image (msgs : Agent_core.Types.message list) =
    List.exists
      (fun (m : Agent_core.Types.message) ->
         List.exists (function Agent_core.Types.Image _ -> true | _ -> false) m.content)
      msgs
  in
  check bool "saved checkpoint retains canonical Image block (no destructive eviction)"
    true (has_image saved.messages);
  let _, loaded =
    Keeper_context_core.load_context_from_checkpoint ~trace_id:"trace-no-evict" ~base_dir
  in
  match loaded with
  | None -> fail "expected saved checkpoint to reload"
  | Some reloaded_ctx ->
    check bool "reloaded working_context still holds the canonical Image block"
      true (has_image (Keeper_context_core.messages_of_context reloaded_ctx))

(* 3. Unified Bidirectional Image Generation *)

let test_generate_image_validation_and_ssrf_guard () =
  (match Keeper_generate_image.parse_args (`Assoc [ "prompt", `String "a red lighthouse" ]) with
   | Ok (req, None) -> check string "prompt parsed" "a red lighthouse" req.prompt
   | Ok (_, Some _) -> fail "unexpected runtime_id"
   | Error err -> fail err);
  check bool "empty prompt rejected" true
    (Result.is_error (Keeper_generate_image.parse_args (`Assoc [ "prompt", `String "   " ])));
  check bool "count=5 rejected" true
    (Result.is_error
       (Keeper_generate_image.parse_args
          (`Assoc [ "prompt", `String "ok"; "count", `Int 5 ])));
  check bool "unknown format rejected" true
    (Result.is_error
       (Keeper_generate_image.parse_args
          (`Assoc [ "prompt", `String "ok"; "output_format", `String "bmp" ])));
  check bool "unknown field rejected" true
    (Result.is_error
       (Keeper_generate_image.parse_args
          (`Assoc [ "prompt", `String "ok"; "rogue", `Bool true ])));

  check bool "public HTTPS download URL allowed" true
    (Result.is_ok (Keeper_generate_image.validate_remote_download_url "https://cdn.example.com/out.png"));
  (* Regression: public hostnames starting with "fd" or "fc" must NOT be
     false-positively blocked as IPv6 ULA literals. *)
  check bool "public hostname starting with fd allowed" true
    (Result.is_ok (Keeper_generate_image.validate_remote_download_url "https://fd.example.com/out.png"));
  check bool "public hostname starting with fc allowed" true
    (Result.is_ok (Keeper_generate_image.validate_remote_download_url "https://fc-assets.example.com/out.png"));
  List.iter
    (fun url ->
       check bool ("SSRF blocked: " ^ url) true
         (Result.is_error (Keeper_generate_image.validate_remote_download_url url)))
    [ "http://cdn.example.com/out.png"
    ; "file:///etc/passwd"
    ; "https://user:pass@cdn.example.com/out.png"
    ; "https://127.0.0.1/img.png"
    ; "https://localhost/img.png"
    ; "https://localhost./img.png"
    ; "https://169.254.169.254/latest/meta-data"
    ; "https://10.0.0.5/internal.png"
    ; "https://192.168.1.10/img.png"
    ; "https://100.64.0.1/cgnat.png"
    ; "https://[fd00::1]/ula.png"
    ; "https://[fc00::1]/ula.png"
    ; "https://[::ffff:127.0.0.1]/mapped-loopback.png"
    ]

let test_generate_image_candidates_and_execution () =
  let toml =
    {|
[runtime]
default = "main"

[providers.openai]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
[providers.openai.credentials]
type = "inline"
value = "fixture-openai-key"

[providers.gemini]
protocol = "gemini-http"
endpoint = "https://generativelanguage.googleapis.com/v1beta"
[providers.gemini.credentials]
type = "inline"
value = "fixture-gemini-key"

[runtime.orders.main]
steps = [{ service = "openai", model = "gpt-4o" }]

[runtime.orders.flash]
steps = [{ service = "gemini", model = "gemini-2.5-flash" }]

[runtime.services.openai.models.gpt-4o]
max-context = 128000
tools-support = false

[runtime.services.openai.models.gpt-4o.capabilities]
supports-image-input = true
supports-image-output = false

[runtime.services.gemini.models."gemini-2.5-flash"]
max-context = 1000000
tools-support = false

[runtime.services.gemini.models."gemini-2.5-flash".capabilities]
supports-image-input = true
supports-image-output = false
|}
  in
  let _, runtimes = parse_and_materialize_all toml in
  let rt_openai = find_runtime runtimes "openai.gpt-4o" in
  let targets =
    Runtime_agent.image_generator_candidates_of
      ~runtimes
      ~media:Runtime_schema.empty_media_overrides
      ~active_runtime:rt_openai
      ()
  in
  check bool "auto-derives sibling image endpoints from OpenAI & Gemini credentials" true
    (List.length targets >= 2);
  let labels = List.map Runtime_agent.image_generator_target_label targets in
  check bool "sibling OpenAI image model is the catalog default" true
    (List.mem "openai.gpt-image-2.6-sunburst" labels);

  with_temp_dir "private-generator-selection-" (fun root ->
    let previous = Runtime_config_commit.For_testing.snapshot () in
    let startup = Runtime_startup_state.get () in
    Fun.protect ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore previous;
      Runtime_startup_state.set startup) @@ fun () ->
    let config_path = Filename.concat root "runtime.toml" in
    let selection config =
      Fs_compat.save_file config_path config;
      (match Runtime.init_default ~config_path with Ok () -> () | Error e -> fail e);
      Keeper_generate_image.operator_image_identity ()
    in
    check (option (list string)) "vision-only provider credentials do not select a private generator"
      None (selection toml);
    let with_painter = toml ^ {|
[runtime.orders.painter]
steps = [{ service = "openai", model = "gpt-image-2" }]
[runtime.services.openai.models.gpt-image-2]
max-context = 32000
tools-support = false
[runtime.services.openai.models.gpt-image-2.capabilities]
supports-image-output = true
|} in
    let painter_id = "openai.gpt-image-2" in
    let painter = Some [painter_id; "openai"; "gpt-image-2"] in
    check (option (list string)) "a configured image-output model is automatically available"
      painter (selection with_painter);
    check (option (list string)) "explicit image-output model" painter
      (selection
         (with_painter
          ^ "\n[runtime.media]\nimage_generator = { service = \"openai\", model = \"gpt-image-2\" }\n")));
  (* Execute end-to-end against mocked endpoint + mocked in-turn + empty candidates *)
  with_temp_dir "gen-image-" @@ fun base_dir ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "painter" ]) with
    | Ok m -> m
    | Error err -> fail err
  in
  let endpoint_target =
    Runtime_agent.Runtime_images_endpoint
      { runtime = rt_openai
      ; dialect = Llm_provider.Capabilities.Openai_images_v1
      }
  in
  let generate_endpoint ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req =
    Ok
      { Llm_provider.Image_gen.images =
          [ { Llm_provider.Image_gen.mime_type = Some "image/png"
            ; data_bytes = Some sample_png
            ; remote_url = None
            ; revised_prompt = Some "a crisp red lighthouse"
            }
          ]
      ; ignored_options = []
      }
  in
  let codex_client script =
    let path = Filename.temp_file ~temp_dir:base_dir "codex-image-" ".sh" in
    Fs_compat.save_file path script;
    Unix.chmod path 0o700;
    let _, configured = parse_and_materialize_all
        (toml ^ Printf.sprintf {|
[providers.codex]
protocol = "codex-app-server"
command = %S

[runtime.orders.official_image]
steps = [{ service = "codex", model = "codex-fixture" }]

[runtime.services.codex.models.codex-fixture]
max-context = 128000
|} path)
    in
    Runtime_agent.Runtime_in_turn
      { runtime = find_runtime configured "codex.codex-fixture"
      ; contract = Llm_provider.Capabilities.In_turn_codex_item }
  in
  let codex_refusal ~error_info ~partial =
    let image_seen =
      if partial then
        {|printf '%s\n' '{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"agentMessage","id":"message-1","text":"Generation started","phase":"commentary"}}}'
|}
      else ""
    in
    codex_client (Printf.sprintf {|#!/bin/sh
set -e
case "$1" in --masc-warmup) exit 0 ;; esac
IFS= read -r request
printf '%%s\n' '{"id":1,"result":{"userAgent":"fixture/0.147.0","codexHome":"/tmp/codex","platformFamily":"unix","platformOs":"linux"}}'
IFS= read -r request
IFS= read -r request
printf '%%s\n' '{"id":2,"result":{"account":{"type":"chatgpt","email":"fixture@example.test","planType":"pro"},"requiresOpenaiAuth":true}}'
IFS= read -r request
printf '%%s\n' '{"id":3,"result":{"thread":{"id":"thread-1"},"model":"codex-fixture"}}'
IFS= read -r request
printf '%%s\n' '{"id":4,"result":{"turn":{"id":"turn-1"}}}'
%sprintf '%%s\n' '{"method":"error","params":{"threadId":"thread-1","turnId":"turn-1","willRetry":false,"error":{"message":"fixture refusal","codexErrorInfo":%s}}}'
while IFS= read -r request; do :; done
|} image_seen error_info)
  in
  let check_official_fallback label ~expected_calls target =
    with_temp_dir "gen-image-fallback-" @@ fun base_dir ->
    let calls = ref 0 in
    let generate_endpoint ~sw ~net ~clock ~config ~dialect req =
      incr calls;
      generate_endpoint ~sw ~net ~clock ~config ~dialect req
    in
    let outcome =
      Keeper_generate_image.handle_with_outcome ~base_path:base_dir
        ~candidates:[target; endpoint_target] ~generate_endpoint ~sw
        ~clock:env#clock ~net:env#net ~meta
        ~args:(`Assoc ["prompt", `String "draw a lighthouse"]) ()
    in
    check int ("fallback calls after " ^ label) expected_calls !calls;
    match outcome.disposition with
    | Tool_result.Completed _ when expected_calls = 1 ->
      let body = Yojson.Safe.from_string outcome.raw_output in
      let id = json_string "attachment_id" body in
      let store = Attachment_store.create ~base_path:base_dir in
      (match
         Attachment_store.get_meta_by_sha256 store
           ~sha256:(Result.get_ok (Attachment_store.parse_id id))
       with
       | Ok (Some _) -> ()
       | Ok None -> fail "the fallback attachment was not persisted"
       | Error error -> fail (Attachment_store.get_error_to_string error))
    | Tool_result.Failed _ when expected_calls = 0 -> ()
    | _ -> failf "unexpected image generation outcome: %s" outcome.raw_output
  in
  Eio_context.set_env env;
  Eio_context.with_test_env ~sw ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock (fun () ->
    let spent = {|"usageLimitExceeded"|} in
    check_official_fallback "a spent account" ~expected_calls:1
      (codex_refusal ~error_info:spent ~partial:false);
    check_official_fallback "an account spent after its answer began" ~expected_calls:0
      (codex_refusal ~error_info:spent ~partial:true);
    check_official_fallback "a stream cut during the turn" ~expected_calls:0
      (codex_refusal ~error_info:{|{"responseStreamDisconnected":{"httpStatusCode":502}}|}
         ~partial:false);
    check_official_fallback "a client that ended before its turn" ~expected_calls:1
      (codex_client {|#!/bin/sh
case "$1" in --masc-warmup) exit 0 ;; esac
IFS= read -r request
exit 9
|}));
  let postcard_claim = "I wrapped the brass lantern in cobalt-blue paper." in
  let read_claim () = Ok postcard_claim in
  let reserve_dispatch () = Ok () in
  let postcard ?scene ?check_inputs ?(authority = Keeper_generate_image.Operator) ?(candidates = [endpoint_target])
      ?(reserve_dispatch = reserve_dispatch) ?(read_claim = read_claim) generate_endpoint =
    Keeper_generate_image.render_postcard ?scene ?check_inputs ~authority ~base_path:base_dir ~keeper:meta.name
      ~reserve_dispatch ~read_claim ~candidates ~generate_endpoint
      ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env) ()
  in
  let png = match Rgb_png.encode ~width:1 ~height:1 ~rgb:"abc" with
    | Ok png -> png
    | Error detail -> fail detail
  in
  let postcard_endpoint ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ req =
    check bool "one selected memory reaches the generator" true
      (String_util.contains_substring req.Llm_provider.Image_gen.prompt postcard_claim);
    Ok { Llm_provider.Image_gen.images =
           [ { mime_type = Some "image/jpeg"; data_bytes = Some png;
               remote_url = None; revised_prompt = None } ]; ignored_options = [] }
  in
  (match postcard postcard_endpoint with
   | Ok (mime, bytes) ->
     check string "postcard MIME comes from the bytes" "image/png" mime;
     check string "original image returned by value" png bytes
   | Error _ -> fail "private postcard generation failed");
  (* The model receives semantic memory content for each new scene. *)
  let seen = ref [] in
  let scene_endpoint ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ req =
    seen := req.Llm_provider.Image_gen.prompt :: !seen;
    check (option string) "landscape request" (Some "16:9") req.aspect_ratio;
    Ok { Llm_provider.Image_gen.images =
           [{ mime_type = Some "image/png"; data_bytes = Some png; remote_url = None; revised_prompt = None }];
         ignored_options = [] }
  in
  let later_claim = "The flooded observatory reopened under a roof of blue glass." in
  let evening = "2026-12-03T23:59:59.750+09:00" and morning = "2026-12-04T08:15:11.231+09:00" in
  let paint scene at memory =
    let claim = Yojson.Safe.to_string (`Assoc ["local_time", `String at; "memories", `List [`String memory]]) in
    let check_inputs identity _equipment =
      check (list string) "provider model was bound before dispatch"
        [rt_openai.id; rt_openai.provider.id; rt_openai.model.api_name] identity;
      Ok () in
    match postcard ~scene ~check_inputs ~read_claim:(fun () -> Ok claim) scene_endpoint with
    | Ok (mime, image) -> check string "scene MIME" "image/png" mime; check string "scene bytes" png image
    | Error _ -> fail "scene dispatch failed"
  in
  paint Keeper_portrait_scene.Chapel evening postcard_claim;
  paint Keeper_portrait_scene.Chapel morning postcard_claim;
  paint Keeper_portrait_scene.Chapel morning later_claim;
  paint Keeper_portrait_scene.Eclipse morning later_claim;
  (match !seen with
   | [eclipse; later; next_day; first] ->
     check bool "evening reaches the configured model" true (String_util.contains_substring first evening);
     check bool "another day's interpretation uses its morning" true (String_util.contains_substring next_day morning);
     check bool "the next day retains the same memory" true (String_util.contains_substring next_day postcard_claim);
     check bool "the next day produces a different model request" false (String.equal next_day first);
     check bool "new memory entered the scene prompt" true (String_util.contains_substring later later_claim);
     check bool "original memory entered the first prompt" true (String_util.contains_substring first postcard_claim);
     check bool "previous memory no longer sent" false (String_util.contains_substring later postcard_claim);
     check bool "same memory gives the model a different scene brief" false (String.equal eclipse later)
   | _ -> fail "each scene must reach its bound model exactly once");
  check bool "postcard bytes stay out of shared chat attachments" false
    (Sys.file_exists (Attachment_store.root_dir (Attachment_store.create ~base_path:base_dir)));
  check bool "truncated image is rejected before it can be saved" true
    (postcard generate_endpoint = Error Keeper_generate_image.Invalid_image);
  let postcard_calls = ref 0 in
  let unavailable ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _ =
    incr postcard_calls;
    Error (Llm_provider.Http_error.HttpError
             { code = 429; body = Llm_provider.Http_error.Received "limited";
               retry_after_header = None })
  in
  check bool "no implicit retry for a private claim" true
    (postcard ~candidates:[endpoint_target; endpoint_target] unavailable =
     Error Keeper_generate_image.Generation_failed);
  check int "only one candidate received the claim" 1 !postcard_calls;
  let forged_authority =
    Keeper_generate_image.Personal (Runtime_account_access.Operator_call, rt_openai)
  in
  check bool "personal action cannot borrow the operator provider" true
    (postcard ~authority:forged_authority unavailable = Error Keeper_generate_image.Generator_unavailable);
  check int "refused authority never invokes provider" 1 !postcard_calls;
  let retracted () = Error Keeper_generate_image.Memory_not_found in
  check bool "a retracted memory cannot reach the image endpoint" true
    (postcard ~read_claim:retracted unavailable =
       Error (Keeper_generate_image.Memory_read_refused Keeper_generate_image.Memory_not_found));
  check int "retraction never invokes the endpoint" 1 !postcard_calls;
  let already_reserved () = Error Keeper_generate_image.Outcome_unknown in
  check bool "unknown dispatch cannot reach the endpoint" true
    (postcard ~reserve_dispatch:already_reserved unavailable =
       Error (Keeper_generate_image.Dispatch_refused Keeper_generate_image.Outcome_unknown));
  check int "refused reservation never invokes the endpoint" 1 !postcard_calls;
  let no_connection ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _ =
    Error (Llm_provider.Http_error.Connect_failed
             { message = "fixture connection refused"; kind = Connection_refused })
  in
  check bool "only explicit connect failure proves no dispatch" true
    (postcard no_connection = Error Keeper_generate_image.Provider_not_dispatched);
  let exec =
    Keeper_generate_image.handle_with_outcome
      ~base_path:base_dir
      ~candidates:[ endpoint_target ]
      ~generate_endpoint
      ~sw
      ~clock:(Eio.Stdenv.clock env)
      ~net:(Eio.Stdenv.net env)
      ~meta
      ~args:(`Assoc [ "prompt", `String "draw a lighthouse" ])
      ()
  in
  check bool "endpoint image generation succeeded" true
    (match exec.disposition with Tool_result.Completed _ -> true | _ -> false);
  let body = Yojson.Safe.from_string exec.raw_output in
  check bool "wire JSON reports ok=true" true
    (json_member "ok" body = `Bool true);
  let att_id = json_string "attachment_id" body in
  let att_sha256 =
    match Attachment_store.parse_id att_id with
    | Ok sha256 -> sha256
    | Error detail -> failf "attachment_id is not canonical att_<64hex>: %s" detail
  in
  check string "url matches Attachment_store.url_of_id"
    (Attachment_store.url_of_id att_id) (json_string "url" body);
  let store = Attachment_store.create ~base_path:base_dir in
  (match Attachment_store.get_meta_by_sha256 store ~sha256:att_sha256 with
   | Ok (Some m) ->
     check string "persisted origin is model_generated" "model_generated"
       (Attachment_store.origin_to_string m.origin);
     check string "persisted retention is durable" "durable"
       (Attachment_store.retention_to_wire_string m.retention);
     check (option string) "generated filename has single extension dot"
       (Some "generated-1.png") m.filename;
     check (option int) "PNG width extracted" (Some 2) m.width;
     check (option int) "PNG height extracted" (Some 1) m.height
   | Ok None -> fail "generated attachment metadata missing"
   | Error err -> fail (Attachment_store.get_error_to_string err));
  (match exec.content_blocks with
   | Some blocks ->
     check bool "returns native Image content block alongside metadata" true
       (List.exists (function Llm_provider.Types.Image _ -> true | _ -> false) blocks)
   | None -> fail "expected native Image content_blocks");

  (* In-turn image generation path *)
  let in_turn_target =
    Runtime_agent.Runtime_in_turn
      { runtime = rt_openai
      ; contract = Llm_provider.Capabilities.In_turn_openai_chat_modalities
      }
  in
  let complete_in_turn ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
    Ok
      { Agent_core.Types.id = "gen-resp-1"
      ; model = "gpt-image-in-turn"
      ; unreadable_tool_uses = []
      ; stop_reason = Agent_core.Types.EndTurn
      ; content =
          [ Llm_provider.Types.Image
              { media_type = "image/png"
              ; source = Llm_provider.Types.Base64 (Base64.encode_string sample_png)
              }
          ]
      ; usage = None
      ; telemetry = None
      }
  in
  let postcard_in_turn ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages ?tools:_ () =
    let body =
      match messages with
      | [ (msg : Llm_provider.Types.message) ] -> msg.content
      | _ -> fail "postcard needs a single user message"
    in
    let reference = List.find_map (function
      | Llm_provider.Types.Image {media_type; source = Llm_provider.Types.Base64 payload} ->
        check string "portrait reference MIME" "image/png" media_type;
        Some (Base64.decode_exn payload)
      | _ -> None) body
    in
    check bool "in-turn provider receives rendered portrait" true
      (Option.fold ~none:false ~some:Rgb_png.has_complete_chunks reference);
    let reply = Llm_provider.Types.image_block ~media_type:"image/png"
        ~source:(Llm_provider.Types.Base64 (Base64.encode_string png)) in
    Ok { Agent_core.Types.id = "private-image"; model = "fixture";
         unreadable_tool_uses = []; stop_reason = Agent_core.Types.EndTurn;
         content = [ reply ]; usage = None; telemetry = None }
  in
  let render_in_turn ~read_claim ~complete_in_turn =
    Keeper_generate_image.render_postcard ~authority:Operator
      ~candidates:[in_turn_target] ~complete_in_turn
      ~base_path:base_dir ~keeper:meta.name ~reserve_dispatch ~read_claim
      ~clock:(Eio.Stdenv.clock env) ~net:(Eio.Stdenv.net env) ()
  in
  (match render_in_turn ~read_claim ~complete_in_turn:postcard_in_turn with
   | Ok (mime, bytes) ->
     check string "in-turn postcard MIME" "image/png" mime;
     check string "in-turn postcard bytes" png bytes
   | Error _ -> fail "in-turn postcard generation failed");
  let unavailable_memory () = Error Keeper_generate_image.Memory_unavailable in
  let unexpected_send ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () =
    fail "in-turn provider invoked after the memory read failed"
  in
  check bool "an unreadable memory cannot reach the in-turn provider" true
    (render_in_turn ~read_claim:unavailable_memory ~complete_in_turn:unexpected_send =
       Error (Keeper_generate_image.Memory_read_refused Keeper_generate_image.Memory_unavailable));
  let in_turn_failure error ~sw:_ ~net:_ ~clock:_ ~config:_ ~messages:_ ?tools:_ () = Error error in
  check bool "an indeterminate in-turn connection failure retains the reservation" true
    (render_in_turn ~read_claim ~complete_in_turn:(in_turn_failure
       (Llm_provider.Http_error.Connect_failed { message = "fixture"; kind = Connection_refused })) =
     Error Keeper_generate_image.Generation_failed);
  check bool "an in-turn timeout before admission proves no dispatch" true
    (render_in_turn ~read_claim ~complete_in_turn:(in_turn_failure
       (Llm_provider.Http_error.TimeoutError { message = "fixture"; phase = Queue })) =
     Error Keeper_generate_image.Provider_not_dispatched);
  let queued_config =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~model_id:"queued-postcard"
      ~base_url:"http://postcard-queue.fixture.invalid" ~request_path:"/v1/chat/completions"
      ~api_key:"fixture" ~max_concurrent_requests:1 ()
  in
  let prepared = ref false in
  let current = ref true in
  let result, publish = Eio.Promise.create () in
  Llm_provider.Provider_admission.with_admission ~config:queued_config (fun () ->
    Eio.Fiber.fork ~sw (fun () ->
      let outcome = Keeper_provider_subcall.complete_image_after_admission
          ~override:unexpected_send ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
          ~config:queued_config
          ~prepare:(fun () ->
            prepared := true;
            if !current then fail "read the claim before the permit was available";
            Error Keeper_generate_image.Memory_not_found)
          ()
      in
      Eio.Promise.resolve publish outcome);
    check bool "read is deferred while the sole permit is held" false !prepared;
    current := false);
  check bool "retracting during admission returns the typed refusal" true
    (Eio.Promise.await result =
     Error (Keeper_provider_subcall.Preparation_refused Keeper_generate_image.Memory_not_found));
  check bool "the claim was read after admission" true !prepared;
  let exec_in_turn =
    Keeper_generate_image.handle_with_outcome
      ~base_path:base_dir
      ~candidates:[ in_turn_target ]
      ~complete_in_turn
      ~sw
      ~clock:(Eio.Stdenv.clock env)
      ~net:(Eio.Stdenv.net env)
      ~meta
      ~args:(`Assoc [ "prompt", `String "in-turn sketch" ])
      ()
  in
  check bool "in-turn image generation succeeded" true
    (match exec_in_turn.disposition with Tool_result.Completed _ -> true | _ -> false);

  (* Empty candidates returns typed error *)
  let exec_empty =
    Keeper_generate_image.handle_with_outcome
      ~base_path:base_dir
      ~candidates:[]
      ~sw
      ~clock:(Eio.Stdenv.clock env)
      ~net:(Eio.Stdenv.net env)
      ~meta
      ~args:(`Assoc [ "prompt", `String "no generator" ])
      ()
  in
  check bool "no candidates fails with typed failure" true
    (match exec_empty.disposition with Tool_result.Failed _ -> true | _ -> false);
  check bool "failure explains missing image generator" true
    (String_util.contains_substring exec_empty.raw_output "No image-generation")

(* 4. Official-Client Image Output Decoding (Codex + ACP) *)

let test_codex_and_acp_image_output_decoders () =
  let b64 = Base64.encode_string sample_png in
  let codex_data_uri_item =
    `Assoc
      [ "type", `String "imageGeneration"
      ; "id", `String "ig-1"
      ; "result", `String ("data:image/png;base64," ^ b64)
      ; "revisedPrompt", `String "sunset over ocean"
      ]
  in
  (match Runtime_codex_item.decode_image_generation_item codex_data_uri_item with
   | Some out ->
     check string "codex item_id" "ig-1" out.item_id;
     check string "codex mime_type" "image/png" out.mime_type;
     check string "codex raw bytes decoded" sample_png out.data_bytes;
     check (option string) "codex revised_prompt" (Some "sunset over ocean") out.revised_prompt
   | None -> fail "expected Codex data-URI imageGeneration item to decode");

  let codex_raw_b64_item =
    `Assoc
      [ "type", `String "imageGeneration"
      ; "id", `String "ig-2"
      ; "result", `String b64
      ]
  in
  (match Runtime_codex_item.decode_image_generation_item codex_raw_b64_item with
   | Some out ->
     check string "codex raw base64 sniffed as image/png" "image/png" out.mime_type;
     check string "codex raw bytes exact" sample_png out.data_bytes
   | None -> fail "expected Codex raw base64 imageGeneration item to decode");

  check bool "non-imageGeneration Codex item returns None" true
    (Option.is_none
       (Runtime_codex_item.decode_image_generation_item
          (`Assoc [ "type", `String "agentMessage"; "text", `String "hi" ])));

  let acp_update =
    `Assoc
      [ "sessionUpdate", `String "agent_message_chunk"
      ; "content",
        `Assoc
          [ "type", `String "image"
          ; "mimeType", `String "image/png"
          ; "data", `String b64
          ]
      ]
  in
  match
    Runtime_acp_session_update.parse_session_update
      ~driver:Runtime_acp_driver.Antigravity acp_update
  with
  | Some (Runtime_acp_protocol.Media_output { mime_type; data_bytes }) ->
    check string "ACP image chunk mime_type" "image/png" mime_type;
    check string "ACP image chunk decoded bytes" sample_png data_bytes
  | _ -> fail "expected ACP agent_message_chunk image to decode to Media_output"

(* 5. Upload-First Chat Ingress, KEEPER_ATTACHMENT AG-UI Projection, Non-Mangling Store & History Attachments *)

let test_upload_first_ingress_agui_and_history_attachments () =
  with_temp_dir "att-plumbing-" @@ fun base_dir ->
  let store = Attachment_store.create ~base_path:base_dir in
  let uploaded =
    match
      Attachment_store.put
        ~declared_mime:"image/png"
        ~filename:"diagram.png"
        ~origin:Attachment_store.User_upload
        ~created_by:"user"
        ~retention:Attachment_store.Durable
        store
        ~bytes:sample_png
    with
    | Ok m -> m
    | Error err -> fail (Attachment_store.put_error_to_string err)
  in

  (* 5a. Upload-first request with ZERO base64 using type:"attachment" *)
  let req_body =
    Printf.sprintf
      {|{"request_id":"req-upload-first","name":"alpha","message":"explain this","user_blocks":[{"type":"attachment","attachment_id":%S}]}|}
      uploaded.id
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let parsed =
    match
      Server_keeper_chat_request.parse_keeper_chat_stream_request
        ~stored_files:{ Server_keeper_chat_request.base_path = base_dir; readers = [] }
        ~media_store req_body
    with
    | Ok p -> p
    | Error err -> fail ("upload-first parse failed: " ^ err)
  in
  check int "hydrated attachment list has 1 entry" 1 (List.length parsed.attachments);
  (match parsed.attachments with
   | [ att ] ->
     check string "hydrated attachment id" uploaded.id att.id;
     check string "hydrated attachment mime" "image/png" att.mime_type;
     check (option int) "hydrated attachment width" (Some 2) att.width
   | _ -> fail "expected 1 hydrated attachment");

  (* 5b. KEEPER_ATTACHMENT AG-UI projection for BOTH Agent_core_media_delta AND Image_block *)
  let url = Attachment_store.url_of_id uploaded.id in
  let media_delta_ev =
    Keeper_chat_events.Agent_core_media_delta
      { index = 0
      ; media_type = "image/png"
      ; source_type = Agent_core.Types.Base64_kind
      ; media_ref = url
      ; response = { response_generation = 0; response_scope = 0 }
      }
  in
  let _, projected_delta =
    Server_keeper_chat_agui_projection.project
      ~base_path:base_dir ~seq:0 ~timestamp:1700000000.0 ~redact_text:Fun.id
      Server_keeper_chat_agui_projection.initial media_delta_ev
  in
  (match projected_delta with
   | [ (_, ev) ] ->
     let payload = attachment_payload "Agent_core_media_delta projects to KEEPER_ATTACHMENT" ev in
     check string "KEEPER_ATTACHMENT attachment_id" uploaded.id (json_string "attachment_id" payload);
     check string "KEEPER_ATTACHMENT url" url (json_string "url" payload);
     check string "KEEPER_ATTACHMENT kind" "image" (json_string "kind" payload);
     check int "KEEPER_ATTACHMENT width" 2 (json_int "width" payload)
   | _ -> fail "expected Agent_core_media_delta to project to KEEPER_ATTACHMENT");

  let img_block_ev =
    Keeper_chat_events.Image_block
      { url
      ; caption = Some "diagram"
      }
  in
  let _, projected_img =
    Server_keeper_chat_agui_projection.project
      ~base_path:base_dir ~seq:0 ~timestamp:1700000001.0 ~redact_text:Fun.id
      Server_keeper_chat_agui_projection.initial img_block_ev
  in
  (match projected_img with
   | [ (_, ev) ] ->
     let payload = attachment_payload "Image_block no longer dropped; projects to KEEPER_ATTACHMENT" ev in
     check string "Image_block attachment_id" uploaded.id (json_string "attachment_id" payload)
   | _ -> fail "Image_block must not be dropped by AG-UI projection");

  (* 5b-ii. Live Attachment_emitted events for BOTH user uploads and tool outputs
     (and journal round-trip + replay parity + tool_result_attachment_ids filtering). *)
  let gen_png = sample_png ^ "generated-tool-output" in
  let generated =
    match
      Attachment_store.put
        ~filename:"generated-1.png"
        ~origin:Attachment_store.Model_generated
        ~created_by:"alpha"
        ~retention:Attachment_store.Durable
        store
        ~bytes:gen_png
    with
    | Ok m -> m
    | Error err -> fail (Attachment_store.put_error_to_string err)
  in
  let user_att_ev =
    Keeper_chat_events.Attachment_emitted
      { attachment_id = uploaded.sha256
      ; role = Keeper_chat_events.Attachment_user
      ; tool_call_id = None
      ; caption = None
      }
  in
  let occurrence : Keeper_chat_events.tool_stream_occurrence =
    { stream_scope = 8; block_index = 3; provider_message_id = None }
  in
  let tool_att_ev =
    Keeper_chat_events.Attachment_emitted
      { attachment_id = generated.sha256
      ; role = Keeper_chat_events.Attachment_tool (Some occurrence)
      ; tool_call_id = Some "tc-gen-1"
      ; caption = None
      }
  in
  let _, projected_user_att =
    Server_keeper_chat_agui_projection.project
      ~base_path:base_dir ~seq:0 ~timestamp:1700000002.0 ~redact_text:Fun.id
      Server_keeper_chat_agui_projection.initial user_att_ev
  in
  (match projected_user_att with
   | [ (_, ev) ] ->
     let payload = attachment_payload "user Attachment_emitted projects to KEEPER_ATTACHMENT" ev in
     check string "user attachment_id" uploaded.id (json_string "attachment_id" payload);
     check string "user role" "user" (json_string "role" payload);
     check string "user origin" "user_upload" (json_string "origin" payload);
     check bool "user tool_call_id is null" true (json_member "tool_call_id" payload = `Null)
   | _ -> fail "expected user Attachment_emitted to project to KEEPER_ATTACHMENT");
  let _, projected_tool_att =
    Server_keeper_chat_agui_projection.project
      ~base_path:base_dir ~seq:0 ~timestamp:1700000003.0 ~redact_text:Fun.id
      Server_keeper_chat_agui_projection.initial tool_att_ev
  in
  (match projected_tool_att with
   | [ (_, ev) ] ->
     let payload = attachment_payload "tool Attachment_emitted projects to KEEPER_ATTACHMENT" ev in
     check string "tool attachment_id" generated.id (json_string "attachment_id" payload);
     check string "tool role" "tool" (json_string "role" payload);
     check string "tool origin" "model_generated" (json_string "origin" payload);
     check string "tool_call_id preserved" "tc-gen-1" (json_string "tool_call_id" payload);
     check int "file scope" occurrence.stream_scope (json_int "toolStreamScope" payload);
     check int "file block" occurrence.block_index (json_int "toolCallBlockIndex" payload);
     check string "generated filename preserved" "generated-1.png" (json_string "filename" payload);
     check int "generated width preserved" 2 (json_int "width" payload)
   | _ -> fail "expected tool Attachment_emitted to project to KEEPER_ATTACHMENT");
  (* Journal round-trip & replay with ~base_path reproduces KEEPER_ATTACHMENT *)
  let roundtrip_ev ev =
    let encoded = Keeper_chat_event_log.keeper_chat_event_to_json ev in
    match Keeper_chat_event_log.keeper_chat_event_of_json encoded with
    | Ok decoded -> decoded
    | Error detail -> failf "Attachment_emitted journal decode failed: %s" detail
  in
  check bool "the attachment keeps the result position on replay" true
    (roundtrip_ev tool_att_ev = tool_att_ev);
  let wrong_role =
    match Keeper_chat_event_log.keeper_chat_event_to_json tool_att_ev with
    | `Assoc fields -> `Assoc (("role", `String "user") :: List.remove_assoc "role" fields)
    | _ -> fail "expected a journal event object"
  in
  check bool "a tool position cannot be assigned to a user upload" true
    (Result.is_error (Keeper_chat_event_log.keeper_chat_event_of_json wrong_role));
  let replayed =
    Server_keeper_chat_replay.replay
      ~base_path:base_dir
      ~redact_text:Fun.id
      ~resume:Server_keeper_chat_replay.Whole_turn
      [ { seq = 1; ts = 1700000002.0; event = roundtrip_ev user_att_ev }
      ; { seq = 2; ts = 1700000003.0; event = roundtrip_ev tool_att_ev }
      ]
  in
  check int "replay emits both KEEPER_ATTACHMENT events" 2 (List.length replayed);
  (* End-to-end tool_result_attachment_ids reads the committed row's typed
     made_attachments field. An id the output only quotes is not shown. *)
  let dated_store_root =
    Workspace.dated_store_root (Workspace.default_config base_dir)
  in
  Keeper_tool_call_log.init ~base_path:base_dir ();
  let exec_id = Ids.Execution_id.of_string "exec-gen-img-1" in
  Keeper_tool_call_log.log_call
    ~keeper_name:"alpha"
    ~tool_name:"keeper_generate_image"
    ~input:(`Assoc [ "prompt", `String "lighthouse" ])
    ~output_text:
      (Yojson.Safe.to_string
         (`Assoc
            [ "ok", `Bool true
            ; "attachment_id", `String generated.id
            ; "source_upload", `String uploaded.id
            ]))
    ~wire_outcome:Tool_result.Ok
    ~made_attachments:[ generated.sha256 ]
    ~duration_ms:10.0
    ~model:"fixture"
    ~execution_id:exec_id
    ~physical_execution_id:exec_id
    ~tool_use_id:"tc-gen-1"
    ();
  let emitted_tool_ids =
    Server_routes_http_keeper_stream.For_testing.tool_result_attachment_ids
      ~dated_store_root
      ~keeper_name:"alpha"
      ~execution_id:exec_id
  in
  check (list string) "the stream shows the file the call stored, not the upload it quoted"
    [ generated.id ] (List.map Attachment_store.id_of_sha256 emitted_tool_ids);
  (* A call that only quotes an id stored nothing. *)
  let quoting_exec_id = Ids.Execution_id.of_string "exec-quote-1" in
  Keeper_tool_call_log.log_call
    ~keeper_name:"alpha"
    ~tool_name:"keeper_fs_read"
    ~input:(`Assoc [ "path", `String "notes.md" ])
    ~output_text:(Yojson.Safe.to_string (`Assoc [ "text", `String generated.id ]))
    ~wire_outcome:Tool_result.Ok
    ~duration_ms:10.0
    ~model:"fixture"
    ~execution_id:quoting_exec_id
    ~physical_execution_id:quoting_exec_id
    ~tool_use_id:"tc-quote-1"
    ~on_committed:(fun () -> ())
    ();
  check int "a quoted id is not a file the call made" 0
    (List.length
       (Server_routes_http_keeper_stream.For_testing.tool_result_attachment_ids
          ~dated_store_root ~keeper_name:"alpha" ~execution_id:quoting_exec_id));

  (* 5c. Chat store non-mangling of binary PNG containing sk-ant-... pattern + history attachments[] synthesis *)
  let made_execution = Ids.Execution_id.of_string "exec-made-image" in
  let quoting_execution = Ids.Execution_id.of_string "exec-quotes-image" in
  (* Stands in for the tool-call rows: only the first call stored the file. *)
  let tool_made_attachments execution =
    if Ids.Execution_id.equal execution made_execution then [ uploaded.sha256 ] else []
  in
  Keeper_chat_store.append_turn
    ~base_dir
    ~keeper_name:"alpha"
    ~user_content:"check this image"
    ~user_attachments:
      [ { Keeper_chat_store.id = "raw-upload"
        ; att_type = Attachment_store.Image
        ; name = "diagram.png"
        ; size = String.length sample_png
        ; mime_type = "image/png"
        ; data = Base64.encode_string sample_png
        ; width = None
        ; height = None
        }
      ]
    ~tool_calls:
      [ { Keeper_chat_store.call_id = "tc-1"
        ; execution_id = Some made_execution
        ; call_name = "keeper_generate_image"
        ; args = "{}"
        }
      ; { Keeper_chat_store.call_id = "tc-2"
        ; execution_id = Some quoting_execution
        ; call_name = "keeper_image_read"
        ; args = Printf.sprintf {|{"attachment_id":%S}|} uploaded.id
        }
      ]
    ~assistant_content:"Here is your image."
    ~blocks:
      [ Keeper_chat_blocks.Image { src = url; cap = Some "generated"; mime_type = Some "image/png" } ]
    ();

  (* Verify binary bytes were NEVER mangled by secret redaction regexes *)
  (match Attachment_store.get_bytes_by_sha256 store ~sha256:uploaded.sha256 with
   | Ok (Some stored_bytes) ->
     check string "binary PNG bytes with sk-ant-... untouched by text redaction"
       sample_png stored_bytes
   | _ -> fail "stored PNG missing");

  let rows = Keeper_chat_store.load ~base_dir ~keeper_name:"alpha" in
  let projected_rows =
    List.map
      (Keeper_chat_projection.message_to_json
         ~base_dir ~tool_made_attachments ~trace_lookup_available:false ~trace_block:None)
      rows
  in
  let has_att_id row =
    match json_member "attachments" row with
    | `List items ->
      List.exists (fun item -> json_member "attachment_id" item = `String uploaded.id) items
    | _ -> false
  in
  let row_of_role role =
    List.find (fun r -> json_member "role" r = `String role) projected_rows
  in
  let tool_row call_id =
    List.find (fun r -> json_member "tool_call_id" r = `String call_id) projected_rows
  in
  check bool "user history row exposes canonical AttachmentRef" true
    (has_att_id (row_of_role "user"));
  check bool "tool history row lists the file its call stored" true
    (has_att_id (tool_row "tc-1"));
  check bool "tool history row does not list a file its arguments only quote" false
    (has_att_id (tool_row "tc-2"));
  check bool "assistant history row synthesizes attachments[] from Image block" true
    (has_att_id (row_of_role "assistant"))

let test_video_attachment_projection_uses_attachment_store_ssot () =
  with_temp_dir "video-att-proj-" @@ fun base_dir ->
  let missing_id = "att_" ^ String.make 64 'a' in
  let missing_url = Attachment_store.url_of_id missing_id in
  (* B5: AG-UI fallback classifies video/* via Attachment_store SSOT. *)
  List.iter
    (fun (media_type, expected_kind) ->
       let ev =
         Keeper_chat_events.Agent_core_media_delta
           { index = 0
           ; media_type
           ; source_type = Agent_core.Types.Base64_kind
           ; media_ref = missing_url
           ; response = { response_generation = 0; response_scope = 0 }
           }
       in
       let _, projected =
         Server_keeper_chat_agui_projection.project
           ~base_path:base_dir ~seq:0 ~timestamp:1700000000.0 ~redact_text:Fun.id
           Server_keeper_chat_agui_projection.initial ev
       in
       match projected with
       | [ (_, agui_ev) ] ->
         let payload =
           attachment_payload ("AG-UI fallback kind for " ^ media_type) agui_ev
         in
         check string ("AG-UI kind for " ^ media_type) expected_kind
           (json_string "kind" payload)
       | _ -> fail ("expected single KEEPER_ATTACHMENT event for " ^ media_type))
    [ "video/mp4", "video"
    ; "video/webm", "video"
    ; "video/quicktime", "video"
    ; "audio/mpeg", "audio"
    ; "image/png", "image"
    ; "application/octet-stream", "document"
    ];
  (* A6: Chat history projection fallback emits "video" for both type and kind. *)
  Keeper_chat_store.append_turn
    ~base_dir
    ~keeper_name:"alpha"
    ~user_content:"watch this clip"
    ~user_attachments:
      [ { Keeper_chat_store.id = missing_id
        ; att_type = Attachment_store.Video
        ; name = "clip.mp4"
        ; size = 1234
        ; mime_type = "video/mp4"
        ; data = missing_url
        ; width = None
        ; height = None
        }
      ]
    ~assistant_content:"Watched it."
    ();
  let rows = Keeper_chat_store.load ~base_dir ~keeper_name:"alpha" in
  let projected_rows =
    List.map
      (Keeper_chat_projection.message_to_json
         ~base_dir ~trace_lookup_available:false ~trace_block:None)
      rows
  in
  let user_row =
    List.find (fun r -> json_member "role" r = `String "user") projected_rows
  in
  match json_member "attachments" user_row with
  | `List [ item ] ->
    check string "history fallback video attachment_id" missing_id
      (json_string "attachment_id" item);
    check string "history fallback video type" "video" (json_string "type" item);
    check string "history fallback video kind" "video" (json_string "kind" item)
  | _ -> fail "expected single projected video attachment in user history row"

(* 6. Board Post & Comment attachment_ids *)

let test_board_attachments_roundtrip () =
  with_temp_dir "board-att-" @@ fun base_dir ->
  let store = Attachment_store.create ~base_path:base_dir in
  let uploaded =
    match
      Attachment_store.put
        ~declared_mime:"image/png"
        ~filename:"board-shot.png"
        ~origin:Attachment_store.User_upload
        ~created_by:"alice"
        ~retention:Attachment_store.Durable
        store
        ~bytes:sample_png
    with
    | Ok m -> m
    | Error err -> fail (Attachment_store.put_error_to_string err)
  in
  let post_id = Board.Post_id.of_string "p-att-test-1" |> Result.get_ok in
  let author = Board.Agent_id.of_string "alice" |> Result.get_ok in
  let make_post attachment_ids : Board.post =
    { id = post_id
    ; author
    ; title = "Visual report"
    ; body = "See attached screenshot"
    ; post_kind = Board.Human_post
    ; meta_json = None
    ; visibility = Board.Internal
    ; audience = None
    ; created_at = 1700000000.0
    ; content_updated_at = 1700000000.0
    ; author_change_id = None
    ; direct_submission = None
    ; updated_at = 1700000000.0
    ; expires_at = 0.0
    ; votes_up = 1
    ; votes_down = 0
    ; reply_count = 0
    ; pinned = false
    ; hearth = None
    ; thread_id = None
    ; origin = None
    ; closed = None
    ; attachment_ids
    }
  in
  (* Empty attachment_ids omitted on wire and round-trips to [] *)
  let empty_json = Board.post_to_yojson (make_post []) in
  check bool "empty attachment_ids omitted from post JSON" true
    (json_member "attachment_ids" empty_json = `Null);
  (match Board.post_of_yojson empty_json with
   | Some p -> check (list string) "empty attachment_ids decodes to []" [] p.attachment_ids
   | None -> fail "post_of_yojson returned None for empty attachment_ids");

  (* Non-empty attachment_ids round-trips *)
  let post_with_att = make_post [ uploaded.id ] in
  let wire_json = Board.post_to_yojson post_with_att in
  (match Board.post_of_yojson wire_json with
   | Some p ->
     check (list string) "post attachment_ids round-trip" [ uploaded.id ] p.attachment_ids
   | None -> fail "post_of_yojson returned None for non-empty attachment_ids");

  let comment : Board.comment =
    { id = Board.Comment_id.generate ()
    ; post_id
    ; parent_id = None
    ; author
    ; content = "Follow-up image"
    ; audience = None
    ; created_at = 1700000010.0
    ; expires_at = 0.0
    ; votes_up = 0
    ; votes_down = 0
    ; attachment_ids = [ uploaded.id ]
    }
  in
  (match Board.comment_of_yojson (Board.comment_to_yojson comment) with
   | Some c ->
     check (list string) "comment attachment_ids round-trip" [ uploaded.id ] c.attachment_ids
   | None -> fail "comment_of_yojson returned None")

(* 7. Review-Fix Regressions: Catalog Capability Floor, Strict Vision Pin,
   Multi-Keeper Ephemeral Pin Isolation, ACP Tool-Update Media Filtering,
   Generate-Image Failover/Partial/Options/Write-Policy, Codex/URI Hardening *)

let test_catalog_false_not_overridden_by_acp_probe () =
  let toml =
    {|
[runtime]
default = "main"

[providers.acp_text]
protocol = "acp"
driver = "kimi_code"
command = "/fake/bin/acp-catalog-false-probe"

[runtime.orders.main]
steps = [{ service = "kimi_code", model = "glm-5" }]

[runtime.services.kimi_code.models.glm-5]
max-context = 128000
|}
  in
  let _, runtimes = parse_and_materialize_all toml in
  let rt = find_runtime runtimes "acp_text.glm-5" in
  let catalog_caps =
    Llm_provider.Capabilities.for_model_id "glm-5"
  in
  check (option bool) "catalog declares glm-5 non-vision" (Some false)
    (Option.map (fun (c : Llm_provider.Capabilities.capabilities) -> c.supports_image_input) catalog_caps);
  Runtime_acp_client.record_observed_image_prompt
    ~driver:Runtime_acp_driver.Kimi_code
    ~cli_path:"/fake/bin/acp-catalog-false-probe"
    true;
  check bool "live ACP probe=true must NOT override catalog supports_image_input=false"
    false (Runtime_agent.runtime_accepts_image_input ~runtime:rt)

let test_vision_reader_strict_pin_and_exact_uri_host_derivation () =
  let toml =
    {|
[runtime]
default = "main"

[providers.proxy_openai]
protocol = "openai-compatible-http"
endpoint = "https://my-openai-proxy.internal/v1"
[providers.proxy_openai.credentials]
type = "inline"
value = "fixture-proxy-key"

[providers.xyz_ai]
protocol = "openai-compatible-http"
endpoint = "https://xyz.ai/v1"
[providers.xyz_ai.credentials]
type = "inline"
value = "fixture-xyz-key"

[providers.real_zai]
protocol = "openai-compatible-http"
endpoint = "https://api.z.ai/api/paas/v4"
[providers.real_zai.credentials]
type = "inline"
value = "fixture-zai-key"

[runtime.orders.main]
steps = [{ service = "proxy_openai", model = "gpt-4o" }]

[runtime.orders.xyz_ai]
steps = [{ service = "xyz_ai", model = "gpt-4o" }]

[runtime.orders.real_zai]
steps = [{ service = "real_zai", model = "gpt-4o" }]

[runtime.services.proxy_openai.models.gpt-4o]
max-context = 128000
tools-support = false

[runtime.services.proxy_openai.models.gpt-4o.capabilities]
supports-image-input = true

[runtime.services.xyz_ai.models.gpt-4o]
max-context = 128000
tools-support = false

[runtime.services.xyz_ai.models.gpt-4o.capabilities]
supports-image-input = true

[runtime.services.real_zai.models.gpt-4o]
max-context = 128000
tools-support = false

[runtime.services.real_zai.models.gpt-4o.capabilities]
supports-image-input = true
|}
  in
  let _, runtimes = parse_and_materialize_all toml in
  let ids = List.map (fun (rt : Runtime_instance.t) -> rt.id) in
  (* Strict pin: explicit vision_reader returns ONLY that runtime *)
  let pinned =
    Runtime_agent.vision_reader_candidates_of
      ~runtimes
      ~media:{ Runtime_schema.empty_media_overrides with vision_reader = Some "real_zai.gpt-4o" }
      ()
  in
  check (list string) "explicit vision_reader strictly pins to one runtime"
    [ "real_zai.gpt-4o" ] (ids pinned);
  (* Exact URI host derivation: xyz.ai and my-openai-proxy.internal must NOT derive siblings *)
  let targets =
    Runtime_agent.image_generator_candidates_of
      ~runtimes
      ~media:Runtime_schema.empty_media_overrides
      ()
  in
  let labels = List.map Runtime_agent.image_generator_target_label targets in
  check bool "api.z.ai derives glm-image sibling" true
    (List.exists (fun l -> String_util.contains_substring l "glm-image") labels);
  check bool "my-openai-proxy.internal does NOT derive OpenAI sibling" false
    (List.exists (fun l -> String_util.contains_substring l "proxy_openai") labels);
  check bool "xyz.ai does NOT derive Z.AI sibling" false
    (List.exists (fun l -> String_util.contains_substring l "xyz_ai") labels)

(* Image siblings are catalog data: a provider row on the runtime's HTTPS
   origin, reachable over the runtime's wire kind, names the model. The URL is
   the one the sibling request sends, so a bare-origin endpoint keeps its API
   version and an endpoint of another wire on the same host gets nothing. *)
let test_image_siblings_come_from_the_catalog () =
  let provider ?(kind = "") name protocol endpoint =
    let kind_line = if kind = "" then "" else Printf.sprintf "kind = %S\n" kind in
    Printf.sprintf
      "[providers.%s]\nprotocol = %S\n%sendpoint = %S\n\
       [providers.%s.credentials]\ntype = \"inline\"\nvalue = \"fixture-%s-key\"\n\n"
      name protocol kind_line endpoint name name
  in
  (* The only account of its service answers an order of its own. *)
  let answers account model max_context =
    Printf.sprintf
      "[runtime.orders.%s]\nsteps = [{ service = %S, model = %S }]\n\n\
       [runtime.services.%s.models.%S]\nmax-context = %d\ntools-support = false\n\n"
      account account model account model max_context
  in
  let chat account = answers account "gpt-4o" 128000 in
  let flash account = answers account "gemini-2.5-flash" 1000000 in
  let toml =
    String.concat ""
      [ "[runtime]\ndefault = \"openai_bare\"\n\n"
      ; provider "openai_bare" "openai-compatible-http" "https://api.openai.com"
      ; provider "openai_v1" "openai-compatible-http" "https://api.openai.com/v1"
      ; provider "openai_other_port" "openai-compatible-http" "https://api.openai.com:8443/v1"
      ; provider "zai_coding" "openai-compatible-http" "https://api.z.ai/api/coding/paas/v4"
      ; provider "zai_cn" "openai-compatible-http" "https://open.bigmodel.cn/api/paas/v4"
      ; provider "xai" "openai-compatible-http" "https://api.x.ai/v1"
      ; provider ~kind:"anthropic" "zai_anthropic" "messages-http" "https://api.z.ai/api/anthropic"
      ; provider "gemini" "gemini-http" "https://generativelanguage.googleapis.com/v1beta"
      ; provider
          "gemini_openai"
          "openai-compatible-http"
          "https://generativelanguage.googleapis.com/v1beta/openai"
      ; provider "own_host" "openai-compatible-http" "https://images.example.com/v1"
      ; "[providers.openai_keyless]\nprotocol = \"openai-compatible-http\"\n\
         endpoint = \"https://api.openai.com/v1\"\n\
         [providers.openai_keyless.credentials]\ntype = \"file\"\n\
         path = \"/nowhere/no-such-key\"\n\n"
      ; chat "openai_keyless"
      ; chat "openai_bare"
      ; chat "openai_v1"
      ; chat "openai_other_port"
      ; chat "zai_coding"
      ; chat "zai_cn"
      ; chat "xai"
      ; chat "zai_anthropic"
      ; flash "gemini"
      ; flash "gemini_openai"
      ; answers "own_host" "gpt-image-2" 32000
      ; "[runtime.services.own_host.models.gpt-image-2.capabilities]\nsupports-image-output = true\n"
      ]
  in
  let _, runtimes = parse_and_materialize_all toml in
  let targets =
    Runtime_agent.image_generator_candidates_of
      ~runtimes
      ~media:Runtime_schema.empty_media_overrides
      ()
  in
  let labels = List.map Runtime_agent.image_generator_target_label targets in
  let endpoint label =
    List.find_map
      (function
        | Runtime_agent.Derived_sibling_images_endpoint
            { label = found; source_runtime; model_id; provider_id; request_path; dialect }
          when String.equal found label ->
          (match source_runtime.Runtime_instance.execution with
           | Runtime_execution.Agent_core sealed ->
             let config =
               Keeper_generate_image.sibling_provider_config
                 (Runtime_account_access.api_declaration sealed)
                 ~model_id
                 ~provider_id
                 ~request_path
                 ()
             in
             Some
               ( Uri.path (Uri.of_string (Llm_provider.Image_gen.request_url ~dialect ~config))
               , Llm_provider.Capability_vocab.images_api_dialect_to_string dialect )
           | Runtime_execution.Codex_app_server _
           | Runtime_execution.Claude_code _
           | Runtime_execution.Acp _ -> None)
        | Runtime_agent.Derived_sibling_images_endpoint _
        | Runtime_agent.Derived_sibling_in_turn _
        | Runtime_agent.Runtime_images_endpoint _
        | Runtime_agent.Runtime_in_turn _ -> None)
      targets
  in
  let from_runtime runtime =
    List.exists (String.starts_with ~prefix:(runtime ^ ".")) labels
  in
  check bool "an account without its key makes no image" false (from_runtime "openai_keyless");
  (* A configured target still makes its diagnostic available when the
     corresponding account cannot be called. *)
  List.iter
    (fun (runtime : Runtime_instance.t) ->
       let has_target =
         Runtime_agent.image_generator_candidates_of
           ~runtimes:[ runtime ]
           ~media:Runtime_schema.empty_media_overrides
           ()
         |> List.is_empty
         |> not
       in
       let offers_image_generation =
         has_target || String.equal runtime.id "openai_keyless.gpt-4o"
       in
       check bool (runtime.id ^ " alone") offers_image_generation
         (Runtime_agent.has_image_generator_of ~runtimes:[ runtime ] ());
       check bool (runtime.id ^ " as the active runtime") offers_image_generation
         (Runtime_agent.has_image_generator_of ~runtimes:[] ~active_runtime:runtime ()))
    runtimes;
  with_temp_dir "unavailable-image-generator-" (fun root ->
    let previous = Runtime_config_commit.For_testing.snapshot () in
    let startup = Runtime_startup_state.get () in
    Fun.protect ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore previous;
      Runtime_startup_state.set startup) @@ fun () ->
    let config_path = Filename.concat root "runtime.toml" in
    let config =
      "[runtime]\ndefault = \"text\"\n\n"
      ^ provider "text" "openai-compatible-http" "https://text.example.com/v1"
      ^ chat "text"
      ^ Printf.sprintf
          "[providers.openai_keyless]\nprotocol = \"openai-compatible-http\"\n\
           endpoint = \"https://api.openai.com/v1\"\n\
           [providers.openai_keyless.credentials]\ntype = \"file\"\npath = %S\n\n"
          (Filename.concat root "missing-key")
      ^ chat "openai_keyless"
    in
    Fs_compat.save_file config_path config;
    (* The load of a server that comes up: a strict one refuses the file. *)
    (match Runtime.init_default_degraded_report ~config_path with
     | Ok () -> ()
     | Error error -> fail error);
    check bool "generation is offered so the caller can get the diagnosis" true
      (Runtime_agent.has_image_generator ());
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let result =
      Keeper_generate_image.handle_with_outcome_for_owner
        ~base_path:root ~sw ~clock:env#clock ~net:env#net ~owner_name:"painter"
        ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _ ->
          fail "an unavailable account must never reach the provider")
        ~args:(`Assoc [ "prompt", `String "draw a lighthouse" ])
        ()
    in
    check bool "the response identifies the unavailable image account" true
      (String_util.contains_substring result.raw_output "No account that makes images can be called:"
       && String_util.contains_substring result.raw_output "openai_keyless"));
  let url_path = option (pair string string) in
  check url_path "a bare OpenAI origin keeps /v1 in the image URL"
    (Some ("/v1/images/generations", "openai_images_v1"))
    (endpoint "openai_bare.gpt-image-2.6-sunburst");
  check url_path "an OpenAI /v1 base gets the same image URL"
    (Some ("/v1/images/generations", "openai_images_v1"))
    (endpoint "openai_v1.gpt-image-2.6-sunburst");
  check bool "another port on the catalog host is not that origin" false
    (from_runtime "openai_other_port");
  check url_path "the Z.AI coding endpoint keeps its own path"
    (Some ("/api/coding/paas/v4/images/generations", "zai_images_v4"))
    (endpoint "zai_coding.glm-image");
  check url_path "the mainland Z.AI endpoint derives glm-image"
    (Some ("/api/paas/v4/images/generations", "zai_images_v4"))
    (endpoint "zai_cn.glm-image");
  check url_path "an xAI runtime derives Grok Imagine as base64 over the xAI images API"
    (Some ("/v1/images/generations", "xai_images_v1"))
    (endpoint "xai.grok-imagine-image-2.0");
  check bool "an Anthropic-wire endpoint on the Z.AI host gets no sibling" false
    (from_runtime "zai_anthropic");
  check bool "a Gemini runtime keeps its in-turn image sibling" true
    (List.exists
       (function
         | Runtime_agent.Derived_sibling_in_turn { label; _ } ->
           String.equal label "gemini.gemini-3.1-flash-image"
         | Runtime_agent.Derived_sibling_images_endpoint _
         | Runtime_agent.Runtime_images_endpoint _
         | Runtime_agent.Runtime_in_turn _ -> false)
       targets);
  check url_path "a Gemini runtime keeps its Imagen sibling"
    (Some ("/v1beta/models/imagen-4.0-generate-001:predict", "gemini_imagen_predict"))
    (endpoint "gemini.imagen-4.0-generate-001");
  check bool "an OpenAI-wire endpoint on the Gemini host gets no Gemini sibling" false
    (from_runtime "gemini_openai")

let test_multi_keeper_identical_ephemeral_capture_isolation () =
  with_temp_dir "multi-keeper-ephem-" @@ fun base_dir ->
  let png_shared = sample_png ^ "shared-frame-bytes" in
  let png_other = sample_png ^ "keeper-a-newer-frame" in
  let handle_a =
    match Keeper_vision_tool.store_frame ~base_path:base_dir ~keeper_name:"keeper-a" png_shared with
    | Ok stored -> stored.Attachment_store.sha256
    | Error err -> fail err
  in
  let handle_b =
    match Keeper_vision_tool.store_frame ~base_path:base_dir ~keeper_name:"keeper-b" png_shared with
    | Ok stored -> stored.Attachment_store.sha256
    | Error err -> fail err
  in
  check bool "identical frame bytes share content-addressed handle" true
    (Agent_core_sha256.equal handle_a handle_b);
  let sha256 = Agent_core_sha256.digest_string png_shared in
  let store = Attachment_store.create ~base_path:base_dir in
  (* Evict keeper-a's ephemeral pin by capping keeper-a at 1 entry with a newer frame *)
  (match
     Attachment_store.put
       ~ephemeral_max_entries:1
       ~origin:Attachment_store.Tool_capture
       ~created_by:"keeper-a"
       ~retention:(Attachment_store.Ephemeral { keeper = "keeper-a" })
       store
       ~bytes:png_other
   with
   | Ok _ -> ()
   | Error err -> fail (Attachment_store.put_error_to_string err));
  check (result bool string) "keeper-a pin evicted" (Ok false)
    (Attachment_store.check_ephemeral_pin store ~keeper:"keeper-a" ~sha256);
  check (result bool string) "keeper-b pin still held" (Ok true)
    (Attachment_store.check_ephemeral_pin store ~keeper:"keeper-b" ~sha256);
  let dir_a = Keeper_vision_tool.vision_store_dir ~base_path:base_dir ~keeper_name:"keeper-a" () in
  let dir_b = Keeper_vision_tool.vision_store_dir ~base_path:base_dir ~keeper_name:"keeper-b" () in
  let dir_c = Keeper_vision_tool.vision_store_dir ~base_path:base_dir ~keeper_name:"keeper-c" () in
  (match Keeper_vision_tool.load_artifact ~dir:dir_b handle_b with
   | Ok loaded -> check string "keeper-b reads shared ephemeral frame after keeper-a eviction" png_shared loaded
   | Error _ -> fail "keeper-b must still read its pinned ephemeral capture");
  check bool "keeper-a denied after its own pin eviction" true
    (Result.is_error (Keeper_vision_tool.load_artifact ~dir:dir_a handle_a));
  check bool "unpinned keeper-c denied" true
    (Result.is_error (Keeper_vision_tool.load_artifact ~dir:dir_c handle_b))

let test_acp_tool_call_update_media_filtering_and_dedup () =
  let b64 = Base64.encode_string sample_png in
  let image_block =
    `Assoc [ "type", `String "image"; "mimeType", `String "image/png"; "data", `String b64 ]
  in
  (* 1. MCP tool (keeper_image_read) echoing ImageContent must NOT emit media_outputs *)
  let mcp_read_update =
    `Assoc
      [ "sessionUpdate", `String "tool_call_update"
      ; "toolCallId", `String "tc-read-1"
      ; "title", `String "keeper_image_read"
      ; "kind", `String "read"
      ; "status", `String "completed"
      ; "content", `List [ image_block ]
      ]
  in
  (match
     Runtime_acp_session_update.parse_session_update
       ~driver:Runtime_acp_driver.Antigravity mcp_read_update
   with
   | Some (Runtime_acp_protocol.Tool_call_updated { media_outputs; _ }) ->
     check int "MCP keeper_image_read tool_call_update emits 0 media_outputs"
       0 (List.length media_outputs)
   | _ -> fail "expected Tool_call_updated for MCP read");

  (* 2. Native generate_image carrying both content and rawOutput emits exactly 1 deduped image *)
  let gen_update =
    `Assoc
      [ "sessionUpdate", `String "tool_call_update"
      ; "toolCallId", `String "tc-gen-1"
      ; "title", `String "generate_image"
      ; "kind", `String "other"
      ; "status", `String "completed"
      ; "content", `List [ image_block ]
      ; "rawOutput", `Assoc [ "content", `List [ image_block ] ]
      ]
  in
  let parsed_media =
    match
      Runtime_acp_session_update.parse_session_update
        ~driver:Runtime_acp_driver.Antigravity gen_update
    with
    | Some (Runtime_acp_protocol.Tool_call_updated { media_outputs; _ }) ->
      check int "native generate_image deduplicates content + rawOutput to 1 image"
        1 (List.length media_outputs);
      media_outputs
    | _ -> fail "expected Tool_call_updated for generate_image"
  in
  (* 3. Stream projection deduplicates repeated Tool_call_updated frames for the same tool_call_id *)
  let emitted_media = ref 0 in
  let on_acp_event, _, _, _, _ =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_event:(function
        | Agent_core.Types.ContentBlockDelta { delta = Agent_core.Types.MediaDelta _; _ } ->
          incr emitted_media
        | _ -> ())
      ~driver:Runtime_acp_driver.Antigravity
      ~mcp_server_name:"masc"
      ~model:"fixture"
      ~session_id:"sess-media-dedupe"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[]
      ()
  in
  let ev =
    Runtime_acp_protocol.Tool_call_updated
      { tool_call_id = "tc-gen-1"
      ; title = Some "generate_image"
      ; kind = None
      ; status = None
      ; raw_input = None
      ; raw_output = None
      ; identity = Some (Runtime_acp_protocol.Native_tool { name = Some "generate_image"; kind = None; read_paths = None })
      ; media_outputs = parsed_media
      }
  in
  on_acp_event ev;
  on_acp_event ev;
  check int "repeated identical Tool_call_updated media emits exactly 1 MediaDelta"
    1 !emitted_media

let test_generate_image_failover_partial_options_and_write_policy () =
  (* Write policy & catalog authority *)
  (match Keeper_tool_descriptor.find_id "keeper.vision.generate_image" with
   | Some desc ->
     check (option bool) "keeper_generate_image is NOT read-only (fences retries)"
       (Some false) (Keeper_tool_descriptor.readonly_static_hint desc)
   | None -> fail "keeper_generate_image descriptor missing");
  let cat = Tool_catalog.metadata "keeper_generate_image" in
  check bool "Tool_catalog grants keeper_generate_image write permission (CanBroadcast)"
    true (cat.required_permission = Masc_domain.CanBroadcast);
  check bool "Tool_catalog does not mark keeper_generate_image read-only"
    true (cat.readonly <> Some true);

  let toml =
    {|
[runtime]
default = "main"

[providers.p1]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
[providers.p1.credentials]
type = "inline"
value = "fixture-key-1"

[providers.p2]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com/v1"
[providers.p2.credentials]
type = "inline"
value = "fixture-key-2"

[runtime.orders.main]
steps = [{ service = "p1", model = "gpt-image-2" }]

[runtime.orders.p2]
steps = [{ service = "p2", model = "gpt-image-2" }]

[runtime.services.p1.models.gpt-image-2]
max-context = 32000
tools-support = false

[runtime.services.p1.models.gpt-image-2.capabilities]
supports-image-output = true

[runtime.services.p2.models.gpt-image-2]
max-context = 32000
tools-support = false

[runtime.services.p2.models.gpt-image-2.capabilities]
supports-image-output = true
|}
  in
  let _, runtimes = parse_and_materialize_all toml in
  let rt1 = find_runtime runtimes "p1.gpt-image-2" in
  let rt2 = find_runtime runtimes "p2.gpt-image-2" in
  let t1 =
    Runtime_agent.Runtime_images_endpoint
      { runtime = rt1; dialect = Llm_provider.Capabilities.Openai_images_v1 }
  in
  let t2 =
    Runtime_agent.Runtime_images_endpoint
      { runtime = rt2; dialect = Llm_provider.Capabilities.Openai_images_v1 }
  in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "painter" ]) with
    | Ok m -> m
    | Error err -> fail err
  in
  with_temp_dir "gen-review-" @@ fun base_dir ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let run ?(candidates = [ t1; t2 ]) ?fetch_remote_url ~generate_endpoint ~args () =
    Keeper_generate_image.handle_with_outcome
      ~base_path:base_dir
      ~candidates
      ~generate_endpoint
      ?fetch_remote_url
      ~sw
      ~clock:(Eio.Stdenv.clock env)
      ~net:(Eio.Stdenv.net env)
      ~meta
      ~args
      ()
  in
  (* 1. A refusal before any work fails over from t1 to t2, and the result reports ignored_options *)
  let goes_on_after ?candidates code =
    let said what = Printf.sprintf "HTTP %d: %s" code what in
    let calls = ref 0 in
    let exec =
      run
        ?candidates
        ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req ->
          incr calls;
          if !calls = 1
          then
            Error
              (Llm_provider.Http_error.HttpError
                 { code
                 ; body = Llm_provider.Http_error.Received "refused"
                 ; retry_after_header = None
                 })
          else
            Ok
              { Llm_provider.Image_gen.images =
                  [ { Llm_provider.Image_gen.mime_type = None
                    ; data_bytes = Some sample_png
                    ; remote_url = None
                    ; revised_prompt = None
                    }
                  ]
              ; ignored_options = [ "aspect_ratio" ]
              })
        ~args:(`Assoc [ "prompt", `String "sun"; "aspect_ratio", `String "16:9" ])
        ()
    in
    check int (said "goes on to the second candidate") 2 !calls;
    check bool (said "and that one makes it") true
      (match exec.disposition with Tool_result.Completed _ -> true | _ -> false);
    let body = Yojson.Safe.from_string exec.raw_output in
    check bool (said "ignored_options surfaced in result JSON") true
      (json_member "ignored_options" body = `List [ `String "aspect_ratio" ]);
    check int (said "the Keeper is told who refused") 1
      (match json_member "refused" body with
       | `List refused -> List.length refused
       | _ -> 0)
  in
  let module Window = Runtime_quota_window in
  let payment_refused () =
    match
      Window.spent
        ~scope:(Runtime_instance.quota_scope_of_runtime rt1)
        ~now:(Eio.Time.now (Eio.Stdenv.clock env))
    with
    | Some { Window.cause = Window.Refused Window.Payment_refused; _ } -> true
    | Some
        { Window.cause = Window.Refused Window.Provider_quota_refused | Window.Usage_read
        ; _
        }
    | None -> false
  in
  Window.reset_for_testing ();
  Fun.protect ~finally:Window.reset_for_testing (fun () ->
    goes_on_after 429;
    check bool "HTTP 429 does not say the account must be paid for" false
      (payment_refused ());
    goes_on_after 402;
    check bool "HTTP 402 is written on the account that refused" true
      (payment_refused ());
    check bool "and not on the one that made the image" true
      (Option.is_none
         (Window.spent
            ~scope:(Runtime_instance.quota_scope_of_runtime rt2)
            ~now:(Eio.Time.now (Eio.Stdenv.clock env))));
    (* The account was paid for: its next image clears what the 402 wrote. *)
    let paid =
      run
        ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req ->
          Ok
            { Llm_provider.Image_gen.images =
                [ { Llm_provider.Image_gen.mime_type = None
                  ; data_bytes = Some sample_png
                  ; remote_url = None
                  ; revised_prompt = None
                  }
                ]
            ; ignored_options = []
            })
        ~args:(`Assoc [ "prompt", `String "sun" ])
        ()
    in
    check bool "the first candidate makes it" true
      (match paid.disposition with Tool_result.Completed _ -> true | _ -> false);
    check bool "an answer clears the refusal" false (payment_refused ());
    let sibling =
      Runtime_agent.Derived_sibling_images_endpoint
        { source_runtime = rt1
        ; model_id = "gpt-image-2"
        ; provider_id = "openai"
        ; request_path = "/images/generations"
        ; dialect = Llm_provider.Capabilities.Openai_images_v1
        ; label = "openai.gpt-image-2"
        }
    in
    goes_on_after ~candidates:[ sibling; t2 ] 402;
    check bool "a borrowed account is not said to refuse its own model" false
      (payment_refused ()));

  (* 2. Terminal 400 does NOT fail over and preserves bounded refusal body *)
  let calls_400 = ref 0 in
  let exec_400 =
    run
      ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req ->
        incr calls_400;
        Error
          (Llm_provider.Http_error.HttpError
             { code = 400
             ; body = Llm_provider.Http_error.Received "safety_system: prompt rejected"
             ; retry_after_header = None
             }))
      ~args:(`Assoc [ "prompt", `String "blocked" ])
      ()
  in
  check int "HTTP 400 must NOT fail over to second candidate" 1 !calls_400;
  check bool "HTTP 400 returns Failed" true
    (match exec_400.disposition with Tool_result.Failed _ -> true | _ -> false);
  check bool "HTTP 400 preserves provider refusal body" true
    (String_util.contains_substring exec_400.raw_output "safety_system: prompt rejected");

  (* 3. Timeout and Response_body_too_large do NOT fail over *)
  let calls_to = ref 0 in
  let exec_to =
    run
      ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req ->
        incr calls_to;
        Error
          (Llm_provider.Http_error.TimeoutError
             { message = "deadline exceeded"; phase = Llm_provider.Http_error.Wall_clock }))
      ~args:(`Assoc [ "prompt", `String "slow" ])
      ()
  in
  check int "TimeoutError must NOT fail over" 1 !calls_to;
  check bool "TimeoutError returns Failed" true
    (match exec_to.disposition with Tool_result.Failed _ -> true | _ -> false);

  let calls_big = ref 0 in
  let exec_big =
    run
      ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req ->
        incr calls_big;
        Error
          (Llm_provider.Http_error.ProviderFailure
             { kind = Llm_provider.Http_error.Response_body_too_large { limit_bytes = 1024 }
             ; message = "too large"
             }))
      ~args:(`Assoc [ "prompt", `String "huge" ])
      ()
  in
  check int "Response_body_too_large must NOT fail over" 1 !calls_big;
  check bool "Response_body_too_large returns Failed" true
    (match exec_big.disposition with Tool_result.Failed _ -> true | _ -> false);

  (* 4. Unsupported negative_prompt fails closed before calling provider *)
  let calls_neg = ref 0 in
  let exec_neg =
    run
      ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req ->
        incr calls_neg;
        Error (Llm_provider.Http_error.AcceptRejected { reason = "should not reach" }))
      ~args:(`Assoc [ "prompt", `String "cat"; "negative_prompt", `String "blurry" ])
      ()
  in
  check int "unsupported negative_prompt rejected before HTTP call" 0 !calls_neg;
  check bool "negative_prompt returns Policy_rejection failure" true
    (match exec_neg.disposition with
     | Tool_result.Failed Tool_result.Policy_rejection -> true
     | _ -> false);

  (* 5. Partial persistence + mismatched MIME retry + remote URL download *)
  let exec_partial =
    run
      ~fetch_remote_url:(fun ~net:_ ~clock:_ ~max_bytes:_ url ->
        if String.equal url "https://cdn.example.com/ok.png"
        then Ok sample_png
        else Error "remote download HTTP 404")
      ~generate_endpoint:(fun ~sw:_ ~net:_ ~clock:_ ~config:_ ~dialect:_ _req ->
        Ok
          { Llm_provider.Image_gen.images =
              [ { Llm_provider.Image_gen.mime_type = Some "image/jpeg" (* mismatched on PNG bytes *)
                ; data_bytes = None
                ; remote_url = Some "https://cdn.example.com/ok.png"
                ; revised_prompt = Some "clean sky"
                }
              ; { Llm_provider.Image_gen.mime_type = None
                ; data_bytes = None
                ; remote_url = Some "https://cdn.example.com/missing.png"
                ; revised_prompt = None
                }
              ]
          ; ignored_options = []
          })
      ~args:(`Assoc [ "prompt", `String "two skies"; "count", `Int 2 ])
      ()
  in
  check bool "partial persistence succeeds without orphaning first image" true
    (match exec_partial.disposition with Tool_result.Completed _ -> true | _ -> false);
  let body_partial = Yojson.Safe.from_string exec_partial.raw_output in
  check int "partial result count = 1" 1 (json_int "count" body_partial);
  check bool "partial flag is true" true (json_member "partial" body_partial = `Bool true);
  (match json_member "errors" body_partial with
   | `List [ `String err ] ->
     check bool "partial error identifies image #2" true
       (String_util.contains_substring err "image #2")
   | other -> failf "expected 1 partial error, got %s" (Yojson.Safe.to_string other))

let test_codex_wrapped_base64_and_synthetic_id () =
  let b64 = Base64.encode_string sample_png in
  let mid = String.length b64 / 2 in
  let wrapped_b64 =
    String.sub b64 0 mid ^ "\r\n  " ^ String.sub b64 mid (String.length b64 - mid)
  in
  let item =
    `Assoc
      [ "type", `String "imageGeneration"
      ; "result", `String wrapped_b64
      ]
  in
  match Runtime_codex_item.decode_image_generation_item item with
  | Some out ->
    check string "missing Codex id gets deterministic indexed synthetic id"
      "image_generation_0" out.item_id;
    check string "whitespace-wrapped base64 decoded cleanly" sample_png out.data_bytes
  | None -> fail "expected wrapped-base64 Codex imageGeneration item to decode"

let () =
  run "vision_attachments_overhaul"
    [ ( "capabilities"
      , [ test_case "unified capability derivation and live ACP probe" `Quick
            test_unified_capability_derivation_and_acp_probe
        ; test_case "catalog supports_image_input=false never overridden by ACP probe" `Quick
            test_catalog_false_not_overridden_by_acp_probe
        ; test_case "strict vision_reader pin and exact URI host sibling derivation" `Quick
            test_vision_reader_strict_pin_and_exact_uri_host_derivation
        ; test_case "image siblings come from the catalog" `Quick
            test_image_siblings_come_from_the_catalog
        ] )
    ; ( "vision_routing"
      , [ test_case "natural vision routing and PreToolUse tool gating" `Quick
            test_natural_vision_routing_and_tool_gating
        ; test_case "checkpoint preserves canonical images without eviction" `Quick
            test_checkpoint_preserves_images_without_eviction
        ; test_case "multi-keeper identical ephemeral capture isolation" `Quick
            test_multi_keeper_identical_ephemeral_capture_isolation
        ] )
    ; ( "image_generation"
      , [ test_case "parse_args validation and SSRF URL guard" `Quick
            test_generate_image_validation_and_ssrf_guard
        ; test_case "candidate discovery and mocked endpoint/in-turn execution" `Quick
            test_generate_image_candidates_and_execution
        ; test_case "failover classification, partial persistence, options, and write policy" `Quick
            test_generate_image_failover_partial_options_and_write_policy
        ] )
    ; ( "official_clients"
      , [ test_case "Codex imageGeneration and ACP image chunk decoding" `Quick
            test_codex_and_acp_image_output_decoders
        ; test_case "ACP tool_call_update media filtering and deduplication" `Quick
            test_acp_tool_call_update_media_filtering_and_dedup
        ; test_case "Codex whitespace-wrapped base64 and indexed synthetic id" `Quick
            test_codex_wrapped_base64_and_synthetic_id
        ] )
    ; ( "attachments"
      , [ test_case "upload-first ingress, KEEPER_ATTACHMENT AG-UI, non-mangling store & history"
            `Quick test_upload_first_ingress_agui_and_history_attachments
        ; test_case "video attachment fallback projection uses Attachment_store SSOT"
            `Quick test_video_attachment_projection_uses_attachment_store_ssot
        ; test_case "Board post/comment attachment_ids"
            `Quick test_board_attachments_roundtrip
        ] )
    ]
