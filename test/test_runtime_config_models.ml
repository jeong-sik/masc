module Models = Runtime_config_models
let success = function Ok value -> value | Error detail -> Alcotest.fail detail
let expect label condition = Alcotest.(check bool) label true condition
let config () =
  match Runtime_toml.parse_string {|
[models."shared.name"]
api-name = "wire-model"
reasoning-effort = "high"
temperature = 0.7
max-context = 64000
[models.unbound]
[model_sets.family]
models = ["shared.name"]
[providers.alpha]
protocol = "openai-compatible-http"
kind = "openai_compat"
endpoint = "http://localhost:9000/v1"
model-set = "family"
max-context = 32000
[providers.beta]
protocol = "openai-compatible-http"
kind = "openai_compat"
endpoint = "http://localhost:9000/v1"
model-set = "family"
enabled = false
[beta."shared.name"]
effort = "low"
max-context = 16000
max-tokens = 2048
[providers.unbound]
protocol = "openai-compatible-http"
kind = "openai_compat"
endpoint = "http://localhost:9000/v1"
|} with
  | Ok config -> config
  | Error errors -> Alcotest.fail (String.concat "; "
      (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors))
let projection () = Models.of_config (config ()) |> success
let wire () = Models.to_json ~path:"/server/runtime.toml" ~source_revision:"revision-a" (Ok (projection ()))

let test_declarations () =
  let value = projection () in
  expect "unbound providers remain available to membership validation"
    (List.mem "unbound" value.provider_ids);
  expect "unbound shared model does not invent a binding"
    (List.for_all (fun (b : Models.binding) -> b.model = "shared.name") value.bindings);
  let row provider = List.find (fun (b : Models.binding) -> b.provider = provider) value.bindings in
  expect "provider context overrides shared model declaration"
    ((row "alpha").context = Some (Models.Provider,32000));
  expect "disabled declaration stays editable with binding-specific override"
    ((row "beta").context = Some (Models.Binding,16000) && (row "beta").max_tokens = Some 2048);
  expect "each binding reports its own effort even when the model is shared"
    ((row "beta").reasoning_effort = Some Llm_provider.Reasoning_effort.Low);
  expect "original shared default is retained" ((row "beta").model_context = Some 64000);
  expect "undeclared output limit stays absent" ((row "alpha").max_tokens = None);
  expect "wire identity and model knobs retained"
    ((row "alpha").api_name = "wire-model" && (row "alpha").temperature = Some 0.7
     && Option.map Llm_provider.Reasoning_effort.to_string (row "alpha").reasoning_effort = Some "high");
  let c = config () in
  let p = List.hd c.providers and m = List.hd c.models and b = List.hd c.bindings in
  let dotted = Models.of_config {c with
    providers=[{p with id="a.b"}; {p with id="a"}];
    models=[{m with id="c"}; {m with id="b.c"}];
    bindings=[{b with provider_id="a.b";model_id="c"}; {b with provider_id="a";model_id="b.c"}]} |> success in
  expect "dotted provider/model pairs remain distinct declarations" (List.length dotted.bindings = 2)

let test_wire_shape () =
  Alcotest.(check (list string)) "preserve the parser's binding order"
    (List.map (fun (b : Runtime_schema.binding) -> b.provider_id) (config ()).bindings)
    (List.map (fun (b : Models.binding) -> b.provider) (projection ()).bindings);
  let member key json = Yojson.Safe.Util.member key json in
  expect "the source is named beside the projection"
    (member "path" (wire ()) = `String "/server/runtime.toml"
     && member "source_revision" (wire ()) = `String "revision-a");
  let failure = Models.to_json ~path:"/server/runtime.toml" ~source_revision:"revision-a" (Error "source invalid") in
  expect "unavailable projection is not an empty catalogue"
    (member "outcome" failure
     = `Assoc ["status", `String "unavailable"; "detail", `String "source invalid"])

let test_dangling_declarations () =
  let c = config () in
  let b = List.hd c.bindings in
  expect "dangling source declaration remains an error"
    (Result.is_error (Models.of_config {c with bindings=[{b with provider_id="absent"}]}));
  expect "duplicate source declaration remains an error"
    (Result.is_error (Models.of_config {c with bindings=b :: c.bindings}))

let () = Alcotest.run "runtime_config_models"
  ["source projection", [
    Alcotest.test_case "declared bindings and precedence" `Quick test_declarations;
    Alcotest.test_case "wire provenance and unavailable results" `Quick test_wire_shape;
    Alcotest.test_case "dangling and duplicate declarations" `Quick test_dangling_declarations]]
