(* runtime.toml thinking-control-format is a closed enum. An unknown
   value now fails the whole config load (Error), mirroring how this parser
   already rejects unknown protocols / credential types, instead of silently
   downgrading to No_thinking_control (which hid config typos that disable
   thinking control for a model that needs it).

   Driven through the public [parse_string] entry. The valid and invalid TOMLs
   differ only in the thinking-control-format value, isolating it as the cause
   of the load failure. *)

open Alcotest

(* A model no catalog knows, called by the only step of the only order. *)
let model_without_capabilities = {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "own", model = "m" }]

[providers.own]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"

[runtime.services.own.models.m]
max-context = 1000
tools-support = true
|}

let model_with_capabilities lines =
  model_without_capabilities
  ^ "\n[runtime.services.own.models.m.capabilities]\n"
  ^ String.concat "" (List.map (fun line -> line ^ "\n") lines)

let toml_with_tcf tcf =
  model_with_capabilities [ Printf.sprintf {|thinking-control-format = "%s"|} tcf ]

let is_error = function Ok _ -> false | Error _ -> true
let is_ok = function Ok _ -> true | Error _ -> false

let render_errors errs =
  errs
  |> List.map (fun (err : Runtime_toml.parse_error) ->
    Printf.sprintf "%s: %s" err.path err.message)
  |> String.concat "\n"

(* The format of the model the step calls. *)
let parsed_thinking_control_format raw toml =
  match Runtime_toml.parse_string toml with
  | Error errs -> failf "expected %S to parse:\n%s" raw (render_errors errs)
  | Ok cfg ->
    (match cfg.Runtime_schema.bindings with
     | [ binding ] ->
       (match
          Option.bind (Runtime_schema.model_of_binding cfg binding)
            (fun (model : Runtime_schema.model_spec) -> model.capabilities)
        with
        | Some caps -> caps.Runtime_schema.thinking_control_format
        | None -> failf "expected capabilities for %S" raw)
     | bindings -> failf "expected one binding for %S, got %d" raw (List.length bindings))

let test_valid_values_load_and_map_to_agent_core_variants () =
  let cases =
    Runtime_schema.
      [ "none", No_thinking_control
      ; "thinking_object", Thinking_object
      ; "thinking-object", Thinking_object
      ; "thinking_object_adaptive", Thinking_object_adaptive
      ; "thinking-object-adaptive", Thinking_object_adaptive
      ; "thinking_object_only", Thinking_object_only
      ; "thinking-object-only", Thinking_object_only
      ; "chat_template_kwargs", Chat_template_kwargs
      ; "chat-template-kwargs", Chat_template_kwargs
      ; "ollama_think", Ollama_think
      ; "ollama-think", Ollama_think
      ; "reasoning_effort", Reasoning_effort
      ; "reasoning-effort", Reasoning_effort
      ; "reasoning_effort_default_on", Reasoning_effort_default_on
      ; "reasoning-effort-default-on", Reasoning_effort_default_on
      ; "reasoning_enabled", Reasoning_enabled
      ; "reasoning-enabled", Reasoning_enabled
      ]
  in
  List.iter
    (fun (raw, expected) ->
       check bool ("thinking-control-format " ^ raw) true
         (Runtime_schema.equal_thinking_control_format
            (parsed_thinking_control_format raw (toml_with_tcf raw))
            expected))
    cases

let test_unknown_value_fails_load () =
  check bool "unknown thinking-control-format fails the load (Error)" true
    (is_error (Runtime_toml.parse_string (toml_with_tcf "bogus-format")));
  check bool "retired no-thinking-control fails the load (Error)" true
    (is_error (Runtime_toml.parse_string (toml_with_tcf "no-thinking-control")));
  check bool "retired no_thinking_control fails the load (Error)" true
    (is_error (Runtime_toml.parse_string (toml_with_tcf "no_thinking_control")));
  check bool "retired max-prompt-bytes model key fails the load (Error)" true
    (is_error
       (Runtime_toml.parse_string
          (model_without_capabilities ^ "max-prompt-bytes = 65536\n")));
  check bool "retired supports-reasoning-budget capability key fails the load (Error)" true
    (is_error
       (Runtime_toml.parse_string
          (model_with_capabilities [ "supports-reasoning-budget = true" ])))

(* chat-template-token carries its token (mirrors agent-core boundary): the format
   requires a thinking-control-token key, blank/padded tokens fail, and an
   orphan token on another format fails. *)
let toml_with_tcf_and_token tcf token =
  model_with_capabilities
    [ Printf.sprintf {|thinking-control-format = "%s"|} tcf
    ; Printf.sprintf {|thinking-control-token = "%s"|} token
    ]

let test_chat_template_token_roundtrip () =
  List.iter
    (fun raw ->
      check bool
        ("thinking-control-token carried for " ^ raw)
        true
        (Runtime_schema.equal_thinking_control_format
           (parsed_thinking_control_format raw (toml_with_tcf_and_token raw "<|think|>"))
           (Runtime_schema.Chat_template_token "<|think|>")))
    [ "chat_template_token"; "chat-template-token" ]

let test_chat_template_token_without_token_fails () =
  check bool "chat-template-token without token fails the load" true
    (is_error (Runtime_toml.parse_string (toml_with_tcf "chat-template-token")))

let test_chat_template_token_padded_token_fails () =
  check bool "padded thinking-control-token fails the load" true
    (is_error
       (Runtime_toml.parse_string
          (toml_with_tcf_and_token "chat-template-token" " <|think|> ")));
  check bool "empty thinking-control-token fails the load" true
    (is_error
       (Runtime_toml.parse_string (toml_with_tcf_and_token "chat-template-token" "")))

let test_orphan_token_fails () =
  check bool "thinking-control-token on a non-token format fails the load" true
    (is_error
       (Runtime_toml.parse_string
          (toml_with_tcf_and_token "reasoning-effort" "<|think|>")))

let test_non_string_token_fails_as_parse_error () =
  let toml =
    model_with_capabilities
      [ {|thinking-control-format = "chat-template-token"|}
      ; "thinking-control-token = 123"
      ]
  in
  check bool "non-string thinking-control-token fails as Error" true
    (is_error (Runtime_toml.parse_string toml))

let test_absent_capabilities_loads () =
  (* No capabilities table at all is fine — absence defaults to no control. *)
  check bool "model without a capabilities table loads" true
    (is_ok (Runtime_toml.parse_string model_without_capabilities))

let () =
  run "thinking_control_format_unknown_error"
    [
      ( "parse_string",
        [
          test_case "valid values map to AGENT_CORE variants" `Quick
            test_valid_values_load_and_map_to_agent_core_variants;
          test_case "unknown value fails load" `Quick test_unknown_value_fails_load;
          test_case "absent capabilities loads" `Quick
            test_absent_capabilities_loads;
          test_case "chat-template-token carries the token" `Quick
            test_chat_template_token_roundtrip;
          test_case "chat-template-token without token fails" `Quick
            test_chat_template_token_without_token_fails;
          test_case "blank/padded token fails" `Quick
            test_chat_template_token_padded_token_fails;
          test_case "orphan token fails" `Quick test_orphan_token_fails;
          test_case "non-string token fails as parse error" `Quick
            test_non_string_token_fails_as_parse_error;
        ] );
    ]
