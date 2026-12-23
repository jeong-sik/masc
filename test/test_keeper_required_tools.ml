open Alcotest
open Masc
module Required = Keeper_required_tools

let write path value = Out_channel.with_open_bin path (fun ch -> output_string ch value)
let quoted s = "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' s) ^ "'"

let good = "good.tool-fixture"
let binding = "binding.tool-fixture"

type candidates =
  { env : Eio_unix.Stdenv.base
  ; sw : Eio.Switch.t
  ; root : string
  ; unsupported : Exact_output_fixture.test_server
  ; supported : Exact_output_fixture.test_server
  ; native_marker : string
  ; tool : Agent_core.Tool.t
  }

(* [binding] and [good] call one model name, whose catalog row takes no tools on
   the first and takes them on the second. [more] adds tables, given the command
   of an official client that leaves [native_marker] when it starts. *)
let with_candidates ?(more = fun ~native_command:_ -> "") f =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let previous = Runtime.For_testing.snapshot () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  let root = Filename.temp_file "keeper-required-tools" "" in
  Unix.unlink root; Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () ->
    Runtime.For_testing.restore previous;
    (Llm_provider.Catalog_snapshot.publish previous_catalog);
    Fs_compat.remove_tree root);
  let server () = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
    (Exact_output_fixture.Reply
      (Exact_output_fixture.openai_response (`Assoc ["answer",`String "accepted"]))) in
  let unsupported = server () in
  let supported = server () in
  let native_marker = Filename.concat root "native-was-spawned" in
  let native_command = Filename.concat root "native-fixture" in
  write native_command ("#!/bin/sh\nprintf 'unexpected dispatch' > " ^ quoted native_marker ^ "\nexit 99\n");
  Unix.chmod native_command 0o755;
  let row provider model supports_tools = Printf.sprintf
    "[[models]]\nmodel_id=%S\nprovider_name=%S\nbase=\"openai_chat\"\nmax_context_tokens=200000\nmax_output_tokens=128\nsupports_tools=%b\nsupports_native_streaming=false\n"
    model provider supports_tools in
  let catalog_path = Filename.concat root "models.toml" in
  write catalog_path (row "binding" "tool-fixture" false ^ row "good" "tool-fixture" true ^
    row "native" "tool-fixture" true ^ row "good" "no-tools-model" false);
  (match Llm_provider.Model_catalog.load_file catalog_path with
   | Ok catalog -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None))) | Error e -> fail e);
  let config_path = Filename.concat root "runtime.toml" in
  write config_path (Printf.sprintf {|[runtime]
default = "required_tools_fixture"
[providers.binding]
protocol = "openai-compatible-http"
endpoint = %S
[providers.good]
protocol = "openai-compatible-http"
endpoint = %S
max-concurrent = 1
[runtime.orders.required_tools_fixture]
steps = [
  { service = "binding", model = "tool-fixture" },
  { service = "good", model = "tool-fixture" },
]
[runtime.orders.unsupported_tools_fixture]
steps = [
  { service = "binding", model = "tool-fixture" },
  { service = "good", model = "no-tools-model" },
]
[runtime.services.binding.models.tool-fixture]
max-context = 200000
tools-support = true
streaming = false
[runtime.services.good.models.tool-fixture]
max-context = 200000
tools-support = true
streaming = false
[runtime.services.good.models.no-tools-model]
max-context = 200000
tools-support = true
streaming = false
%s|} unsupported.base_url supported.base_url (more ~native_command));
  (match Runtime.init_default_degraded_report ~config_path with
   | Ok Runtime.Initialized -> ()
   | Ok (Runtime.Initialized_degraded _) -> fail "fixture must resolve every candidate"
   | Error e -> fail (Runtime.strict_init_error_to_string e));
  let tool = Agent_core.Tool.create
    ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
    ~name:"fixture_tool" ~description:"Offered callable tool." ~parameters:[]
    (fun _ -> Ok {Agent_core.Types.content="fixture result"; content_blocks = None; _meta = None}) in
  f { env; sw; root; unsupported; supported; native_marker; tool }

(* Only [models] and a binding table can say that the model of an official
   client takes no tools. *)
let test_a_client_whose_model_takes_no_tools_is_passed_over () =
  let more ~native_command = Printf.sprintf {|[providers.native]
protocol = "claude-code"
command = %S
[models.no_tools]
api-name = "tool-fixture"
max-context = 200000
tools-support = false
[native.no_tools]
[runtime.lanes.client_without_tools_fixture]
candidates = ["native.no_tools", "good.tool-fixture"]
|} native_command in
  with_candidates ~more
  @@ fun { env; sw; root; supported; native_marker; tool; unsupported = _ } ->
  let errors = ref [] in
  (match
     Keeper_turn_driver.run_named
       ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "client-without-tools" })
       ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
       ~runtime_id:"client_without_tools_fixture" ~keeper_name:"client-without-tools"
       ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
       ~system_prompt:"Tool requirement dispatch fixture." ~goal:"Answer the request."
       ~tools:[ tool ] ~agent_core_tools:[ tool ] ~tool_requirement:Required.Required
       ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
         errors := (runtime_id, dispatch, error) :: !errors)
       ~sw ~net:env#net ()
   with
   | Ok result -> check string "the next candidate answers" good result.selected_runtime_id
   | Error error -> fail (Agent_core.Error.to_string error));
  (match !errors with
   | [ (runtime_id, dispatch, error) ] ->
     check string "the client is the one passed over" "native.no_tools" runtime_id;
     check bool "it is refused before dispatch" true
       (dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
     check bool "the refusal is about its model, not its binding" true
       (Option.map (fun (failure : Required.failure) -> failure.reason) (Required.of_core_error error)
        = Some Required.Model_tools_disabled)
   | errors -> failf "expected one refusal, got %d" (List.length errors));
  check bool "the client never launched" false (Sys.file_exists native_marker);
  check int "the next candidate received one request" 1 (Exact_output_fixture.post_count supported)

let test_required_candidate_delivery () =
  with_candidates
  @@ fun { env; sw; root; unsupported; supported; tool; native_marker = _ } ->
  let errors = ref [] in
  let run ?provider_config_transform ?output_contract ~tool_requirement ~tools runtime_id =
    Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "required-tools-proof" }) ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk ~runtime_id ~keeper_name:"required-tools-proof"
      ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root) ~system_prompt:"Tool requirement dispatch fixture."
      ~goal:"Answer the request." ~tools ~agent_core_tools:tools ~tool_requirement
      ?provider_config_transform ?output_contract
      ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error -> errors := (runtime_id,dispatch,error) :: !errors)
      ~sw ~net:env#net () in
  (match run ~tool_requirement:Required.Required ~tools:[tool] "required_tools_fixture" with
   | Ok result -> check string "declared supported candidate selected" good result.selected_runtime_id
   | Error e -> fail (Agent_core.Error.to_string e));
  let classified = List.rev !errors |> List.map (fun (runtime_id,_dispatch,error) ->
    match Required.of_core_error error with
    | Some failure -> runtime_id, failure.Required.reason
    | None -> fail "candidate lost typed tool support reason") in
  check bool "tool-surface refusals are reported as rejected before dispatch, never as the candidate's answer" true
    (List.for_all (fun (_,dispatch,_) -> dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch) !errors);
  check bool "the binding that takes no tools is the one refused" true
    (classified=[binding,Required.Binding_tools_unsupported]);
  check int "unsupported binding performed no HTTP POST" 0 (Exact_output_fixture.post_count unsupported);
  check int "next declared provider received one request" 1 (Exact_output_fixture.post_count supported);
  let body = List.hd (Exact_output_fixture.request_bodies supported) |> Yojson.Safe.from_string in
  let tools = Yojson.Safe.Util.(body |> member "tools" |> to_list) in
  check bool "actual accepted wire includes offered tool" true
    (List.exists (fun t -> Yojson.Safe.Util.(t |> member "function" |> member "name") = `String "fixture_tool") tools);
  let expect reason = function
    | Ok _ -> fail "required tool refusal unexpectedly succeeded"
    | Error error ->
      (match Required.of_core_error error with Some f -> check bool "typed terminal reason" true (f.reason=reason)
       | None -> fail (Agent_core.Error.to_string error));
      check bool "rendered prose is not a retry authority" false
        (Required.should_try_next (Agent_core.Error.Internal (Agent_core.Error.to_string error))) in
  (match
     List.find_opt
       (fun (lane : Runtime_lane.t) ->
         String.equal lane.id "unsupported_tools_fixture")
       (Runtime.lanes ())
   with
   | Some lane -> check (list string) "all resolved candidates are actually unsupported"
       [binding;"good.no-tools-model"] (Runtime_lane.ordered_candidates lane)
   | None -> fail "unsupported fixture lane disappeared");
  run ~tool_requirement:Required.Required ~tools:[tool] "unsupported_tools_fixture"
  |> expect Required.Binding_tools_unsupported;
  run ~tool_requirement:Required.Required ~tools:[] good |> expect Required.No_tools_supplied;
  let transform (cfg:Llm_provider.Provider_config.t) =
    Ok {cfg with model_id="no-tools-model";model_capabilities_override=None} in
  run ~provider_config_transform:transform ~tool_requirement:Required.Required ~tools:[tool] good
  |> expect Required.Binding_tools_unsupported;
  check int "all refused attempts leave successful peer count unchanged" 1 (Exact_output_fixture.post_count supported);
  (match run ~tool_requirement:Required.Optional ~tools:[] binding with
   | Ok _ -> () | Error e -> fail (Agent_core.Error.to_string e));
  check int "ordinary tool-free call remains valid" 1 (Exact_output_fixture.post_count unsupported);
  let preset_json (cfg:Llm_provider.Provider_config.t) =
    Ok {cfg with response_format=Agent_core.Types.JsonMode} in
  (match run ~provider_config_transform:preset_json
     ~output_contract:Keeper_turn_driver.Tool_verdict
     ~tool_requirement:Required.Required ~tools:[tool] good with
   | Ok _ -> () | Error e -> fail (Agent_core.Error.to_string e));
  let body = Exact_output_fixture.request_bodies supported |> List.rev |> List.hd
    |> Yojson.Safe.from_string in
  check bool "tool verdict contract clears preset format on actual API wire" true
    (Yojson.Safe.Util.member "response_format" body = `Null);
  (* The completion verifier reaches the driver through this wrapper
     (workspace_metric_hooks.ml), so a requirement the wrapper drops is a
     requirement the verdict tool never had. The turn itself fails: Required
     refuses the only candidate before dispatch, which is the point -- left
     Optional this runtime is dispatched though its model takes no tools, and
     no channel is left to report a verdict on. *)
  let rejected_dispatches = ref 0 in
  let invalid_schema_result =
    Keeper_turn_driver_wrappers.run_named_with_masc_tools
      ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "invalid-schema-wrapper" })
      ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
      ~runtime_id:binding ~keeper_name:"invalid-schema-wrapper"
      ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
      ~system_prompt:"Invalid schema fixture." ~goal:"Answer the request."
      ~masc_tools:[ { Masc_domain.name = "broken_tool"; description = "Bad schema"
                    ; input_schema = `Assoc [ "type", `String "array" ] } ]
      ~dispatch:(fun ~name ~args:_ ->
        incr rejected_dispatches;
        Tool_result.ok ~tool_name:name ~start_time:(Tool_timing.start ()) "unexpected")
      ~sw ~net:env#net ()
  in
  (match invalid_schema_result with
   | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; detail })) ->
     check string "schema failure field" "tool input_schema" field;
     check bool "schema failure names tool" true (String.starts_with ~prefix:"tool \"broken_tool\"" detail)
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "invalid tool schema must refuse turn setup");
  check int "invalid schema never dispatches" 0 !rejected_dispatches;
  let wrapper_attempts = ref [] in
  ignore
    (Keeper_turn_driver_wrappers.run_named_with_masc_tools ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "required-tools-wrapper" }) ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
       ~runtime_id:binding ~keeper_name:"required-tools-wrapper"
       ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root) ~system_prompt:"Wrapper requirement fixture."
       ~goal:"Answer the request."
       ~masc_tools:
         [ { Masc_domain.name = "fixture_tool"
           ; description = "Offered callable tool."
           ; input_schema = `Assoc [ "type", `String "object" ]
           } ]
       ~dispatch:(fun ~name ~args:_ ->
         Tool_result.ok ~tool_name:name ~start_time:(Tool_timing.start ()) "wrapper fixture")
       ~tool_requirement:Required.Required
       ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
         wrapper_attempts := (runtime_id, dispatch, error) :: !wrapper_attempts)
       ~sw ~net:env#net ());
  (match List.rev !wrapper_attempts with
   | (runtime_id, dispatch, error) :: _ ->
     check string "the wrapper carries the requirement to the refused runtime"
       binding runtime_id;
     check bool "wrapper refusal is reported before dispatch" true
       (dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
     (match Required.of_core_error error with
      | Some failure ->
        check bool "typed tool reason survives the wrapper" true
          (failure.Required.reason = Required.Binding_tools_unsupported)
      | None -> fail "wrapper refusal lost its typed tool reason")
   | [] ->
     fail "the wrapper dropped tool_requirement: a tools-disabled runtime was admitted");
  check int "neither wrapper call reached the binding" 1 (Exact_output_fixture.post_count unsupported)

(* The account's only permit is held until the turn's request has queued, so
   the wait the request reports names the queue it joined. *)
let test_a_persons_chat_waits_ahead_of_keeper_work () =
  with_candidates @@ fun { env; sw; root; _ } ->
  let module Admission = Llm_provider.Provider_admission in
  let queue_joined caller_lane =
    let observed = ref [] in
    let remove = Admission.install_wait_observer (fun wait -> observed := wait :: !observed) in
    let hold_the_permit config =
      let held, holding = Eio.Promise.create () in
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Admission.with_admission ~config (fun () ->
          Eio.Promise.resolve holding ();
          let rec until_queued () =
            match Admission.snapshot_for ~config with
            | Some state when state.Llm_provider.Slot_scheduler.queue_length > 0 -> ()
            | Some _ | None ->
              Eio.Fiber.yield ();
              until_queued ()
          in
          until_queued ());
        `Stop_daemon);
      Eio.Promise.await held;
      Ok config
    in
    Fun.protect ~finally:remove (fun () ->
      match
        Keeper_turn_driver.run_named
          ~input_source:(Keeper_request_source.Keeper_history { trace_id = "chat-queue" })
          ~raw_trace:None ~walk_owner:Keeper_turn_driver.One_shot_walk ~runtime_id:good
          ~keeper_name:"chat-queue" ~base_path:root
          ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
          ~system_prompt:"Permit queue fixture." ~goal:"Answer the request." ~agent_core_tools:[]
          ~provider_config_transform:hold_the_permit ~caller_lane ~sw ~net:env#net ()
      with
      | Ok _ -> ()
      | Error error -> fail (Agent_core.Error.to_string error));
    List.map
      (fun (wait : Admission.wait) ->
         Llm_provider.Admission_class.to_string wait.admission_class)
      !observed
  in
  check (list string) "a person's chat" [ "priority" ]
    (queue_joined Standalone_lane.Interactive_chat);
  check (list string) "a Keeper's own work" [ "standard" ]
    (queue_joined Standalone_lane.Keeper_work)

let test_frozen_runtime_media_survives_registry_replacement () =
  List.iter (fun (label,initial,replacement,present) ->
    Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
    Masc_test_deps.init_eio_clock ~sw env;
    let previous=Runtime.For_testing.snapshot () in
    let catalog=Llm_provider.Catalog_snapshot.current () in
    let root=Filename.temp_dir "keeper-frozen-media-" "" in
    Eio.Switch.on_release sw (fun () ->
      Runtime.For_testing.restore previous;
      Llm_provider.Catalog_snapshot.publish catalog;
      Fs_compat.remove_tree root);
    let expected=initial=Some true in
    let tool_calls=ref 0 in
    let image_tool=Agent_core.Tool.create
      ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
      ~name:"keeper_image_read" ~description:"Fixture image read" ~parameters:[]
      (fun _ -> incr tool_calls;Ok {Agent_core.Types.content="image read";content_blocks=None;_meta=None}) in
    let server=Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Reply_with (fun index _ ->
        if expected && index=0 then `OK,{|{"id":"read-image","model":"frozen-image-model","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"image-read","type":"function","function":{"name":"keeper_image_read","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
        else `OK,Exact_output_fixture.openai_response (`String "accepted"))) in
    let catalog_text=String.concat "" (List.map (fun provider -> Printf.sprintf
      "[[models]]\nmodel_id=\"frozen-image-model\"\nprovider_name=%S\nbase=\"openai_chat\"\nmax_context_tokens=200000\nmax_output_tokens=128\nsupports_tools=true\nsupports_native_streaming=false\nsupports_image_input=false\n"
      provider) ["image";"standby"]) in
    (match Llm_provider.Model_catalog.of_toml_string ~source:label catalog_text with
     | Ok models ->
       let _,providers=Llm_provider.Catalog_snapshot.sources catalog in
       Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers)
     | Error error -> fail error);
    let path=Filename.concat root "runtime.toml" in
    let image_runtime = "image.frozen-image-model" in
    let config_text image present =
      let services = if present then ["image";"standby"] else ["standby"] in
      let step service = Printf.sprintf "{ service = %S, model = \"frozen-image-model\" }" service in
      let tables service =
        let model = Printf.sprintf "runtime.services.%s.models.frozen-image-model" service in
        Printf.sprintf "[providers.%s]\nprotocol=\"openai-compatible-http\"\nendpoint=%S\n" service server.base_url
        ^ Printf.sprintf "[%s]\nmax-context=200000\ntools-support=true\nstreaming=false\n" model
        ^ (match image with None -> "" | Some value ->
            Printf.sprintf "[%s.capabilities]\nsupports-image-input=%b\n" model value) in
      Printf.sprintf "[runtime]\ndefault=\"main\"\n[runtime.orders.main]\nsteps=[%s]\n"
        (String.concat ", " (List.map step services))
      ^ String.concat "" (List.map tables services) in
    let reload image present =
      write path (config_text image present);
      match Runtime.init_default ~config_path:path with Ok () -> () | Error error -> fail error in
    reload initial true;
    let media_store=Agent_core.History.Memory_store.create () in
    let image=Agent_core.Types.image_block ~media_type:"image/png"
      ~source:(Agent_core.Types.Url "https://example.invalid/frozen-input.png") in
    let selected=ref None and transformed=ref None in
    let project_for_runtime ~runtime ~carried:_ =
      selected:=Some runtime;
      let accepts=Runtime_agent.runtime_accepts_image_input ~runtime in
      check bool (label ^ ": tool projection captures the selected model") expected accepts;
      let tools=if accepts then [image_tool] else [] in
      Keeper_tools_agent_core.assemble_model_tool_surface
        ~image_admission:(if accepts then Keeper_tools_agent_core.Image_input_admitted else Image_input_unavailable)
        ~tools ~agent_core_tools:tools ~on_demand_tool_names:[] ~result_bounds:[]
        ~listing:Keeper_tools_agent_core.No_listing in
    let provider_config_transform (provider:Llm_provider.Provider_config.t) =
      check bool "catalogued provider config reflects frozen media override" expected
        (match provider.model_capabilities_override with
         | Some c -> c.supports_image_input
         | None -> false);
      reload replacement present;
      let provider={provider with temperature=Some 0.3125;max_tokens=Some 31;
        response_format=Agent_core.Types.JsonMode} in
      transformed:=Some provider;
      Ok provider in
    (match Keeper_turn_driver.run_named
       ~input_source:(Keeper_request_source.Keeper_history {trace_id="frozen-media-proof"})
       ~raw_trace:None ~walk_owner:Keeper_turn_driver.One_shot_walk
       ~runtime_id:image_runtime ~keeper_name:"frozen-media-proof" ~base_path:root ~media_store
       ~system_prompt:"Keep the selected runtime's input contract."
       ~goal:"Inspect the image." ~goal_blocks:[image] ~tools:[image_tool] ~agent_core_tools:[image_tool]
       ~project_for_runtime ~provider_config_transform ~sw ~net:env#net () with
     | Error error -> failf "%s: %s" label (Agent_core.Error.to_string error)
     | Ok result -> check string "dispatch remains attributed to the selected runtime" image_runtime result.selected_runtime_id);
    let runtime=Option.get !selected in
    check bool "the captured runtime retains its model after reload" expected
      (Runtime_agent.runtime_accepts_image_input ~runtime);
    check (option bool) "the live registry really changed or removed the same runtime"
      (if present then Some (replacement=Some true) else None)
      (Option.map (fun runtime -> Runtime_agent.runtime_accepts_image_input ~runtime)
         (Runtime.get_runtime_by_id image_runtime));
    let bodies=Exact_output_fixture.request_bodies server in
    check int "only an admitted image reader executes" (if expected then 1 else 0) !tool_calls;
    check int "preflight reaches the fake provider with the frozen policy" (if expected then 2 else 1) (List.length bodies);
    let rec has_image = function
      | `Assoc fields -> List.assoc_opt "type" fields=Some (`String "image_url")
        || List.exists (fun (_,value) -> has_image value) fields
      | `List values -> List.exists has_image values
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> false in
    List.iter (fun body ->
      let json=Yojson.Safe.from_string body in
      check bool "frozen media projection and preflight agree on the actual wire" expected (has_image json);
      check (float 0.0) "provider transform temperature survives" 0.3125
        Yojson.Safe.Util.(json |> member "temperature" |> to_float);
      check int "provider transform output budget survives" 31 Yojson.Safe.Util.(json |> member "max_tokens" |> to_int);
      check bool "provider transform serialization format survives" true
        (Yojson.Safe.Util.(json |> member "response_format" |> member "type")=`String "json_object")) bodies;
    let first=Yojson.Safe.from_string (List.hd bodies) in
    let offered=match Yojson.Safe.Util.member "tools" first with `List tools -> tools | _ -> [] in
    check bool "only the frozen image-capable surface offers the native image reader" expected
      (List.exists (fun tool -> Yojson.Safe.Util.(tool |> member "function" |> member "name")=`String "keeper_image_read") offered);
    if not expected then (
      let config=Runtime_agent.default_config ~media_store ~name:"direct-frozen-media"
        ~provider_cfg:(Option.get !transformed) ~system_prompt:"Frozen preflight boundary" ~tools:[] in
      let config={config with runtime_id=Some image_runtime;input_runtime=Some runtime} in
      (match Runtime_agent.run_blocks ~sw ~net:env#net ~config
               ~execution_capture:(Runtime_agent.execution_capture config) [Agent_core.Types.Text "Inspect the image.";image]
             |> Result.map_error Runtime_agent.run_failure_error with
       | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="multimodal_input";_})) -> ()
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ -> fail "a frozen false or unknown declaration was widened by the replacement");
      check int "direct preflight refuses before any extra provider request" (List.length bodies)
        (Exact_output_fixture.post_count server));
    if initial=Some true && replacement=Some false && present then (
      let config=Runtime_agent.default_config ~media_store ~name:"id-only-media"
        ~provider_cfg:(Option.get !transformed) ~system_prompt:"Existing ID-only boundary" ~tools:[] in
      let config={config with runtime_id=Some image_runtime} in
      (match Runtime_agent.run_blocks ~sw ~net:env#net ~config
               ~execution_capture:(Runtime_agent.execution_capture config) [Agent_core.Types.Text "Inspect the image.";image]
             |> Result.map_error Runtime_agent.run_failure_error with
       | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="multimodal_input";_})) -> ()
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ -> fail "ID-only caller stopped honoring the live runtime declaration");
      check int "ID-only refusal still precedes provider dispatch" (List.length bodies)
        (Exact_output_fixture.post_count server)))
    ["true to false",Some true,Some false,true;"true to unknown",Some true,None,true;
     "true to removed",Some true,None,false;"false to true",Some false,Some true,true;
     "unknown to true",None,Some true,true]

let test_unclosed_native_candidate_skipped_when_accounts_present () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  let previous = Runtime.For_testing.snapshot () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  let root = Filename.temp_file "keeper-native-fallback" "" in
  Unix.unlink root; Unix.mkdir root 0o700;
  Eio.Switch.on_release sw (fun () ->
    Runtime.For_testing.restore previous;
    Llm_provider.Catalog_snapshot.publish previous_catalog;
    Fs_compat.remove_tree root);
  let supported = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
    (Exact_output_fixture.Reply
      (Exact_output_fixture.openai_response (`Assoc ["answer",`String "accepted"]))) in
  let codex_marker = Filename.concat root "codex-was-spawned" in
  let codex_command = Filename.concat root "codex-fixture" in
  write codex_command ("#!/bin/sh\nprintf 'unexpected codex dispatch' > " ^ quoted codex_marker ^ "\nexit 99\n");
  Unix.chmod codex_command 0o755;
  let persons = Filename.concat (Common.masc_dir_from_base_path ~base_path:root) "accounts" in
  Fs_compat.mkdir_p persons;
  (* An empty folder of persons holds nothing a CLI could read; a login a
     person left there is what keeps native tools off. *)
  write (Filename.concat persons "login") "";
  let write_profile ~name ?native () =
    let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:root name in
    Fs_compat.mkdir_p (Filename.dirname path);
    let native_section =
      match native with
      | None -> ""
      | Some value -> Printf.sprintf "\n[keeper.tools]\nnative = %S\n" value in
    write path (Printf.sprintf
      "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = %S\n%s"
      (name ^ " fixture instructions") native_section) in
  write_profile ~name:"unset-native-keeper" ();
  write_profile ~name:"sole-codex-keeper" ();
  write_profile ~name:"explicit-none-keeper" ~native:"none" ();
  write_profile ~name:"explicit-read-keeper" ~native:"read" ();
  write_profile ~name:"explicit-full-keeper" ~native:"full" ();
  let row provider model supports_tools = Printf.sprintf
    "[[models]]\nmodel_id=%S\nprovider_name=%S\nbase=\"openai_chat\"\nmax_context_tokens=200000\nmax_output_tokens=128\nsupports_tools=%b\nsupports_native_streaming=false\n"
    model provider supports_tools in
  let catalog_path = Filename.concat root "models.toml" in
  write catalog_path (row "codex" "codex-fixture" true ^ row "claude" "claude-fixture" true ^ row "good" "tool-fixture" true);
  (match Llm_provider.Model_catalog.load_file catalog_path with
   | Ok catalog -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some catalog) ~providers:None)
   | Error e -> fail e);
  let config_path = Filename.concat root "runtime.toml" in
  let install ?claude_home account =
    let claude, spare =
      match claude_home with
      | None -> "", ""
      | Some home ->
        Printf.sprintf {|[providers.claude]
protocol = "claude-code"
command = %S
account-home = %S
[runtime.services.claude-code.models.claude-fixture]
max-context = 400000
|} codex_command home, {|{ service = "claude-code", model = "claude-fixture" }, |}
    in
    write config_path (Printf.sprintf {|[runtime]
default = "good"
[providers.codex]
protocol = "codex-app-server"
command = %S
%s
[providers.good]
protocol = "openai-compatible-http"
endpoint = %S
[runtime.services.codex.models.codex-fixture]
max-context = 400000
[runtime.services.codex.models.codex-second]
max-context = 400000
[runtime.services.good.models.tool-fixture]
max-context = 200000
tools-support = true
streaming = false
%s[runtime.orders.good]
steps = [{ service = "good", model = "tool-fixture" }]
[runtime.orders.native_fallback_fixture]
steps = [{ service = "codex", model = "codex-fixture" }, %s{ service = "good", model = "tool-fixture" }]
[runtime.orders.sole_codex_fixture]
steps = [{ service = "codex", model = "codex-fixture" }]
[runtime.orders.all_unclosed_fixture]
steps = [{ service = "codex", model = "codex-fixture" }, { service = "codex", model = "codex-second" }]
[runtime.orders.deferred_native_fallback_fixture]
steps = [{ service = "good", model = "tool-fixture" }, { service = "codex", model = "codex-fixture" }]
[runtime.assignments]
unset-native-keeper = "native_fallback_fixture"
sole-codex-keeper = "sole_codex_fixture"
explicit-none-keeper = "native_fallback_fixture"
explicit-read-keeper = "native_fallback_fixture"
explicit-full-keeper = "native_fallback_fixture"
|} codex_command account supported.base_url claude spare);
    match Runtime.init_default_degraded_report ~config_path with
    | Ok Runtime.Initialized -> ()
    | Ok (Runtime.Initialized_degraded _) -> fail "fixture must resolve every candidate"
    | Error e -> fail (Runtime.strict_init_error_to_string e)
  in
  install "";
  let tool = Agent_core.Tool.create
    ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
    ~name:"fixture_tool" ~description:"Offered callable tool." ~parameters:[]
    (fun _ -> Ok {Agent_core.Types.content="fixture result"; content_blocks = None; _meta = None}) in
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Host_tool { base_path = root }) @@ fun () ->
  let module Skills = Skill_catalog_snapshot_service in
  let workspace =
    match Skills.workspace_of_base_path ~base_path:root with
    | Error _ -> fail "fixture workspace not available"
    | Ok workspace -> workspace
  in
  Eio.Switch.on_release sw (fun () -> Skills.retire ~workspace);
  (match Skills.refresh ~workspace ~user_home:None
           ~read_config:(fun () -> { path = config_path; source_text = In_channel.with_open_bin config_path In_channel.input_all }) with
   | Published _ | Unchanged _ -> ()
   | Workspace_retired -> fail "fixture workspace already retired");
  let config = Workspace.default_config root in
  let surface keeper_name =
    let meta = Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ]) in
    (match Result.bind meta (Keeper_meta_store.replace_snapshot config) with
     | Ok () -> ()
     | Error detail -> fail detail);
    Keeper_effective_tool_surface.resolve ~config ~keeper_name
  in
  let selected keeper_name =
    match surface keeper_name with
    | Available result ->
      check bool "no official built-ins on the selected binding" true (result.native_posture = None);
      result.runtime_id
    | Unavailable missing -> failf "%s: %s" missing.reason missing.detail
  in
  let selected_unset = selected "unset-native-keeper" in
  check string "explicit none projects the same fallback" selected_unset (selected "explicit-none-keeper");
  List.iter (fun name ->
    match surface name with
    | Unavailable missing -> check string "native access was not downgraded" "native_posture_rejected" missing.reason
    | Available result -> failf "exposed %s for %s" result.runtime_id name)
    ["explicit-read-keeper"; "explicit-full-keeper"];
  check int "projection does not dispatch" 0 (Exact_output_fixture.post_count supported);
  let run_for ~errors keeper_name =
    Keeper_turn_driver.run_named
      ~input_source:(Keeper_request_source.Keeper_history { trace_id = keeper_name })
      ~raw_trace:None ~walk_owner:Keeper_turn_driver.One_shot_walk
      ~runtime_id:"native_fallback_fixture" ~keeper_name
      ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
      ~system_prompt:"Native posture failover fixture."
      ~goal:"Answer the request." ~tools:[tool] ~agent_core_tools:[tool]
      ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
        errors := (runtime_id, dispatch, error) :: !errors)
      ~sw ~net:env#net () in
  let unset_errors = ref [] in
  (match run_for ~errors:unset_errors "unset-native-keeper" with
   | Ok result ->
     check string "unset profile skips codex and selects fallback" good result.selected_runtime_id;
     check string "projected runtime agrees with the admitted client" selected_unset result.selected_runtime_id
   | Error e -> fail (Agent_core.Error.to_string e));
  (match List.rev !unset_errors with
   | [ (runtime_id, dispatch, error) ] ->
     check string "skipped runtime id" "codex.codex-fixture" runtime_id;
     check bool "skipped before dispatch" true (dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
     (match Required.of_core_error error with
      | Some failure ->
        check string "failure runtime id" "codex.codex-fixture" failure.Required.runtime_id;
        check bool "failure reason is Native_tools_cannot_be_disabled" true
          (failure.Required.reason = Required.Native_tools_cannot_be_disabled)
      | None -> fail (Agent_core.Error.to_string error))
   | errors -> failf "expected one pre-dispatch refusal, got %d" (List.length errors));
  check bool "codex fixture never launched on unset profile" false (Sys.file_exists codex_marker);
  check int "fallback provider received one request" 1 (Exact_output_fixture.post_count supported);
  let explicit_errors = ref [] in
  (match run_for ~errors:explicit_errors "explicit-read-keeper" with
   | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field = "keeper.tools.native"; _ })) -> ()
   | Error e -> fail (Agent_core.Error.to_string e)
   | Ok result -> failf "explicit native=read unexpectedly ran on %s" result.selected_runtime_id);
  check bool "explicit native=read is not skipped as Native_tools_cannot_be_disabled" false
    (List.exists (fun (_, _, error) ->
       match Required.of_core_error error with
       | Some { Required.reason = Required.Native_tools_cannot_be_disabled; _ } -> true
       | Some _ | None -> false) !explicit_errors);
  check bool "codex fixture never launched on explicit native=read" false (Sys.file_exists codex_marker);
  let keeper_name = "explicit-full-keeper" in
  let modes = Keeper_tool_approval_mode.shared () in
  let previous = Keeper_tool_approval_mode.resolve modes ~keeper_name in
  let set mode =
    match Keeper_tool_approval_mode.set modes ~base_path:root ~actor:"test" ~keeper_name mode with
    | Ok _ -> ()
    | Error detail -> fail detail
  in
  Fun.protect ~finally:(fun () -> set previous) (fun () ->
    List.iter (fun mode ->
      set mode;
      let projected =
        match surface keeper_name with
        | Unavailable missing -> missing.detail
        | Available result -> failf "unexpected surface on %s" result.runtime_id
      in
      match run_for ~errors:(ref []) keeper_name with
      | Error (Agent_core.Error.Config (InvalidConfig { field = "keeper.tools.native"; detail }) as error) ->
        check string "refusal identifies the requested posture"
          (Runtime_account_access.native_refusal_to_string (Native_tools_reach_person_homes Native_full)) detail;
        check string "the refusal explains the same request on both paths"
          (Agent_core.Error.to_string error) projected
      | Error error -> fail (Agent_core.Error.to_string error)
      | Ok result -> failf "dispatched native full on %s" result.selected_runtime_id)
      [Keeper_tool_approval_mode.Yolo; Auto]);
  let accounts = Filename.concat (Common.masc_dir_from_base_path ~base_path:root) "accounts/fixture" in
  let expect_refusal name =
    (match run_for ~errors:(ref []) name with
     | Error error when Keeper_account_refusal.of_core_error error = Some Operator_turn_refused -> ()
     | Error error -> fail (Agent_core.Error.to_string error)
     | Ok result -> failf "dispatched %s past an account refusal" result.selected_runtime_id);
    match surface name with
    | Unavailable missing ->
      check string "account rejection is not a route" "native_posture_rejected" missing.reason
    | Available result -> failf "projected %s past an account refusal" result.runtime_id
  in
  let personal = Filename.concat accounts "codex" in
  Fs_compat.mkdir_p personal;
  install (Printf.sprintf "account-home = %S" personal);
  expect_refusal "unset-native-keeper";
  let claude_home = Filename.concat accounts "claude" in
  Fs_compat.mkdir_p claude_home;
  install ~claude_home "";
  List.iter expect_refusal ["unset-native-keeper"; "explicit-none-keeper"];
  check bool "no rejected candidate launched" false (Sys.file_exists codex_marker);
  check int "fallback provider received no extra request" 1 (Exact_output_fixture.post_count supported);
  install "";
  (match surface "sole-codex-keeper" with
   | Unavailable missing ->
     check string "sole codex surface rejects with native_posture_rejected" "native_posture_rejected" missing.reason;
     check bool "sole codex surface preserves .masc/accounts diagnosis" true
       (String_util.contains_substring missing.detail ".masc/accounts")
   | Available result -> failf "sole codex surface unexpectedly exposed %s" result.runtime_id);
  let sole_errors = ref [] in
  (match
     Keeper_turn_driver.run_named
       ~input_source:(Keeper_request_source.Keeper_history { trace_id = "sole-codex-keeper" })
       ~raw_trace:None ~walk_owner:Keeper_turn_driver.One_shot_walk
       ~runtime_id:"sole_codex_fixture" ~keeper_name:"sole-codex-keeper"
       ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
       ~system_prompt:"Native posture failover fixture."
       ~goal:"Answer the request." ~tools:[tool] ~agent_core_tools:[tool]
       ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
         sole_errors := (runtime_id, dispatch, error) :: !sole_errors)
       ~sw ~net:env#net ()
   with
   | Error
       (Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig { field = "keeper.tools.native"; detail })) ->
     check bool "sole unclosed candidate preserves .masc/accounts diagnosis" true
       (String_util.contains_substring detail ".masc/accounts")
   | Error e -> fail (Agent_core.Error.to_string e)
   | Ok result -> failf "sole codex lane unexpectedly ran on %s" result.selected_runtime_id);
  check int "sole unclosed candidate records one error" 1 (List.length !sole_errors);
  check bool "sole unclosed candidate is not skipped as Native_tools_cannot_be_disabled" false
    (List.exists (fun (_, _, error) ->
       match Required.of_core_error error with
       | Some { Required.reason = Required.Native_tools_cannot_be_disabled; _ } -> true
       | Some _ | None -> false) !sole_errors);
  check bool "codex fixture never launched as sole candidate" false (Sys.file_exists codex_marker);
  let all_unclosed_errors = ref [] in
  (match
     Keeper_turn_driver.run_named
       ~input_source:(Keeper_request_source.Keeper_history { trace_id = "unset-native-all-unclosed" })
       ~raw_trace:None ~walk_owner:Keeper_turn_driver.One_shot_walk
       ~runtime_id:"all_unclosed_fixture" ~keeper_name:"unset-native-keeper"
       ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
       ~system_prompt:"Native posture failover fixture."
       ~goal:"Answer the request." ~tools:[tool] ~agent_core_tools:[tool]
       ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
         all_unclosed_errors := (runtime_id, dispatch, error) :: !all_unclosed_errors)
       ~sw ~net:env#net ()
   with
   | Error
       (Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig { field = "keeper.tools.native"; detail })) ->
     check bool "final unclosed candidate preserves .masc/accounts diagnosis" true
       (String_util.contains_substring detail ".masc/accounts")
   | Error e -> fail (Agent_core.Error.to_string e)
   | Ok result -> failf "all-unclosed lane unexpectedly ran on %s" result.selected_runtime_id);
  (match List.rev !all_unclosed_errors with
   | [ (first_id, first_dispatch, first_error); (second_id, second_dispatch, second_error) ] ->
     check string "first unclosed candidate skipped" "codex.codex-fixture" first_id;
     check bool "first skip before dispatch" true
       (first_dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
     check bool "first skip reason is Native_tools_cannot_be_disabled" true
       (match Required.of_core_error first_error with
        | Some { Required.reason = Required.Native_tools_cannot_be_disabled; _ } -> true
        | Some _ | None -> false);
     check string "second unclosed candidate terminal" "codex.codex-second" second_id;
     check bool "second refusal before dispatch" true
       (second_dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
     check bool "second refusal is keeper.tools.native InvalidConfig" true
       (match second_error with
        | Agent_core.Error.Config
            (Agent_core.Error.InvalidConfig { field = "keeper.tools.native"; detail }) ->
          String_util.contains_substring detail ".masc/accounts"
        | _ -> false)
   | errors -> failf "expected two errors for all-unclosed lane, got %d" (List.length errors));
  check bool "codex fixture never launched on all-unclosed lane" false (Sys.file_exists codex_marker);
  let resumed_hint =
    Keeper_turn_driver.For_testing.make_deferred_runtime_lane
      ~assignment_id:"deferred_native_fallback_fixture"
      ~failed_runtime_id:good
      ~next_runtime_id:"codex.codex-fixture"
      ~later_runtime_ids:[]
      ~failure:(Agent_core.Error.Internal "prior transient failure")
    |> Keeper_turn_driver.resumed_runtime_lane
         ~keeper_name:"unset-native-keeper"
         ~spill:Runtime.Own_assignment_only
         ~now:1000.0
  in
  let deferred_errors = ref [] in
  (match
     Keeper_turn_driver.run_named
       ~input_source:(Keeper_request_source.Keeper_history { trace_id = "unset-native-deferred" })
       ~raw_trace:None ~walk_owner:Keeper_turn_driver.One_shot_walk
       ~deferred_runtime_lane:resumed_hint
       ~runtime_id:(Keeper_turn_driver.resumed_head resumed_hint)
       ~keeper_name:"unset-native-keeper"
       ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root)
       ~system_prompt:"Native posture failover fixture."
       ~goal:"Answer the request." ~tools:[tool] ~agent_core_tools:[tool]
       ~on_runtime_attempt_error:(fun ~runtime_id ~attempt:_ ~dispatch error ->
         deferred_errors := (runtime_id, dispatch, error) :: !deferred_errors)
       ~sw ~net:env#net ()
   with
   | Ok result ->
     check string "deferred resumed walk skips untried codex for Failed_last good"
       good result.selected_runtime_id
   | Error e -> fail (Agent_core.Error.to_string e));
  (match List.rev !deferred_errors with
   | [ (runtime_id, dispatch, error) ] ->
     check string "deferred skipped runtime id" "codex.codex-fixture" runtime_id;
     check bool "deferred skip before dispatch" true
       (dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
     check bool "deferred skip reason is Native_tools_cannot_be_disabled" true
       (match Required.of_core_error error with
        | Some { Required.reason = Required.Native_tools_cannot_be_disabled; _ } -> true
        | Some _ | None -> false)
   | errors -> failf "expected one skip on deferred resumed walk, got %d" (List.length errors));
  check bool "codex fixture never launched on deferred resumed walk" false (Sys.file_exists codex_marker);
  check int "fallback provider received second request from deferred walk" 2
    (Exact_output_fixture.post_count supported)

let () = Alcotest.run "Required tool delivery across runtime candidates"
  ["actual-dispatch",[
    test_case "skip unsupported bindings before dispatch" `Quick test_required_candidate_delivery;
    test_case "skip a client whose model takes no tools" `Quick test_a_client_whose_model_takes_no_tools_is_passed_over;
    test_case "a person's chat waits ahead of a Keeper's own work" `Quick test_a_persons_chat_waits_ahead_of_keeper_work;
    test_case "selected media and tool policy survives registry replacement" `Quick test_frozen_runtime_media_survives_registry_replacement;
    test_case "skip unclosed native candidate when accounts exist" `Quick test_unclosed_native_candidate_skipped_when_accounts_present]]
