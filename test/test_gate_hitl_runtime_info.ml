open Alcotest

let has_field name = function
  | `Assoc fields -> Option.is_some (List.assoc_opt name fields)
  | _ -> false
;;

let test_nonblocking_hitl_is_available () =
  let json = Server_dashboard_http_runtime_info.gate_hitl_json () in
  check string
    "schema"
    "masc.gate_hitl.v1"
    Yojson.Safe.Util.(member "schema" json |> to_string);
  check string
    "state"
    "available"
    Yojson.Safe.Util.(member "state" json |> to_string);
  check bool
    "nonblocking"
    true
    Yojson.Safe.Util.(member "nonblocking" json |> to_bool);
  check bool "no environment kill switch" false (has_field "disable_env_key" json)
;;

(* Runtime declaration data must survive the same public inventory projection
   used by the Dashboard, independently of provider connectivity. *)
let test_default_on_effort_inventory_roundtrip () =
  let source format = Printf.sprintf
    {|[runtime]
default = "main"
[providers.test_provider]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]
[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = false
[runtime.services.test_provider.models.test_model.capabilities]
thinking-control-format = "%s"
|} format in
  let path = Filename.temp_file "runtime-effort-" ".toml" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun ch -> output_string ch (source "reasoning_effort_default_on"));
    (match Runtime.init_default ~config_path:path with
     | Ok () -> () | Error detail -> fail detail);
    let inventory = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let rows = Yojson.Safe.Util.(member "providers" inventory |> to_list) in
    let row = match rows with [row] -> row | _ -> fail "expected one declared runtime" in
    let format = Yojson.Safe.Util.(row |> member "declared_spec" |> member "model"
      |> member "capabilities" |> member "thinking_control_format" |> to_string) in
    check string "inventory retains canonical default-on format" "reasoning-effort-default-on" format;
    match Runtime_toml.parse_string (source format) with
    | Error _ -> fail "projected format cannot be reloaded"
    | Ok cfg ->
      match List.concat_map (fun (service : Runtime_schema.service) -> service.models)
              cfg.Runtime_schema.orders.services with
      | [{spec={capabilities=Some caps;_};_}] ->
        check bool "reloaded declaration retains typed control" true
          (caps.Runtime_schema.thinking_control_format=Runtime_schema.Reasoning_effort_default_on)
      | _ -> fail "reloaded runtime lost model capabilities")
;;

let () =
  run
    "gate_hitl_runtime_info"
    [ "gate_hitl", [ test_case "available and nonblocking" `Quick test_nonblocking_hitl_is_available ]
    ; "runtime inventory", [test_case "default-on effort declaration roundtrip" `Quick
        test_default_on_effort_inventory_roundtrip] ]
;;
