open Agent_core_test_deps
open Llm_provider
open Result.Syntax
open Exact_output_plan

(* A rejection names the constructor it hit: folded into [false] it reads as
   "the happy path failed". *)
let rejection_name = function
  | Explicit_capability_snapshot_required -> "explicit_capability_snapshot_required"
  | Unsupported_output_contract _ -> "unsupported_output_contract"
  | Unsupported_exact_cross_feature -> "unsupported_exact_cross_feature"
  | Global_admission_not_allowed -> "global_admission_not_allowed"
  | Invalid_connect_timeout _ -> "invalid_connect_timeout"
  | Invalid_body_timeout _ -> "invalid_body_timeout"
  | Missing_deadline _ -> "missing_deadline"
  | Caller_supplied_header_not_allowed name ->
    "caller_supplied_header_not_allowed:" ^ name
  | Unsupported_image_input -> "unsupported_image_input"
  | Unsupported_document_input -> "unsupported_document_input"
  | Unsupported_audio_input -> "unsupported_audio_input"
  | Unsupported_system_prompt -> "unsupported_system_prompt"
  | Provider_request_rejected _ -> "provider_request_rejected"
  | Request_serialization_rejected _ -> "request_serialization_rejected"
;;

(* No request is sent, so the values
   only need to be positive and finite. *)
let fixture_connect_timeout_s = 30.0

let fixture_body_timeout_s = 60.0

let deadline_fixture_config () =
  Provider_config.make ~kind:OpenAI_compat ~model_id:"fixture"
    ~base_url:"https://example.test" ~max_tokens:16
    ~connect_timeout_s:fixture_connect_timeout_s
    ~model_capabilities_override:Capabilities.default_capabilities
    ~auth_scheme:Bearer_token ()
;;

let plan ?(declared = []) config =
  match
    preflight
      ~config
      ~declared_headers:(Exact_output_declared_headers.of_binding_headers declared)
      ~messages:[ Types.user_msg "Hello" ]
      ~body_timeout_s:(Some fixture_body_timeout_s)
      ~anthropic_thinking_control:None
  with
  | Error e -> failwith ("preflight unexpectedly rejected: " ^ rejection_name e)
  | Ok admitted ->
    (match finalize_unmeasured admitted with
     | Ok plan -> plan
     | Error _ -> failwith "an unmeasured plan should finalize")
;;

(* What a plan that asked for no JSON mode reads from a reply's text. *)
let read_locally text =
  normalize
    (plan (deadline_fixture_config ()))
    { Types.id = "off"
    ; model = "fixture"
    ; unreadable_tool_uses = []
    ; stop_reason = Types.EndTurn
    ; content = [ Types.Text text ]
    ; usage = None
    ; telemetry = None
    }
;;

let refused_as_json text =
  match read_locally text with
  | Error (Invalid_json _) -> true
  | Ok _
  | Error
      ( Output_limit_stopped
      | Window_stopped _
      | Incomplete_structured_response _
      | Missing_structured_text
      | Ambiguous_structured_text _
      | Unexpected_structured_content ) -> false
;;

let rules =
  [ holds "binding observation omits URL credentials and query" (fun () ->
      let config = Provider_config.make ~kind:OpenAI_compat ~model_id:"binding-fixture"
        ~base_url:"https://user:secret@binding.example"
        ~request_path:"/v1/chat/completions?key=secret#secret" () in
      let binding = binding_of_config config in
      binding.endpoint = "https://binding.example/v1/chat/completions"
      && binding.model_id = "binding-fixture")
  ; holds "binding observation uses Gemini generation path" (fun () ->
      let config = Provider_config.make ~kind:Gemini ~model_id:"binding-fixture"
        ~base_url:"https://binding.example/v1beta" ~request_path:"/unused" () in
      (binding_of_config config).endpoint
      = "https://binding.example/v1beta/models/binding-fixture:generateContent")
  ; holds "exact preflight refuses a connect-only wire" (fun () ->
      match
        preflight ~config:(deadline_fixture_config ())
          ~declared_headers:Exact_output_declared_headers.empty ~messages:[Types.user_msg "Hello"]
          ~body_timeout_s:None ~anthropic_thinking_control:None
      with
      | Error (Missing_deadline _) -> true
      | Error
          (( Explicit_capability_snapshot_required
           | Unsupported_output_contract _
           | Unsupported_exact_cross_feature
           | Global_admission_not_allowed
           | Invalid_connect_timeout _
           | Invalid_body_timeout _
           | Caller_supplied_header_not_allowed _
           | Unsupported_image_input
           | Unsupported_document_input
           | Unsupported_audio_input
           | Unsupported_system_prompt
           | Provider_request_rejected _
           | Request_serialization_rejected _ ) as e) ->
        failwith ("connect-only preflight hit another rejection: " ^ rejection_name e)
      | Ok _ -> false)
  ; holds "exact preflight admits a connect and body wire" (fun () ->
      match
        preflight ~config:(deadline_fixture_config ())
          ~declared_headers:Exact_output_declared_headers.empty ~messages:[Types.user_msg "Hello"]
          ~body_timeout_s:(Some fixture_body_timeout_s) ~anthropic_thinking_control:None
      with
      | Error e -> failwith ("preflight unexpectedly rejected: " ^ rejection_name e)
      | Ok admitted ->
        preflight_connect_timeout_s admitted = Some fixture_connect_timeout_s
        && preflight_body_timeout_s admitted = Some fixture_body_timeout_s)
  ; holds "exact preflight still rejects genuinely caller-supplied headers" (fun () ->
      let test_headers expected_err headers =
        let config =
          Provider_config.make ~kind:OpenAI_compat ~model_id:"fixture"
            ~base_url:"https://example.test" ~max_tokens:16
            ~connect_timeout_s:fixture_connect_timeout_s
            ~model_capabilities_override:Capabilities.default_capabilities
            ~auth_scheme:Bearer_token ~headers () in
        match
          preflight ~config ~declared_headers:Exact_output_declared_headers.empty
            ~messages:[Types.user_msg "Hello"]
            ~body_timeout_s:(Some fixture_body_timeout_s) ~anthropic_thinking_control:None
        with
        | Error (Caller_supplied_header_not_allowed reported) ->
          expected_err = Some reported
        | Error (Explicit_capability_snapshot_required) | Error (Unsupported_output_contract _)
        | Error (Unsupported_exact_cross_feature) | Error (Global_admission_not_allowed)
        | Error (Invalid_connect_timeout _) | Error (Invalid_body_timeout _)
        | Error (Missing_deadline _) | Error (Unsupported_image_input)
        | Error (Unsupported_document_input) | Error (Unsupported_audio_input)
        | Error (Unsupported_system_prompt) | Error (Provider_request_rejected _)
        | Error (Request_serialization_rejected _) -> false
        | Ok _ -> expected_err = None in
      test_headers None []
      && test_headers None [ ("Content-Type", "application/json") ]
      && test_headers None [ ("content-type", "application/json") ]
      && test_headers None [ ("CONTENT-TYPE", "application/json") ]
      && test_headers (Some "X-Custom") [ ("X-Custom", "v") ]
      && test_headers (Some "Content-Type") [ ("Content-Type", "text/event-stream") ]
      && test_headers (Some "X-Custom")
           [ ("Content-Type", "application/json"); ("X-Custom", "v") ]
      && test_headers (Some "X-Custom")
           [ ("X-Custom", "v"); ("Content-Type", "application/json") ]
      && test_headers (Some "X-Custom")
           [ ("content-type", "application/json"); ("X-Custom", "v") ]
      && test_headers (Some "X-First")
           [ ("Content-Type", "application/json"); ("X-First", "1"); ("X-Second", "2") ])
  ; holds "a plan keeps the credential it was prepared with" (fun () ->
      let calls = ref 0 in
      let config =
        Provider_config.make ~kind:OpenAI_compat ~model_id:"fixture"
          ~base_url:"https://example.test" ~max_tokens:16
          ~connect_timeout_s:fixture_connect_timeout_s
          ~model_capabilities_override:Capabilities.default_capabilities
          ~auth_scheme:Bearer_token
          ~credential_source:
            (Refreshable_credential
               (fun () ->
                  incr calls;
                  Ok (Secret.of_string (Printf.sprintf "fixture-token-%d" !calls))))
          ()
      in
      let first = plan config in
      ignore (dispatch_request first : Http_client.validated_sync_request);
      let after_first = !calls in
      ignore (plan config : t);
      after_first = 1 && !calls = 2)
  ; holds "the fingerprint covers the binding's declared headers" (fun () ->
      let of_headers declared = fingerprint (plan ~declared (deadline_fixture_config ())) in
      let session = [ "x-opencode-session", "fleet" ] in
      of_headers session <> of_headers []
      && of_headers session = of_headers (("Content-Type", "application/json") :: session))
  ; holds "a prompt-requested answer is read here, and other text is refused" (fun () ->
      (match read_locally {|{"accepted":true}|} with
       | Ok { value; validation = Json_syntax_validated } ->
         value = `Assoc [ "accepted", `Bool true ]
       | Ok { validation = Provider_schema_requested_client_validation_required; _ } | Error _ ->
         false)
      && refused_as_json "not json")
  ; holds "deeply nested JSON is refused without running out of stack" (fun () ->
      let depth = 5000 in
      refused_as_json (String.make depth '[' ^ String.make depth ']'))
  ]
;;

let suites = [ "exact_output_plan", rules ]
