(* History in these fixtures holds media by reference; every agent, runtime
   config and projector here reads the bytes back from this store. *)
let test_media_store = Agent_core.History.Memory_store.create ()

(* No server runs here to turn Browser work on. *)
let () = Browser_lane.install_activity_observer (Some (fun _ -> Browser_lane.Enabled))

module Vt = Masc.Keeper_vision_tool

external unsetenv : string -> unit = "masc_test_unsetenv"

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some previous -> Unix.putenv key previous
      | None -> unsetenv key)
    (fun () ->
      Unix.putenv key value;
      f ())

let json_of_output raw =
  try Yojson.Safe.from_string raw with
  | Yojson.Json_error msg -> failwith ("invalid json output: " ^ msg ^ ": " ^ raw)

let assoc_string key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String s) -> s
     | Some other ->
       failwith
         (Printf.sprintf
            "field %s was not a string: %s"
            key
            (Yojson.Safe.to_string other))
     | None -> failwith ("missing field: " ^ key))
  | other -> failwith ("expected object: " ^ Yojson.Safe.to_string other)

let make_meta name : Masc.Keeper_meta_contract.keeper_meta =
  let json = `Assoc [ "name", `String name ] in
match Masc_test_deps.meta_of_json_fixture json with
| Ok meta -> meta
| Error e -> failwith e

let ok_response text : Agent_core.Types.api_response =
  let text_json =
    Yojson.Safe.to_string (`Assoc [ "text", `String text ])
  in
  { id = "vision-test"
  ; model = "vision-test-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Agent_core.Types.EndTurn
  ; content = [ Llm_provider.Types.Text text_json ]
  ; usage = None
  ; telemetry = None
  }

let text_response text : Agent_core.Types.api_response =
  { id = "vision-test"
  ; model = "vision-test-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Agent_core.Types.EndTurn
  ; content = [ Llm_provider.Types.Text text ]
  ; usage = None
  ; telemetry = None
  }

let with_temp_base f =
  let path = Filename.temp_file "masc-vision-tool-test-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  Masc_test_deps.with_workspace path @@ fun () ->
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree path)
    (fun () -> f path)

let store_image meta bytes =
  let store_dir =
    Vt.vision_store_dir ~keeper_name:meta.Masc.Keeper_meta_contract.name ()
  in
  let handle = Agent_core_sha256.hex bytes in
  Fs_compat.mkdir_p store_dir;
  match Fs_compat.save_file_atomic (Filename.concat store_dir handle) bytes with
  | Ok () -> handle
  | Error msg -> failwith msg

let readable bytes = Result.get_ok (Vt.readable_image bytes)

let artifact_args artifact =
  `Assoc [ "artifact", `String artifact; "query", `String "describe" ]

let metric_value metric ~labels =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string metric)
    ~labels
    ()
;;

let assert_metric_increment label before after =
  let delta = after -. before in
  if abs_float (delta -. 1.0) > 0.0001
  then
    failwith
      (Printf.sprintf
         "expected metric %s to increment by 1.0, before=%f after=%f"
         label
         before
         after)
;;

(* Run [f] with one managed prompt override in place, restoring the previous
   override (or none) however [f] ends. *)
let with_managed_prompt key value f =
  let previous = (Prompt_registry.resolve_prompt key).override_value in
  let set value = match Prompt_registry.set_override key value with
    | Ok () -> () | Error detail -> failwith detail in
  set value;
  Fun.protect ~finally:(fun () -> match previous with
    | Some value -> set value
    | None -> Prompt_registry.clear_prompt_override key) f

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let no_image_runtime_toml =
  {|
[runtime]
default = "main"

[providers.p0]
protocol = "openai-compatible-http"
endpoint = "https://p0.example/v1"

[runtime.orders.main]
steps = [{ service = "p0", model = "text" }]

[runtime.services.p0.models.text]
max-context = 4096
tools-support = false

[runtime.services.p0.models.text.capabilities]
supports-image-input = false
supports-multimodal-inputs = false
|}

let init_runtime_or_fail path =
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error msg -> failwith ("Runtime.init_default failed: " ^ msg)
;;

let reset_runtime_to_no_image_fixture () =
  let path = Filename.temp_file "masc-vision-runtime-reset-" ".toml" in
  write_file path no_image_runtime_toml;
  Fun.protect
    ~finally:(fun () ->
      try Sys.remove path with
      | _ -> ())
    (fun () -> init_runtime_or_fail path)
;;

let runtime_config_stack = ref []

let with_temp_runtime_toml content f =
  let path = Filename.temp_file "masc-vision-runtime-" ".toml" in
  write_file path content;
  let previous_stack = !runtime_config_stack in
  runtime_config_stack := path :: previous_stack;
  Fun.protect
    ~finally:(fun () ->
      Fun.protect
        ~finally:(fun () ->
          try Sys.remove path with
          | _ -> ())
        (fun () ->
          runtime_config_stack := previous_stack;
          match previous_stack with
          | previous_path :: _ -> init_runtime_or_fail previous_path
          | [] -> reset_runtime_to_no_image_fixture ()))
    (fun () ->
      init_runtime_or_fail path;
      f ())

(* The browser fixture attaches its workers under its own runtime.toml, a
   codex-only config with no vision-capable HTTP fallback, and restores the
   caller's runtime state when it returns. A test that reads pixels through
   the vision reader inside that body re-establishes its vision runtime first:
   under the fixture's config the vision candidate set is empty, so the reader
   answers no image-capable runtime instead of calling the provider. *)
let reinit_vision_runtime_from_stack () =
  match !runtime_config_stack with
  | path :: _ -> init_runtime_or_fail path
  | [] -> ()

let vision_failover_runtime_toml =
  {|
[runtime]
default = "main"

[providers.p1]
protocol = "ollama-http"
endpoint = "https://p1.example/v1"

[providers.p2]
protocol = "ollama-http"
endpoint = "https://p2.example/v1"

[runtime.orders.main]
steps = [{ service = "p1", model = "vision-a" }]

[runtime.orders.vision-b]
steps = [{ service = "p2", model = "vision-b" }]

[runtime.services.p1.models.vision-a]
max-context = 4096
tools-support = false

[runtime.services.p1.models.vision-a.capabilities]
supports-image-input = true
supports-multimodal-inputs = true

[runtime.services.p2.models.vision-b]
max-context = 4096
tools-support = false

[runtime.services.p2.models.vision-b.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|}

let single_vision_runtime_toml =
  {|
[runtime]
default = "main"

[providers.p3]
protocol = "ollama-http"
endpoint = "https://p3.example/v1"

[runtime.orders.main]
steps = [{ service = "p3", model = "vision-c", temperature = 1.0 }]

[runtime.services.p3.models.vision-c]
max-context = 4096
tools-support = false

[runtime.services.p3.models.vision-c.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|}

let image_capable_vision_runtime_toml =
  {|
[runtime]
default = "main"

[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[runtime.orders.main]
steps = [{ service = "local", model = "vision" }]

[runtime.services.local.models.vision]
max-context = 4096
tools-support = false

[runtime.services.local.models.vision.capabilities]
supports-image-input = true
supports-multimodal-inputs = true
|}

(* A 402 from the read walk is recorded on that account, the walk
   moves on at once, and the answering account is recorded as live. *)
let vision_standing_runtime id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> runtime
  | None -> Alcotest.fail ("missing vision runtime " ^ id)

let truncated_json_response ~stop_reason : Agent_core.Types.api_response =
  (* A reply cut off mid-JSON: the closing quote and brace never arrive, so the
     structured parse fails. This is what a MaxTokens budget cut produces. *)
  { id = "vision-test"
  ; model = "vision-test-model"
  ; unreadable_tool_uses = []
  ; stop_reason
  ; content = [ Llm_provider.Types.Text {|{"text":"a red circle on a white backg|} ]
  ; usage = None
  ; telemetry = None
  }
