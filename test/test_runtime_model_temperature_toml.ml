(** Tests for the sampling values a step of [runtime.orders] states.

    Pinned invariants:

    1. [temperature = 1.0] (float) parses to [Some 1.0].
    2. [temperature = 1] (integer) parses to [Some 1.0] — an operator writing
       the bare integer is not tripped by "1 vs 1.0".
    3. [temperature = 0.0] (greedy) is a valid value → [Some 0.0]; temperature
       is NOT a positive-only field.
    4. Absent [temperature] → [None]; the caller keeps its fallback
       ([MASC_KEEPER_UNIFIED_TEMP] / the AGENT_CORE agent_default profile).
    5. An out-of-range value (outside [0.0, 2.0]) fails the parse (fail-closed):
       an invalid temperature is rejected at load rather than sent to the
       provider, which would reject it at request time.
    6. A non-number value fails the parse.
    7. [top-p], [top-k], and [min-p] parse into the sampling fields of the model
       the step calls.
    8. Sampling probability fields are finite numbers in [0.0, 1.0].
    9. [top-k] is a positive integer.
    10. [top-k]/[min-p] fail closed when the capabilities the service's table
        declares for the model say the field is unsupported.

    The field lets runtime.toml choose a sampling temperature per step;
    [Runtime_inference.resolve_temperature] consumes it via
    [Runtime.temperature_of_runtime_id]. *)

open Alcotest

module Schema = Runtime_schema
module Toml = Runtime_toml

let parse_string_or_fail s =
  match Toml.parse_string s with
  | Ok cfg -> cfg
  | Error errs ->
    let rendered =
      errs
      |> List.map (fun (e : Toml.parse_error) ->
        Printf.sprintf "[%s] %s" e.path e.message)
      |> String.concat "; "
    in
    failf "parse_string failed: %s" rendered
;;

let parse_string_expect_error label s =
  match Toml.parse_string s with
  | Ok _ -> failf "%s: expected parse error, got Ok" label
  | Error _ -> ()
;;

let parse_string_expect_error_entry label ~path ~message s =
  match Toml.parse_string s with
  | Ok _ -> failf "%s: expected parse error, got Ok" label
  | Error errors ->
    let found =
      List.exists
        (fun (err : Toml.parse_error) ->
           String.equal err.path path && String.equal err.message message)
        errors
    in
    check bool label true found
;;

(* The model as the only step of the file calls it. *)
let called_model (cfg : Schema.config) =
  match cfg.bindings with
  | [ binding ] ->
    (match Schema.model_of_binding cfg binding with
     | Some model -> model
     | None -> failf "runtime %S calls no model" (Schema.binding_key binding))
  | bindings -> failf "one step on one account made %d runtimes" (List.length bindings)
;;

let model_temperature cfg = (called_model cfg).Schema.temperature

let model_sampling cfg =
  let model = called_model cfg in
  model.Schema.top_p, model.Schema.top_k, model.Schema.min_p
;;

(* A minimal valid step names a service and a model; its values are appended
   per case. [described] is what the service's table says of the model. *)
let step_toml ?(described = "") ?(model = "m") values =
  Printf.sprintf
    {|[providers.own]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "own", model = %S%s }]
%s|}
    model
    values
    described
;;

let sampling_support supported =
  Printf.sprintf
    {|[runtime.services.own.models.m]
max-context = 200000
tools-support = true
[runtime.services.own.models.m.capabilities]
supports-top-k = %b
supports-min-p = %b
|}
    supported
    supported
;;

let test_float_temperature_parses () =
  let cfg = parse_string_or_fail (step_toml ", temperature = 1.0") in
  check (option (float 0.0001)) "temperature = 1.0 → Some 1.0" (Some 1.0) (model_temperature cfg)
;;

let test_integer_temperature_parses_as_float () =
  let cfg = parse_string_or_fail (step_toml ", temperature = 1") in
  check (option (float 0.0001)) "temperature = 1 → Some 1.0" (Some 1.0) (model_temperature cfg)
;;

let test_zero_temperature_is_valid () =
  let cfg = parse_string_or_fail (step_toml ", temperature = 0.0") in
  check (option (float 0.0001)) "temperature = 0.0 → Some 0.0 (greedy is valid)"
    (Some 0.0) (model_temperature cfg)
;;

let test_absent_temperature_is_none () =
  let cfg = parse_string_or_fail (step_toml "") in
  check (option (float 0.0001)) "absent temperature → None" None (model_temperature cfg)
;;

let test_out_of_range_temperature_fails_closed () =
  parse_string_expect_error "temperature = 5.0 (above 2.0 ceiling)"
    (step_toml ", temperature = 5.0");
  parse_string_expect_error "temperature = -1.0 (below 0.0 floor)"
    (step_toml ", temperature = -1.0")
;;

let test_non_number_temperature_fails_closed () =
  parse_string_expect_error "temperature = \"hot\" (not a number)"
    (step_toml ", temperature = \"hot\"")
;;

let test_sampling_fields_parse () =
  let cfg =
    parse_string_or_fail
      (step_toml ", top-p = 0.91, top-k = 42, min-p = 0.07")
  in
  let top_p, top_k, min_p = model_sampling cfg in
  check (option (float 0.0001)) "top-p parses" (Some 0.91) top_p;
  check (option int) "top-k parses" (Some 42) top_k;
  check (option (float 0.0001)) "min-p parses" (Some 0.07) min_p
;;

let test_sampling_probability_integer_bounds_parse () =
  let cfg =
    parse_string_or_fail (step_toml ", top-p = 1, min-p = 0")
  in
  let top_p, top_k, min_p = model_sampling cfg in
  check (option (float 0.0001)) "top-p = 1 parses" (Some 1.0) top_p;
  check (option int) "absent top-k remains None" None top_k;
  check (option (float 0.0001)) "min-p = 0 parses" (Some 0.0) min_p
;;

let test_sampling_fields_parse_with_declared_capabilities () =
  let cfg =
    parse_string_or_fail
      (step_toml ~described:(sampling_support true) ", top-k = 42, min-p = 0.07")
  in
  let _, top_k, min_p = model_sampling cfg in
  check (option int) "top-k parses when declared supported" (Some 42) top_k;
  check (option (float 0.0001)) "min-p parses when declared supported" (Some 0.07) min_p
;;

let test_absent_sampling_fields_are_none () =
  let cfg = parse_string_or_fail (step_toml "") in
  let top_p, top_k, min_p = model_sampling cfg in
  check (option (float 0.0001)) "absent top-p" None top_p;
  check (option int) "absent top-k" None top_k;
  check (option (float 0.0001)) "absent min-p" None min_p
;;

let test_sampling_probability_out_of_range_fails_closed () =
  parse_string_expect_error "top-p = 1.1 (above probability ceiling)"
    (step_toml ", top-p = 1.1");
  parse_string_expect_error "min-p = -0.1 (below probability floor)"
    (step_toml ", min-p = -0.1")
;;

let test_sampling_probability_non_number_fails_closed () =
  parse_string_expect_error "top-p = \"wide\" (not a number)"
    (step_toml ", top-p = \"wide\"");
  parse_string_expect_error "min-p = \"narrow\" (not a number)"
    (step_toml ", min-p = \"narrow\"")
;;

let test_top_k_invalid_values_fail_closed () =
  parse_string_expect_error "top-k = 0 (not positive)"
    (step_toml ", top-k = 0");
  parse_string_expect_error "top-k = 1.5 (not integer)"
    (step_toml ", top-k = 1.5")
;;

let test_sampling_fields_conflicting_declared_capabilities_fail_closed () =
  let content =
    step_toml ~described:(sampling_support false) ", top-k = 42, min-p = 0.07"
  in
  parse_string_expect_error_entry
    "top-k conflicts with declared capabilities"
    ~path:"runtime.orders.main.steps.1.top-k"
    ~message:
      "top-k is set but runtime.services.own.models.m.capabilities.supports-top-k is false"
    content;
  parse_string_expect_error_entry
    "min-p conflicts with declared capabilities"
    ~path:"runtime.orders.main.steps.1.min-p"
    ~message:
      "min-p is set but runtime.services.own.models.m.capabilities.supports-min-p is false"
    content
;;

(* A step carries the upstream API model name verbatim, and those names contain
   dots (gpt-5.3-codex-spark, mimo-v2.5). Provider ids stay dot-free so the
   "<provider>.<model>" Runtime id remains unambiguous. *)
let test_dotted_model_id_parses () =
  let cfg = parse_string_or_fail (step_toml ~model:"gpt-5.3-codex-spark" "") in
  check
    (list string)
    "dotted model id parses"
    [ "own.gpt-5.3-codex-spark" ]
    (List.map Schema.binding_key cfg.Schema.bindings)
;;

let test_dotted_provider_id_fails_closed () =
  parse_string_expect_error_entry
    "provider id with a dot is rejected"
    ~path:"providers.bad.provider"
    ~message:"provider id must match [A-Za-z0-9_-]+"
    "[providers.\"bad.provider\"]\nendpoint = \"http://127.0.0.1:1\"\n"
;;

let test_model_id_rejection_names_dotted_charset () =
  parse_string_expect_error_entry
    "model id outside the charset names the dotted accepted set"
    ~path:"models.bad model"
    ~message:"model id must match [A-Za-z0-9._-]+"
    "[models.\"bad model\"]\nmax-context = 200000\n"
;;

let () =
  run "runtime_model_temperature_toml"
    [ ( "valid values"
      , [ test_case "float temperature parses" `Quick test_float_temperature_parses
        ; test_case "integer temperature parses as float" `Quick
            test_integer_temperature_parses_as_float
        ; test_case "zero temperature is valid (greedy)" `Quick test_zero_temperature_is_valid
        ; test_case "absent temperature is None" `Quick test_absent_temperature_is_none
        ; test_case "sampling fields parse" `Quick test_sampling_fields_parse
        ; test_case "sampling probability integer bounds parse" `Quick
            test_sampling_probability_integer_bounds_parse
        ; test_case "sampling fields parse with declared capabilities" `Quick
            test_sampling_fields_parse_with_declared_capabilities
        ; test_case "absent sampling fields are None" `Quick
            test_absent_sampling_fields_are_none
        ] )
    ; ( "invalid values fail closed"
      , [ test_case "out-of-range temperature fails parse" `Quick
            test_out_of_range_temperature_fails_closed
        ; test_case "non-number temperature fails parse" `Quick
            test_non_number_temperature_fails_closed
        ; test_case "sampling probability out-of-range fails parse" `Quick
            test_sampling_probability_out_of_range_fails_closed
        ; test_case "sampling probability non-number fails parse" `Quick
            test_sampling_probability_non_number_fails_closed
        ; test_case "top-k invalid values fail parse" `Quick
            test_top_k_invalid_values_fail_closed
        ; test_case "sampling fields conflict with declared capabilities" `Quick
            test_sampling_fields_conflicting_declared_capabilities_fail_closed
        ] )
    ; ( "id charset"
      , [ test_case "dotted model id parses" `Quick test_dotted_model_id_parses
        ; test_case "dotted provider id fails closed" `Quick
            test_dotted_provider_id_fails_closed
        ; test_case "model id rejection names dotted charset" `Quick
            test_model_id_rejection_names_dotted_charset
        ] )
    ]
;;
