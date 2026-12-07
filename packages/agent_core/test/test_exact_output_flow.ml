open Alcotest
open Llm_provider
module EO = Agent_core.Exact_output

exception Advance_committed_before_successor

let msg text : Types.message =
  { origin = Llm_provider.Types.Conversation;  role = Types.User
  ; content = [ Types.Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let schema =
  `Assoc
    [ "type", `String "object"
    ; "properties", `Assoc [ "name", `Assoc [ "type", `String "string" ] ]
    ; "required", `List [ `String "name" ]
    ; "additionalProperties", `Bool false
    ]
;;

type catalog_fixture =
  { id : string
  ; base_url : string
  ; kind : string
  ; request_path : string
  ; requires_api_key : bool
  ; native : bool
  ; json : bool
  ; body_timeout_s : float option
  ; connect_timeout_s : float option
  ; serving_constraint : bool
  ; serving_accepted_through_tokens : int
  ; serving_rejected_from_tokens : int
  ; model_id : string
  ; anthropic_thinking_control : string option
  ; enable_thinking : bool option
  }

(* Plan admission refuses an exact target without a body deadline, so every
   fixture target declares one unless a test passes [None]. Long enough that
   no non-stalling fixture reaches it. *)
let fixture_body_timeout_s = 30.0

let catalog_entry
      ?(body_timeout_s = Some fixture_body_timeout_s)
      ?(connect_timeout_s = Some 30.0)
      ?(serving_constraint = false)
      ?(serving_accepted_through_tokens = 524298)
      ?(serving_rejected_from_tokens = 524299)
      ?(kind = "openai_compat")
      ?(request_path = "/v1/chat/completions")
      ?(requires_api_key = false)
      ?model_id
      ?anthropic_thinking_control
      ?enable_thinking
      ~id
      ~base_url
      ~native
      ~json
      ()
  =
  { id
  ; base_url
  ; kind
  ; request_path
  ; requires_api_key
  ; native
  ; json
  ; body_timeout_s
  ; connect_timeout_s
  ; serving_constraint
  ; serving_accepted_through_tokens
  ; serving_rejected_from_tokens
  ; model_id = Option.value model_id ~default:(id ^ "-model")
  ; anthropic_thinking_control
  ; enable_thinking
  }
;;

let catalog_fixture_toml entry =
  (* The model row owns the Anthropic wire dialect. The target row owns the
     explicit request policy, so capability never implies enablement. *)
  let target_options =
    (match entry.connect_timeout_s with
     | None -> ""
     | Some seconds -> Printf.sprintf "connect_timeout_s = %.17g\n" seconds)
    ^
    (match entry.body_timeout_s with
     | None -> ""
     | Some seconds -> Printf.sprintf "body_timeout_s = %.17g\n" seconds)
    ^
    match entry.enable_thinking with
    | None -> ""
    | Some enabled -> Printf.sprintf "enable_thinking = %b\n" enabled
  in
  let model_options =
    match entry.anthropic_thinking_control with
    | None -> ""
    | Some control -> Printf.sprintf "anthropic_thinking_control = %S\n" control
  in
  let serving_options =
    if entry.serving_constraint
    then
      Printf.sprintf
        "serving_constraint_source_kind = \"probe\"\n\
         serving_constraint_source = \"probe://incident/2793\"\n\
         serving_constraint_checked_at_unix_s = 0\n\
         serving_constraint_confidence = \"high\"\n\
         serving_constraint_expires_at_unix_s = 2000000000\n\
         serving_constraint_accepted_through_tokens = %d\n\
         serving_constraint_rejected_from_tokens = %d\n"
        entry.serving_accepted_through_tokens
        entry.serving_rejected_from_tokens
    else ""
  in
  Printf.sprintf
    "[[providers]]\n\
     capabilities_base = \"models_only\"\n\
     id = %S\n\
     kind = %S\n\
     base_url = %S\n\
     request_path = %S\n\
     auth = %S\n\n\
     [[models]]\n\
     model_id = %S\n\
     provider_name = %S\n\
     max_context_tokens = 8192\n\
     max_output_tokens = 1024\n\
     %ssupports_response_format_json = %b\n\
     supports_structured_output = %b\n\n\
     [[targets]]\n\
     id = %S\n\
     provider_ref = %S\n\
     model_id = %S\n\
     %s"
    entry.id
    entry.kind
    entry.base_url
    entry.request_path
    (if entry.requires_api_key then "api-key" else "none")
    entry.model_id
    entry.id
    (serving_options ^ model_options)
    entry.json
    entry.native
    entry.id
    entry.id
    entry.model_id
    target_options
;;

let with_catalog entries f =
  let document : EO.catalog_document =
    { source = "exact-output outer-flow fixture"
    ; contents = String.concat "\n" (List.map catalog_fixture_toml entries)
    }
  in

  match EO.load_resolver_snapshot ~catalog:(EO.Full_replacement document) () with
  (* Naming the rejected field beats "should load". Discarding the error made a
     catalog that the resolver refuses indistinguishable from any other load
     failure, so a fixture drift showed up only as an assertion label. *)
  | Error (EO.Target_catalog_invalid { detail; _ }) ->
    failf "outer-flow catalog rejected by the resolver: %s" detail
  | Error (EO.Catalog_parse_failed { detail; _ }) ->
    failf "outer-flow catalog did not parse: %s" detail
  | Error (EO.Target_binding_missing { target_ref; _ }) ->
    failf "outer-flow catalog target %s has an unbound component" target_ref
  | Error _ -> fail "outer-flow resolver snapshot should load"
  | Ok snapshot -> f snapshot
;;

let with_bound_targets ?admission_account ?admission_priority_run_limit
      ?(request_path = "/chat/completions") ~base_url ~body_timeout_s f =
  (* The admission registry lives for the whole process and admits one
     allowance per endpoint identity. A loopback port can come back in a
     later case, so each allowance gets its own key. *)
  let key_for name =
    match admission_priority_run_limit with
    | None -> name
    | Some limit -> Printf.sprintf "%s-run-limit-%d" name limit
  in
  let binding key =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~provider_id:"deepseek"
      ~model_id:"deepseek-v4-pro"
      ~base_url
      ~api_key:key
      ~request_path
      ~max_concurrent_requests:1
      ?admission_account
      ?admission_priority_run_limit
      ()
  in
  let target id key : EO.declared_target =
    { target_ref = id
    ; binding = binding key
    ; credential = EO.Credential_resolved (Secret.of_string key)
    ; body_timeout_s = Some body_timeout_s
    ; model_declaration = EO.No_model_declaration
    }
  in

  match
    EO.load_resolver_snapshot
      ~catalog:
        (EO.Embedded_with_targets
           [ target "bound-primary" (key_for "primary-test-key")
           ; target "bound-successor" (key_for "successor-test-key")
           ])
      ()
  with
  | Ok snapshot -> f snapshot (binding (key_for "primary-test-key"))
  | Error _ -> fail "bound exact targets should resolve"
;;

let with_bound_anthropic ?headers ~base_url ~body_timeout_s f =
  let serving_constraint =
    match
      Serving_constraint.make
        ~source_kind:Serving_constraint.Declaration
        ~source_ref:"exact admission test boundary"
        ~checked_at_unix_s:1
        ~confidence:Serving_constraint.High
        ~accepted_through:8192
        ()
    with
    | Ok value -> value
    | Error _ -> fail "serving fixture should be valid"
  in
  let capabilities =
    { Capabilities.default_capabilities with
      max_context_tokens = Some 8192
    ; max_output_tokens = Some 1024
    ; supports_response_format_json = true
    ; supports_structured_output = true
    ; serving_constraint = Some serving_constraint
    }
  in
  let config =
    Provider_config.make
      ~kind:Provider_config.Anthropic
      ~provider_id:"deepseek-anthropic"
      ~model_id:"deepseek-v4-pro"
      ~base_url
      ~api_key:"anthropic-test-key"
      ?headers
      ~request_path:"/v1/messages"
      ~model_capabilities_override:capabilities
      ~max_concurrent_requests:1
      ()
  in
  let target : EO.declared_target =
    { target_ref = "bound-measured"
    ; binding = config
    ; credential =
        EO.Credential_resolved (Secret.of_string "anthropic-test-key")
    ; body_timeout_s = Some body_timeout_s
    ; model_declaration = EO.No_model_declaration
    }
  in

  match
    EO.load_resolver_snapshot
      ~catalog:(EO.Embedded_with_targets [ target ])
      ()
  with
  | Ok snapshot -> f snapshot config
  | Error (EO.Target_catalog_invalid { detail; _ }) ->
    failf "bound measured target rejected: %s" detail
  | Error (EO.Target_binding_missing { target_ref; component }) ->
    failf
      "bound measured target %s has no catalog %s"
      target_ref
      (match component with
       | EO.Target_provider -> "provider"
       | EO.Target_model -> "model")
  | Error (EO.Catalog_parse_failed { detail; _ }) ->
    failf "bound measured catalog invalid: %s" detail
  | Error _ -> fail "bound measured target should resolve"
;;

let admitted_target snapshot selector =
  match EO.admit_target_ref snapshot selector with
  | Error _ -> failf "target ref %s was not admitted" selector
  | Ok admitted -> admitted
;;

let test_direct_grok_4_7_admits_provider_schema () =
  let target_ref = "xai.xai-grok-4-7" in
  let api_key = "test-key" in
  let target : EO.declared_target =
    { target_ref
    ; binding =
        Provider_config.make
          ~kind:OpenAI_compat
          ~provider_id:"xai"
          ~model_id:"grok-4.7"
          ~base_url:"https://api.x.ai/v1"
          ~request_path:"/chat/completions"
          ~api_key
          ~reasoning_effort:Reasoning_effort.Low
          ()
    ; credential = EO.Credential_resolved (Secret.of_string api_key)
    ; body_timeout_s = Some fixture_body_timeout_s
    ; model_declaration = EO.No_model_declaration
    }
  in
  let snapshot =
    match EO.load_resolver_snapshot ~catalog:(EO.Embedded_with_targets [ target ]) () with
    | Ok snapshot -> snapshot
    | Error _ -> fail "direct Grok 4.7 should bind to the embedded catalog"
  in
  let selected =
    match EO.resolve_target (admitted_target snapshot target_ref) with
    | Ok selected -> selected
    | Error _ -> fail "direct Grok 4.7 should resolve"
  in
  let requirement = EO.make_output_requirement ~schema ~minimum_guarantee:EO.Provider_schema in
  match EO.admit ~target:selected ~messages:[ msg "Report the name." ] requirement with
  | Ok _ -> ()
  | Error error -> failf "direct Grok 4.7 should admit a native schema: %s" (EO.admission_error_reason error)
;;

let flow_candidate_as snapshot ~id ~target_ref =
  match
    EO.make_flow_candidate ~id ~admitted_target:(admitted_target snapshot target_ref)
  with
  | Ok candidate -> candidate
  | Error EO.Blank_flow_candidate_id -> fail "fixture candidate id was blank"
;;

let flow_candidate snapshot id = flow_candidate_as snapshot ~id ~target_ref:id

let snapshot_candidates
      ?(messages = [ msg "return one exact object" ])
      ?(requirement =
        EO.make_output_requirement ~schema ~minimum_guarantee:EO.Json_syntax)
      candidates
  =
  match candidates with
  | [] -> fail "flow fixture must be nonempty"
  | first :: rest -> EO.snapshot_flow ~first ~rest ~messages requirement
;;

let frozen_candidates ?messages ?requirement candidates =
  match snapshot_candidates ?messages ?requirement candidates with
  | Ok ready -> ready
  | Error _ -> fail "flow fixture did not admit"
;;

let frozen_flow ?messages snapshot ids =
  List.map (flow_candidate snapshot) ids |> frozen_candidates ?messages
;;

let start_flow ready =
  match EO.start_flow ~admission_class:Llm_provider.Admission_class.Standard ready with
  | Ok flow -> flow
  | Error (EO.Flow_id_generation_failed detail) ->
    failf "flow identity allocation failed: %s" detail
;;

let contains ~affix text =
  let affix_length = String.length affix in
  let text_length = String.length text in
  let rec from index =
    index + affix_length <= text_length
    && (String.equal (String.sub text index affix_length) affix || from (index + 1))
  in
  from 0
;;

(* The terminal-error renderer is checked where a real flow produced the
   error, so the payload it prints is the one AGENT_CORE actually carried. *)
let check_rendered label ~affixes (error : string EO.flow_execution_error) =
  let rendered =
    EO.flow_execution_error_to_string
      ~callback_error_to_string:Fun.id
      ~raw_response_to_string:EO.raw_response_sha256_to_string
      error
  in
  List.iter
    (fun affix ->
       check bool (Printf.sprintf "%s renders %S in %S" label affix rendered) true
         (contains ~affix rendered))
    affixes
;;

let fresh_port () =
  let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt socket Unix.SO_REUSEADDR true;
  Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname socket with
    | Unix.ADDR_INET (_, port) -> port
    | _ -> fail "loopback socket did not expose a TCP port"
  in
  Unix.close socket;
  port
;;

let openai_response ?(input=1) ?(output=1) content =
  let encoded_content = Yojson.Safe.to_string (`String content) in
  Printf.sprintf
    {|{"id":"resp-flow","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":%s},"finish_reason":"stop"}],"usage":{"prompt_tokens":%d,"completion_tokens":%d,"total_tokens":%d}}|}
    encoded_content input output (input + output)
;;

let tool_response =
  {|{"id":"resp-tool","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call-1","type":"function","function":{"name":"forbidden","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
;;

(* The measured thinking-eats-content shape: the answer sits complete in the
   reasoning field while content is the empty string. *)
let missing_output_response =
  {|{"id":"resp-missing","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":"","reasoning_content":"{\"name\":\"answer-routed-into-reasoning\"}"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
;;

module Stalling_response_body = struct
  type t = { mutable pending : string option }

  let read_methods = []

  let single_read t dst =
    match t.pending with
    | Some bytes ->
      t.pending <- None;
      let len = min (String.length bytes) (Cstruct.length dst) in
      Cstruct.blit_from_string bytes 0 dst 0 len;
      if len < String.length bytes
      then t.pending <- Some (String.sub bytes len (String.length bytes - len));
      len
    | None -> Eio.Fiber.await_cancel ()
  ;;
end

let stalling_response_body bytes =
  Eio.Resource.T
    ( { Stalling_response_body.pending = Some bytes }
    , Eio.Flow.Pi.source (module Stalling_response_body) )
;;

let with_server
      ?on_request_before_reply
      ?response_delay_s
      ?(status = `OK)
      ?first_response
      ?(first_response_headers = [])
      ?first_stalled_response
      ?(abort_completion = false)
      ~response
      f
  =
  let completion_posts = Atomic.make 0 in
  let result =
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    let port = fresh_port () in
    let handler _conn _request body =
      ignore (Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) : string);
      let post_index = Atomic.fetch_and_add completion_posts 1 in
      Option.iter (fun hook -> hook ()) on_request_before_reply;
      if abort_completion then raise Exit;
      Option.iter (Eio.Time.sleep clock) response_delay_s;
      match first_stalled_response, post_index with
      | Some (response_status, first_bytes), 0 ->
        Cohttp_eio.Server.respond
          ~status:response_status
          ~body:(stalling_response_body first_bytes)
          ()
      | Some _, _ | None, _ ->
        let response_status, response_body, response_headers =
          match first_response, post_index with
          | Some (first_status, first_body), 0 ->
            first_status, first_body, first_response_headers
          | Some _, _ | None, _ -> status, response, []
        in
        Cohttp_eio.Server.respond_string
          ~headers:(Cohttp.Header.of_list response_headers)
          ~status:response_status
          ~body:response_body
          ()
    in
    let socket =
      Eio.Net.listen
        net
        ~sw
        ~backlog:8
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let server = Cohttp_eio.Server.make ~callback:handler () in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    f ~sw ~net ~clock ~base_url:(Printf.sprintf "http://127.0.0.1:%d" port)
  in
  result, Atomic.get completion_posts
;;

(* Send an informational response while the first request is still awaiting
   its final response, then [final_body] as that response. A later connection
   can answer a successor if the flow incorrectly advances. *)
let with_interim_server ~status_line ~final_body f =
  let posts = Atomic.make 0 in
  let result =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
    let port = fresh_port () in
    let socket = Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
    let read_request reader =
      ignore (Eio.Buf_read.line reader : string);
      let rec headers length =
        let line = String.trim (Eio.Buf_read.line reader) in
        if String.equal line "" then length
        else
          let length = match String.index_opt line ':' with
            | Some index when
                String.lowercase_ascii (String.sub line 0 index) = "content-length" ->
              int_of_string (String.trim (String.sub line (index + 1) (String.length line - index - 1)))
            | None | Some _ -> length in
          headers length in
      ignore (Eio.Buf_read.take (headers 0) reader : string)
    in
    let handle flow _ =
      try
        let reader = Eio.Buf_read.of_flow ~max_size:max_int flow in
        read_request reader;
        let index = Atomic.fetch_and_add posts 1 in
        if index = 0 then (
          Eio.Flow.copy_string ("HTTP/1.1 " ^ status_line ^ "\r\n\r\n") flow;
          Eio.Time.sleep clock 0.25);
        Eio.Flow.copy_string
          (Printf.sprintf "HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
             (String.length final_body) final_body) flow
      with End_of_file | Eio.Io _ | Unix.Unix_error _ -> ()
    in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      while true do Eio.Net.accept_fork socket ~sw ~on_error:(fun _ -> ()) handle done);
    f ~net ~clock ~base_url:(Printf.sprintf "http://127.0.0.1:%d" port)
  in
  result, Atomic.get posts
;;

type measurement_reply =
  | Measurement_tokens of int
  | Measurement_invalid_response
  | Measurement_transport_failure

type post_counts =
  { measurement_posts : int
  ; generation_posts : int
  ; journal_posts : int
  ; measurement_bodies : string list
  ; generation_bodies : string list
  }

let rec atomic_prepend target value =
  let current = Atomic.get target in
  if not (Atomic.compare_and_set target current (value :: current))
  then atomic_prepend target value
;;

let with_counted_server ?measurement_delay_s ?(check_request = fun _ _ -> ())
    ~measurement_reply ~response f =
  let measurement_posts = Atomic.make 0 in
  let generation_posts = Atomic.make 0 in
  let journal_posts = Atomic.make 0 in
  let measurement_bodies = Atomic.make [] in
  let generation_bodies = Atomic.make [] in
  let result =
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    let port = fresh_port () in
    let handler _conn request body =
      let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
      check_request request request_body;
      let path = Uri.path (Cohttp.Request.uri request) in
      match path with
      | path
        when String.equal path "/v1/messages/count_tokens"
             || String.ends_with ~suffix:":countTokens" path ->
        Atomic.incr measurement_posts;
        atomic_prepend measurement_bodies request_body;
        Option.iter (Eio.Time.sleep clock) measurement_delay_s;
        (match measurement_reply with
         | Measurement_tokens input_tokens ->
           let body =
             if String.ends_with ~suffix:":countTokens" path
             then Printf.sprintf {|{"totalTokens":%d}|} input_tokens
             else Printf.sprintf {|{"input_tokens":%d}|} input_tokens
           in
           Cohttp_eio.Server.respond_string ~status:`OK ~body ()
         | Measurement_invalid_response ->
           Cohttp_eio.Server.respond_string ~status:`OK ~body:{|{"wrong":true}|} ()
         | Measurement_transport_failure ->
           Cohttp_eio.Server.respond_string
             ~status:`Internal_server_error
             ~body:{|{"error":"measurement failed"}|}
             ())
      | "/journal" ->
        Atomic.incr journal_posts;
        Cohttp_eio.Server.respond_string ~status:`OK ~body:{|{"stored":true}|} ()
      | _ ->
        Atomic.incr generation_posts;
        atomic_prepend generation_bodies request_body;
        Cohttp_eio.Server.respond_string ~status:`OK ~body:response ()
    in
    let socket =
      Eio.Net.listen
        net
        ~sw
        ~backlog:8
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let server = Cohttp_eio.Server.make ~callback:handler () in
    Eio.Fiber.fork_daemon ~sw (fun () ->
      Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    f ~sw ~net ~clock ~base_url:(Printf.sprintf "http://127.0.0.1:%d" port)
  in
  ( result
  , { measurement_posts = Atomic.get measurement_posts
    ; generation_posts = Atomic.get generation_posts
    ; journal_posts = Atomic.get journal_posts
    ; measurement_bodies = List.rev (Atomic.get measurement_bodies)
    ; generation_bodies = List.rev (Atomic.get generation_bodies)
    } )
;;

let candidate_id (candidate : EO.flow_attempt_receipt) =
  candidate.visit.identity.candidate_id
;;

let flow_failure_id = function
  | EO.Flow_candidate_rejected rejection ->
    (EO.candidate_rejection_identity rejection).candidate_id
  | EO.Flow_candidate_execution_failed { candidate; _ } -> candidate_id candidate
;;

let flow_advance_failure_id = function
  | EO.Flow_advance_candidate_rejected rejection ->
    (EO.candidate_rejection_identity rejection).candidate_id
  | EO.Flow_advance_execution_failed { candidate; _ } ->
    candidate.visit.identity.candidate_id
;;

let flow_execution_failure = function
  | EO.Flow_candidate_execution_failed { candidate; cause; _ } -> candidate, cause
  | EO.Flow_candidate_rejected _ ->
    fail "expected an execution failure, got a pre-dispatch failure"
;;

let attempt_for evidence id =
  match
    List.find_opt
      (fun (attempt : EO.flow_attempt_snapshot) ->
         String.equal attempt.visit.identity.candidate_id id)
      evidence.EO.attempts
  with
  | Some attempt -> attempt
  | None -> failf "missing attempt evidence for %s" id
;;

type no_semantic_rejection = |

let accepting_test_validator success
  : (EO.flow_success, no_semantic_rejection) EO.semantic_verdict
  =
  EO.Accept success
;;

let transport_test_result
      (result :
        ( (EO.flow_success, no_semantic_rejection) EO.validated_flow_success
          , ('callback_error, no_semantic_rejection) EO.validated_flow_error )
          result)
  : (EO.flow_success, 'callback_error EO.flow_execution_error) result
  =
  match result with
  | Ok success -> Ok success.transport_success
  | Error (EO.Flow_execution_terminal { cause; _ }) -> Error cause
  | Error (EO.Flow_semantic_candidates_exhausted _) -> .
;;

let execute_with_accepting_test_validator
      ~net
      ~clock
      ~before_measurement_dispatch
      ~on_measurement_terminal
      ~before_dispatch
      ~before_advance
      flow
  =
  EO.execute_flow_once
    ~net
    ~clock
    ~before_measurement_dispatch
    ~on_measurement_terminal
    ~before_dispatch
    ~before_advance
    ~validate:accepting_test_validator
    flow
  |> transport_test_result
;;

let execute_ok ~net ~clock flow =
  execute_with_accepting_test_validator
    ~net
    ~clock
    ~on_measurement_terminal:(fun _ -> Ok ())
    ~before_measurement_dispatch:(fun _ -> Ok ())
    ~before_dispatch:(fun _ -> Ok ())
    ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
    flow
;;

let execute_with_validator ~net ~clock ~before_advance ~validate flow =
  EO.execute_flow_once
    ~net
    ~clock
    ~on_measurement_terminal:(fun _ -> Ok ())
    ~before_measurement_dispatch:(fun _ -> Ok ())
    ~before_dispatch:(fun _ -> Ok ())
    ~before_advance
    ~validate
    flow
;;

let semantic_rejection_candidate_id (rejection : _ EO.semantic_rejection_receipt) =
  rejection.EO.transport_success |> EO.flow_success_candidate |> candidate_id
;;

let candidate_ids identities =
  List.map
    (fun (identity : EO.flow_candidate_identity) -> identity.candidate_id)
    identities
;;

let flow_snapshot_evidence ready = EO.flow_attempt_evidence (start_flow ready)

let flow_snapshot_ids ready =
  flow_snapshot_evidence ready
  |> fun evidence -> candidate_ids evidence.declared_candidate_snapshot
;;

let test_snapshot_defers_admission_and_allocates_nonshared_current_attempts () =
  let (before_a, before_b, result_a, result_b), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let entry id native json = catalog_entry ~id ~base_url ~native ~json () in
    with_catalog
      [ entry "flow-good-a" true true
      ; entry "flow-rejected" false false
      ; entry "flow-good-b" true true
      ]
    @@ fun snapshot ->
    let candidates =
      List.map (flow_candidate snapshot) [ "flow-good-a"; "flow-rejected"; "flow-good-b" ]
    in
    let ready =
      match candidates with
      | first :: rest ->
        (match
           EO.snapshot_flow
             ~first
             ~rest
             ~messages:[ msg "freeze all" ]
             (EO.make_output_requirement ~schema ~minimum_guarantee:EO.Json_syntax)
         with
         | Ok ready -> ready
         | Error _ -> fail "valid flow topology should freeze")
      | [] -> assert false
    in
    let flow_a = start_flow ready in
    let flow_b = start_flow ready in
    let before_a = EO.flow_attempt_evidence flow_a in
    let before_b = EO.flow_attempt_evidence flow_b in
    check
      string
      "flow A handle and evidence share one identity"
      (EO.flow_id_to_string before_a.flow_id)
      (EO.flow_id_to_string (EO.flow_attempt_id flow_a));
    check
      string
      "flow B handle and evidence share one identity"
      (EO.flow_id_to_string before_b.flow_id)
      (EO.flow_id_to_string (EO.flow_attempt_id flow_b));
    before_a, before_b, execute_ok ~net ~clock flow_a, execute_ok ~net ~clock flow_b
  in
  check int "two independent current attempts make two POSTs" 2 posts;
  check
    bool
    "independent flow starts do not share outer identity"
    true
    (not
       (String.equal
          (EO.flow_id_to_string before_a.flow_id)
          (EO.flow_id_to_string before_b.flow_id)));
  List.iter
    (fun evidence ->
       check
         int
         "candidate snapshot is complete"
         3
         (List.length evidence.EO.declared_candidate_snapshot);
       check int "no admission is speculative" 0 (List.length evidence.admissions);
       check int "no attempt is speculative" 0 (List.length evidence.attempts);
       check
         int
         "candidate visit count starts at zero"
         0
         (EO.candidate_visit_count_to_int evidence.candidate_visit_count))
    [ before_a; before_b ];
  match result_a, result_b with
  | Ok success_a, Ok success_b ->
    List.iter
      (fun success ->
         let evidence = EO.flow_success_evidence success in
         check
           int
           "only current candidate is admitted"
           1
           (List.length evidence.EO.admissions);
         check
           int
           "only current candidate gets an attempt"
           1
           (List.length evidence.attempts);
         check
           int
           "candidate visit count advances once"
           1
           (EO.candidate_visit_count_to_int evidence.candidate_visit_count))
      [ success_a; success_b ];
    check
      bool
      "separate flows do not share call identity"
      true
      (not
         (String.equal
            (EO.receipt_call_id (EO.flow_success_candidate success_a).receipt
             |> EO.call_id_to_string)
            (EO.receipt_call_id (EO.flow_success_candidate success_b).receipt
             |> EO.call_id_to_string)));
    List.iter
      (fun success ->
         let candidate = EO.flow_success_candidate success in
         let evidence = EO.flow_success_evidence success in
         check
           string
           "attempt visit remains bound to its outer flow"
           (EO.flow_id_to_string evidence.flow_id)
           (EO.flow_id_to_string candidate.visit.flow_id);
         check
           int
           "current candidate visit ordinal is one"
           1
           (EO.flow_visit_ordinal_to_int candidate.visit.ordinal))
      [ success_a; success_b ]
  | Ok _, Error _ | Error _, Ok _ | Error _, Error _ ->
    fail "independent current candidates did not both succeed"
;;

let test_later_missing_credential_does_not_block_current_success () =
  let (result, advances), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"current-good" ~base_url ~native:true ~json:true ()
      ; catalog_entry
          ~requires_api_key:true
          ~id:"later-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "current-good"; "later-missing" ]))
    in
    result, !advances
  in
  check int "only the current candidate posts" 1 posts;
  check int "unvisited missing credential does not advance" 0 advances;
  match result with
  | Ok success ->
    check
      string
      "current candidate succeeds"
      "current-good"
      (candidate_id (EO.flow_success_candidate success));
    check
      int
      "full candidate snapshot remains frozen"
      2
      (List.length (EO.flow_success_evidence success).declared_candidate_snapshot);
    check
      int
      "only current admission is recorded"
      1
      (List.length (EO.flow_success_evidence success).admissions);
    check
      int
      "only current attempt is allocated"
      1
      (List.length (EO.flow_success_evidence success).attempts);
    check
      int
      "only current candidate is visited"
      1
      (EO.candidate_visit_count_to_int
         (EO.flow_success_evidence success).candidate_visit_count)
  | Error _ -> fail "later missing credential blocked the current candidate"
;;

let test_json_syntax_requests_json_mode_when_the_target_can_enforce_it () =
  let (result, advances), posts =
    with_counted_server
      ~measurement_reply:(Measurement_tokens 1)
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [ catalog_entry ~id:"text-json" ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "text-json" ]))
    in
    result, !advances
  in
  check int "prompt-only syntax skips measurement" 0 posts.measurement_posts;
  check int "prompt-only syntax posts exactly once" 1 posts.generation_posts;
  check int "successful prompt-only syntax does not advance" 0 advances;
  let request =
    match posts.generation_bodies with
    | [ body ] -> Yojson.Safe.from_string body
    | _ -> fail "prompt-only syntax did not retain its single generation body"
  in
  (match request with
   | `Assoc fields ->
     (* Escalation contract (2026-08-29): a json-mode-capable target gets the
        provider-native syntax fence — the caller's stated requirement is
        exactly "valid JSON", so enforcing it at the provider is not the
        schema escalation the old pin forbade. glm-5-turbo failed the
        librarian lane's JSON on 63 of 67 live runs while this tier sat
        unreachable. *)
     (match List.assoc_opt "response_format" fields with
      | Some (`Assoc format_fields) ->
        check
          bool
          "json-mode-capable target gets response_format json_object"
          true
          (List.assoc_opt "type" format_fields = Some (`String "json_object"))
      | Some _ -> fail "response_format was not an object"
      | None ->
        fail "json-mode-capable target did not receive a response_format fence")
   | _ -> fail "prompt-only syntax request body was not an object");
  let messages = Yojson.Safe.Util.(request |> member "messages" |> to_list) in
  check int "strict JSON instruction is appended last" 2 (List.length messages);
  let instruction =
    match List.rev messages with
    | final :: _ -> Yojson.Safe.Util.(final |> member "content" |> to_string)
    | [] -> fail "text fallback request lost all messages"
  in
  check
    bool
    "final instruction requires a bare JSON value"
    true
    (String.starts_with
       ~prefix:
         "Return exactly one JSON value matching this JSON Schema. Do not use Markdown \
          code fences or include any explanation. JSON Schema:"
       instruction);
  match result with
  | Ok success ->
    check
      string
      "prompt-only syntax candidate serves the request"
      "text-json"
      (candidate_id (EO.flow_success_candidate success));
    check
      bool
      "strict text fallback returns parsed JSON"
      true
      ((EO.flow_success_output success).output = `Assoc [ "name", `String "accepted" ])
  | Error _ -> fail "valid JSON text fallback did not succeed"
;;

let test_json_syntax_stays_prompt_only_without_json_mode () =
  let (result, _advances), posts =
    with_counted_server
      ~measurement_reply:(Measurement_tokens 1)
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"text-only" ~base_url ~native:false ~json:false () ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "text-only" ]))
    in
    result, !advances
  in
  (match result with
   | Ok _ -> ()
   | Error _ -> fail "text-only target failed the accepting validator");
  let request =
    match posts.generation_bodies with
    | [ body ] -> Yojson.Safe.from_string body
    | _ -> fail "text-only syntax did not retain its single generation body"
  in
  match request with
  | `Assoc fields ->
    check
      bool
      "a target without JSON mode still gets no response_format field"
      false
      (List.mem_assoc "response_format" fields)
  | _ -> fail "text-only request body was not an object"
;;

let test_fenced_text_json_advances_to_frozen_successor () =
  let first_response =
    `OK, openai_response "```json\n{\"name\":\"must-not-be-cleaned\"}\n```"
  in
  let (result, observed_advance, advances), posts =
    with_server ~first_response ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"fenced-text" ~base_url ~native:false ~json:false ()
      ; catalog_entry ~id:"bare-text" ~base_url ~native:false ~json:false ()
      ]
    @@ fun snapshot ->
    let observed_advance = ref None in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next ->
          let candidate, failure = flow_execution_failure failed in
          observed_advance
          := Some
               ( candidate_id candidate
               , next.identity.candidate_id
               , failure.EO.cause
               , EO.receipt_phase failure.receipt
               , EO.receipt_dispatch_count failure.receipt );
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "fenced-text"; "bare-text" ]))
    in
    result, !observed_advance, !advances
  in
  check int "invalid then valid fallback performs two POSTs" 2 posts;
  check int "invalid fallback advances once" 1 advances;
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string "invalid fallback candidate" "fenced-text" failed;
     check string "frozen fallback successor" "bare-text" next;
     check bool "fenced text is invalid JSON" true (cause = EO.Invalid_json_output);
     check bool "invalid fallback receipt holds the response" true (phase = EO.Response_received);
     check int "invalid fallback preserves one POST" 1 dispatch_count
   | None -> fail "invalid fallback did not request its frozen successor");
  match result with
  | Ok success ->
    check
      string
      "bare JSON successor serves the request"
      "bare-text"
      (candidate_id (EO.flow_success_candidate success));
    (match (EO.flow_success_evidence success).advances with
     | [ advance ] ->
       check
         string
         "durable advance binds failed candidate"
         "fenced-text"
         (flow_advance_failure_id advance.failed);
       check
         string
         "durable advance binds declared successor"
         "bare-text"
         advance.next.identity.candidate_id
     | _ -> fail "successful fallback did not retain exactly one advance receipt");
    check
      bool
      "successor output is parsed without cleanup"
      true
      ((EO.flow_success_output success).output = `Assoc [ "name", `String "accepted" ])
  | Error _ -> fail "strict fallback did not advance to its frozen successor"
;;

(* The answer routed into reasoning with empty content used to terminate the
   lane. It is a property of the binding's output dialect, so the declared
   successor gets the request — the same shape as the fenced-JSON case. *)
let test_missing_output_advances_to_frozen_successor () =
  let first_response = `OK, missing_output_response in
  let (result, observed_advance, advances, frozen_endpoint), posts =
    with_server ~first_response ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"missing-text" ~base_url ~native:false ~json:false ()
      ; catalog_entry ~id:"present-text" ~base_url ~native:false ~json:false ()
      ]
      @@ fun snapshot ->
      let observed_advance = ref None in
      let advances = ref 0 in
      let result =
        execute_with_accepting_test_validator
          ~clock
          ~net
          ~on_measurement_terminal:(fun _ -> Ok ())
          ~before_measurement_dispatch:(fun _ -> Ok ())
          ~before_dispatch:(fun _ -> Ok ())
          ~before_advance:(fun ~failed ~next ->
            let candidate, failure = flow_execution_failure failed in
            observed_advance
            := Some
                 ( candidate_id candidate
                 , next.identity.candidate_id
                 , failure.EO.cause
                 , EO.receipt_phase failure.receipt
                 , EO.receipt_dispatch_count failure.receipt );
            incr advances;
            Ok ())
          (start_flow (frozen_flow snapshot [ "missing-text"; "present-text" ]))
      in
      result, !observed_advance, !advances, base_url ^ "/v1/chat/completions"
  in
  check int "missing then valid fallback performs two POSTs" 2 posts;
  check int "missing output fallback advances once" 1 advances;
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string "missing output fallback candidate" "missing-text" failed;
     check string "missing output frozen successor" "present-text" next;
     check bool "empty content with reasoning is missing output" true (cause = EO.Missing_output);
     (* The failure is raised when the response is normalized, before the
        receipt turns terminal — unlike fenced JSON, which fails at parse. *)
     check
       bool
       "missing output fails at response-received phase"
       true
       (phase = EO.Response_received);
     check int "missing output fallback preserves one POST" 1 dispatch_count
   | None -> fail "missing output did not request its frozen successor");
  match result with
  | Ok success ->
    check
      string
      "content-bearing successor serves the request"
      "present-text"
      (candidate_id (EO.flow_success_candidate success));
    (* Every list of the evidence reads in the order the flow walked: the
       failed candidate, then its successor. [attempts] used to read newest
       first while [admissions] and [advances] read oldest first (#38530). *)
    check
      (list string)
      "attempts are listed in the order the flow walked them"
      [ "missing-text"; "present-text" ]
      (List.map
         (fun (attempt : EO.flow_attempt_snapshot) -> attempt.visit.identity.candidate_id)
         (EO.flow_success_evidence success).attempts);
    List.iter (fun (attempt : EO.flow_attempt_snapshot) ->
      let receipt = attempt.receipt in
      let binding = EO.generation_receipt_snapshot_binding receipt in
      check string "each predecessor retains its frozen wire endpoint"
        frozen_endpoint binding.endpoint;
      check string "model identity is the original candidate's"
        (attempt.visit.identity.candidate_id ^ "-model") binding.model_id;
      check bool "each executed attempt has its own observed start" true
        (Option.is_some (EO.generation_receipt_snapshot_execution_started_at receipt));
      check bool "a returned failed or successful executor has an observed finish" true
        (Option.is_some (EO.generation_receipt_snapshot_execution_finished_at receipt)))
      (EO.flow_success_evidence success).attempts
  | Error _ -> fail "missing output did not advance to its frozen successor"
;;

(* The first candidate sends, returns no output and advances; the successor's
   bind fails before it sends. The error answers for the invocation that ended
   the flow, which sent nothing. The evidence answers for the walk, which did:
   a caller that reports what the walk sent reads the second (#38450). *)
let test_walk_dispatch_counts_a_candidate_that_advanced () =
  let first_response = `OK, missing_output_response in
  let result, posts =
    with_server ~first_response ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"sent-first" ~base_url ~native:false ~json:false ()
      ; catalog_entry ~id:"bind-refused" ~base_url ~native:false ~json:false ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun candidate ->
        if String.equal (candidate_id candidate) "bind-refused"
        then Error "bind-not-durable"
        else Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "sent-first"; "bind-refused" ]))
  in
  check int "only the first candidate sent" 1 posts;
  match result with
  | Error (EO.Flow_before_dispatch_callback_failed { candidate; evidence; _ } as terminal) ->
    check_rendered
      "before dispatch callback"
      ~affixes:
        [ "before_dispatch_callback_failed: slot=bind-refused"; "cause=bind-not-durable" ]
      terminal;
    check string "the flow ended on the successor" "bind-refused" (candidate_id candidate);
    check
      int
      "the candidate that ended the flow sent nothing"
      0
      (EO.receipt_dispatch_count candidate.receipt);
    check
      bool
      "the walk sent from its first candidate"
      true
      (EO.flow_evidence_generation_dispatch evidence = EO.Generation_dispatch_started)
  | Ok _ | Error _ -> fail "a refused successor bind did not end the flow"
;;

let test_provider_schema_still_requires_native_capability () =
  let requirement =
    EO.make_output_requirement ~schema ~minimum_guarantee:EO.Provider_schema
  in
  let (result, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"no-native-schema" ~base_url ~native:false ~json:false () ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_candidates ~requirement [ flow_candidate snapshot "no-native-schema" ])
    in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ ->
          fail "provider-schema rejection reached measurement terminal")
        ~before_measurement_dispatch:(fun _ ->
          fail "provider-schema rejection reached measurement dispatch")
        ~before_dispatch:(fun _ ->
          fail "provider-schema rejection reached generation dispatch")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          fail "single provider-schema rejection requested a successor")
        flow
    in
    result, EO.flow_attempt_evidence flow
  in
  check
    int
    "provider-schema rejection performs no measurement POST"
    0
    posts.measurement_posts;
  check
    int
    "provider-schema rejection performs no generation POST"
    0
    posts.generation_posts;
  check
    int
    "provider-schema rejection allocates no attempt"
    0
    (List.length evidence.attempts);
  match result with
  | Error (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence }) ->
    check
      bool
      "provider-schema rejection starts no outward dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Output_requirement_rejected -> ()
     | _ -> fail "provider-schema rejection lost its typed disposition");
    check
      string
      "provider-schema rejection keeps its original cause"
      "provider_schema_unavailable"
      (EO.candidate_rejection_reason rejection)
  | Ok _ | Error _ -> fail "missing native schema support was not rejected pre-dispatch"
;;

let test_missing_current_credential_advances_after_durable_settlement () =
  let (result, transitions, bound, next_visit), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"current-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"next-good" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let bound = ref [] in
    let next_visit = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          bound := candidate_id candidate :: !bound;
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            let identity = EO.candidate_rejection_identity rejection in
            (match EO.candidate_rejection_disposition rejection with
             | EO.Runtime_slot_unavailable -> ()
             | _ -> fail "missing credential lost its neutral slot disposition");
            check
              string
              "rejected current identity"
              "current-missing"
              identity.candidate_id;
            check
              int
              "selection rejection is first visit"
              1
              (EO.flow_visit_ordinal_to_int
                 (EO.candidate_rejection_visit rejection).ordinal);
            check
              string
              "rejection and successor share one outer flow"
              (EO.flow_id_to_string (EO.candidate_rejection_visit rejection).flow_id)
              (EO.flow_id_to_string next.flow_id);
            check
              int
              "successor visit is second"
              2
              (EO.flow_visit_ordinal_to_int next.ordinal);
            next_visit := Some next;
            transitions
            := (identity.candidate_id, next.identity.candidate_id) :: !transitions;
            Ok ()
          | EO.Flow_candidate_execution_failed _ ->
            fail "missing credential became an execution failure")
        (start_flow (frozen_flow snapshot [ "current-missing"; "next-good" ]))
    in
    result, List.rev !transitions, List.rev !bound, !next_visit
  in
  check int "only resolved successor posts" 1 posts;
  check
    (list (pair string string))
    "selection rejection advances to predetermined successor"
    [ "current-missing", "next-good" ]
    transitions;
  check (list string) "only successor reaches before_dispatch" [ "next-good" ] bound;
  match result with
  | Ok success ->
    check
      string
      "resolved successor succeeds"
      "next-good"
      (candidate_id (EO.flow_success_candidate success));
    check
      int
      "both candidate outcomes remain ordered"
      2
      (List.length (EO.flow_success_evidence success).admissions);
    check
      int
      "only successor gets an attempt"
      1
      (List.length (EO.flow_success_evidence success).attempts);
    (match next_visit with
     | Some next ->
       check
         string
         "settled successor visit becomes the successful attempt visit"
         (EO.flow_id_to_string next.flow_id)
         (EO.flow_id_to_string (EO.flow_success_candidate success).visit.flow_id);
       check
         int
         "settled successor ordinal is retained by the attempt"
         (EO.flow_visit_ordinal_to_int next.ordinal)
         (EO.flow_visit_ordinal_to_int (EO.flow_success_candidate success).visit.ordinal);
       check
         string
         "settled successor identity is retained by the attempt"
         next.identity.candidate_id
         (EO.flow_success_candidate success).visit.identity.candidate_id
     | None -> fail "successful successor had no settled visit");
    check
      int
      "both candidates are visited"
      2
      (EO.candidate_visit_count_to_int
         (EO.flow_success_evidence success).candidate_visit_count)
  | Error _ -> fail "durably settled selection rejection did not reach successor"
;;

let test_read_failed_current_credential_advances_to_good_successor () =
  let (result, advances), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"read-failed-current"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"read-failed-successor" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next ->
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            (match EO.candidate_rejection_disposition rejection with
             | EO.Runtime_slot_unavailable -> ()
             | _ -> fail "read-failed credential lost its neutral slot disposition");
            advances
            := ( (EO.candidate_rejection_identity rejection).candidate_id
               , next.identity.candidate_id )
               :: !advances;
            Ok ()
          | EO.Flow_candidate_execution_failed _ ->
            fail "read-failed credential became an execution attempt")
        (start_flow
           (frozen_flow snapshot [ "read-failed-current"; "read-failed-successor" ]))
    in
    result, List.rev !advances
  in
  check int "only the read-failed successor posts" 1 posts;
  check
    (list (pair string string))
    "read-failed credential advances in frozen order"
    [ "read-failed-current", "read-failed-successor" ]
    advances;
  match result with
  | Ok success ->
    check
      string
      "read-failed successor succeeds"
      "read-failed-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "read-failed current candidate blocked its good successor"
;;

let test_credential_rejections_are_ordered_zero_dispatch_terminal () =
  let (result, transitions, evidence), posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"credential-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~requires_api_key:true
          ~id:"credential-invalid"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~requires_api_key:true
          ~id:"credential-read-failed"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "credential-missing"; "credential-invalid"; "credential-read-failed" ])
    in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          failf "credential rejection %s reached before_dispatch" (candidate_id candidate))
        ~before_advance:(fun ~failed ~next ->
          transitions
          := (flow_failure_id failed, next.identity.candidate_id) :: !transitions;
          Ok ())
        flow
    in
    result, List.rev !transitions, EO.flow_attempt_evidence flow
  in
  check int "credential rejections perform zero completion POSTs" 0 posts;
  check
    (list (pair string string))
    "credential rejection transitions remain ordered"
    [ "credential-missing", "credential-invalid"
    ; "credential-invalid", "credential-read-failed"
    ]
    transitions;
  check
    int
    "credential rejections fabricate no attempts"
    0
    (List.length evidence.attempts);
  check int "all credential outcomes remain ordered" 3 (List.length evidence.admissions);
  let check_rejection ~id ~visit ~reason_prefix rejection =
    check
      string
      "credential rejection identity"
      id
      (EO.candidate_rejection_identity rejection).candidate_id;
    check
      int
      "credential rejection visit is exact"
      visit
      (EO.flow_visit_ordinal_to_int (EO.candidate_rejection_visit rejection).ordinal);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Runtime_slot_unavailable -> ()
     | _ -> fail "credential rejection leaked a non-neutral disposition");
    let reason = EO.candidate_rejection_reason rejection in
    check
      bool
      "credential rejection reason keeps the typed credential kind"
      true
      (String.starts_with
         ~prefix:(reason_prefix ^ "(")
         reason);
    check bool "rejection reason has no newline" false (String.contains reason '\n');
    check
      bool
      "rejection reason has no carriage return"
      false
      (String.contains reason '\r')
  in
  (match evidence.admissions with
   | [ EO.Candidate_rejected missing
     ; EO.Candidate_rejected invalid
     ; EO.Candidate_rejected read_failed
     ] ->
     check_rejection
       ~id:"credential-missing" ~visit:1 ~reason_prefix:"missing_declared_target_credential" missing;
     check_rejection
       ~id:"credential-invalid" ~visit:2 ~reason_prefix:"missing_declared_target_credential" invalid;
     check_rejection
       ~id:"credential-read-failed"
       ~visit:3
       ~reason_prefix:"missing_declared_target_credential"
       read_failed;
     check
       string
       "declared-key credential reason contains identity, never the credential value"
       "missing_declared_target_credential(target_ref=\"credential-invalid\" \
        provider_id=\"credential-invalid\")"
       (EO.candidate_rejection_reason invalid)
   | _ -> fail "credential evidence did not retain three typed rejections");
  match result with
  | Error
      (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence })
    ->
    check
      bool
      "candidate exhaustion starts no outward dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    check
      string
      "last rejected candidate is terminal"
      "credential-read-failed"
      (EO.candidate_rejection_identity rejection).candidate_id;
    check int "terminal retains zero attempts" 0 (List.length terminal_evidence.attempts);
    check
      int
      "terminal candidate visit count is exact"
      3
      (EO.candidate_visit_count_to_int terminal_evidence.candidate_visit_count)
  | Ok _ | Error _ -> fail "credential exhaustion lost its typed terminal rejection"
;;

let test_unmeasured_constraint_advances_only_after_durable_settlement () =
  let (result, transitions, bound), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~id:"constrained-exact"
          ~base_url
          ~native:true
          ~json:true
          ~serving_constraint:true
          ()
      ; catalog_entry ~id:"unconstrained-exact" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let ready = frozen_flow snapshot [ "constrained-exact"; "unconstrained-exact" ] in
    let transitions = ref [] in
    let bound = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          bound := candidate_id candidate :: !bound;
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            let identity = EO.candidate_rejection_identity rejection in
            let accepted_through_tokens, rejected_from_tokens =
              match EO.candidate_rejection_disposition rejection with
              | EO.Input_capacity
                  (EO.Token_measurement_required
                     { accepted_through_tokens; rejected_from_tokens }) ->
                accepted_through_tokens, rejected_from_tokens
              | _ -> fail "capacity rejection lost its neutral disposition"
            in
            check
              string
              "settled rejected identity"
              "constrained-exact"
              identity.candidate_id;
            check int "settled constraint remains exact" 524298 accepted_through_tokens;
            check
              (option int)
              "settled rejected boundary remains exact"
              (Some 524299)
              rejected_from_tokens;
            check
              string
              "candidate rejection and successor share one flow"
              (EO.flow_id_to_string (EO.candidate_rejection_visit rejection).flow_id)
              (EO.flow_id_to_string next.flow_id);
            check
              bool
              "unsupported measurement starts no measurement wire"
              true
              (EO.candidate_rejection_measurement_dispatch_fact rejection
               = EO.No_measurement_dispatch);
            check
              bool
              "unsupported measurement remains typed"
              true
              (EO.candidate_rejection_measurement_outcome rejection
               = EO.Measurement_unsupported);
            transitions
            := (identity.candidate_id, next.identity.candidate_id) :: !transitions;
            Ok ()
          | _ -> fail "capacity rejection lost its typed durable transition")
        (start_flow ready)
    in
    result, List.rev !transitions, List.rev !bound
  in
  check int "only the admitted successor posts" 1 posts;
  check
    (list (pair string string))
    "capacity transition is explicit"
    [ "constrained-exact", "unconstrained-exact" ]
    transitions;
  check
    (list string)
    "only the admitted successor reaches before_dispatch"
    [ "unconstrained-exact" ]
    bound;
  match result with
  | Ok success ->
    check
      string
      "admitted successor succeeds"
      "unconstrained-exact"
      (candidate_id (EO.flow_success_candidate success));
    let evidence = EO.flow_success_evidence success in
    check int "only reached candidates are admitted" 2 (List.length evidence.admissions);
    check
      int
      "candidate visit count preserves ordered progress"
      2
      (EO.candidate_visit_count_to_int evidence.candidate_visit_count)
  | Error _ -> fail "durably settled admission rejection did not reach its successor"
;;

let test_request_body_projection_is_exact_and_credential_free () =
  let id = "body-projection" in
  let base_url = "https://projection.invalid" in
  let requires_api_key = true in
  let requirement =
    EO.make_output_requirement ~schema ~minimum_guarantee:EO.Provider_schema
  in
  let messages = [ msg "measure the exact provider request body" ] in
  let project () =
    with_catalog
      [ catalog_entry ~requires_api_key ~id ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let target = admitted_target snapshot id in
    let projection =
      match EO.project_request_body ~target ~messages requirement with
      | Ok projection -> projection
      | Error _ -> fail "credential-free body projection was rejected"
    in
    (match EO.resolve_target target with
     | Error _ -> ()
     | Ok _ -> fail "fixture did not retain its missing credential");
    projection
  in
  let projection = project () in
  check bool "body projection is finite" true (projection.actual_bytes > 0);
  check int "the projection is the same bytes on every read" projection.actual_bytes (project ()).actual_bytes
;;

let test_measured_token_capacity_admits_and_rejects () =
  let large_input = String.make 65536 'x' in
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let cases =
    [ "low-token large-byte success", 2, `Success
    ; "token boundary rejection", 3, `Token_rejected
    ]
  in
  List.iter
    (fun (label, measured_tokens, expected) ->
       let (result, evidence), posts =
         with_counted_server
           ~measurement_reply:(Measurement_tokens measured_tokens)
           ~response
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         with_catalog
           [ catalog_entry
               ~kind:"anthropic"
               ~request_path:"/v1/messages"
               ~serving_constraint:true
               ~serving_accepted_through_tokens:2
               ~serving_rejected_from_tokens:3
               ~id:"measured-capacity"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow
             (frozen_flow ~messages:[ msg large_input ] snapshot [ "measured-capacity" ])
         in
         let result =
           execute_with_accepting_test_validator
             ~clock
             ~net
             ~on_measurement_terminal:(fun _ -> Ok ())
             ~before_measurement_dispatch:(fun _ -> Ok ())
             ~before_dispatch:(fun _ -> Ok ())
             ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
             flow
         in
         result, EO.flow_attempt_evidence flow
       in
       match expected, result with
       | `Success, Ok _ ->
         check int (label ^ " measurement dispatches") 1 posts.measurement_posts;
         check int (label ^ " generation dispatches") 1 posts.generation_posts;
         check int (label ^ " owns one attempt") 1 (List.length evidence.attempts);
         (match evidence.admissions with
          | [ EO.Candidate_admitted candidate ] ->
            check
              bool
              (label ^ " records measurement dispatch")
              true
              (candidate.measurement.dispatch = EO.Measurement_dispatch_started);
            check
              bool
              (label ^ " records successful measurement")
              true
              (candidate.measurement.outcome = EO.Measurement_succeeded)
          | _ -> fail (label ^ " lost admitted measurement evidence"))
       | `Token_rejected, Error (EO.Flow_candidates_exhausted { rejection; _ } as terminal)
         ->
         check_rendered
           label
           ~affixes:
             [ "candidates_exhausted: slot=measured-capacity"
             ; "capacity input rejected (input=3 accepted_through=2 rejected_from=3)"
             ]
           terminal;
         (match EO.candidate_rejection_disposition rejection with
          | EO.Input_capacity
              (EO.Token_capacity_rejected
                 (EO.Capacity_input_rejected
                    { input_tokens = 3
                    ; accepted_through_tokens = 2
                    ; rejected_from_tokens = 3
                    })) -> ()
          | _ -> fail (label ^ " lost its typed token-capacity rejection"));
         check int (label ^ " measurement dispatches") 1 posts.measurement_posts;
         check int (label ^ " generation dispatches") 0 posts.generation_posts;
         check
           bool
           (label ^ " records measurement dispatch")
           true
           (EO.candidate_rejection_measurement_dispatch_fact rejection
            = EO.Measurement_dispatch_started);
         check
           bool
           (label ^ " records successful measurement")
           true
           (EO.candidate_rejection_measurement_outcome rejection
            = EO.Measurement_succeeded);
         check int (label ^ " fabricates no attempt") 0 (List.length evidence.attempts)
       | `Success, Error _ -> fail (label ^ " did not admit")
       | `Token_rejected, Ok _ -> fail (label ^ " dispatched")
       | `Token_rejected, Error _ -> fail (label ^ " returned the wrong terminal error"))
    cases
;;

let test_measurement_receipt_codec_and_transition () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (intent, terminal), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-receipt-codec"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "measurement-receipt-codec" ]) in
    let intent = ref None in
    let terminal = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          intent := Some (EO.flow_measurement_receipt_snapshot measurement);
          Ok ())
        ~on_measurement_terminal:(fun measurement ->
          terminal := Some (EO.flow_measurement_receipt_snapshot measurement);
          Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        flow
    in
    (match result with
     | Ok _ -> ()
     | Error _ -> fail "measurement receipt codec fixture did not complete");
    let require_snapshot label = function
      | Some snapshot -> snapshot
      | None -> fail (label ^ " snapshot was not published")
    in
    require_snapshot "intent" !intent, require_snapshot "terminal" !terminal
  in
  check int "codec fixture measures once" 1 posts.measurement_posts;
  check int "codec fixture generates once" 1 posts.generation_posts;
  let decode label encoded =
    match EO.measurement_receipt_snapshot_of_string encoded with
    | Ok snapshot -> snapshot
    | Error error ->
      failf
        "%s decode failed: %s"
        label
        (EO.measurement_receipt_snapshot_decode_error_to_string error)
  in
  let intent_encoded = EO.measurement_receipt_snapshot_to_string intent in
  let terminal_encoded = EO.measurement_receipt_snapshot_to_string terminal in
  let decoded_intent = decode "intent" intent_encoded in
  let decoded_terminal = decode "terminal" terminal_encoded in
  check
    string
    "intent codec is canonical"
    intent_encoded
    (EO.measurement_receipt_snapshot_to_string decoded_intent);
  check
    string
    "terminal codec is canonical"
    terminal_encoded
    (EO.measurement_receipt_snapshot_to_string decoded_terminal);
  check
    string
    "operation identity survives durable round trip"
    (EO.measurement_operation_id_to_string (EO.measurement_receipt_operation_id intent))
    (EO.measurement_operation_id_to_string
       (EO.measurement_receipt_operation_id decoded_terminal));
  check
    string
    "catalog generation survives durable round trip"
    (EO.measurement_receipt_catalog_generation_fingerprint intent)
    (EO.measurement_receipt_catalog_generation_fingerprint decoded_terminal);
  check
    string
    "catalog evidence survives durable round trip"
    (EO.measurement_receipt_catalog_evidence_sha256 intent)
    (EO.measurement_receipt_catalog_evidence_sha256 decoded_terminal);
  check
    bool
    "first callback is dispatch intent"
    true
    (match EO.classify_measurement_receipt_transition ~previous:None ~incoming:intent with
     | EO.Measurement_dispatch_intent -> true
     | _ -> false);
  check
    bool
    "same dispatch intent is idempotent"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some intent)
         ~incoming:decoded_intent
     with
     | EO.Measurement_idempotent_replay -> true
     | _ -> false);
  check
    bool
    "terminal callback advances the same operation"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some decoded_intent)
         ~incoming:decoded_terminal
     with
     | EO.Measurement_terminal_advance -> true
     | _ -> false);
  check
    bool
    "same terminal evidence is idempotent"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some terminal)
         ~incoming:decoded_terminal
     with
     | EO.Measurement_idempotent_replay -> true
     | _ -> false);
  check
    bool
    "terminal to intent is a typed monotonicity conflict"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some terminal)
         ~incoming:intent
     with
     | EO.Measurement_transition_conflict
         (EO.Measurement_phase_regression
            { previous_phase = EO.Measurement_terminal
            ; incoming_phase = EO.Measurement_fence_committed
            }) -> true
     | _ -> false);
  let rewrite_field encoded name replacement =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields ->
      `Assoc
        (List.map
           (fun (field, value) ->
              if String.equal field name then field, replacement else field, value)
           fields)
      |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  let remove_field encoded name =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields ->
      `Assoc (List.filter (fun (field, _) -> not (String.equal field name)) fields)
      |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  let add_field encoded name value =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields -> `Assoc (fields @ [ name, value ]) |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  (match EO.measurement_receipt_snapshot_of_string "{" with
   | Error (EO.Measurement_receipt_snapshot_malformed_json _) -> ()
   | Ok _ | Error _ -> fail "malformed receipt did not fail typed decode");
  (match
     remove_field intent_encoded "catalog_evidence_sha256"
     |> EO.measurement_receipt_snapshot_of_string
   with
   | Error EO.Measurement_receipt_snapshot_invalid_fields -> ()
   | Ok _ | Error _ -> fail "missing receipt field did not fail exact schema");
  (match
     add_field intent_encoded "unexpected" (`Bool true)
     |> EO.measurement_receipt_snapshot_of_string
   with
   | Error EO.Measurement_receipt_snapshot_invalid_fields -> ()
   | Ok _ | Error _ -> fail "extra receipt field did not fail exact schema");
  let tampered = rewrite_field terminal_encoded "outcome" (`String "cancelled") in
  (match EO.measurement_receipt_snapshot_of_string tampered with
   | Error EO.Measurement_receipt_snapshot_integrity_mismatch -> ()
   | Ok _ | Error _ -> fail "tampered receipt did not fail integrity");
  let future = rewrite_field terminal_encoded "version" (`Int 2) in
  (match EO.measurement_receipt_snapshot_of_string future with
   | Error (EO.Measurement_receipt_snapshot_unsupported_version 2) -> ()
   | Ok _ | Error _ -> fail "future receipt version did not fail closed");
  check
    bool
    "terminal evidence cannot initialize a dispatch journal"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:None
         ~incoming:decoded_terminal
     with
     | EO.Measurement_transition_conflict
         (EO.Measurement_invalid_commit_phase EO.Measurement_terminal) -> true
     | _ -> false);
  let rewrite_with_integrity encoded name replacement =
    match Yojson.Safe.from_string encoded with
    | `Assoc fields ->
      let payload =
        fields
        |> List.filter (fun (field, _) -> not (String.equal field "integrity_sha256"))
        |> List.map (fun (field, value) ->
          if String.equal field name then field, replacement else field, value)
      in
      let integrity_sha256 =
        `Assoc payload
        |> Yojson.Safe.to_string
        |> Agent_core_sha256.digest_string
        |> Agent_core_sha256.to_hex
      in
      `Assoc (payload @ [ "integrity_sha256", `String integrity_sha256 ])
      |> Yojson.Safe.to_string
    | _ -> fail "encoded measurement receipt was not an object"
  in
  let inconsistent =
    rewrite_with_integrity terminal_encoded "phase" (`String "fence_committed")
  in
  (match EO.measurement_receipt_snapshot_of_string inconsistent with
   | Error (EO.Measurement_receipt_snapshot_invalid_field "receipt_state") -> ()
   | Ok _ | Error _ -> fail "internally inconsistent receipt did not fail closed");
  let other_operation =
    rewrite_with_integrity intent_encoded "operation_id" (`String "other-operation")
    |> decode "other operation"
  in
  check
    bool
    "operation mismatch is typed"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some intent)
         ~incoming:other_operation
     with
     | EO.Measurement_transition_conflict EO.Measurement_operation_mismatch -> true
     | _ -> false);
  let other_binding =
    rewrite_with_integrity
      intent_encoded
      "candidate_binding_sha256"
      (`String (String.make 64 'a'))
    |> decode "other binding"
  in
  check
    bool
    "operation binding mismatch is typed"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some intent)
         ~incoming:other_binding
     with
     | EO.Measurement_transition_conflict EO.Measurement_operation_binding_mismatch ->
       true
     | _ -> false);
  let check_catalog_binding_conflict label field replacement =
    let incoming =
      rewrite_with_integrity intent_encoded field (`String replacement) |> decode label
    in
    check
      bool
      label
      true
      (match
         EO.classify_measurement_receipt_transition ~previous:(Some intent) ~incoming
       with
       | EO.Measurement_transition_conflict EO.Measurement_operation_binding_mismatch ->
         true
       | _ -> false)
  in
  check_catalog_binding_conflict
    "catalog generation mismatch is binding conflict"
    "catalog_generation_fingerprint"
    (String.make 64 'b');
  check_catalog_binding_conflict
    "catalog evidence mismatch is binding conflict"
    "catalog_evidence_sha256"
    (String.make 64 'c');
  let wire_started =
    intent_encoded
    |> fun encoded ->
    rewrite_with_integrity encoded "phase" (`String "wire_started")
    |> fun encoded ->
    rewrite_with_integrity encoded "dispatch" (`String "dispatch_started")
    |> decode "wire started"
  in
  let no_dispatch_intent =
    rewrite_with_integrity intent_encoded "dispatch" (`String "no_dispatch")
    |> decode "no-dispatch fence"
  in
  let check_invalid_previous label previous expected_phase expected_dispatch =
    check
      bool
      label
      true
      (match
         EO.classify_measurement_receipt_transition
           ~previous:(Some previous)
           ~incoming:terminal
       with
       | EO.Measurement_transition_conflict
           (EO.Measurement_invalid_previous_boundary { phase; dispatch; outcome = None })
         -> phase = expected_phase && dispatch = expected_dispatch
       | _ -> false)
  in
  check_invalid_previous
    "wire-started previous boundary fails closed"
    wire_started
    EO.Measurement_wire_started
    EO.Measurement_dispatch_started;
  check_invalid_previous
    "no-dispatch fence previous boundary fails closed"
    no_dispatch_intent
    EO.Measurement_fence_committed
    EO.No_measurement_dispatch;
  check
    bool
    "wire-started incoming snapshot is not a durable commit"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some intent)
         ~incoming:wire_started
     with
     | EO.Measurement_transition_conflict
         (EO.Measurement_invalid_commit_phase EO.Measurement_wire_started) -> true
     | _ -> false);
  let conflicting_terminal =
    rewrite_with_integrity terminal_encoded "outcome" (`String "cancelled")
    |> decode "conflicting terminal"
  in
  check
    bool
    "terminal evidence conflict fails closed"
    true
    (match
       EO.classify_measurement_receipt_transition
         ~previous:(Some terminal)
         ~incoming:conflicting_terminal
     with
     | EO.Measurement_transition_conflict EO.Measurement_evidence_conflict -> true
     | _ -> false);
  let conflicting_intent =
    rewrite_with_integrity intent_encoded "dispatch" (`String "no_dispatch")
    |> decode "conflicting intent"
  in
  match
    EO.classify_measurement_receipt_transition
      ~previous:(Some intent)
      ~incoming:conflicting_intent
  with
  | EO.Measurement_transition_conflict EO.Measurement_evidence_conflict -> ()
  | _ -> fail "same-phase conflicting evidence was not typed"
;;

let test_measurement_fence_rejection_is_terminal_without_wire () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"unused\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (result, replay, evidence, intent_callbacks, terminal_callbacks, advances), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-fence-rejected"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~id:"measurement-fence-withheld"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "measurement-fence-rejected"; "measurement-fence-withheld" ])
    in
    let intent_callbacks = ref 0 in
    let terminal_callbacks = ref 0 in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun measurement ->
          incr terminal_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "terminal callback observes terminal receipt"
            true
            (snapshot.phase = EO.Measurement_terminal);
          Ok ())
        ~before_measurement_dispatch:(fun measurement ->
          incr intent_callbacks;
          let live = EO.flow_attempt_evidence flow in
          check
            int
            "measurement receipt is registered before fence"
            1
            (List.length live.measurements);
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "callback observes committed intent"
            true
            (snapshot.phase = EO.Measurement_fence_committed);
          check
            bool
            "callback never receives a no-dispatch claim"
            true
            (snapshot.dispatch = EO.Measurement_dispatch_unknown);
          Error "measurement-fence-not-durable")
        ~before_dispatch:(fun _ -> fail "fence rejection reached generation dispatch")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    ( result
    , execute_ok ~net ~clock flow
    , EO.flow_attempt_evidence flow
    , !intent_callbacks
    , !terminal_callbacks
    , !advances )
  in
  check int "fence rejection starts no measurement POST" 0 posts.measurement_posts;
  check int "fence rejection starts no generation POST" 0 posts.generation_posts;
  check
    int
    "fence rejection creates no generation attempt"
    0
    (List.length evidence.attempts);
  check int "intent callback runs once" 1 intent_callbacks;
  check int "terminal callback runs once" 1 terminal_callbacks;
  check int "fence callback failure cannot advance" 0 advances;
  let measurement =
    match evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "fence rejection lost its sole measurement receipt"
  in
  let snapshot = measurement in
  check
    bool
    "fence rejection terminalizes receipt"
    true
    (snapshot.phase = EO.Measurement_terminal);
  check
    bool
    "fence rejection records definitive zero dispatch"
    true
    (snapshot.dispatch = EO.No_measurement_dispatch);
  check
    (option bool)
    "fence rejection preserves typed outcome"
    (Some true)
    (Option.map (fun outcome -> outcome = EO.Measurement_fence_rejected) snapshot.outcome);
  check
    bool
    "measurement operation identity is nonempty"
    true
    (not (String.equal "" (EO.measurement_operation_id_to_string snapshot.operation_id)));
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "fence-rejected flow replayed");
  match result with
  | Error
      (EO.Flow_before_measurement_dispatch_callback_failed
         { measurement = failed
         ; cause = "measurement-fence-not-durable"
         ; evidence = terminal_evidence
         } as terminal) ->
    check_rendered
      "before measurement dispatch callback"
      ~affixes:
        [ "before_measurement_dispatch_callback_failed: slot="
        ; "cause=measurement-fence-not-durable"
        ; "; flow=["
        ]
      terminal;
    check
      string
      "terminal error retains the same operation"
      (EO.measurement_operation_id_to_string snapshot.operation_id)
      (EO.measurement_operation_id_to_string
         (EO.flow_measurement_receipt_snapshot failed).operation_id);
    check
      bool
      "fence rejection starts no generation dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch)
  | Ok _ | Error _ -> fail "fence rejection lost its typed terminal error"
;;

let test_measurement_fence_nested_http_does_not_mark_outer_dispatch () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (result, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-nested-journal"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "measurement-nested-journal" ]) in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          let before = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "durable callback starts from committed ambiguity"
            true
            (before.phase = EO.Measurement_fence_committed
             && before.dispatch = EO.Measurement_dispatch_unknown);
          (match
             Http_client.post_sync_once
               ~net
               ~url:(base_url ^ "/journal")
               ~headers:[ "content-type", "application/json" ]
               ~body:{|{"operation":"measurement-intent"}|}
               ()
           with
           | Error _ -> fail "nested journal HTTP failed"
           | Ok _ -> ());
          let during =
            match (EO.flow_attempt_evidence flow).measurements with
            | [ receipt ] -> receipt
            | _ -> fail "nested journal lost the outer measurement receipt"
          in
          check
            bool
            "nested journal HTTP cannot mark outer measurement dispatch"
            true
            (during.phase = EO.Measurement_fence_committed
             && during.dispatch = EO.Measurement_dispatch_unknown);
          Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        flow
    in
    result, EO.flow_attempt_evidence flow
  in
  check int "nested journal dispatches once" 1 posts.journal_posts;
  check int "outer measurement dispatches once" 1 posts.measurement_posts;
  check int "generation dispatches once" 1 posts.generation_posts;
  (match result with
   | Ok _ -> ()
   | Error _ -> fail "nested journal fixture did not complete");
  match evidence.measurements with
  | [ receipt ] ->
    check
      bool
      "outer measurement terminal records its own dispatch"
      true
      (receipt.phase = EO.Measurement_terminal
       && receipt.dispatch = EO.Measurement_dispatch_started
       && receipt.outcome = Some EO.Measurement_succeeded)
  | _ -> fail "nested journal fixture lost terminal measurement evidence"
;;

let test_measurement_terminal_callback_failure_blocks_generation () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"unused\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let (result, replay, evidence, terminal_callbacks, advances), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-terminal-rejected"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~id:"measurement-terminal-withheld"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "measurement-terminal-rejected"; "measurement-terminal-withheld" ])
    in
    let terminal_callbacks = ref 0 in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "intent callback receives committed ambiguity"
            true
            (snapshot.dispatch = EO.Measurement_dispatch_unknown);
          Ok ())
        ~on_measurement_terminal:(fun measurement ->
          incr terminal_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "terminal callback receives successful terminal outcome"
            true
            (snapshot.phase = EO.Measurement_terminal
             && snapshot.dispatch = EO.Measurement_dispatch_started
             && snapshot.outcome = Some EO.Measurement_succeeded);
          Error "measurement-terminal-not-durable")
        ~before_dispatch:(fun _ ->
          fail "terminal measurement callback failure allocated generation")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    ( result
    , execute_ok ~net ~clock flow
    , EO.flow_attempt_evidence flow
    , !terminal_callbacks
    , !advances )
  in
  check int "terminal callback failure still measures once" 1 posts.measurement_posts;
  check int "terminal callback failure generates nothing" 0 posts.generation_posts;
  check int "terminal callback runs once" 1 terminal_callbacks;
  check int "terminal callback failure cannot advance" 0 advances;
  check
    int
    "terminal callback failure creates no generation attempt"
    0
    (List.length evidence.attempts);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "terminal callback failure left flow replayable");
  match result with
  | Error
      (EO.Flow_measurement_terminal_callback_failed
         { measurement
         ; cause = "measurement-terminal-not-durable"
         ; evidence = terminal_evidence
         } as terminal) ->
    check_rendered
      "measurement terminal callback"
      ~affixes:
        [ "measurement_terminal_callback_failed: slot="
        ; "cause=measurement-terminal-not-durable"
        ]
      terminal;
    let snapshot = EO.flow_measurement_receipt_snapshot measurement in
    check
      bool
      "terminal callback error is generation-zero"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    check
      bool
      "terminal callback error retains terminal receipt"
      true
      (snapshot.phase = EO.Measurement_terminal)
  | Ok _ | Error _ -> fail "terminal callback failure lost its typed terminal error"
;;

let test_measurement_predispatch_failure_records_zero_dispatch () =
  let result, replay, evidence, intent_callbacks, terminal_callbacks =
    Eio_main.run
    @@ fun env ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"measurement-predispatch-failure"
          ~base_url:dead_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "measurement-predispatch-failure" ]) in
    let intent_callbacks = ref 0 in
    let terminal_callbacks = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun measurement ->
          incr intent_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "predispatch intent is committed"
            true
            (snapshot.phase = EO.Measurement_fence_committed);
          check
            bool
            "predispatch intent is ambiguous"
            true
            (snapshot.dispatch = EO.Measurement_dispatch_unknown);
          Ok ())
        ~on_measurement_terminal:(fun measurement ->
          incr terminal_callbacks;
          let snapshot = EO.flow_measurement_receipt_snapshot measurement in
          check
            bool
            "predispatch failure terminalizes definitive zero dispatch"
            true
            (snapshot.phase = EO.Measurement_terminal
             && snapshot.dispatch = EO.No_measurement_dispatch);
          Ok ())
        ~before_dispatch:(fun _ ->
          fail "predispatch measurement failure allocated generation")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          fail "final predispatch measurement failure requested successor advance")
        flow
    in
    ( result
    , execute_ok ~net ~clock flow
    , EO.flow_attempt_evidence flow
    , !intent_callbacks
    , !terminal_callbacks )
  in
  check int "predispatch intent callback runs once" 1 intent_callbacks;
  check int "predispatch terminal callback runs once" 1 terminal_callbacks;
  check
    int
    "predispatch failure creates no generation attempt"
    0
    (List.length evidence.attempts);
  let snapshot =
    match evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "predispatch failure lost its sole measurement receipt"
  in
  check
    bool
    "predispatch failure records definitive zero dispatch"
    true
    (snapshot.dispatch = EO.No_measurement_dispatch);
  check
    bool
    "predispatch failure retains transport outcome"
    true
    (snapshot.outcome = Some EO.Measurement_transport_failed);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "predispatch measurement failure replayed");
  match result with
  | Error (EO.Flow_candidates_exhausted _) -> ()
  | Ok _ | Error _ -> fail "predispatch measurement failure lost typed exhaustion"
;;

let test_measurement_cancellation_terminalizes_receipt () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"unused\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let run
        ~label
        ?measurement_delay_s
        ?(after_measurement_terminal = fun _ -> Ok ())
        before_measurement_dispatch
    =
    with_counted_server
      ?measurement_delay_s
      ~measurement_reply:(Measurement_tokens 1)
      ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:label
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~id:(label ^ "-successor")
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let successor = label ^ "-successor" in
    let flow = start_flow (frozen_flow snapshot [ label; successor ]) in
    let terminal_callbacks = ref 0 in
    let advances = ref 0 in
    let timed_out =
      try
        ignore
          (Eio.Time.with_timeout_exn clock 0.01 (fun () ->
             execute_with_accepting_test_validator
               ~clock
               ~net
               ~on_measurement_terminal:(fun measurement ->
                 incr terminal_callbacks;
                 let snapshot = EO.flow_measurement_receipt_snapshot measurement in
                 check
                   bool
                   "cancellation callback observes terminal receipt"
                   true
                   (snapshot.phase = EO.Measurement_terminal
                    && snapshot.outcome = Some EO.Measurement_cancelled);
                 after_measurement_terminal measurement)
               ~before_measurement_dispatch:(before_measurement_dispatch ~clock)
               ~before_dispatch:(fun _ ->
                 fail "measurement cancellation reached generation dispatch")
               ~before_advance:(fun ~failed:_ ~next:_ ->
                 incr advances;
                 Ok ())
               flow)
           : (EO.flow_success, _ EO.flow_execution_error) result);
        false
      with
      | Eio.Time.Timeout -> true
    in
    let replay = execute_ok ~net ~clock flow in
    timed_out, replay, EO.flow_attempt_evidence flow, !terminal_callbacks, !advances
  in
  let ( ( before_timed_out
        , before_replay
        , before_evidence
        , before_terminal_callbacks
        , before_advances )
      , before_posts )
    =
    run ~label:"measurement-cancel-before-fence" (fun ~clock _ ->
      Eio.Time.sleep clock 0.1;
      Ok ())
  in
  check bool "cancellation inside fence callback escapes" true before_timed_out;
  check int "pre-fence terminal callback runs once" 1 before_terminal_callbacks;
  check int "pre-fence cancellation does not advance" 0 before_advances;
  check
    int
    "pre-fence cancellation starts no measurement POST"
    0
    before_posts.measurement_posts;
  check
    int
    "pre-fence cancellation starts no generation POST"
    0
    before_posts.generation_posts;
  let before_snapshot =
    match before_evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "pre-fence cancellation lost its measurement receipt"
  in
  check
    bool
    "intent-callback cancellation terminalizes"
    true
    (before_snapshot.phase = EO.Measurement_terminal);
  check
    bool
    "intent-callback cancellation remains ambiguous"
    true
    (before_snapshot.dispatch = EO.Measurement_dispatch_unknown);
  check
    (option bool)
    "pre-fence cancellation records terminal outcome"
    (Some true)
    (Option.map
       (fun outcome -> outcome = EO.Measurement_cancelled)
       before_snapshot.outcome);
  (match before_replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "pre-fence cancelled flow replayed");
  let ( ( callback_error_timed_out
        , _
        , callback_error_evidence
        , callback_error_terminal_callbacks
        , _ )
      , callback_error_posts )
    =
    run
      ~label:"measurement-cancel-callback-error"
      ~after_measurement_terminal:(fun _ -> failwith "terminal callback ordinary failure")
      (fun ~clock _ ->
         Eio.Time.sleep clock 0.1;
         Ok ())
  in
  check
    bool
    "terminal callback exception cannot replace cancellation"
    true
    callback_error_timed_out;
  check
    int
    "failing terminal callback is attempted once"
    1
    callback_error_terminal_callbacks;
  check
    int
    "callback-error cancellation starts no measurement POST"
    0
    callback_error_posts.measurement_posts;
  (match callback_error_evidence.measurements with
   | [ { phase = EO.Measurement_terminal; outcome = Some EO.Measurement_cancelled; _ } ]
     -> ()
   | _ -> fail "callback-error cancellation lost terminal receipt evidence");
  let ( ( after_timed_out
        , after_replay
        , after_evidence
        , after_terminal_callbacks
        , after_advances )
      , after_posts )
    =
    run
      ~label:"measurement-cancel-after-fence"
      ~measurement_delay_s:0.1
      (fun ~clock:_ _ -> Ok ())
  in
  check bool "cancellation after fence escapes" true after_timed_out;
  check int "post-fence terminal callback runs once" 1 after_terminal_callbacks;
  check int "post-dispatch cancellation forbids successor" 0 after_advances;
  check
    int
    "post-fence cancellation reaches one measurement POST"
    1
    after_posts.measurement_posts;
  check
    int
    "post-fence cancellation starts no generation POST"
    0
    after_posts.generation_posts;
  check
    int
    "measurement cancellation creates no generation attempt"
    0
    (List.length after_evidence.attempts);
  let after_snapshot =
    match after_evidence.measurements with
    | [ measurement ] -> measurement
    | _ -> fail "post-fence cancellation lost its measurement receipt"
  in
  check
    bool
    "post-fence cancellation terminalizes"
    true
    (after_snapshot.phase = EO.Measurement_terminal);
  check
    bool
    "post-fence cancellation never claims zero dispatch"
    true
    (after_snapshot.dispatch = EO.Measurement_dispatch_started);
  check
    (option bool)
    "post-fence cancellation records terminal outcome"
    (Some true)
    (Option.map
       (fun outcome -> outcome = EO.Measurement_cancelled)
       after_snapshot.outcome);
  match after_replay with
  | Error (EO.Flow_attempt_already_started _) -> ()
  | Ok _ | Error _ -> fail "post-fence cancelled flow replayed"
;;

let test_predispatch_measurement_failure_advances_without_wire () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let (result, advances, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~serving_constraint:true
          ~id:"predispatch-measurement-failure"
          ~base_url:dead_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~id:"predispatch-measurement-successor"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow
        (frozen_flow
           snapshot
           [ "predispatch-measurement-failure"; "predispatch-measurement-successor" ])
    in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          check
            string
            "only the zero-dispatch successor reaches generation"
            "predispatch-measurement-successor"
            (candidate_id candidate);
          Ok ())
        ~before_advance:(fun ~failed ~next:_ ->
          incr advances;
          match failed with
          | EO.Flow_candidate_rejected rejection ->
            check
              bool
              "predispatch rejection records zero measurement dispatch"
              true
              (EO.candidate_rejection_measurement_dispatch_fact rejection
               = EO.No_measurement_dispatch);
            check
              bool
              "predispatch rejection preserves typed transport outcome"
              true
              (EO.candidate_rejection_measurement_outcome rejection
               = EO.Measurement_transport_failed);
            Ok ()
          | EO.Flow_candidate_execution_failed _ ->
            fail "predispatch measurement rejection became a generation failure")
        flow
    in
    result, !advances, EO.flow_attempt_evidence flow
  in
  check int "predispatch failure performs no measurement POST" 0 posts.measurement_posts;
  check int "predispatch failure advances once" 1 advances;
  check int "only successor generates" 1 posts.generation_posts;
  check int "only successor owns an attempt" 1 (List.length evidence.attempts);
  match result with
  | Ok success ->
    check
      string
      "predispatch failure reaches successor"
      "predispatch-measurement-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "predispatch zero-dispatch failure did not advance"
;;

(* A binding whose endpoint cannot be sent (port 0 passes the catalog's
   scheme and host check) is refused when its plan is frozen, not when its
   turn to dispatch comes: the walk hands the input on without allocating an
   attempt or calling [before_dispatch] for it. *)
let test_unsendable_endpoint_is_refused_before_an_attempt () =
  let (result, advances, evidence), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~id:"port-zero"
          ~base_url:"http://127.0.0.1:0"
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"port-zero-successor" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "port-zero"; "port-zero-successor" ]) in
    let advances = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          check
            string
            "only the successor reaches dispatch"
            "port-zero-successor"
            (candidate_id candidate);
          Ok ())
        ~before_advance:(fun ~failed ~next:_ ->
          (match failed with
           | EO.Flow_candidate_rejected rejection ->
             advances := EO.candidate_rejection_disposition rejection :: !advances
           | EO.Flow_candidate_execution_failed _ ->
             fail "an unsendable endpoint reached execution");
          Ok ())
        flow
    in
    result, List.rev !advances, EO.flow_attempt_evidence flow
  in
  check int "only the successor posts" 1 posts;
  check
    bool
    "the endpoint is refused as a request preparation failure"
    true
    (advances = [ EO.Request_preparation_failed ]);
  check int "only the successor owns an attempt" 1 (List.length evidence.attempts);
  match result with
  | Ok success ->
    check
      string
      "the successor answers"
      "port-zero-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the walk did not reach the successor"
;;

let test_postdispatch_measurement_failures_advance () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let cases =
    [ ( "measurement transport failure"
      , Measurement_transport_failure
      , EO.Measurement_transport_failed )
    ; ( "measurement invalid response"
      , Measurement_invalid_response
      , EO.Measurement_invalid_response )
    ]
  in
  List.iter
    (fun (label, measurement_reply, expected_outcome) ->
       let (result, replay, evidence, advances, terminal_callbacks), posts =
         with_counted_server ~measurement_reply ~response
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         with_catalog
           [ catalog_entry
               ~kind:"anthropic"
               ~request_path:"/v1/messages"
               ~serving_constraint:true
               ~id:"measured-failure"
               ~base_url
               ~native:true
               ~json:true
               ()
           ; catalog_entry
               ~kind:"anthropic"
               ~request_path:"/v1/messages"
               ~id:"measured-successor"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow (frozen_flow snapshot [ "measured-failure"; "measured-successor" ])
         in
         let advances = ref 0 in
         let terminal_callbacks = ref 0 in
         let result =
           execute_with_accepting_test_validator
             ~clock
             ~net
             ~on_measurement_terminal:(fun measurement ->
               incr terminal_callbacks;
               let snapshot = EO.flow_measurement_receipt_snapshot measurement in
               check
                 bool
                 (label ^ " terminal callback observes settled receipt")
                 true
                 (snapshot.phase = EO.Measurement_terminal
                  && snapshot.outcome = Some expected_outcome);
               Ok ())
             ~before_measurement_dispatch:(fun _ -> Ok ())
             ~before_dispatch:(fun candidate ->
               check
                 string
                 (label ^ " only the successor reaches generation")
                 "measured-successor"
                 (candidate_id candidate);
               Ok ())
             ~before_advance:(fun ~failed ~next:_ ->
               incr advances;
               match failed with
               | EO.Flow_candidate_rejected rejection ->
                 check
                   bool
                   (label ^ " records measurement wire")
                   true
                   (EO.candidate_rejection_measurement_dispatch_fact rejection
                    = EO.Measurement_dispatch_started);
                 check
                   bool
                   (label ^ " preserves typed outcome")
                   true
                   (EO.candidate_rejection_measurement_outcome rejection
                    = expected_outcome);
                 Ok ()
               | EO.Flow_candidate_execution_failed _ ->
                 failf "%s measurement rejection became a generation failure" label)
             flow
         in
         let replay = execute_ok ~net ~clock flow in
         result, replay, EO.flow_attempt_evidence flow, !advances, !terminal_callbacks
       in
       check int (label ^ " measurement posts") 1 posts.measurement_posts;
       check int (label ^ " successor advances") 1 advances;
       check int (label ^ " generation posts") 1 posts.generation_posts;
       check int (label ^ " terminal callback count") 1 terminal_callbacks;
       check
         int
         (label ^ " only the successor owns a generation attempt")
         1
         (List.length evidence.attempts);
       (match result with
        | Ok success ->
          check
            string
            (label ^ " reaches the successor")
            "measured-successor"
            (candidate_id (EO.flow_success_candidate success))
        | Error _ -> fail (label ^ " did not advance past the dispatched measurement"));
       match replay with
       | Error (EO.Flow_attempt_already_started _) -> ()
       | Ok _ | Error _ -> fail (label ^ " replayed a finished flow"))
    cases
;;

let test_exact_anthropic_frozen_artifact_parity () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"thinking-parity-model","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":1,"output_tokens":1}}|}
  in
  let successes, posts =
    with_counted_server
      ~check_request:(fun request body ->
        let open Yojson.Safe.Util in
        let thinking = Yojson.Safe.from_string body |> member "thinking" in
        match thinking with
        | `Assoc fields when List.mem_assoc "block_binding" fields ->
          let beta = Cohttp.Header.get (Cohttp.Request.headers request) "anthropic-beta" in
          check (option string) "frozen generation includes required beta"
            (Some "thinking-binding-controls-2026-08-01") beta
        | _ -> ())
      ~measurement_reply:(Measurement_tokens 1) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-parity-model"
          ~anthropic_thinking_control:"adaptive_between_tools"
          ~enable_thinking:true
          ~id:"thinking-unmeasured"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-parity-model"
          ~anthropic_thinking_control:"adaptive_between_tools"
          ~enable_thinking:true
          ~serving_constraint:true
          ~serving_accepted_through_tokens:10
          ~serving_rejected_from_tokens:11
          ~id:"thinking-measured"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-default-implicit-model"
          ~anthropic_thinking_control:"adaptive_default"
          ~id:"thinking-default-implicit"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-default-disabled-model"
          ~anthropic_thinking_control:"adaptive_default"
          ~enable_thinking:false
          ~id:"thinking-default-disabled"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~kind:"anthropic"
          ~request_path:"/v1/messages"
          ~model_id:"thinking-between-tools-model"
          ~anthropic_thinking_control:"adaptive_between_tools"
          ~enable_thinking:false
          ~id:"thinking-between-tools"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let execute id =
      let flow = start_flow (frozen_flow snapshot [ id ]) in
      match execute_ok ~net ~clock flow with
      | Error _ -> failf "%s did not execute" id
      | Ok success -> EO.flow_success_output success
    in
    let unmeasured = execute "thinking-unmeasured" in
    let measured = execute "thinking-measured" in
    let implicit = execute "thinking-default-implicit" in
    let disabled = execute "thinking-default-disabled" in
    let between_tools = execute "thinking-between-tools" in
    [ unmeasured; measured; implicit; disabled; between_tools ]
  in
  check int "exact artifact measures only constrained request" 1 posts.measurement_posts;
  check int "exact artifact generates all five requests" 5 posts.generation_posts;
  List.iter
    (fun (success : EO.success) ->
       match
         EO.receipt_phase success.receipt, EO.receipt_provider_trace success.receipt
       with
       | EO.Terminal, Some _ -> ()
       | _ -> fail "terminal generation receipt lost its late provider trace")
    successes;
  let unmeasured_body, measured_body, implicit_body, disabled_body, between_tools_body =
    match posts.generation_bodies with
    | [ unmeasured; measured; implicit; disabled; between_tools ] ->
      unmeasured, measured, implicit, disabled, between_tools
    | _ -> fail "frozen artifact fixture lost generation request bodies"
  in
  let measurement_body =
    match posts.measurement_bodies with
    | [ body ] -> body
    | _ -> fail "frozen artifact fixture lost measurement request body"
  in
  let measured_success : EO.success =
    match successes with
    | [ _; measured; _; _; _ ] -> measured
    | _ -> fail "frozen artifact fixture lost measured success"
  in
  check
    string
    "measured generation receipt binds the actual wire bytes"
    Agent_core_sha256.(to_hex (digest_string measured_body))
    (EO.receipt_request_body_sha256 measured_success.receipt);
  let unmeasured_json = Yojson.Safe.from_string unmeasured_body in
  let measured_json = Yojson.Safe.from_string measured_body in
  let implicit_json = Yojson.Safe.from_string implicit_body in
  let disabled_json = Yojson.Safe.from_string disabled_body in
  let measurement_json = Yojson.Safe.from_string measurement_body in
  let thinking json = Yojson.Safe.Util.member "thinking" json in
  check
    bool
    "catalog thinking control reaches actual generation bytes"
    true
    (thinking measured_json = `Assoc [
       "block_binding", `Assoc ["prefix_mismatch_behavior", `String "drop_block"];
       "type", `String "adaptive" ]);
  check
    bool
    "measured and unmeasured generation use the same frozen thinking control"
    true
    (thinking unmeasured_json = thinking measured_json);
  check
    bool
    "count request derives thinking from the frozen generation artifact"
    true
    (thinking measurement_json = `Assoc [ "type", `String "adaptive" ]);
  check
    bool
    "unset target thinking policy emits no thinking control"
    true
    (thinking implicit_json = `Null);
  check
    bool
    "explicit false target thinking policy emits disabled control"
    true
    (thinking disabled_json = `Assoc [ "type", `String "disabled" ]);
  check bool "frozen catalog preserves the between_tools policy" true
    (thinking (Yojson.Safe.from_string between_tools_body)
     = `Assoc [ "type", `String "between_tools" ]);
  check
    int
    "frozen output-token receipt reaches actual generation bytes"
    1024
    Yojson.Safe.Util.(measured_json |> member "max_tokens" |> to_int);
  let count_projection =
    match measured_json with
    | `Assoc fields ->
      `Assoc
        (List.filter
           (fun (name, _) ->
              not
                (List.mem
                   name
                   [ "max_tokens"; "stream"; "temperature"; "top_p"; "top_k" ]))
           fields
         |> List.map (function
           | "thinking", `Assoc fields -> "thinking", `Assoc (List.remove_assoc "block_binding" fields)
           | field -> field))
    | _ -> fail "Anthropic generation request must be a JSON object"
  in
  check
    bool
    "count body is the exact frozen generation projection"
    true
    (measurement_json = count_projection);
  check
    string
    "count body bytes are the exact frozen generation projection bytes"
    (Yojson.Safe.to_string count_projection)
    measurement_body
;;

let test_all_candidate_rejections_return_typed_zero_dispatch_terminal () =
  let (result, transitions, evidence), posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~serving_constraint:true
          ~id:"rejected-a"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~serving_constraint:true
          ~id:"rejected-b"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let flow = start_flow (frozen_flow snapshot [ "rejected-a"; "rejected-b" ]) in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          failf "rejected candidate %s reached before_dispatch" (candidate_id candidate))
        ~before_advance:(fun ~failed ~next ->
          transitions
          := (flow_failure_id failed, next.identity.candidate_id) :: !transitions;
          Ok ())
        flow
    in
    result, List.rev !transitions, EO.flow_attempt_evidence flow
  in
  check int "all-rejected flow performs zero completion POSTs" 0 posts;
  check
    (list (pair string string))
    "all-rejected flow settles the ordered transition"
    [ "rejected-a", "rejected-b" ]
    transitions;
  check int "all-rejected flow fabricates no attempts" 0 (List.length evidence.attempts);
  check int "all rejection evidence remains ordered" 2 (List.length evidence.admissions);
  (match evidence.admissions with
   | [ EO.Candidate_rejected first; EO.Candidate_rejected second ] ->
     check
       string
       "first retained rejection"
       "rejected-a"
       (EO.candidate_rejection_identity first).candidate_id;
     check
       int
       "first retained candidate count"
       1
       (EO.flow_visit_ordinal_to_int (EO.candidate_rejection_visit first).ordinal);
     check
       string
       "second retained rejection"
       "rejected-b"
       (EO.candidate_rejection_identity second).candidate_id;
     check
       int
       "second retained candidate count"
       2
       (EO.flow_visit_ordinal_to_int (EO.candidate_rejection_visit second).ordinal);
     List.iter
       (fun rejection ->
          check
            bool
            "retained rejection has no measurement wire"
            true
            (EO.candidate_rejection_measurement_dispatch_fact rejection
             = EO.No_measurement_dispatch))
       [ first; second ]
   | _ -> fail "flow evidence did not retain typed admission receipts");
  match result with
  | Error (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence }) ->
    check
      string
      "terminal rejected candidate"
      "rejected-b"
      (EO.candidate_rejection_identity rejection).candidate_id;
    (match EO.candidate_rejection_disposition rejection with
     | EO.Input_capacity _ -> ()
     | _ -> fail "terminal admission receipt lost its neutral capacity disposition");
    check int "terminal retains zero attempts" 0 (List.length terminal_evidence.attempts);
    check
      int
      "terminal candidate count is exact"
      2
      (EO.candidate_visit_count_to_int terminal_evidence.candidate_visit_count)
  | Ok _ | Error _ -> fail "all-rejected flow lost its typed terminal admission failure"
;;

exception Rejection_advance_committed_before_successor

let test_exception_after_durable_rejection_stops_before_successor () =
  let durable_path = Filename.temp_file "agent_core-rejection-advance-" ".json" in
  Fun.protect
    ~finally:(fun () -> Sys.remove durable_path)
    (fun () ->
       let (raised, replay, evidence, observed), posts =
         with_server ~response:(openai_response {|{"name":"must-not-dispatch"}|})
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         with_catalog
           [ catalog_entry
               ~requires_api_key:true
               ~id:"rejection-committed"
               ~base_url
               ~native:true
               ~json:true
               ()
           ; catalog_entry
               ~id:"rejection-withheld-successor"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow
             (frozen_flow
                snapshot
                [ "rejection-committed"; "rejection-withheld-successor" ])
         in
         let observed = ref None in
         let raised =
           try
             ignore
               (execute_with_accepting_test_validator
                  ~net
                  ~clock
                  ~on_measurement_terminal:(fun _ -> Ok ())
                  ~before_measurement_dispatch:(fun _ -> Ok ())
                  ~before_dispatch:(fun candidate ->
                    failf
                      "zero-dispatch rejection unexpectedly prepared %s"
                      (candidate_id candidate))
                  ~before_advance:(fun ~failed ~next ->
                    match failed with
                    | EO.Flow_candidate_rejected rejection ->
                      let failed_visit = EO.candidate_rejection_visit rejection in
                      let payload =
                        `Assoc
                          [ "flow_id", `String (EO.flow_id_to_string failed_visit.flow_id)
                          ; ( "failed_ordinal"
                            , `Int (EO.flow_visit_ordinal_to_int failed_visit.ordinal) )
                          ; ( "next_ordinal"
                            , `Int (EO.flow_visit_ordinal_to_int next.ordinal) )
                          ; ( "failed_candidate_id"
                            , `String failed_visit.identity.candidate_id )
                          ; "next_candidate_id", `String next.identity.candidate_id
                          ]
                      in
                      Out_channel.with_open_bin durable_path (fun channel ->
                        output_string channel (Yojson.Safe.to_string payload);
                        flush channel;
                        Unix.fsync (Unix.descr_of_out_channel channel));
                      observed := Some (failed_visit, next);
                      raise Rejection_advance_committed_before_successor
                    | EO.Flow_candidate_execution_failed _ ->
                      fail "credential rejection allocated an execution attempt")
                  flow
                : (EO.flow_success, unit EO.flow_execution_error) result);
             false
           with
           | Rejection_advance_committed_before_successor -> true
         in
         raised, execute_ok ~net ~clock flow, EO.flow_attempt_evidence flow, !observed
       in
       check bool "exception escaped after durable rejection settlement" true raised;
       check int "rejection and withheld successor dispatch nothing" 0 posts;
       check int "only rejected admission is recorded" 1 (List.length evidence.admissions);
       check int "rejection fabricates no attempt" 0 (List.length evidence.attempts);
       check
         int
         "only rejected candidate is visited"
         1
         (EO.candidate_visit_count_to_int evidence.candidate_visit_count);
       (match replay with
        | Error (EO.Flow_attempt_already_started _) -> ()
        | Ok _ | Error _ -> fail "rejection callback exception left flow replayable");
       (match observed with
        | Some (failed_visit, next) ->
          check
            string
            "rejection and withheld successor share a flow"
            (EO.flow_id_to_string failed_visit.flow_id)
            (EO.flow_id_to_string next.flow_id);
          check
            int
            "rejected visit ordinal"
            1
            (EO.flow_visit_ordinal_to_int failed_visit.ordinal);
          check int "withheld visit ordinal" 2 (EO.flow_visit_ordinal_to_int next.ordinal)
        | None -> fail "durable rejection visit was not observed");
       check
         bool
         "durable visit settlement was written"
         true
         (In_channel.with_open_bin durable_path In_channel.input_all <> ""))
;;

let test_predispatch_transport_failure_advances_after_durable_callback () =
  let (result, bound, advanced, events), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry ~id:"flow-dead" ~base_url:dead_url ~native:true ~json:true ()
      ; catalog_entry ~id:"flow-live" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "flow-dead"; "flow-live" ]) in
    let bound = ref [] in
    let advanced = ref [] in
    let events = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          events := ("bind:" ^ candidate_id candidate) :: !events;
          bound := candidate_id candidate :: !bound;
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          let failed_candidate, failure = flow_execution_failure failed in
          check
            bool
            "advance failure is pre-dispatch"
            true
            (EO.receipt_phase failure.EO.receipt = EO.Before_dispatch);
          check
            int
            "advance failure has zero dispatch"
            0
            (EO.receipt_dispatch_count failure.receipt);
          events
          := Printf.sprintf
               "advance:%s->%s"
               (candidate_id failed_candidate)
               next.identity.candidate_id
             :: !events;
          advanced
          := (candidate_id failed_candidate, next.identity.candidate_id) :: !advanced;
          Ok ())
        flow
    in
    result, List.rev !bound, List.rev !advanced, List.rev !events
  in
  check int "only live successor posts" 1 posts;
  check (list string) "bind order" [ "flow-dead"; "flow-live" ] bound;
  check
    (list (pair string string))
    "predetermined successor"
    [ "flow-dead", "flow-live" ]
    advanced;
  check
    (list string)
    "durable advance precedes successor bind"
    [ "bind:flow-dead"; "advance:flow-dead->flow-live"; "bind:flow-live" ]
    events;
  match result with
  | Ok success ->
    check
      string
      "successor succeeds"
      "flow-live"
      (candidate_id (EO.flow_success_candidate success));
    let failed = attempt_for (EO.flow_success_evidence success) "flow-dead" in
    check
      bool
      "failed receipt remains before dispatch"
      true
      (EO.generation_receipt_snapshot_phase failed.receipt = EO.Before_dispatch);
    check
      int
      "failed receipt remains zero dispatch"
      0
      (EO.generation_receipt_snapshot_dispatch_count failed.receipt)
  | Error _ -> fail "eligible pre-dispatch failure did not advance"
;;

let test_exception_after_durable_advance_stops_before_successor () =
  let durable_path = Filename.temp_file "agent_core-exact-flow-advance-" ".json" in
  Fun.protect
    ~finally:(fun () ->
      try Sys.remove durable_path with
      | Sys_error _ -> ())
    (fun () ->
       let persist_advance json =
         let channel = open_out_bin durable_path in
         Fun.protect
           ~finally:(fun () -> close_out_noerr channel)
           (fun () ->
              output_string channel (Yojson.Safe.to_string json);
              flush channel;
              Unix.fsync (Unix.descr_of_out_channel channel))
       in
       let (raised, replay, evidence, bound, committed), posts =
         with_server ~response:(openai_response {|{"name":"unused"}|})
         @@ fun ~sw:_ ~net ~clock ~base_url ->
         let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
         with_catalog
           [ catalog_entry
               ~id:"advance-committed-dead"
               ~base_url:dead_url
               ~native:true
               ~json:true
               ()
           ; catalog_entry
               ~id:"advance-withheld-live"
               ~base_url
               ~native:true
               ~json:true
               ()
           ]
         @@ fun snapshot ->
         let flow =
           start_flow
             (frozen_flow snapshot [ "advance-committed-dead"; "advance-withheld-live" ])
         in
         let bound = ref [] in
         let raised =
           try
             ignore
               (execute_with_accepting_test_validator
                  ~net
                  ~clock
                  ~on_measurement_terminal:(fun _ -> Ok ())
                  ~before_measurement_dispatch:(fun _ -> Ok ())
                  ~before_dispatch:(fun candidate ->
                    bound := candidate_id candidate :: !bound;
                    Ok ())
                  ~before_advance:(fun ~failed ~next ->
                    let failed, failure = flow_execution_failure failed in
                    (match failure.EO.cause with
                     | EO.Completion_failed _ -> ()
                     | _ ->
                       fail
                         "advance callback did not receive the typed completion failure");
                    check
                      bool
                      "committed failure is before dispatch"
                      true
                      (EO.receipt_phase failure.receipt = EO.Before_dispatch);
                    check
                      int
                      "committed failure has zero dispatch"
                      0
                      (EO.receipt_dispatch_count failure.receipt);
                    persist_advance
                      (`Assoc
                          [ "failed_candidate_id", `String (candidate_id failed)
                          ; "next_candidate_id", `String next.identity.candidate_id
                          ; ( "failed_call_id"
                            , `String
                                (EO.receipt_call_id failed.receipt |> EO.call_id_to_string)
                            )
                          ; ( "failed_plan_fingerprint"
                            , `String (EO.receipt_plan_fingerprint failed.receipt) )
                          ; "failure_cause", `String "completion_failed"
                          ; "failure_phase", `String "before_dispatch"
                          ; "failure_dispatch_count", `Int 0
                          ]);
                    raise Advance_committed_before_successor)
                  flow
                : (EO.flow_success, unit EO.flow_execution_error) result);
             false
           with
           | Advance_committed_before_successor -> true
         in
         let replay = execute_ok ~net ~clock flow in
         let evidence = EO.flow_attempt_evidence flow in
         let committed =
           In_channel.with_open_bin durable_path In_channel.input_all
           |> Yojson.Safe.from_string
         in
         raised, replay, evidence, List.rev !bound, committed
       in
       check bool "exception escaped after durable advance" true raised;
       check int "successor POST count remains zero" 0 posts;
       check
         (list string)
         "successor before_dispatch never runs"
         [ "advance-committed-dead" ]
         bound;
       (match replay with
        | Error (EO.Flow_attempt_already_started replay_evidence) ->
          check
            int
            "replay evidence keeps successor unprepared"
            1
            (List.length replay_evidence.attempts)
        | Ok _ | Error _ -> fail "flow was replayable after committed advance exception");
       let failed = attempt_for evidence "advance-committed-dead" in
       check
         bool
         "failed attempt evidence remains before dispatch"
         true
         (EO.generation_receipt_snapshot_phase failed.receipt = EO.Before_dispatch);
       check
         int
         "failed attempt evidence remains zero dispatch"
         0
         (EO.generation_receipt_snapshot_dispatch_count failed.receipt);
       check int "successor has no speculative attempt" 1 (List.length evidence.attempts);
       check
         int
         "only the failed candidate was attempted"
         1
         (EO.candidate_visit_count_to_int evidence.candidate_visit_count);
       let open Yojson.Safe.Util in
       let committed_string field = committed |> member field |> to_string in
       let committed_int field = committed |> member field |> to_int in
       check
         string
         "committed failed candidate joins retained evidence"
         (* [failed] is a flow_attempt_snapshot from [attempt_for], not the
            flow_attempt_receipt [candidate_id] reads. The path is inlined here the
            same way attempt_for itself reads it (:390-391): the two records are
            distinct nominal types, so one accessor cannot serve both without a
            functor, and a near-duplicate helper would say less than the path does. *)
         failed.visit.identity.candidate_id
         (committed_string "failed_candidate_id");
       check
         string
         "committed successor joins retained evidence"
         "advance-withheld-live"
         (committed_string "next_candidate_id");
       check
         string
         "committed failed call joins retained evidence"
         (EO.generation_receipt_snapshot_call_id failed.receipt |> EO.call_id_to_string)
         (committed_string "failed_call_id");
       check
         string
         "committed failed plan joins retained evidence"
         (EO.generation_receipt_snapshot_plan_fingerprint failed.receipt)
         (committed_string "failed_plan_fingerprint");
       check
         string
         "caller reconciliation retains typed cause"
         "completion_failed"
         (committed_string "failure_cause");
       check
         string
         "caller reconciliation retains exact phase"
         "before_dispatch"
         (committed_string "failure_phase");
       check
         int
         "caller reconciliation retains exact dispatch count"
         0
         (committed_int "failure_dispatch_count"))
;;

let test_callback_failures_are_terminal () =
  let before_dispatch_result, before_dispatch_posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"bind-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"bind-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Error "bind-not-durable")
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "bind-a"; "bind-b" ]))
  in
  check int "failed bind dispatches nothing" 0 before_dispatch_posts;
  (match before_dispatch_result with
   | Error
       (EO.Flow_before_dispatch_callback_failed
          { candidate; cause = "bind-not-durable"; evidence }) ->
     check
       bool
       "a walk whose only bind failed sent nothing"
       true
       (EO.flow_evidence_generation_dispatch evidence = EO.No_generation_dispatch);
     check string "failed bind candidate" "bind-a" (candidate_id candidate);
     check
       bool
       "failed bind leaves receipt not started"
       true
       (EO.receipt_phase candidate.receipt = EO.Not_started);
     check int "successor remains unprepared" 1 (List.length evidence.attempts)
   | Ok _ | Error _ -> fail "failed bind did not return typed terminal evidence");
  let before_advance_result, before_advance_posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    let dead_url = Printf.sprintf "http://127.0.0.1:%d" (fresh_port ()) in
    with_catalog
      [ catalog_entry ~id:"advance-a" ~base_url:dead_url ~native:true ~json:true ()
      ; catalog_entry ~id:"advance-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Error "release-not-durable")
      (start_flow (frozen_flow snapshot [ "advance-a"; "advance-b" ]))
  in
  check int "failed advance dispatches no successor" 0 before_advance_posts;
  match before_advance_result with
  | Error
      (EO.Flow_before_advance_callback_failed
         { failed; next; cause = "release-not-durable"; evidence; _ } as terminal) ->
    check_rendered
      "before advance callback"
      ~affixes:
        [ "before_advance_callback_failed: failed=["
        ; "slot=advance-a"
        ; "next=advance-b"
        ; "cause=release-not-durable"
        ]
      terminal;
    check
      bool
      "a walk whose only candidate never connected sent nothing"
      true
      (EO.flow_evidence_generation_dispatch evidence = EO.No_generation_dispatch);
    check string "failed attempt identity" "advance-a" (flow_failure_id failed);
    check string "withheld successor identity" "advance-b" next.identity.candidate_id;
    check int "withheld successor remains unprepared" 1 (List.length evidence.attempts);
    check
      int
      "failed callback publishes no advance receipt"
      0
      (List.length evidence.advances)
  | Ok _ | Error _ -> fail "failed advance did not return typed terminal evidence"
;;

let assert_typed_capacity_refusal_advances_once
      ?first_response_headers
      ~refused_kind
      ~label
      ~first_response
      ~assert_cause
      ()
  =
  let refused_id = label ^ "-refused" in
  let successor_id = label ^ "-successor" in
  let ( (result, replay, advances, evidence, observed_advance, initial_snapshot, dispatches_before_replay)
      , posts )
    =
    with_server
      ?first_response_headers
      ~first_response
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~kind:refused_kind ~id:refused_id ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:successor_id ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ refused_id; successor_id ]) in
    let advances = ref 0 in
    let observed_advance = ref None in
    let initial_snapshot = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun candidate ->
          if String.equal (candidate_id candidate) refused_id then
            initial_snapshot := Some ((attempt_for (EO.flow_attempt_evidence flow) refused_id).receipt);
          Ok ())
        ~before_advance:(fun ~failed ~next ->
          let failed_candidate, failure = flow_execution_failure failed in
          observed_advance
          := Some
               ( candidate_id failed_candidate
               , next.identity.candidate_id
               , failure.EO.cause
               , EO.receipt_phase failure.receipt
               , EO.receipt_dispatch_count failure.receipt );
          incr advances;
          Ok ())
        flow
    in
    let evidence = EO.flow_attempt_evidence flow in
    let dispatches_before_replay =
      List.fold_left
        (fun total (attempt : EO.flow_attempt_snapshot) ->
           total + EO.generation_receipt_snapshot_dispatch_count attempt.receipt)
        0
        evidence.attempts
    in
    ( result
    , execute_ok ~net ~clock flow
    , !advances
    , evidence
    , !observed_advance
    , !initial_snapshot
    , dispatches_before_replay )
  in
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string (label ^ " typed capacity failure candidate") refused_id failed;
     check string (label ^ " typed capacity predetermined successor") successor_id next;
     assert_cause cause;
     check
       bool
       (label ^ " typed capacity refusal records response receipt")
       true
       (phase = EO.Response_received);
     check int (label ^ " typed capacity refusal records one dispatch") 1 dispatch_count
   | None -> fail (label ^ " capacity refusal did not request advance"));
  check int (label ^ " flow performs two total POSTs") 2 posts;
  check int (label ^ " typed capacity requests one successor advance") 1 advances;
  check
    int
    (label ^ " typed capacity retains one advance receipt")
    1
    (List.length evidence.advances);
  check
    int
    (label ^ " typed capacity retains two attempts")
    2
    (List.length evidence.attempts);
  let refused_attempt = attempt_for evidence refused_id in
  check
    int
    (refused_id ^ " dispatch count")
    1
    (EO.generation_receipt_snapshot_dispatch_count refused_attempt.receipt);
  check
    (option int)
    (refused_id ^ " actual HTTP status")
    (Some (Cohttp.Code.code_of_status (fst first_response)))
    (EO.generation_receipt_snapshot_http_status refused_attempt.receipt);
  (match initial_snapshot with
   | Some snapshot ->
     check (option int) (refused_id ^ " earlier snapshot remains without headers") None
       (EO.generation_receipt_snapshot_http_status snapshot)
   | None -> fail (label ^ " did not publish its initial snapshot"));
  let successor_attempt = attempt_for evidence successor_id in
  check
    int
    (successor_id ^ " dispatch count")
    1
    (EO.generation_receipt_snapshot_dispatch_count successor_attempt.receipt);
  check
    (option int)
    (successor_id ^ " actual HTTP status")
    (Some 200)
    (EO.generation_receipt_snapshot_http_status successor_attempt.receipt);
  check int (label ^ " replay adds zero POSTs") 0 (posts - dispatches_before_replay);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail (label ^ " capacity flow replay dispatched again"));
  match result with
  | Ok success ->
    check
      string
      (label ^ " typed capacity successor succeeds")
      successor_id
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail (label ^ " typed capacity refusal did not advance")
;;

(* A 409 is not a 400 or 422 refusal of the request: the flow names it
   [Unclassified_status] and treats it as it treats [Invalid_request]. *)
let test_unclassified_status_advances_under_its_own_name () =
  let (result, advances), posts =
    with_server ~status:`Conflict ~response:{|{"error":"conflict"}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"status-409-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"status-409-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "status-409-a"; "status-409-b" ]))
    in
    result, !advances
  in
  check int "HTTP 409 dispatches twice" 2 posts;
  check int "HTTP 409 advances once" 1 advances;
  match result with
  | Ok _ -> fail "HTTP 409 was answered"
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "HTTP 409 is an unclassified status, not an invalid request"
      true
      (failure.cause.cause
       = EO.Provider_response_refused
           { http_status = 409; refusal = EO.Unclassified_status; retry_after_s = None });
    check
      bool
      "HTTP 409 is not a binding at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Error _ -> fail "HTTP 409 did not end as an execution failure"
;;

let test_context_window_400_prose_advances_to_successor () =
  let response =
    {|{"error":"The prompt is too long: 1400014, model maximum context length: 1048576 (ref: 8519ccf3-5d45-4686-9ac1-64d159f75ec1)"}|}
  in
  let (result, advances), posts =
    with_server ~status:`Bad_request ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"context-prose-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"context-prose-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        (start_flow (frozen_flow snapshot [ "context-prose-a"; "context-prose-b" ]))
    in
    result, !advances
  in
  check int "HTTP 400 prose dispatches twice" 2 posts;
  check int "HTTP 400 prose requests advance" 1 advances;
  match result with
  | Ok _ -> ()
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "HTTP 400 prose advances as an un-attributed refusal"
      true
      (failure.cause.cause
       = EO.Provider_response_refused
           { http_status = 400; refusal = EO.Invalid_request; retry_after_s = None });
    check
      bool
      "HTTP 400 prose is an advanceable terminal"
      true
      (EO.flow_execution_terminal_kind (EO.Flow_exact_execution_failed failure)
       = EO.Advanceable_candidates_exhausted);
    (* A successor may take it, but the refusal may be about this input, so
       it is not a binding at rest. *)
    check
      bool
      "HTTP 400 prose is not a binding at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Error _ -> fail "HTTP 400 prose did not advance"
;;

(* Every candidate refused with 429: each binding's quota is spent and none
   refused the input, so the same input can be served once one frees. *)
let test_every_candidate_rate_limited_is_every_binding_resting () =
  let response = {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} in
  let result, posts =
    with_server ~status:(Cohttp.Code.status_of_code 429) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"resting-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"resting-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "resting-a"; "resting-b" ]))
  in
  check int "both rate-limited candidates were dispatched" 2 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "every visited binding is at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "a rate-limited lane produced an answer"
  | Error _ -> fail "a rate-limited lane did not end on its last candidate's refusal"
;;

let test_every_candidate_server_error_is_every_binding_resting () =
  let response = {|{"error":{"message":"Provider returned error","code":503}}|} in
  let result, posts =
    with_server ~status:(Cohttp.Code.status_of_code 503) ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"outage-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"outage-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "outage-a"; "outage-b" ]))
  in
  check int "both 503 candidates were dispatched" 2 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check
      bool
      "upstream 503 across every visited binding is at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "a 503 lane produced an answer"
  | Error _ -> fail "a 503 lane did not end on its last candidate's refusal"
;;

(* A connection to a port nothing listens on is refused before any byte of the
   request is written, so it is [Connect_failed] (RFC #52028 §2.3). No provider
   read the input, so the input cannot be the reason, and the lane waits for
   the network instead of quarantining. Live, a
   DNS outage quarantined 1,154 Board attention candidates this way. *)
let test_network_failure_before_dispatch_is_every_binding_resting () =
  let result, posts =
    with_server ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url:_ ->
    with_catalog
      [ catalog_entry ~id:"unreachable-a" ~base_url:"http://127.0.0.1:1" ~native:true ~json:true ()
      ; catalog_entry ~id:"unreachable-b" ~base_url:"http://127.0.0.1:1" ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "unreachable-a"; "unreachable-b" ]))
  in
  check int "nothing reached the fixture server" 0 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    (match failure.cause.cause with
     | EO.Completion_failed
         { error = Http_client.Connect_failed _ | Http_client.TimeoutError _
         ; dispatch = EO.No_generation_dispatch
         } -> ()
     | other ->
       failf
         "a refused connection was not a connect failure before dispatch: %s"
         (EO.execution_error_cause_to_string other));
    let refused_attempt = attempt_for failure.evidence "unreachable-b" in
    check
      (option int)
      "a connection failure has no captured HTTP status"
      None
      (EO.generation_receipt_snapshot_http_status refused_attempt.receipt);
    check
      bool
      "every visited binding is at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "an unreachable lane produced an answer"
  | Error _ -> fail "an unreachable lane did not end on its last candidate's failure"
;;

(* The server reads the whole request and drops the connection. The request was
   dispatched, so the provider may have acted on it: the failure is not a
   binding at rest. *)
let test_dropped_connection_after_dispatch_is_not_a_binding_at_rest () =
  let result, posts =
    with_server ~abort_completion:true ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"dropped-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"dropped-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    execute_with_accepting_test_validator
      ~clock
      ~net
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_measurement_dispatch:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> Ok ())
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      (start_flow (frozen_flow snapshot [ "dropped-a"; "dropped-b" ]))
  in
  check int "both candidates were dispatched" 2 posts;
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    (match failure.cause.cause with
     | EO.Completion_failed { error = _; dispatch = EO.Generation_dispatch_started } -> ()
     | other ->
       failf
         "a dropped connection was not a completion failure after dispatch: %s"
         (EO.execution_error_cause_to_string other));
    let dropped_attempt = attempt_for failure.evidence "dropped-b" in
    check bool "the dropped attempt was dispatched" true
      (EO.generation_receipt_snapshot_generation_dispatched dropped_attempt.receipt);
    check (option int) "a dispatch can lack response headers" None
      (EO.generation_receipt_snapshot_http_status dropped_attempt.receipt);
    check
      bool
      "a dropped connection after dispatch is not rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Ok _ -> fail "a dropped connection produced an answer"
  | Error _ -> fail "a dropped connection did not end on its last candidate's failure"
;;

(* OpenAI names a spent account quota [insufficient_quota]; on a 429 the
   exact path reads it as [Hard_quota]. *)
let spent_quota_429_body =
  {|{"error":{"code":"insufficient_quota","type":"insufficient_quota","message":"You exceeded your current quota"}}|}
;;

let check_hard_quota_cause label (cause : EO.execution_error_cause) =
  match cause with
  | EO.Completion_failed
      { error = Http_client.ProviderFailure { kind = Http_client.Hard_quota _; _ }; _ } -> ()
  | other ->
    failf "%s was not a hard quota: %s" label (EO.execution_error_cause_to_string other)
;;

(* The first slot is refused before dispatch because this input cannot be
   shown to fit it, and the next has spent its account's quota. The size
   refusal is about the input, so the flow does not rest even though the
   last refusal does. Of the rejections before dispatch only a pass-over for
   full seats rests. *)
let test_an_input_size_refusal_then_a_spent_quota_is_not_every_binding_resting () =
  let (result, advance_failures), posts =
    with_server ~status:(Cohttp.Code.status_of_code 429) ~response:spent_quota_429_body
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~id:"size-refused"
          ~base_url
          ~native:true
          ~json:true
          ~serving_constraint:true
          ()
      ; catalog_entry ~id:"quota-spent" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advance_failures = ref [] in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next:_ ->
          advance_failures := failed :: !advance_failures;
          Ok ())
        (start_flow (frozen_flow snapshot [ "size-refused"; "quota-spent" ]))
    in
    result, List.rev !advance_failures
  in
  check int "only the quota-spent candidate was dispatched" 1 posts;
  (match advance_failures with
   | [ EO.Flow_candidate_rejected rejection ] ->
     (match EO.candidate_rejection_disposition rejection with
      | EO.Input_capacity _ -> ()
      | _ -> fail "the first candidate was not refused for the input's size")
   | _ -> fail "the size refusal must be passed as one rejection before dispatch");
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check_hard_quota_cause "the spent quota" failure.cause.cause;
    check
      bool
      "an input size refusal keeps the flow from resting"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Not_every_binding_resting)
  | Ok _ -> fail "a spent quota produced an answer"
  | Error _ -> fail "a size-then-quota walk did not end on its last candidate's refusal"
;;

let test_serialized_request_413_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:"serialized-request"
    ~first_response:
      (Cohttp.Code.status_of_code 413, {|{"error":"request body too large"}|})
    ~assert_cause:(function
      | EO.Provider_response_refused
          { http_status = 413; refusal = EO.Request_body_refused; _ } -> ()
      | _ -> fail "HTTP 413 lost its typed serialized-request cause")
    ()
;;

(* A 429 says the binding's quota is spent, not that the request is bad. Before
   the refusal kind survived classification it arrived as [Completion_failed],
   which the advance table reads as terminal: the lane stopped on its first
   candidate and the keeper reported "completion failed" with no status. *)
let test_rate_limited_429_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:"rate-limited"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused { http_status = 429; refusal = EO.Rate_limited; _ } ->
        ()
      | _ -> fail "HTTP 429 lost its typed rate-limit cause")
    ()
;;

(* The body can declare a provider condition even when the actual HTTP status
   is 200. The retained snapshot must not confuse those separate facts. *)
let test_http_200_provider_reported_429_keeps_actual_status () =
  let (result, replay, evidence, initial_snapshot, dispatches_before_replay), posts =
    with_server ~response:{|{"error":{"code":429,"message":"rate limited"}}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"http-200-provider-429" ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "http-200-provider-429" ]) in
    let initial_snapshot = ref None in
    let result =
      execute_with_accepting_test_validator ~net ~clock
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ ->
          initial_snapshot := Some ((attempt_for (EO.flow_attempt_evidence flow)
            "http-200-provider-429").receipt);
          Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ()) flow
    in
    let evidence = EO.flow_attempt_evidence flow in
    let dispatches_before_replay =
      List.fold_left (fun count (attempt : EO.flow_attempt_snapshot) ->
        count + EO.generation_receipt_snapshot_dispatch_count attempt.receipt) 0 evidence.attempts in
    result, execute_ok ~net ~clock flow, evidence, !initial_snapshot, dispatches_before_replay
  in
  check int "one candidate makes one POST" 1 posts;
  check int "same in-memory flow replay sends nothing" 0 (posts - dispatches_before_replay);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "same flow replay did not stop");
  (match initial_snapshot with
   | Some snapshot -> check (option int) "earlier snapshot stays without headers" None
       (EO.generation_receipt_snapshot_http_status snapshot)
   | None -> fail "initial snapshot was not published");
  let attempt = attempt_for evidence "http-200-provider-429" in
  check (option int) "wire HTTP status" (Some 200)
    (EO.generation_receipt_snapshot_http_status attempt.receipt);
  match result with
  | Error (EO.Flow_exact_execution_failed { cause = { cause =
      EO.Provider_response_refused { http_status = 429; refusal = EO.Rate_limited; _ }; _ }; _ }) -> ()
  | Ok _ | Error _ -> fail "the provider's declared 429 condition was not retained"
;;

let test_responses_lifecycle_is_captured_with_actual_status () =
  let run ~label ~path ~status ~response ~expected_lifecycle ~expected_success =
    let (result, evidence, initial_snapshot, result_snapshot), posts =
      with_server ~status ~response
      @@ fun ~sw:_ ~net ~clock ~base_url ->
      with_catalog
        [ catalog_entry ~id:label ~base_url ~request_path:path ~native:true ~json:true () ]
      @@ fun snapshot ->
      let flow = start_flow (frozen_flow snapshot [ label ]) in
      let initial = ref None in
      let result = execute_with_accepting_test_validator ~net ~clock
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ ->
          initial := Some ((attempt_for (EO.flow_attempt_evidence flow) label).receipt);
          Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ()) flow in
      let receipt = match result with
        | Ok success -> (EO.flow_success_candidate success).receipt
        | Error (EO.Flow_exact_execution_failed {candidate;_}) -> candidate.receipt
        | Error _ -> fail (label ^ " did not reach the provider") in
      result, EO.flow_attempt_evidence flow, !initial, EO.receipt_snapshot receipt
    in
    check int (label ^ " sends once") 1 posts;
    let receipt = (attempt_for evidence label).receipt in
    check (option int) (label ^ " actual HTTP status")
      (Some (Cohttp.Code.code_of_status status))
      (EO.generation_receipt_snapshot_http_status receipt);
    check bool (label ^ " frozen response family") true
      (EO.generation_receipt_snapshot_response_family receipt
       = (if path="/v1/responses" then EO.Openai_responses_codec else EO.Other_http_codec));
    let body_sha256=Agent_core_sha256.(to_hex (digest_string response)) in
    check (option string) (label ^ " complete response body digest") (Some body_sha256)
      (EO.generation_receipt_snapshot_response_body_sha256 receipt);
    check bool (label ^ " same-parse lifecycle") true
      (EO.generation_receipt_snapshot_responses_lifecycle receipt = expected_lifecycle);
    check (option int) (label ^ " result snapshot HTTP status")
      (Some (Cohttp.Code.code_of_status status))
      (EO.generation_receipt_snapshot_http_status result_snapshot);
    check bool (label ^ " result snapshot lifecycle") true
      (EO.generation_receipt_snapshot_responses_lifecycle result_snapshot = expected_lifecycle);
    check (option string) (label ^ " result snapshot body digest") (Some body_sha256)
      (EO.generation_receipt_snapshot_response_body_sha256 result_snapshot);
    Option.iter (fun expected -> check bool (label ^ " result") expected (Result.is_ok result))
      expected_success;
    match initial_snapshot with
    | Some snapshot ->
      check bool (label ^ " earlier snapshot remains unobserved") true
        (EO.generation_receipt_snapshot_responses_lifecycle snapshot = None);
      check (option string) (label ^ " earlier snapshot has no body digest") None
        (EO.generation_receipt_snapshot_response_body_sha256 snapshot)
    | None -> fail (label ^ " initial snapshot was not published")
  in
  let observed status = Some (Backend_openai_responses.Observed_status status) in
  run ~label:"responses-completed" ~path:"/v1/responses" ~status:`OK
    ~response:{|{"status":"completed","error":null,"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|}
    ~expected_lifecycle:(observed Responses_stop_reason.Completed) ~expected_success:(Some true);
  run ~label:"responses-partial-refusal" ~path:"/v1/responses" ~status:`OK
    ~response:{|{"status":"queued","output":[{"type":"message","role":"assistant","content":[{"type":"refusal","refusal":"not yet"}]}]}|}
    ~expected_lifecycle:(observed Responses_stop_reason.Queued) ~expected_success:(Some false);
  run ~label:"responses-invalid-output-item" ~path:"/v1/responses" ~status:`OK
    ~response:{|{"status":"in_progress","output":[{"type":"function_call"}]}|}
    ~expected_lifecycle:(observed Responses_stop_reason.In_progress) ~expected_success:(Some false);
  run ~label:"responses-invalid-json" ~path:"/v1/responses" ~status:`OK
    ~response:{|{"status":|}
    ~expected_lifecycle:(Some Backend_openai_responses.Unreadable_json) ~expected_success:(Some false);
  run ~label:"responses-duplicate-status" ~path:"/v1/responses" ~status:`OK
    ~response:{|{"status":"completed","status":"queued","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|}
    ~expected_lifecycle:(Some Backend_openai_responses.Ambiguous_envelope) ~expected_success:None;
  run ~label:"responses-actual-refusal" ~path:"/v1/responses"
    ~status:(Cohttp.Code.status_of_code 429)
    ~response:{|{"status":"completed","error":null,"output":[]}|}
    ~expected_lifecycle:None ~expected_success:(Some false);
  run ~label:"chat-completed" ~path:"/v1/chat/completions" ~status:`OK
    ~response:(openai_response {|{"name":"accepted"}|}) ~expected_lifecycle:None
    ~expected_success:(Some true)
;;

let test_responses_lifecycle_is_bound_to_each_visit () =
  let (result, evidence), posts =
    with_server
      ~first_response:(Cohttp.Code.status_of_code 429, {|{"error":"rate limited"}|})
      ~response:{|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"refused-visit" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ()
      ; catalog_entry ~id:"answered-visit" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "refused-visit"; "answered-visit" ]) in
    let result = execute_ok ~net ~clock flow in
    result, EO.flow_attempt_evidence flow
  in
  check int "both visits sent once" 2 posts;
  check bool "the real-refusal successor answered" true (Result.is_ok result);
  let refused = (attempt_for evidence "refused-visit").receipt in
  let answered = (attempt_for evidence "answered-visit").receipt in
  check (option int) "refusal wire status" (Some 429)
    (EO.generation_receipt_snapshot_http_status refused);
  check bool "refusal has no Responses body parse" true
    (EO.generation_receipt_snapshot_responses_lifecycle refused = None);
  check (option int) "answer wire status" (Some 200)
    (EO.generation_receipt_snapshot_http_status answered);
  check bool "answer observation belongs to the answer visit" true
    (EO.generation_receipt_snapshot_responses_lifecycle answered
     = Some (Backend_openai_responses.Observed_status Responses_stop_reason.Completed));
  let (result, evidence), posts =
    with_server
      ~first_response:(`OK, {|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"not-json"}]}]}|})
      ~response:{|{"status":"queued","output":[]}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"completed-visit" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ()
      ; catalog_entry ~id:"queued-visit" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "completed-visit"; "queued-visit" ]) in
    let result = execute_ok ~net ~clock flow in
    result, EO.flow_attempt_evidence flow
  in
  check int "both parsed responses sent once" 2 posts;
  check bool "queued final visit did not yield an answer" true (Result.is_error result);
  let completed = (attempt_for evidence "completed-visit").receipt in
  let queued = (attempt_for evidence "queued-visit").receipt in
  check bool "first parsed visit keeps completed" true
    (EO.generation_receipt_snapshot_responses_lifecycle completed
     = Some (Backend_openai_responses.Observed_status Responses_stop_reason.Completed));
  check bool "second parsed visit keeps queued" true
    (EO.generation_receipt_snapshot_responses_lifecycle queued
     = Some (Backend_openai_responses.Observed_status Responses_stop_reason.Queued))
;;

let test_responses_incomplete_body_has_no_lifecycle () =
  let (result, evidence), posts =
    with_server ~first_stalled_response:(`OK, {|{"status":"queued"|}) ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~body_timeout_s:(Some 1.0) ~id:"partial-responses"
          ~base_url ~request_path:"/v1/responses" ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "partial-responses" ]) in
    let result = execute_ok ~net ~clock flow in
    result, EO.flow_attempt_evidence flow
  in
  check int "partial response sent once" 1 posts;
  (match result with
   | Error (EO.Flow_exact_execution_failed {cause={cause=EO.Response_body_deadline_exceeded;_};_}) -> ()
   | Ok _ | Error _ -> fail "incomplete body did not preserve its deadline result");
  let receipt = (attempt_for evidence "partial-responses").receipt in
  check (option int) "partial body kept its actual HTTP status" (Some 200)
    (EO.generation_receipt_snapshot_http_status receipt);
  check bool "partial body was not parsed into a lifecycle" true
    (EO.generation_receipt_snapshot_responses_lifecycle receipt = None);
  check (option string) "partial body has no complete response digest" None
    (EO.generation_receipt_snapshot_response_body_sha256 receipt)
;;

let guarded_flow ~net ~clock ~before_advance ~validate flow =
  EO.execute_flow_once_guarded ~net ~clock
    ~before_measurement_dispatch:(fun _ -> Ok ())
    ~on_measurement_terminal:(fun _ -> Ok ())
    ~before_dispatch:(fun _ -> Ok ()) ~before_advance ~validate flow
;;

let check_guarded_observation label (candidate : EO.flow_attempt_receipt)
      observation evidence =
  let recorded = attempt_for evidence candidate.visit.identity.candidate_id in
  let actual = recorded.receipt in
  let same field = check bool (label ^ " " ^ field) true in
  same "flow identity"
    (EO.flow_id_to_string candidate.visit.flow_id = EO.flow_id_to_string recorded.visit.flow_id);
  same "visit ordinal"
    (EO.flow_visit_ordinal_to_int candidate.visit.ordinal
     = EO.flow_visit_ordinal_to_int recorded.visit.ordinal);
  same "call identity"
    (EO.call_id_to_string (EO.receipt_call_id candidate.receipt)
     = EO.call_id_to_string (EO.generation_receipt_snapshot_call_id observation)
     && EO.call_id_to_string (EO.generation_receipt_snapshot_call_id observation)
        = EO.call_id_to_string (EO.generation_receipt_snapshot_call_id actual));
  same "plan fingerprint"
    (EO.generation_receipt_snapshot_plan_fingerprint observation
     = EO.generation_receipt_snapshot_plan_fingerprint actual);
  same "request digest"
    (EO.generation_receipt_snapshot_request_body_sha256 observation
     = EO.generation_receipt_snapshot_request_body_sha256 actual);
  same "phase"
    (EO.generation_receipt_snapshot_phase observation = EO.generation_receipt_snapshot_phase actual);
  same "dispatch count"
    (EO.generation_receipt_snapshot_dispatch_count observation
     = EO.generation_receipt_snapshot_dispatch_count actual);
  same "dispatch fact"
    (EO.generation_receipt_snapshot_generation_dispatched observation
     = EO.generation_receipt_snapshot_generation_dispatched actual);
  same "actual HTTP status"
    (EO.generation_receipt_snapshot_http_status observation
     = EO.generation_receipt_snapshot_http_status actual);
  same "response family"
    (EO.generation_receipt_snapshot_response_family observation
     = EO.generation_receipt_snapshot_response_family actual);
  same "response digest"
    (EO.generation_receipt_snapshot_response_body_sha256 observation
     = EO.generation_receipt_snapshot_response_body_sha256 actual);
  same "lifecycle"
    (EO.generation_receipt_snapshot_responses_lifecycle observation
     = EO.generation_receipt_snapshot_responses_lifecycle actual)
;;

let test_guarded_flow_stops_unresolved_responses () =
  let completed={|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|} in
  let cases =
    [ "queued", {|{"status":"queued","output":[]}|}, EO.Response_queued
    ; "in-progress", {|{"status":"in_progress","output":[{"type":"function_call"}]}|}, EO.Response_in_progress
    ; "ambiguous-success", {|{"status":"completed","status":"queued","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|}, EO.Response_envelope_ambiguous
    ; "failed-envelope", {|{"status":"failed","error":{"message":"failed"}}|}, EO.Response_envelope_ambiguous
    ; "unreadable", {|{"status":|}, EO.Response_json_unreadable
    ; "new-status", {|{"status":"new_provider_state","output":[]}|}, EO.Response_status_unrecognized
    ] in
  List.iter (fun (label,body,expected) ->
    let (result,replay,validations,advances),posts =
      with_server ~first_response:(`OK,body) ~response:completed
      @@ fun ~sw:_ ~net ~clock ~base_url ->
      with_catalog
        [ catalog_entry ~id:"first" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ()
        ; catalog_entry ~id:"second" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true () ]
      @@ fun snapshot ->
      let flow=start_flow (frozen_flow snapshot ["first";"second"]) in
      let validations=ref 0 and advances=ref 0 in
      let run ()=guarded_flow ~net ~clock
        ~before_advance:(fun ~failed:_ ~next:_ -> incr advances;Ok ())
        ~validate:(fun _ -> incr validations;EO.Accept ()) flow in
      let result=run () in
      let replay=run () in
      result,replay,!validations,!advances in
    check int (label ^ " sends no successor or replay") 1 posts;
    check int (label ^ " never enters semantic validation") 0 validations;
    check int (label ^ " never authorizes an advance") 0 advances;
    (match result with
     | EO.Guarded_unresolved unresolved ->
       check bool (label ^ " reason") true (unresolved.reason=expected);
       check string (label ^ " candidate") "first" unresolved.candidate.visit.identity.candidate_id;
       check int (label ^ " records one visit") 1 (List.length unresolved.evidence.attempts);
       check int (label ^ " has no prior semantic rejection") 0 (List.length unresolved.prior_rejections);
       check_guarded_observation label unresolved.candidate unresolved.observation unresolved.evidence
     | EO.Guarded_finished _ -> fail (label ^ " did not stop as unresolved"));
    (match replay with
     | EO.Guarded_finished (Error (EO.Flow_execution_terminal {cause=EO.Flow_attempt_already_started _;_})) -> ()
     | EO.Guarded_finished _ | EO.Guarded_unresolved _ -> fail (label ^ " replay did not stop"))) cases
;;

let test_guarded_flow_preserves_prior_semantic_rejections () =
  let completed={|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|} in
  let (result,validations),posts =
    with_server ~first_response:(`OK,completed) ~response:{|{"status":"queued","output":[]}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog (List.map (fun id ->
      catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
      ["first";"second";"third"])
    @@ fun snapshot ->
    let flow=start_flow (frozen_flow snapshot ["first";"second";"third"]) in
    let validations=ref 0 in
    let result=guarded_flow ~net ~clock ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      ~validate:(fun _ -> incr validations;EO.Reject_and_advance "domain rejection") flow in
    result,!validations in
  check int "no third candidate after unresolved second" 2 posts;
  check int "only the first response reached semantic validation" 1 validations;
  match result with
  | EO.Guarded_unresolved unresolved ->
    check bool "second response is queued" true (unresolved.reason=EO.Response_queued);
    check string "second candidate stopped" "second" unresolved.candidate.visit.identity.candidate_id;
    (match unresolved.prior_rejections with
     | [earlier] ->
       check string "earlier semantic rejection stays bound" "first" (semantic_rejection_candidate_id earlier);
       check string "earlier rejection detail stays" "domain rejection" earlier.rejection
     | [] | _::_::_ -> fail "expected one earlier semantic rejection")
  | EO.Guarded_finished _ -> fail "last observed response was not held"
;;

let test_guarded_flow_keeps_other_response_paths () =
  let completed={|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|} in
  List.iter (fun status ->
    let result, posts =
      with_server ~first_response:(Cohttp.Code.status_of_code status, {|{"error":"unavailable"}|})
        ~response:completed
      @@ fun ~sw:_ ~net ~clock ~base_url ->
      with_catalog (List.map (fun id ->
        catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
        ["first";"second"])
      @@ fun snapshot ->
      let flow = start_flow (frozen_flow snapshot ["first";"second"]) in
      guarded_flow ~net ~clock
        ~before_advance:(fun ~failed:_ ~next:_ -> fail "unproven refusal advanced")
        ~validate:(fun _ -> fail "unproven refusal was validated") flow in
    check int "non-success status sent no successor" 1 posts;
    match result with
    | EO.Guarded_unresolved unresolved ->
      check bool "non-success status remains unresolved" true
        (unresolved.reason = EO.Response_non_success_status);
      check (option int) "actual non-success status retained" (Some status)
        (EO.generation_receipt_snapshot_http_status unresolved.observation);
      (match unresolved.execution_error with
       | Some {cause=EO.Provider_response_refused {http_status;_};_} ->
         check int "original refusal status retained" status http_status
       | None | Some _ -> fail "original refusal cause was discarded");
      check_guarded_observation "non-success" unresolved.candidate unresolved.observation unresolved.evidence
    | EO.Guarded_finished _ -> fail "non-success Responses status was not held")
    [302; 400; 429; 500; 502; 503; 504; 600];
  let (result,advances),posts =
    with_server
      ~first_response:(`OK, {|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"not-json"}]}]}|})
      ~response:completed
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog (List.map (fun id ->
      catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ()) ["first";"second"])
    @@ fun snapshot ->
    let flow=start_flow (frozen_flow snapshot ["first";"second"]) in
    let advances=ref 0 in
    let result=guarded_flow ~net ~clock
      ~before_advance:(fun ~failed:_ ~next:_ -> incr advances;Ok ())
      ~validate:(fun _ -> EO.Accept ()) flow in
    result,!advances in
  check int "model JSON normalization keeps the declared successor" 2 posts;
  check int "normalization failure used the ordinary advance callback" 1 advances;
  (match result with EO.Guarded_finished (Ok _) -> ()
   | EO.Guarded_finished (Error _) | EO.Guarded_unresolved _ -> fail "completed successor did not finish");
  let result,posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [catalog_entry ~id:"chat" ~base_url ~request_path:"/v1/chat/completions" ~native:true ~json:true ()]
    @@ fun snapshot ->
    let flow=start_flow (frozen_flow snapshot ["chat"]) in
    guarded_flow ~net ~clock ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      ~validate:(fun _ -> EO.Accept ()) flow in
  check int "other HTTP codec sent once" 1 posts;
  (match result with EO.Guarded_finished (Ok _) -> ()
   | EO.Guarded_finished (Error _) | EO.Guarded_unresolved _ -> fail "Chat response was incorrectly held");
  let result,posts =
    with_server ~response:completed
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [catalog_entry ~id:"denied" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ()]
    @@ fun snapshot ->
    let flow=start_flow (frozen_flow snapshot ["denied"]) in
    EO.execute_flow_once_guarded ~net ~clock ~before_measurement_dispatch:(fun _ -> Ok ())
      ~on_measurement_terminal:(fun _ -> Ok ()) ~before_dispatch:(fun _ -> Error "not authorized")
      ~before_advance:(fun ~failed:_ ~next:_ -> fail "pre-dispatch denial advanced")
      ~validate:(fun _ -> fail "pre-dispatch denial was validated") flow in
  check int "pre-dispatch denial sends nothing" 0 posts;
  match result with
  | EO.Guarded_finished (Error (EO.Flow_execution_terminal
      {cause=EO.Flow_before_dispatch_callback_failed {cause="not authorized";_};_})) -> ()
  | EO.Guarded_finished _ | EO.Guarded_unresolved _ -> fail "pre-dispatch denial became an unresolved response"
;;

let test_guarded_flow_stops_on_refusal_for_success_status () =
  let result, posts =
    with_server ~first_response:(`OK, {|{"status":"completed","output":[{}]}|})
      ~response:{|{"status":"completed","output":[]}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog (List.map (fun id ->
      catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
      ["first";"second"])
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot ["first";"second"]) in
    guarded_flow ~net ~clock
      ~before_advance:(fun ~failed:_ ~next:_ -> fail "synthetic refusal advanced")
      ~validate:(fun _ -> fail "malformed envelope was validated") flow in
  check int "malformed success response sends no successor" 1 posts;
  match result with
  | EO.Guarded_unresolved unresolved ->
    check bool "success/refusal mismatch retained" true
      (unresolved.reason = EO.Response_refusal_on_success_status);
    check (option int) "original wire status is 200" (Some 200)
      (EO.generation_receipt_snapshot_http_status unresolved.observation);
    check bool "observed completed status retained" true
      (EO.generation_receipt_snapshot_responses_lifecycle unresolved.observation
       = Some (Backend_openai_responses.Observed_status Responses_stop_reason.Completed));
    (match unresolved.execution_error with
     | Some {cause=EO.Provider_response_refused {http_status=400;_};_} -> ()
     | None | Some _ -> fail "synthetic error was not retained separately");
    check_guarded_observation "synthetic refusal" unresolved.candidate unresolved.observation unresolved.evidence
  | EO.Guarded_finished _ -> fail "synthetic refusal was not held"
;;

let test_guarded_flow_stops_after_unobserved_response () =
  let run ?(abort_completion=false) ?first_stalled_response expected =
    let result,posts =
      with_server ~abort_completion ?first_stalled_response ~response:"unused"
      @@ fun ~sw:_ ~net ~clock ~base_url ->
      with_catalog (List.map (fun id ->
        catalog_entry ~body_timeout_s:(Some 1.0) ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
        ["first";"second"])
      @@ fun snapshot ->
      let flow=start_flow (frozen_flow snapshot ["first";"second"]) in
      guarded_flow ~net ~clock
        ~before_advance:(fun ~failed:_ ~next:_ -> fail "unobserved response advanced")
        ~validate:(fun _ -> fail "unobserved response was validated") flow in
    check int "unobserved response sent no successor" 1 posts;
    match result with
    | EO.Guarded_unresolved unresolved ->
      check bool "precise observation reason" true (unresolved.reason=expected);
      check string "first visit was held" "first" unresolved.candidate.visit.identity.candidate_id;
      (match unresolved.execution_error with
       | Some {cause=(EO.Response_body_deadline_exceeded | EO.Completion_failed _);_} -> ()
       | None | Some _ -> fail "unobserved response lost the original transport failure");
      check_guarded_observation "unobserved" unresolved.candidate unresolved.observation unresolved.evidence
    | EO.Guarded_finished _ -> fail "unobserved Responses attempt did not stop" in
  run ~first_stalled_response:(`OK,{|{"status":"queued"|}) EO.Response_lifecycle_unobserved;
  run ~abort_completion:true EO.Response_headers_unobserved
;;

(* 101 ends HTTP on its connection, so no final response follows it and the
   attempt stays unresolved. *)
let test_guarded_flow_holds_a_protocol_switch () =
  List.iter (fun (status, status_line) ->
    let result, posts =
      with_interim_server ~status_line ~final_body:{|{"status":"completed","output":[]}|}
      @@ fun ~net ~clock ~base_url ->
      with_catalog (List.map (fun id ->
        catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
        ["first";"second"])
      @@ fun snapshot ->
      let flow = start_flow (frozen_flow snapshot ["first";"second"]) in
      guarded_flow ~net ~clock
        ~before_advance:(fun ~failed:_ ~next:_ -> fail "interim response advanced")
        ~validate:(fun _ -> fail "interim response was validated") flow in
    check int "interim response did not dispatch a successor" 1 posts;
    match result with
    | EO.Guarded_unresolved unresolved ->
      check bool "interim status is unresolved" true (unresolved.reason = EO.Response_informational);
      check (option int) "interim status retained" (Some status)
        (EO.generation_receipt_snapshot_http_status unresolved.observation);
      check_guarded_observation "interim" unresolved.candidate unresolved.observation unresolved.evidence
    | EO.Guarded_finished _ -> fail "interim response was treated as a final result")
    [101, "101 Switching Protocols"]
;;

(* An interim response comes before the final one (RFC 9110 §15.2): the
   attempt is decided on the final response, on the same dispatch. *)
let test_guarded_flow_reads_past_interim_responses () =
  let completed={|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|} in
  List.iter (fun status_line ->
    let result, posts =
      with_interim_server ~status_line ~final_body:completed @@ fun ~net ~clock ~base_url ->
      with_catalog (List.map (fun id ->
        catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
        ["first";"second"])
      @@ fun snapshot ->
      let flow = start_flow (frozen_flow snapshot ["first";"second"]) in
      guarded_flow ~net ~clock
        ~before_advance:(fun ~failed:_ ~next:_ -> fail "final response after an interim one advanced")
        ~validate:(fun _ -> EO.Accept ()) flow in
    check int "one dispatch" 1 posts;
    match result with
    | EO.Guarded_finished (Ok _) -> ()
    | EO.Guarded_finished (Error _) | EO.Guarded_unresolved _ ->
      fail (status_line ^ ": the final response was not read"))
    ["100 Continue"; "103 Early Hints"]
;;

let test_guarded_flow_holds_nonfinal_success_status () =
  let body={|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|} in
  List.iter (fun (status, reason) ->
    let headers =
      if status = 206 then
        ["content-range", Printf.sprintf "bytes 0-%d/%d" (String.length body - 1) (String.length body + 20)]
      else [] in
    let result, posts =
      with_server ~first_response:(Cohttp.Code.status_of_code status, body)
        ~first_response_headers:headers ~response:body
      @@ fun ~sw:_ ~net ~clock ~base_url ->
      with_catalog (List.map (fun id ->
        catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
        ["first";"second"])
      @@ fun snapshot ->
      let flow = start_flow (frozen_flow snapshot ["first";"second"]) in
      guarded_flow ~net ~clock
        ~before_advance:(fun ~failed:_ ~next:_ -> fail "nonfinal success advanced")
        ~validate:(fun _ -> fail "nonfinal success was validated") flow in
    check int "nonfinal success sent no successor" 1 posts;
    match result with
    | EO.Guarded_unresolved unresolved ->
      check bool "nonfinal success reason retained" true (unresolved.reason = reason);
      check (option int) "nonfinal success actual status retained" (Some status)
        (EO.generation_receipt_snapshot_http_status unresolved.observation);
      check bool "completed JSON observation was not discarded" true
        (EO.generation_receipt_snapshot_responses_lifecycle unresolved.observation
         = Some (Backend_openai_responses.Observed_status Responses_stop_reason.Completed));
      (* The foreground Responses parser refuses a completed body under 202
         or 206 as unfinished. The held visit keeps that refusal; no HTTP
         refusal is made up for a success status. *)
      (match unresolved.execution_error with
       | Some
           { cause =
               EO.Completion_failed
                 { error =
                     Http_client.ProviderFailure
                       { kind = Http_client.Provider_interrupted; _ }
                 ; dispatch = EO.Generation_dispatch_started
                 }
           ; _
           } -> ()
       | None | Some _ -> fail "nonfinal success lost the foreground refusal");
      check_guarded_observation "nonfinal success" unresolved.candidate unresolved.observation unresolved.evidence
    | EO.Guarded_finished _ -> fail "nonfinal success was treated as complete")
    [202, EO.Response_accepted_for_processing; 206, EO.Response_partial_content]
;;

let test_guarded_flow_unnamed_success_body_evidence () =
  let status = Cohttp.Code.status_of_code 299 in
  let completed={|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|} in
  let (complete, evidence), complete_posts =
    with_server ~status ~response:completed @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [catalog_entry ~id:"complete" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ()]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot ["complete"]) in
    let result = execute_ok ~net ~clock flow in
    result, EO.flow_attempt_evidence flow in
  check int "unnamed success complete body sent once" 1 complete_posts;
  check bool "legacy flow accepts complete unnamed success" true (Result.is_ok complete);
  let complete = (attempt_for evidence "complete").receipt in
  check (option int) "complete wire status" (Some 299)
    (EO.generation_receipt_snapshot_http_status complete);
  check bool "complete body has digest" true
    (Option.is_some (EO.generation_receipt_snapshot_response_body_sha256 complete));
  let result, posts =
    with_server ~first_stalled_response:(status, {|{"status":"queued"|}) ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog (List.map (fun id ->
      catalog_entry ~body_timeout_s:(Some 1.0) ~id ~base_url
        ~request_path:"/v1/responses" ~native:true ~json:true ()) ["first";"second"])
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot ["first";"second"]) in
    guarded_flow ~net ~clock
      ~before_advance:(fun ~failed:_ ~next:_ -> fail "incomplete 299 advanced")
      ~validate:(fun _ -> fail "incomplete 299 was validated") flow in
  check int "unnamed success incomplete body sends no successor" 1 posts;
  match result with
  | EO.Guarded_unresolved unresolved ->
    check bool "incomplete body has no lifecycle" true
      (unresolved.reason = EO.Response_lifecycle_unobserved
       && EO.generation_receipt_snapshot_responses_lifecycle unresolved.observation = None);
    check (option int) "incomplete wire status" (Some 299)
      (EO.generation_receipt_snapshot_http_status unresolved.observation);
    check (option string) "no fabricated empty-body digest" None
      (EO.generation_receipt_snapshot_response_body_sha256 unresolved.observation);
    (match unresolved.execution_error with
     | Some {cause=EO.Response_body_deadline_exceeded;_} -> ()
     | None | Some _ -> fail "incomplete 299 did not retain its body deadline");
    check_guarded_observation "incomplete 299" unresolved.candidate unresolved.observation unresolved.evidence
  | EO.Guarded_finished _ -> fail "incomplete 299 was not held"
;;

let test_guarded_flow_holds_final_candidate () =
  let result, posts =
    with_server ~response:{|{"status":"queued","output":[]}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [catalog_entry ~id:"only" ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ()]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot ["only"]) in
    guarded_flow ~net ~clock
      ~before_advance:(fun ~failed:_ ~next:_ -> fail "single candidate advanced")
      ~validate:(fun _ -> fail "queued final candidate was validated") flow in
  check int "single unresolved candidate sent once" 1 posts;
  match result with
  | EO.Guarded_unresolved unresolved ->
    check bool "final queued response is unresolved" true (unresolved.reason = EO.Response_queued);
    check_guarded_observation "final candidate" unresolved.candidate unresolved.observation unresolved.evidence
  | EO.Guarded_finished _ -> fail "final queued candidate was reported as finished"
;;

(* The provider's own wait survives the collapsed refusal, so a caller that
   keeps per-binding rate-limit evidence rests the binding for as long as the
   provider asked instead of inventing a time. *)
let test_rate_limited_429_keeps_retry_after () =
  assert_typed_capacity_refusal_advances_once
    ~first_response_headers:[ "retry-after", "30" ]
    ~refused_kind:"openai_compat"
    ~label:"rate-limited-retry-after"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused
          { http_status = 429; refusal = EO.Rate_limited; retry_after_s = Some 30.0 } -> ()
      | _ -> fail "HTTP 429 lost the provider's Retry-After")
    ()
;;

(* A 402 says the binding's account cannot pay, not that the request is bad.
   Like a 429 it refused before any generation, and the successor carries its
   own account, so the lane walks it instead of ending on the first candidate —
   this is the promotion that lets a lane whose last HTTP slot is out of paid
   quota reach its CLI tail. *)
let test_payment_required_402_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:"payment-required"
    ~first_response:
      ( Cohttp.Code.status_of_code 402
      , {|{"error":{"message":"Insufficient Balance"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused
          { http_status = 402; refusal = EO.Payment_required; retry_after_s = None } -> ()
      | _ -> fail "HTTP 402 lost its typed payment-required cause")
    ()
;;

(* The account reset accompanies the actual 402 response. It must reach the
   advance callback without being discarded by the collapsed PaymentRequired
   classification; a JSON-body hint has the existing priority over a header. *)
let test_payment_required_402_keeps_retry_after_body_header_priority () =
  List.iter
    (fun (label, headers, body, expected) ->
       assert_typed_capacity_refusal_advances_once
         ~first_response_headers:headers
         ~refused_kind:"openai_compat"
         ~label
         ~first_response:(Cohttp.Code.status_of_code 402, body)
         ~assert_cause:(function
           | EO.Provider_response_refused
               { http_status; refusal; retry_after_s } ->
             check int (label ^ " keeps the HTTP status") 402 http_status;
             check bool (label ^ " keeps the typed payment refusal") true
               (refusal = EO.Payment_required);
             check (option (float 0.0)) (label ^ " preserves the actual account reset")
               expected retry_after_s
           | EO.Completion_failed _ | EO.Response_body_deadline_exceeded | EO.Provider_context_overflow _
           | EO.Output_limit_reached | EO.Window_reached _ | EO.Incomplete_output _
           | EO.Missing_output | EO.Ambiguous_output _ | EO.Unexpected_output_content
           | EO.Invalid_json_output ->
             fail "HTTP 402 lost its typed payment-required cause")
         ())
    [ ( "payment-body-hint", [], {|{"error":{"retry_after":90}}|}, Some 90.0 )
    ; ( "payment-header-hint", ["retry-after", "30"],
        {|{"error":{"message":"Insufficient Balance"}}|}, Some 30.0 )
    ; ( "payment-body-over-header", ["retry-after", "30"],
        {|{"error":{"retry_after":90}}|}, Some 90.0 )
    ]
;;

let test_server_refusal_advances_once_to_successor status =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:(Printf.sprintf "server-refusal-%d" status)
    ~first_response:(Cohttp.Code.status_of_code status, {|{"error":"unavailable"}|})
    ~assert_cause:(function
      | EO.Provider_response_refused { http_status; refusal; _ }
        when http_status = status
             && refusal = (if status = 529 then EO.Overloaded else EO.Server_error) -> ()
      | _ -> fail "HTTP server refusal lost its typed cause")
    ()
;;

(* A provider that refuses the input as larger than its window refused it
   before generating, and the successor carries its own window. GLM names the
   refusal in its body (code 1261); the glm response codec turns it into the
   typed [Context_overflow] this advance reads. *)
let test_context_overflow_refusal_advances_once_to_successor () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"glm"
    ~label:"context-overflow"
    ~first_response:
      ( Cohttp.Code.status_of_code 400
      , {|{"error":{"code":"1261","message":"Prompt exceeds max length"}}|} )
    ~assert_cause:(function
      | EO.Provider_context_overflow
          { http_status = Some 400; dispatch = EO.Generation_dispatch_started; _ } -> ()
      | _ -> fail "a GLM window refusal lost its typed context-overflow cause")
    ()
;;

(* GLM sends a spent quota as a 429 whose body names the quota code (1308:
   the 5-hour usage limit). The sync and stream seams read it as [Hard_quota]
   (#38742); this path read only the window code, so the same body was a rate
   limit here. On main the cause is [Provider_response_refused {429;
   Rate_limited}] and the assertion below fails. *)
let test_glm_quota_code_is_a_hard_quota_that_advances_once () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"glm"
    ~label:"glm-quota"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1308","message":"Usage limit reached for 5 hour. Your limit will reset at 2026-09-26 18:00:00"}}|}
      )
    ~assert_cause:(function
      | EO.Completion_failed
          { error =
              Http_client.ProviderFailure
                { kind = Http_client.Hard_quota { retry_after = None }; _ }
          ; _
          } -> ()
      | _ -> fail "a GLM quota code lost its typed hard-quota cause")
    ()
;;

(* A GLM rate-limit code at the same status stays a rate limit: only the
   quota and window codes are promoted. *)
let test_glm_rate_limit_code_stays_a_rate_limit () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"glm"
    ~label:"glm-rate-limit"
    ~first_response:
      ( Cohttp.Code.status_of_code 429
      , {|{"error":{"code":"1302","message":"Rate limit reached for requests"}}|} )
    ~assert_cause:(function
      | EO.Provider_response_refused { http_status = 429; refusal = EO.Rate_limited; _ } ->
        ()
      | _ -> fail "a GLM rate-limit code lost its typed rate-limit cause")
    ()
;;

(* An answer the provider stopped at its window spent a generation on an
   input that fit. It is its own cause, not a refusal of the input, whether it
   is empty or carries text. *)
let test_window_stopped_answer_advances_once_to_successor ~content () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:("window-stopped-" ^ if String.equal content "" then "empty" else "text")
    ~first_response:
      ( Cohttp.Code.status_of_code 200
      , Printf.sprintf
          {|{"id":"resp-window","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"model_context_window_exceeded"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
          content )
    ~assert_cause:(fun cause ->
      match String.equal content "", cause with
      | true, EO.Window_reached { output = EO.No_output }
      | false, EO.Window_reached { output = EO.Partial_output } -> ()
      | _, _ ->
        fail
          (Printf.sprintf
             "an answer stopped at the window read as %s"
             (EO.execution_error_cause_to_string cause)))
    ()
;;

(* The Anthropic codec keeps an empty answer and lets normalization read it.
   An answer stopped at the window with no content block is the empty answer
   there too, so it is [No_output] as on the OpenAI-compatible path. *)
let test_anthropic_window_stopped_answer_reads_its_content ~content () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"anthropic"
    ~label:("anthropic-window-stopped-" ^ if String.equal content "[]" then "empty" else "text")
    ~first_response:
      ( Cohttp.Code.status_of_code 200
      , Printf.sprintf
          {|{"id":"msg-window","type":"message","role":"assistant","model":"flow","content":%s,"stop_reason":"model_context_window_exceeded","usage":{"input_tokens":1,"output_tokens":1}}|}
          content )
    ~assert_cause:(fun cause ->
      match String.equal content "[]", cause with
      | true, EO.Window_reached { output = EO.No_output }
      | false, EO.Window_reached { output = EO.Partial_output } -> ()
      | _, _ ->
        fail
          (Printf.sprintf
             "an Anthropic answer stopped at the window read as %s"
             (EO.execution_error_cause_to_string cause)))
    ()
;;

(* An answer the provider cut at its output limit (finish_reason "length")
   advances once to the declared successor with its own typed cause, whether
   the cut answer carries JSON text or is empty. *)
let test_output_limit_advances_once_to_successor ~content () =
  assert_typed_capacity_refusal_advances_once
    ~refused_kind:"openai_compat"
    ~label:("output-limit-" ^ if String.equal content "" then "empty" else "text")
    ~first_response:
      ( Cohttp.Code.status_of_code 200
      , Printf.sprintf
          {|{"id":"resp-limit","model":"flow","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"length"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
          content )
    ~assert_cause:(function
      | EO.Output_limit_reached -> ()
      | _ -> fail "an output-limited answer lost its output-limit cause")
    ()
;;

(* Which of its own deadlines the first candidate misses: the header deadline
   ([connect_timeout_s]) or the total deadline ([body_timeout_s]), which ends
   a request with no headers when it is the earlier one. *)
type sent_deadline =
  | Header_deadline
  | Total_deadline

(* A sent request that gets no answer within its binding's deadline advances to
   the declared successor, which carries its own deadline. The server answers
   every POST after a delay; only the first candidate's deadline is shorter
   than that delay, and loopback connects well inside it, so the deadline
   falls after dispatch. *)
let test_sent_timeout_advances_once_to_successor deadline () =
  let timed_out_id = "sent-timeout-first" in
  let successor_id = "sent-timeout-successor" in
  let (result, advances, observed_advance), posts =
    with_server
      ~response_delay_s:1.5
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ (match deadline with
         | Header_deadline ->
           catalog_entry
             ~connect_timeout_s:(Some 0.5)
             ~id:timed_out_id
             ~base_url
             ~native:true
             ~json:true
             ()
         | Total_deadline ->
           catalog_entry
             ~body_timeout_s:(Some 0.5)
             ~id:timed_out_id
             ~base_url
             ~native:true
             ~json:true
             ())
      ; catalog_entry ~id:successor_id ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ timed_out_id; successor_id ]) in
    let advances = ref 0 in
    let observed_advance = ref None in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed ~next ->
          let failed_candidate, failure = flow_execution_failure failed in
          observed_advance
          := Some
               ( candidate_id failed_candidate
               , next.identity.candidate_id
               , failure.EO.cause
               , EO.receipt_phase failure.receipt
               , EO.receipt_dispatch_count failure.receipt );
          incr advances;
          Ok ())
        flow
    in
    result, !advances, !observed_advance
  in
  (match observed_advance with
   | Some (failed, next, cause, phase, dispatch_count) ->
     check string "the timed-out candidate" timed_out_id failed;
     check string "the declared successor" successor_id next;
     (match deadline, cause with
      | ( Header_deadline
        , EO.Completion_failed
            { error = Http_client.TimeoutError { phase = Http_client.Http_operation; _ }
            ; _
            } )
      | ( Total_deadline
        , EO.Completion_failed
            { error = Http_client.TimeoutError { phase = Http_client.Wall_clock; _ }; _ } )
        -> ()
      | (Header_deadline | Total_deadline), _ ->
        fail "the first candidate did not end on its sent-request deadline");
     check bool "the timed-out request was dispatched" true (phase = EO.Dispatch_started);
     check int "the timed-out candidate records one dispatch" 1 dispatch_count
   | None -> fail "a sent-request timeout did not request an advance");
  check int "one advance to the successor" 1 advances;
  check int "both candidates reach the server" 2 posts;
  match result with
  | Ok success ->
    check
      string
      "the successor answers"
      successor_id
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the flow ended on the first candidate's deadline"
;;

let test_body_deadline_advances_after_settlement ~http_status ~settle () =
  let first_id = "body-deadline" in
  let next_id = "body-deadline-successor" in
  let (result, replay, observed_failure, validated_ids, evidence), posts =
    with_server
      ~first_stalled_response:(Cohttp.Code.status_of_code http_status, {|{"choices":[|})
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~body_timeout_s:(Some 1.0) ~id:first_id ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:next_id ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [first_id; next_id]) in
    let observed_failure = ref None in
    let validated_ids = ref [] in
    let result = execute_with_validator ~net ~clock
      ~before_advance:(fun ~failed ~next ->
        let failed_candidate, failure = flow_execution_failure failed in
        check string "settlement is for the timed-out candidate" first_id
          (candidate_id failed_candidate);
        check string "settlement names the configured successor" next_id
          next.identity.candidate_id;
        observed_failure := Some failure;
        if settle then Ok () else Error "durable release failed")
      ~validate:(fun success ->
        let id = candidate_id (EO.flow_success_candidate success) in
        validated_ids := id :: !validated_ids;
        EO.Accept id)
      flow in
    result, execute_ok ~net ~clock flow, !observed_failure, !validated_ids,
    EO.flow_attempt_evidence flow
  in
  (match observed_failure with
   | Some failure ->
     check bool "deadline cause is preserved" true
       (failure.EO.cause = EO.Response_body_deadline_exceeded);
     check bool "received headers remain evidence" true
       (EO.receipt_phase failure.receipt = EO.Response_received);
     check (option int) "received successful HTTP status is retained" (Some http_status)
       (EO.receipt_http_status failure.receipt);
     check int "timed-out request keeps its dispatch" 1
       (EO.receipt_dispatch_count failure.receipt);
     check bool "no fabricated complete body" true (Option.is_none failure.raw_response);
     check bool "no fabricated provider trace" true
       (Option.is_none (EO.receipt_provider_trace failure.receipt))
   | None -> fail "body deadline never reached the settlement callback");
  check int "only settled successor dispatches; replay adds none"
    (if settle then 2 else 1) posts;
  check (list string) "validator sees only a complete successor result"
    (if settle then [next_id] else []) validated_ids;
  let timed_out = (attempt_for evidence first_id).receipt in
  check bool "the snapshot retains the response-received phase" true
    (EO.generation_receipt_snapshot_phase timed_out = EO.Response_received);
  check (option int) "a partial body can still have a captured HTTP status" (Some http_status)
    (EO.generation_receipt_snapshot_http_status timed_out);
  check int "only durable settlement records an advance"
    (if settle then 1 else 0) (List.length evidence.advances);
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "body deadline flow was replayable");
  match settle, result with
  | true, Ok success ->
    check string "configured successor supplies the accepted output" next_id success.accepted
  | false, Error (EO.Flow_execution_terminal
      { cause = EO.Flow_before_advance_callback_failed _; _ }) -> ()
  | _, (Ok _ | Error _) -> fail "body deadline did not respect durable settlement"
;;

let test_stalled_server_refusal_body_advances_to_successor () =
  let refused_id = "stalled-refusal" in
  let successor_id = "stalled-refusal-successor" in
  let ((result, advances, evidence), posts) =
    with_server
      ~first_stalled_response:
        (Cohttp.Code.status_of_code 503, {|{"error":"unfinished|})
      ~response:(openai_response {|{"name":"must-not-run"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~body_timeout_s:(Some 0.05)
          ~id:refused_id
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~id:successor_id
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ refused_id; successor_id ]) in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    result, !advances, EO.flow_attempt_evidence flow
  in
  check int "stalled refusal dispatched both candidates" 2 posts;
  check int "stalled refusal requested advance" 1 advances;
  check int "stalled refusal recorded one advance" 1 (List.length evidence.advances);
  check
    int
    "stalled refusal records one dispatch"
    1
    (EO.generation_receipt_snapshot_dispatch_count
       (attempt_for evidence refused_id).receipt);
  match result with
  | Error (EO.Flow_exact_execution_failed failure as terminal) ->
    check_rendered
      "exact execution failure"
      ~affixes:[ "execution_failed: slot="; "raw_response_sha256=none"; "; flow=[" ]
      terminal;
    check
      bool
      "stalled refusal body remains unread"
      true
      (Option.is_none failure.cause.raw_response);
    check
      bool
      "stalled refusal is not promoted to a server refusal"
      true
      (failure.cause.cause
       = EO.Provider_response_refused
           { http_status = 503; refusal = EO.Refusal_body_not_received; retry_after_s = None })
  | Ok _ -> ()
  | Error _ -> fail "stalled refusal did not advance"
;;

let test_generic_400_advances_to_successor () =
  let (result, advances, evidence), posts =
    with_server ~status:`Bad_request ~response:{|{"error":"generic request rejection"}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"generic-400-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"generic-400-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "generic-400-a"; "generic-400-b" ]) in
    let advances = ref 0 in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        flow
    in
    result, !advances, EO.flow_attempt_evidence flow
  in
  check int "generic 400 dispatches twice" 2 posts;
  check int "generic 400 requests advance" 1 advances;
  check int "generic 400 prepares successor" 2 (List.length evidence.attempts);
  match result with
  | Ok _ -> ()
  | Error
      ((EO.Flow_exact_execution_failed
          { candidate
          ; cause =
              { cause =
                  EO.Provider_response_refused
                    { http_status = 400; refusal = EO.Invalid_request; _ }
              ; _
              }
          ; _
          }) as terminal) ->
    check string "generic 400 terminal candidate" "generic-400-b" (candidate_id candidate);
    check
      bool
      "generic 400 is an advanceable terminal"
      true
      (EO.flow_execution_terminal_kind terminal = EO.Advanceable_candidates_exhausted)
  | Error _ -> fail "generic 400 did not advance"
;;

(* A sent request whose answer is unknown (the connection dropped after the
   request) or unreadable (a body the provider parser rejects, a tool call
   where text was asked for) hands the same input to the successor
   (RFC-exact-lane-walks-one-slot-list.md Q1). Each candidate is dispatched
   once, and the walk ends on the last one as an advanceable exhaustion. *)
let test_postdispatch_outcomes_advance_once_to_successor () =
  let run ?(status = `OK) ?(abort_completion = false) label response =
    let (result, advances), posts =
      with_server ~status ~abort_completion ~response
      @@ fun ~sw:_ ~net ~clock ~base_url ->
      with_catalog
        [ catalog_entry ~id:(label ^ "-a") ~base_url ~native:true ~json:true ()
        ; catalog_entry ~id:(label ^ "-b") ~base_url ~native:true ~json:true ()
        ]
      @@ fun snapshot ->
      let advances = ref [] in
      let result =
        execute_with_accepting_test_validator
          ~clock
          ~net
          ~on_measurement_terminal:(fun _ -> Ok ())
          ~before_measurement_dispatch:(fun _ -> Ok ())
          ~before_dispatch:(fun _ -> Ok ())
          ~before_advance:(fun ~failed ~next ->
            (match failed with
             | EO.Flow_candidate_execution_failed { candidate; _ } ->
               advances := (candidate_id candidate, next.identity.candidate_id) :: !advances
             | EO.Flow_candidate_rejected _ ->
               fail (label ^ " advanced on a rejection it never met"));
            Ok ())
          (start_flow (frozen_flow snapshot [ label ^ "-a"; label ^ "-b" ]))
      in
      result, List.rev !advances
    in
    check int (label ^ " dispatches once per candidate") 2 posts;
    check
      (list (pair string string))
      (label ^ " advances once to the declared successor")
      [ label ^ "-a", label ^ "-b" ]
      advances;
    match result with
    | Error (EO.Flow_exact_execution_failed { candidate; cause; evidence } as terminal) ->
      check
        bool
        (label ^ " walk evidence counts the attempt that ended it")
        true
        (EO.flow_evidence_generation_dispatch evidence = EO.Generation_dispatch_started);
      check string (label ^ " terminal candidate") (label ^ "-b") (candidate_id candidate);
      check
        int
        (label ^ " terminal dispatch count")
        1
        (EO.receipt_dispatch_count cause.receipt);
      check int (label ^ " both candidates own an attempt") 2 (List.length evidence.attempts);
      (* The attempts are listed in the order the walk met them. *)
      check
        (list string)
        (label ^ " attempts are listed in walk order")
        [ label ^ "-a"; label ^ "-b" ]
        (List.map
           (fun (attempt : EO.flow_attempt_snapshot) ->
              attempt.visit.identity.candidate_id)
           evidence.attempts);
      check
        bool
        (label ^ " ends as an advanceable exhaustion")
        true
        (EO.flow_execution_terminal_kind terminal = EO.Advanceable_candidates_exhausted)
    | Ok _ | Error _ -> fail (label ^ " did not end on the successor's execution failure")
  in
  run ~abort_completion:true "partial" "unused";
  run "provider-parser" "not-provider-json";
  run "tool" tool_response
;;

(* The flow walk never republishes an earlier candidate, so the in-place
   replacement of a value that is not at the head is only reachable here. *)
let test_progress_lists_keep_first_seen_order () =
  let progress = Exact_output_flow.create_progress () in
  let same (id, _) (other, _) = String.equal id other in
  List.iter (Exact_output_flow.publish_attempt progress ~same) [ "a", 1; "b", 1; "a", 2 ];
  List.iter
    (Exact_output_flow.publish_measurement progress ~same)
    [ "a", 1; "b", 1; "b", 2 ];
  let { Exact_output_flow.attempts; measurements; _ } =
    Exact_output_flow.progress_snapshot progress
  in
  check
    (list (pair string int))
    "attempts keep first-seen order and a republished one replaces in place"
    [ "a", 2; "b", 1 ]
    attempts;
  check
    (list (pair string int))
    "measurements keep first-seen order and a republished one replaces in place"
    [ "a", 1; "b", 2 ]
    measurements
;;

let test_snapshot_preserves_caller_declared_order () =
  with_catalog
    [ catalog_entry
        ~id:"catalog-a"
        ~base_url:"http://127.0.0.1:1"
        ~native:true
        ~json:true
        ()
    ; catalog_entry
        ~id:"catalog-b"
        ~base_url:"http://127.0.0.1:2"
        ~native:true
        ~json:true
        ()
    ]
  @@ fun snapshot ->
  let ready = frozen_flow snapshot [ "catalog-b"; "catalog-a" ] in
  check
    (list string)
    "snapshot preserves caller order"
    [ "catalog-b"; "catalog-a" ]
    (flow_snapshot_ids ready)
;;

let test_semantic_rejection_advances_to_declared_successor () =
  let (result, validated_ids, advances), posts =
    with_server ~first_response:(`OK, openai_response ~input:17 ~output:4 {|{"name":"rejected"}|})
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"semantic-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"semantic-b" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let validated_ids = ref [] in
    let advances = ref 0 in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        ~validate:(fun success ->
          let id = candidate_id (EO.flow_success_candidate success) in
          validated_ids := id :: !validated_ids;
          if String.equal id "semantic-a"
          then EO.Reject_and_advance ("domain-invalid:" ^ id)
          else EO.Accept id)
        (start_flow (frozen_flow snapshot [ "semantic-a"; "semantic-b" ]))
    in
    result, List.rev !validated_ids, !advances
  in
  check int "one POST per visited candidate" 2 posts;
  check
    (list string)
    "validator follows declared order"
    [ "semantic-a"; "semantic-b" ]
    validated_ids;
  check int "semantic rejection bypasses before_advance" 0 advances;
  match result with
  | Ok success ->
    check string "accepted successor" "semantic-b" success.accepted;
    let evidence = EO.flow_success_evidence success.transport_success in
    check (list (pair string (option (pair int int)))) "usage for each actual generation"
      ["semantic-a", Some (17, 4); "semantic-b", Some (1, 1)]
      (List.map (fun (attempt : EO.flow_attempt_snapshot) ->
         attempt.visit.identity.candidate_id,
         Option.map (fun (u : Types.api_usage) -> u.input_tokens, u.output_tokens)
           (EO.generation_receipt_snapshot_usage attempt.receipt)) evidence.attempts);
    check
      string
      "transport success belongs to successor"
      "semantic-b"
      (candidate_id (EO.flow_success_candidate success.transport_success));
    check
      int
      "semantic rejection emits no transport advance receipt"
      0
      (List.length (EO.flow_success_evidence success.transport_success).advances);
    check
      (list string)
      "prior opaque rejection is preserved"
      [ "semantic-a" ]
      (List.map semantic_rejection_candidate_id success.prior_rejections)
  | Error _ -> fail "declared semantic successor did not succeed"
;;

let test_all_semantic_rejections_return_nonempty_ordered_exhaustion () =
  let (result, advances), posts =
    with_server ~response:(openai_response {|{"name":"rejected"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"reject-a" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"reject-b" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"reject-c" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        ~validate:(fun success ->
          let id = candidate_id (EO.flow_success_candidate success) in
          EO.Reject_and_advance ("rejected:" ^ id))
        (start_flow (frozen_flow snapshot [ "reject-a"; "reject-b"; "reject-c" ]))
    in
    result, !advances
  in
  check int "each exhausted candidate posts once" 3 posts;
  check int "semantic exhaustion bypasses before_advance" 0 advances;
  match result with
  | Error (EO.Flow_semantic_candidates_exhausted { rejections; evidence }) ->
    let ordered = rejections.first :: rejections.rest in
    check
      (list string)
      "nonempty rejection trace preserves declared order"
      [ "reject-a"; "reject-b"; "reject-c" ]
      (List.map semantic_rejection_candidate_id ordered);
    List.iter
      (fun (rejection : _ EO.semantic_rejection_receipt) ->
         check
           int
           "semantic candidate dispatch count"
           1
           (EO.receipt_dispatch_count
              (EO.flow_success_candidate rejection.transport_success).receipt))
      ordered;
    check int "terminal evidence retains every attempt" 3 (List.length evidence.attempts)
  | Ok _ | Error _ -> fail "semantic exhaustion lost its typed nonempty trace"
;;

let test_missing_deadline_rejects_every_candidate_before_dispatch ~connect_timeout_s () =
  (* No body budget is declared. The connect budget, when present, ends at the
     response headers, so the body would be read with no deadline; admission
     must reject the plan before any request leaves, for every candidate. *)
  let result, posts =
    with_server ~response:(openai_response {|{"name":"unused"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~connect_timeout_s
          ~body_timeout_s:None
          ~id:"no-deadline-a"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry
          ~connect_timeout_s
          ~body_timeout_s:None
          ~id:"no-deadline-b"
          ~base_url
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    execute_with_validator
      ~clock
      ~net
      ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
      ~validate:(fun _ -> EO.Accept {|{"name":"unused"}|})
      (start_flow (frozen_flow snapshot [ "no-deadline-a"; "no-deadline-b" ]))
  in
  check int "missing-deadline candidates never reach the provider" 0 posts;
  match result with
  | Error
      (EO.Flow_execution_terminal
         { cause = EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence }
         ; _
         }) ->
    check
      bool
      "missing-deadline rejection starts no outward dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Runtime_contract_rejected -> ()
     | _ -> fail "missing-deadline rejection lost its typed disposition");
    check
      string
      "exhaustion names the last deadline-less candidate"
      "no-deadline-b"
      (EO.candidate_rejection_identity rejection).candidate_id
  | Ok _ | Error _ -> fail "deadline-less plan was not rejected pre-dispatch"
;;

let test_admission_and_semantic_rejections_share_one_declared_walk () =
  let (result, transitions, validated_ids), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~requires_api_key:true
          ~id:"mixed-missing"
          ~base_url
          ~native:true
          ~json:true
          ()
      ; catalog_entry ~id:"mixed-semantic" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"mixed-accepted" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let transitions = ref [] in
    let validated_ids = ref [] in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed ~next ->
          transitions
          := (flow_failure_id failed, next.identity.candidate_id) :: !transitions;
          Ok ())
        ~validate:(fun success ->
          let id = candidate_id (EO.flow_success_candidate success) in
          validated_ids := id :: !validated_ids;
          if String.equal id "mixed-semantic"
          then EO.Reject_and_advance id
          else EO.Accept id)
        (start_flow
           (frozen_flow snapshot [ "mixed-missing"; "mixed-semantic"; "mixed-accepted" ]))
    in
    result, List.rev !transitions, List.rev !validated_ids
  in
  check int "only transport-admitted candidates post" 2 posts;
  check
    (list (pair string string))
    "admission rejection advances only to predetermined successor"
    [ "mixed-missing", "mixed-semantic" ]
    transitions;
  check
    (list string)
    "semantic validation retains declared suffix order"
    [ "mixed-semantic"; "mixed-accepted" ]
    validated_ids;
  match result with
  | Ok success ->
    check string "mixed walk accepted final candidate" "mixed-accepted" success.accepted;
    check
      (list string)
      "mixed walk preserves semantic evidence only"
      [ "mixed-semantic" ]
      (List.map semantic_rejection_candidate_id success.prior_rejections)
  | Error _ -> fail "mixed declared walk did not accept its final candidate"
;;

let test_prior_semantic_rejection_survives_later_transport_terminal () =
  let first_response = `OK, openai_response {|{"name":"first"}|} in
  let (result, advances), posts =
    with_server
      ~first_response
      ~status:`Bad_request
      ~response:{|{"error":"generic invalid request"}|}
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"prior-semantic" ~base_url ~native:true ~json:true ()
      ; catalog_entry ~id:"later-terminal" ~base_url ~native:true ~json:true ()
      ]
    @@ fun snapshot ->
    let advances = ref 0 in
    let result =
      execute_with_validator
        ~clock
        ~net
        ~before_advance:(fun ~failed:_ ~next:_ ->
          incr advances;
          Ok ())
        ~validate:(fun success ->
          EO.Reject_and_advance (candidate_id (EO.flow_success_candidate success)))
        (start_flow (frozen_flow snapshot [ "prior-semantic"; "later-terminal" ]))
    in
    result, !advances
  in
  check int "semantic then transport terminal posts once each" 2 posts;
  check int "neither terminal path requests before_advance" 0 advances;
  match result with
  | Error
      (EO.Flow_execution_terminal
         { cause = EO.Flow_exact_execution_failed { candidate; evidence; _ }
         ; prior_rejections
         }) ->
    check string "later terminal candidate" "later-terminal" (candidate_id candidate);
    check
      (list string)
      "earlier opaque rejection survives"
      [ "prior-semantic" ]
      (List.map semantic_rejection_candidate_id prior_rejections);
    check int "terminal evidence retains both attempts" 2 (List.length evidence.attempts)
  | Ok _ | Error _ -> fail "later transport terminal lost prior semantic evidence"
;;

let test_gemini_structural_sibling_rejects_before_outer_dispatch () =
  let id = "gemini-structural-sibling-flow" in
  let string_branch =
    `Assoc [ "type", `String "string"; "enum", `List [ `String "ready" ] ]
  in
  let invalid_schema =
    `Assoc
      [ "anyOf", `List [ string_branch; `Assoc [ "type", `String "null" ] ]
      ; "type", `String "string"
      ]
  in
  let requirement =
    EO.make_output_requirement
      ~schema:invalid_schema
      ~minimum_guarantee:EO.Provider_schema
  in
  let (result, evidence), posts =
    with_counted_server ~measurement_reply:(Measurement_tokens 1) ~response:"unused"
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry
          ~kind:"gemini"
          ~request_path:""
          ~id
          ~base_url:(base_url ^ "/v1beta/models")
          ~native:true
          ~json:true
          ()
      ]
    @@ fun snapshot ->
    let flow =
      start_flow (frozen_candidates ~requirement [ flow_candidate snapshot id ])
    in
    let result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~before_measurement_dispatch:(fun _ ->
          fail "schema rejection reached measurement intent")
        ~on_measurement_terminal:(fun _ ->
          fail "schema rejection reached measurement terminal")
        ~before_dispatch:(fun _ -> fail "schema rejection allocated generation")
        ~before_advance:(fun ~failed:_ ~next:_ ->
          fail "single rejected schema requested successor advance")
        flow
    in
    result, EO.flow_attempt_evidence flow
  in
  check int "invalid Gemini schema performs no measurement POST" 0 posts.measurement_posts;
  check int "invalid Gemini schema performs no generation POST" 0 posts.generation_posts;
  check int "invalid Gemini schema allocates no attempt" 0 (List.length evidence.attempts);
  match result with
  | Error
      (EO.Flow_candidates_exhausted { rejection; evidence = terminal_evidence })
    ->
    check
      bool
      "invalid Gemini schema starts no generation dispatch"
      true
      (EO.flow_evidence_generation_dispatch terminal_evidence = EO.No_generation_dispatch);
    (match EO.candidate_rejection_disposition rejection with
     | EO.Output_requirement_rejected -> ()
     | _ -> fail "invalid Gemini schema lost its output-requirement disposition");
    check
      bool
      "invalid Gemini schema records no measurement dispatch"
      true
      (EO.candidate_rejection_measurement_dispatch_fact rejection
       = EO.No_measurement_dispatch);
    check
      bool
      "invalid Gemini schema records local invalid measurement outcome"
      true
      (EO.candidate_rejection_measurement_outcome rejection = EO.Measurement_local_invalid);
    check
      int
      "terminal invalid Gemini schema retains no attempt"
      0
      (List.length terminal_evidence.attempts)
  | Ok _ | Error _ -> fail "invalid Gemini schema lost typed candidate exhaustion"
;;

let test_admission_account_belongs_to_the_frozen_exact_target () =
  let fingerprints ?admission_account () =
    with_bound_targets ?admission_account ~base_url:"https://exact-accounts.test"
      ~body_timeout_s:2.0 (fun snapshot _ ->
        EO.catalog_generation_fingerprint (EO.resolver_catalog_generation snapshot),
        EO.catalog_evidence_sha256 (EO.resolver_catalog_evidence snapshot))
  in
  let named name = match Provider_config.Admission_account.of_string name with
    | Ok account -> fingerprints ~admission_account:account ()
    | Error detail -> fail detail
  in
  let initial = named "first-plan" in
  check (pair string string) "the same pool has stable identities" initial (named "first-plan");
  List.iter (fun (generation, evidence) ->
    check bool "the target generation identifies its permit pool" false (String.equal (fst initial) generation);
    check bool "the catalog evidence identifies the declared pool" false (String.equal (snd initial) evidence))
    [ fingerprints (); named "second-plan" ]
;;

let check_bound_exact_waits_for_shared_provider_permit ?admission_account ?holder_key () =
  let (blocked, result, declared_limit), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ?admission_account ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let holder = match holder_key with
      | None -> config
      | Some key -> { config with Provider_config.api_key = Secret.of_string key }
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let started = Atomic.make false in
    let blocked = ref false in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config:holder (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         Eio.Fiber.both
           (fun () ->
              result :=
                Some
                  (execute_with_accepting_test_validator
                     ~net
                     ~clock
                     ~on_measurement_terminal:(fun _ -> Ok ())
                     ~before_measurement_dispatch:(fun _ -> Ok ())
                     ~before_dispatch:(fun _ ->
                       Atomic.set started true;
                       Ok ())
                     ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
                     flow))
           (fun () ->
              Eio.Time.sleep clock 0.03;
              blocked := not (Atomic.get started);
              Eio.Promise.resolve release_resolver ()));
    let result =
      match !result with
      | Some result -> result
      | None -> fail "bound exact result was not collected"
    in
    !blocked, result, config.max_concurrent_requests
  in
  check (option int) "binding retains declared limit" (Some 1) declared_limit;
  check bool "exact callback waited behind shared permit" true blocked;
  check int "exact generation sent once after release" 1 posts;
  match result with
  | Ok _ -> ()
  | Error _ -> fail "bound exact generation should succeed after release"
;;

let test_bound_exact_waits_for_shared_provider_permit () =
  check_bound_exact_waits_for_shared_provider_permit ()
;;

let test_bound_exact_waits_across_key_rotation () =
  match Provider_config.Admission_account.of_string "exact-test-rotation" with
  | Error detail -> fail detail
  | Ok admission_account ->
    check_bound_exact_waits_for_shared_provider_permit ~admission_account
      ~holder_key:"the-previous-key" ()
;;

(* The exact request carries no admission declaration of its own: the flow
   takes the binding's permit around it. A binding that declares a priority
   run limit is admitted the same way and its request is sent. *)
let test_bound_exact_with_a_priority_run_limit_is_sent () =
  let result, posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~admission_priority_run_limit:3 ~base_url ~body_timeout_s:2.0
    @@ fun snapshot _config ->
    execute_ok
      ~net
      ~clock
      (start_flow
         (frozen_candidates
            [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ]))
  in
  check int "exact generation sent once" 1 posts;
  match result with
  | Ok _ -> ()
  | Error error ->
    failf
      "bound exact generation with a run limit should succeed: %s"
      (EO.flow_execution_error_to_string
         ~callback_error_to_string:(fun () -> "callback")
         ~raw_response_to_string:EO.raw_response_sha256_to_string
         error)
;;

(* A flow started as Priority takes the endpoint's freed permit ahead of a
   Standard request that queued before it, on an endpoint that declares a
   priority run limit. The run limit reaches the flow's admission through
   the binding; a flow that dropped it would be refused as a conflicting
   declaration. *)
let exact_flow_grant_order ~admission_class =
  let order, posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~admission_priority_run_limit:3 ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      match
        EO.start_flow
          ~admission_class
          (frozen_candidates
             [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
      with
      | Ok flow -> flow
      | Error (EO.Flow_id_generation_failed detail) ->
        failf "flow identity allocation failed: %s" detail
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let order = ref [] in
    let note label = order := label :: !order in
    (* Steps on the permit queue itself, so the arrival order does not depend
       on how fast the machine runs the fibers. *)
    let await_queued count =
      let deadline = Eio.Time.now clock +. 30.0 in
      let rec loop () =
        match Provider_admission.snapshot_for ~config with
        | Some snapshot when snapshot.queue_length >= count -> ()
        | Some _ | None ->
          if Eio.Time.now clock > deadline
          then failf "%d requests never queued for the permit" count
          else (
            Eio.Time.sleep clock 0.001;
            loop ())
      in
      loop ()
    in
    Eio.Fiber.all
      [ (fun () ->
          Provider_admission.with_admission ~config (fun () ->
            Eio.Promise.resolve occupied_resolver ();
            Eio.Promise.await release))
      ; (fun () ->
          Eio.Promise.await occupied;
          Provider_admission.with_admission ~config (fun () -> note "standard"))
      ; (fun () ->
          Eio.Promise.await occupied;
          await_queued 1;
          match
            execute_with_accepting_test_validator
              ~net
              ~clock
              ~on_measurement_terminal:(fun _ -> Ok ())
              ~before_measurement_dispatch:(fun _ -> Ok ())
              ~before_dispatch:(fun _ ->
                note "flow";
                Ok ())
              ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
              flow
          with
          | Ok _ -> ()
          | Error error ->
            failf
              "bound exact generation should succeed after release: %s"
              (EO.flow_execution_error_to_string
                 ~callback_error_to_string:(fun () -> "callback")
                 ~raw_response_to_string:EO.raw_response_sha256_to_string
                 error))
      ; (fun () ->
          Eio.Promise.await occupied;
          await_queued 2;
          Eio.Promise.resolve release_resolver ())
      ];
    List.rev !order
  in
  check int "exact generation sent once" 1 posts;
  order
;;

let test_priority_exact_flow_takes_the_freed_permit_first () =
  check
    (list string)
    "the priority flow is granted before the earlier standard request"
    [ "flow"; "standard" ]
    (exact_flow_grant_order ~admission_class:Admission_class.Priority)
;;

let test_standard_exact_flow_keeps_arrival_order () =
  check
    (list string)
    "a standard flow waits behind the earlier standard request"
    [ "standard"; "flow" ]
    (exact_flow_grant_order ~admission_class:Admission_class.Standard)
;;

(* A walk does not stand in front of a full slot while a later one has a
   free seat: the primary is passed over and never dispatched. *)
let test_a_full_primary_is_passed_for_a_free_successor () =
  let (result, evidence, dispatched, advance_failures), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary"
           ; flow_candidate_as
               snapshot
               ~id:"bound-successor"
               ~target_ref:"bound-successor"
           ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let dispatched = ref [] in
    let advance_failures = ref [] in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         result :=
           Some
             (execute_with_accepting_test_validator
                ~net
                ~clock
                ~on_measurement_terminal:(fun _ -> Ok ())
                ~before_measurement_dispatch:(fun _ -> Ok ())
                ~before_dispatch:(fun candidate ->
                  dispatched := candidate_id candidate :: !dispatched;
                  Ok ())
                ~before_advance:(fun ~failed ~next:_ ->
                  advance_failures := failed :: !advance_failures;
                  Ok ())
                flow);
         Eio.Promise.resolve release_resolver ());
    let result =
      match !result with
      | Some result -> result
      | None -> fail "pass-over result was not collected"
    in
    result, EO.flow_attempt_evidence flow, List.rev !dispatched, List.rev !advance_failures
  in
  check int "only the successor POST reached a provider" 1 posts;
  check (list string) "before_dispatch ran for the successor only" [ "bound-successor" ] dispatched;
  (match advance_failures with
   | [ EO.Flow_candidate_rejected rejection ] ->
     check
       string
       "passed candidate"
       "bound-primary"
       (EO.candidate_rejection_identity rejection).candidate_id;
     check
       bool
       "passed for full seats"
       true
       (EO.candidate_rejection_disposition rejection = EO.Seats_full)
   | _ -> fail "a full primary must be passed over as a rejection");
  check
    (list string)
    "no attempt was started on the passed primary"
    [ "bound-successor" ]
    (List.map
       (fun (attempt : EO.flow_attempt_snapshot) -> attempt.visit.identity.candidate_id)
       evidence.EO.attempts);
  match result with
  | Ok success ->
    check
      string
      "the successor answered"
      "bound-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the successor should answer while the primary is full"
;;

(* The Board lane's shape of 2026-12-01..07: the walk passed one slot because
   all its seats were held, and the slot it ran on had spent its account's
   quota. Neither says anything about the input, so every binding rests and
   the caller waits for one to free. Before this rule the pass-over counted as
   a refusal of the input and the candidate was quarantined. *)
let test_a_full_seat_then_a_spent_quota_is_every_binding_resting () =
  let (result, advance_failures), posts =
    with_server ~status:(Cohttp.Code.status_of_code 429) ~response:spent_quota_429_body
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary"
           ; flow_candidate_as
               snapshot
               ~id:"bound-successor"
               ~target_ref:"bound-successor"
           ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let advance_failures = ref [] in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         result :=
           Some
             (execute_with_accepting_test_validator
                ~net
                ~clock
                ~on_measurement_terminal:(fun _ -> Ok ())
                ~before_measurement_dispatch:(fun _ -> Ok ())
                ~before_dispatch:(fun _ -> Ok ())
                ~before_advance:(fun ~failed ~next:_ ->
                  advance_failures := failed :: !advance_failures;
                  Ok ())
                flow);
         Eio.Promise.resolve release_resolver ());
    match !result with
    | Some result -> result, List.rev !advance_failures
    | None -> fail "full-seat result was not collected"
  in
  check int "only the successor POST reached a provider" 1 posts;
  (match advance_failures with
   | [ EO.Flow_candidate_rejected rejection ] ->
     check
       bool
       "the primary was passed for full seats"
       true
       (EO.candidate_rejection_disposition rejection = EO.Seats_full)
   | _ -> fail "a full primary must be passed over as a rejection");
  match result with
  | Error (EO.Flow_exact_execution_failed failure) ->
    check_hard_quota_cause "the successor's spent quota" failure.cause.cause;
    check
      bool
      "a full seat and a spent quota are every binding at rest"
      true
      (EO.flow_execution_binding_standing (EO.Flow_exact_execution_failed failure)
       = EO.Every_binding_resting)
  | Ok _ -> fail "a spent quota produced an answer"
  | Error _ -> fail "a full-then-spent walk did not end on its last candidate's refusal"
;;

let held_permits config =
  match Provider_admission.snapshot_for ~config with
  | Some snapshot -> snapshot.Slot_scheduler.active
  | None -> 0
;;

let primary_seat_source snapshot =
  match
    EO.target_seats
      ~admission_class:Admission_class.Standard
      (admitted_target snapshot "bound-primary")
  with
  | Ok source -> source
  | Error _ -> fail "the bound primary should give seats"
;;

(* A caller that chose the slot before the flow holds its seat already: the
   first candidate sends under that seat and takes no second permit, and the
   flow returns the seat when it ends. *)
let test_a_flow_sends_under_the_seat_its_caller_took () =
  let (result, held_while_sending, held_after), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let (), seat = Provider_admission.take_first_seat ((), primary_seat_source snapshot) [] in
    let held_while_sending = ref None in
    let result =
      EO.execute_flow_once
        ~seat
        ~net
        ~clock
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ ->
          held_while_sending := Some (held_permits config);
          Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        ~validate:accepting_test_validator
        flow
      |> transport_test_result
    in
    result, !held_while_sending, held_permits config
  in
  check int "one POST" 1 posts;
  check (option int) "one permit held while it sends" (Some 1) held_while_sending;
  check int "the flow returned the caller's seat" 0 held_after;
  match result with
  | Ok success ->
    check
      string
      "the primary answered"
      "bound-primary"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the flow should answer under its caller's seat"
;;

(* A seat another endpoint gave never carries the first candidate's request:
   the flow returns it and refuses before any callback or request. *)
let test_a_seat_of_another_endpoint_is_refused_before_any_request () =
  let (refused, callbacks, held_after), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let successor_config =
      { config with api_key = Secret.of_string "successor-test-key" }
    in
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let (), seat =
      Provider_admission.take_first_seat
        ((), Provider_admission.Endpoint_seats successor_config)
        []
    in
    let callbacks = ref 0 in
    let counted _ =
      incr callbacks;
      Ok ()
    in
    let refused =
      match
        EO.execute_flow_once
          ~seat
          ~net
          ~clock
          ~before_measurement_dispatch:counted
          ~on_measurement_terminal:counted
          ~before_dispatch:counted
          ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
          ~validate:accepting_test_validator
          flow
      with
      | exception Invalid_argument _ -> true
      | Ok _ | Error _ -> false
    in
    refused, !callbacks, held_permits successor_config
  in
  check bool "the flow refused the seat" true refused;
  check int "no callback ran" 0 callbacks;
  check int "no POST" 0 posts;
  check int "the seat went back to its endpoint" 0 held_after
;;

(* When every slot is full the walk queues on all of them and runs on the
   first seat to free, passing the slots in front of it. *)
let test_a_full_walk_runs_on_the_first_seat_to_free () =
  let (result, dispatched), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let successor_config =
      { config with api_key = Secret.of_string "successor-test-key" }
    in
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary"
           ; flow_candidate_as
               snapshot
               ~id:"bound-successor"
               ~target_ref:"bound-successor"
           ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release_primary, release_primary_resolver = Eio.Promise.create () in
    let release_successor, release_successor_resolver = Eio.Promise.create () in
    let dispatched = ref [] in
    let result = ref None in
    Eio.Fiber.all
      [ (fun () ->
          Provider_admission.with_admission ~config (fun () ->
            Eio.Promise.await release_primary))
      ; (fun () ->
          Provider_admission.with_admission ~config:successor_config (fun () ->
            Eio.Promise.resolve occupied_resolver ();
            Eio.Promise.await release_successor))
      ; (fun () ->
          Eio.Promise.await occupied;
          result :=
            Some
              (execute_with_accepting_test_validator
                 ~net
                 ~clock
                 ~on_measurement_terminal:(fun _ -> Ok ())
                 ~before_measurement_dispatch:(fun _ -> Ok ())
                 ~before_dispatch:(fun candidate ->
                   dispatched := candidate_id candidate :: !dispatched;
                   Ok ())
                 ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
                 flow);
          Eio.Promise.resolve release_primary_resolver ())
      ; (fun () ->
          Eio.Promise.await occupied;
          Eio.Time.sleep clock 0.03;
          check bool "nothing dispatched while both are full" true (!dispatched = []);
          Eio.Promise.resolve release_successor_resolver ())
      ];
    let result =
      match !result with
      | Some result -> result
      | None -> fail "full-walk result was not collected"
    in
    result, List.rev !dispatched
  in
  check int "one POST, on the seat that freed" 1 posts;
  check (list string) "the successor ran" [ "bound-successor" ] dispatched;
  match result with
  | Ok success ->
    check
      string
      "the successor answered"
      "bound-successor"
      (candidate_id (EO.flow_success_candidate success))
  | Error _ -> fail "the walk should answer on the first seat to free"
;;

(* The body deadline does not count the wait for a seat (#52981): a slot
   whose seat frees long after its body deadline still answers. *)
let test_the_body_deadline_counts_from_the_dispatch_not_the_wait () =
  let (result, dispatched), posts =
    with_server ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_targets ~base_url ~body_timeout_s:0.05
    @@ fun snapshot config ->
    let flow =
      start_flow
        (frozen_candidates
           [ flow_candidate_as snapshot ~id:"bound-primary" ~target_ref:"bound-primary" ])
    in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let dispatched = ref [] in
    let result = ref None in
    Eio.Fiber.all
      [ (fun () ->
          Provider_admission.with_admission ~config (fun () ->
            Eio.Promise.resolve occupied_resolver ();
            Eio.Promise.await release))
      ; (fun () ->
          Eio.Promise.await occupied;
          result :=
            Some
              (execute_with_accepting_test_validator
                 ~net
                 ~clock
                 ~on_measurement_terminal:(fun _ -> Ok ())
                 ~before_measurement_dispatch:(fun _ -> Ok ())
                 ~before_dispatch:(fun candidate ->
                   dispatched := candidate_id candidate :: !dispatched;
                   Ok ())
                 ~before_advance:(fun ~failed:_ ~next:_ ->
                   fail "a lone slot has nothing to advance to")
                 flow))
      ; (fun () ->
          Eio.Promise.await occupied;
          (* Twice the body deadline passes while the seat is held. *)
          Eio.Time.sleep clock 0.1;
          Eio.Promise.resolve release_resolver ())
      ];
    let result =
      match !result with
      | Some result -> result
      | None -> fail "seat-wait result was not collected"
    in
    result, List.rev !dispatched
  in
  check int "the generation was sent once" 1 posts;
  check (list string) "before_dispatch ran after the seat freed" [ "bound-primary" ] dispatched;
  match result with
  | Ok _ -> ()
  | Error _ -> fail "a slot that waited past its body deadline should still answer"
;;

let test_bound_measurement_waits_for_shared_provider_permit () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let (blocked, result), posts =
    with_counted_server
      ~measurement_reply:(Measurement_tokens 2)
      ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_anthropic ~base_url ~body_timeout_s:2.0
    @@ fun snapshot config ->
    let flow = start_flow (frozen_flow snapshot [ "bound-measured" ]) in
    let occupied, occupied_resolver = Eio.Promise.create () in
    let release, release_resolver = Eio.Promise.create () in
    let measurement_started = Atomic.make false in
    let blocked = ref false in
    let result = ref None in
    Eio.Fiber.both
      (fun () ->
         Provider_admission.with_admission ~config (fun () ->
           Eio.Promise.resolve occupied_resolver ();
           Eio.Promise.await release))
      (fun () ->
         Eio.Promise.await occupied;
         Eio.Fiber.both
           (fun () ->
              result :=
                Some
                  (execute_with_accepting_test_validator
                     ~net
                     ~clock
                     ~on_measurement_terminal:(fun _ -> Ok ())
                     ~before_measurement_dispatch:(fun _ ->
                       Atomic.set measurement_started true;
                       Ok ())
                     ~before_dispatch:(fun _ -> Ok ())
                     ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
                     flow))
           (fun () ->
              Eio.Time.sleep clock 0.03;
              blocked := not (Atomic.get measurement_started);
              Eio.Promise.resolve release_resolver ()));
    let result =
      match !result with
      | Some result -> result
      | None -> fail "bound measured result was not collected"
    in
    !blocked, result
  in
  (match result with
   | Ok _ -> ()
   | Error error ->
     failf
       "bound measured flow failed: %s"
       (EO.flow_execution_error_to_string
          ~callback_error_to_string:Fun.id
          ~raw_response_to_string:EO.raw_response_sha256_to_string
          error));
  check bool "count-tokens callback waited behind shared permit" true blocked;
  check int "one count-tokens POST after release" 1 posts.measurement_posts;
  check int "one generation POST after measurement" 1 posts.generation_posts
;;

(* An Anthropic-wire endpoint reads [anthropic-version] on every route, so the
   count-tokens request needs the binding's headers as much as the generation
   request it measures. *)
let test_bound_measurement_carries_the_binding_headers () =
  let response =
    {|{"id":"msg-flow","type":"message","role":"assistant","model":"flow","content":[{"type":"text","text":"{\"name\":\"accepted\"}"}],"stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}|}
  in
  let binding_headers =
    [ "anthropic-version", "2023-06-01"; "x-fixture-session", "fleet" ]
  in
  (* The two requests carry different bodies, so their entity headers differ. *)
  let follows_from_body name =
    match String.lowercase_ascii name with
    | "content-length" -> true
    | _ -> false
  in
  let seen = Atomic.make [] in
  let result, posts =
    with_counted_server
      ~check_request:(fun request _body ->
        atomic_prepend
          seen
          ( Uri.path (Cohttp.Request.uri request)
          , Cohttp.Request.headers request
            |> Cohttp.Header.to_list
            |> List.filter (fun (name, _) -> not (follows_from_body name)) ))
      ~measurement_reply:(Measurement_tokens 2)
      ~response
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_bound_anthropic ~headers:binding_headers ~base_url ~body_timeout_s:2.0
    @@ fun snapshot _config ->
    execute_ok ~net ~clock (start_flow (frozen_flow snapshot [ "bound-measured" ]))
  in
  (match result with
   | Ok _ -> ()
   | Error _ -> fail "bound measured flow with binding headers should succeed");
  check int "one count-tokens POST" 1 posts.measurement_posts;
  check int "one generation POST" 1 posts.generation_posts;
  let headers_of path =
    match List.filter (fun (seen_path, _) -> String.equal seen_path path) (Atomic.get seen) with
    | [ _, headers ] -> headers
    | _ -> failf "fixture server saw %s other than once" path
  in
  let measurement = headers_of "/v1/messages/count_tokens" in
  let generation = headers_of "/v1/messages" in
  List.iter
    (fun (name, value) ->
       check
         (option string)
         (name ^ " reaches the count-tokens request")
         (Some value)
         (List.assoc_opt name measurement))
    binding_headers;
  check
    (list (pair string string))
    "count-tokens request carries the generation request's headers"
    generation
    measurement
;;

let test_concurrent_duplicate_flow_does_not_double_dispatch () =
  let (left, right), posts =
    with_server ~response_delay_s:0.1 ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog
      [ catalog_entry ~id:"concurrent-flow" ~base_url ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "concurrent-flow" ]) in
    let execute () : (EO.flow_success, string EO.flow_execution_error) result =
      execute_with_accepting_test_validator
        ~clock
        ~net
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> Ok ())
        flow
    in
    let left_promise, left_resolver = Eio.Promise.create () in
    let right_promise, right_resolver = Eio.Promise.create () in
    Eio.Fiber.both
      (fun () -> Eio.Promise.resolve left_resolver (execute ()))
      (fun () -> Eio.Promise.resolve right_resolver (execute ()));
    Eio.Promise.await left_promise, Eio.Promise.await right_promise
  in
  check int "concurrent duplicate makes one POST" 1 posts;
  let is_success = function
    | Ok _ -> true
    | Error _ -> false
  in
  let is_replay = function
    | Error (EO.Flow_attempt_already_started _) -> true
    | Ok _ | Error _ -> false
  in
  check
    bool
    "one concurrent invocation succeeds"
    true
    (is_success left <> is_success right);
  check
    bool
    "one concurrent invocation is rejected"
    true
    (is_replay left <> is_replay right)
;;

let check_cancellation_terminalizes_outer_attempt ?(guarded=false) ~after_dispatch () =
  let reached_boundary, resolve_reached_boundary = Eio.Promise.create () in
  let (cancelled, replay, receipt_dispatches, evidence), posts =
    with_server
      ~on_request_before_reply:(fun () ->
        Eio.Promise.resolve resolve_reached_boundary ();
        Eio.Fiber.await_cancel ())
      ~response:(openai_response {|{"name":"accepted"}|})
    @@ fun ~sw:_ ~net ~clock ~base_url ->
    with_catalog [ catalog_entry ~id:"cancel-flow" ~base_url
      ~request_path:(if guarded then "/v1/responses" else "/v1/chat/completions") ~native:true ~json:true () ]
    @@ fun snapshot ->
    let flow = start_flow (frozen_flow snapshot [ "cancel-flow" ]) in
    let context_ready, resolve_context_ready = Eio.Promise.create () in
    let finished, resolve_finished = Eio.Promise.create () in
    let observed_receipt = ref None in
    let cancellation_reason = Failure "controlled exact-flow cancellation" in
    let await ~label promise =
      match
        Eio.Time.with_timeout clock 30.0 (fun () -> Ok (Eio.Promise.await promise))
      with
      | Ok value -> value
      | Error `Timeout -> failf "%s did not reach its fixture boundary" label
    in
    Eio.Fiber.both
      (fun () ->
         let cancelled =
           try
             Eio.Cancel.sub (fun context ->
               Eio.Promise.resolve resolve_context_ready context;
               let before_dispatch candidate =
                 observed_receipt := Some candidate;
                 if after_dispatch then Ok ()
                 else (
                   Eio.Promise.resolve resolve_reached_boundary ();
                   Eio.Fiber.await_cancel ()) in
               let before_advance ~failed:_ ~next:_ = fail "cancelled attempt advanced to a successor" in
               if guarded then
                 ignore (EO.execute_flow_once_guarded ~net ~clock
                   ~on_measurement_terminal:(fun _ -> Ok ())
                   ~before_measurement_dispatch:(fun _ -> Ok ())
                   ~before_dispatch ~before_advance ~validate:accepting_test_validator flow)
               else
                 ignore (execute_with_accepting_test_validator ~net ~clock
                   ~on_measurement_terminal:(fun _ -> Ok ())
                   ~before_measurement_dispatch:(fun _ -> Ok ())
                   ~before_dispatch ~before_advance flow));
             false
           with
           | Eio.Cancel.Cancelled reason ->
             check bool "original cancellation reason escapes" true
               (reason == cancellation_reason);
             true
         in
         Eio.Promise.resolve resolve_finished cancelled)
      (fun () ->
         let context = await ~label:"flow context" context_ready in
         await ~label:"cancel point" reached_boundary;
         Eio.Cancel.cancel context cancellation_reason);
    let cancelled = await ~label:"cancelled flow" finished in
    let receipt_dispatches =
      match !observed_receipt with
      | Some (candidate : EO.flow_attempt_receipt) ->
        EO.receipt_dispatch_count candidate.receipt
      | None -> fail "cancellation never reached the allocated attempt"
    in
    let replay = execute_ok ~net ~clock flow in
    cancelled, replay, receipt_dispatches, EO.flow_attempt_evidence flow
  in
  let expected_dispatches = if after_dispatch then 1 else 0 in
  check bool "controlled cancellation escaped" true cancelled;
  check int "actual provider POST count at cancellation boundary"
    expected_dispatches posts;
  check int "attempt receipt records exact dispatch count"
    expected_dispatches receipt_dispatches;
  check bool "published generation dispatch agrees with the chosen boundary" true
    (EO.flow_evidence_generation_dispatch evidence
     = (if after_dispatch then EO.Generation_dispatch_started
        else EO.No_generation_dispatch));
  (match replay with
   | Error (EO.Flow_attempt_already_started _) -> ()
   | Ok _ | Error _ -> fail "cancelled flow was not terminal on the next invocation");
  if after_dispatch then (
    let receipt = (attempt_for evidence "cancel-flow").receipt in
    check int "published cancelled receipt records one dispatch" 1
      (EO.generation_receipt_snapshot_dispatch_count receipt);
    check bool "cancelled generation retains its observed start" true
      (Option.is_some (EO.generation_receipt_snapshot_execution_started_at receipt));
    check (option (float 0.)) "cancellation does not invent a return time" None
      (EO.generation_receipt_snapshot_execution_finished_at receipt))
;;

let test_cancellation_before_dispatch_terminalizes_outer_attempt () =
  check_cancellation_terminalizes_outer_attempt ~after_dispatch:false ()
;;

let test_cancellation_after_dispatch_terminalizes_outer_attempt () =
  check_cancellation_terminalizes_outer_attempt ~after_dispatch:true ()
;;

let test_guarded_cancellation_before_dispatch () =
  check_cancellation_terminalizes_outer_attempt ~guarded:true ~after_dispatch:false ()
;;

let test_guarded_cancellation_after_dispatch () =
  check_cancellation_terminalizes_outer_attempt ~guarded:true ~after_dispatch:true ()
;;

let () =
  run
    "exact-output-flow"
    [ ( "outer-flow"
      , [ test_case
            "snapshot defers admission and current attempts do not share"
            `Quick
            test_snapshot_defers_admission_and_allocates_nonshared_current_attempts
        ; test_case
            "later missing credential does not block current success"
            `Quick
            test_later_missing_credential_does_not_block_current_success
        ; test_case
            "JSON syntax requests JSON mode when the target can enforce it"
            `Quick
            test_json_syntax_requests_json_mode_when_the_target_can_enforce_it
        ; test_case
            "JSON syntax stays prompt-only when the target cannot enforce it"
            `Quick
            test_json_syntax_stays_prompt_only_without_json_mode
        ; test_case
            "fenced JSON advances to frozen successor"
            `Quick
            test_fenced_text_json_advances_to_frozen_successor
        ; test_case
            "missing output advances to frozen successor"
            `Quick
            test_missing_output_advances_to_frozen_successor
        ; test_case
            "walk dispatch counts a candidate that advanced"
            `Quick
            test_walk_dispatch_counts_a_candidate_that_advanced
        ; test_case
            "direct Grok 4.7 admits a native schema from the embedded catalog"
            `Quick
            test_direct_grok_4_7_admits_provider_schema
        ; test_case
            "provider schema still requires native capability"
            `Quick
            test_provider_schema_still_requires_native_capability
        ; test_case
            "missing current credential advances after durable settlement"
            `Quick
            test_missing_current_credential_advances_after_durable_settlement
        ; test_case
            "read-failed current credential advances to good successor"
            `Quick
            test_read_failed_current_credential_advances_to_good_successor
        ; test_case
            "credential rejections remain ordered zero-dispatch terminal"
            `Quick
            test_credential_rejections_are_ordered_zero_dispatch_terminal
        ; test_case
            "unmeasured constraint advances after durable settlement"
            `Quick
            test_unmeasured_constraint_advances_only_after_durable_settlement
        ; test_case
            "request body projection is exact and credential-free"
            `Quick
            test_request_body_projection_is_exact_and_credential_free
        ; test_case
            "measured token capacity admits and rejects"
            `Quick
            test_measured_token_capacity_admits_and_rejects
        ; test_case
            "measurement receipt codec and monotonic transition"
            `Quick
            test_measurement_receipt_codec_and_transition
        ; test_case
            "measurement fence rejection is terminal without wire"
            `Quick
            test_measurement_fence_rejection_is_terminal_without_wire
        ; test_case
            "nested journal HTTP cannot mark measurement dispatch"
            `Quick
            test_measurement_fence_nested_http_does_not_mark_outer_dispatch
        ; test_case
            "measurement terminal callback blocks generation"
            `Quick
            test_measurement_terminal_callback_failure_blocks_generation
        ; test_case
            "measurement predispatch failure records zero dispatch"
            `Quick
            test_measurement_predispatch_failure_records_zero_dispatch
        ; test_case
            "measurement cancellation terminalizes receipt"
            `Quick
            test_measurement_cancellation_terminalizes_receipt
        ; test_case
            "predispatch measurement failure advances without wire"
            `Quick
            test_predispatch_measurement_failure_advances_without_wire
        ; test_case
            "postdispatch measurement failure advances to successor"
            `Quick
            test_postdispatch_measurement_failures_advance
        ; test_case
            "bound count-tokens request carries the binding headers"
            `Quick
            test_bound_measurement_carries_the_binding_headers
        ; test_case
            "frozen Anthropic artifact parity"
            `Quick
            test_exact_anthropic_frozen_artifact_parity
        ; test_case
            "all candidate rejections return zero-dispatch terminal"
            `Quick
            test_all_candidate_rejections_return_typed_zero_dispatch_terminal
        ; test_case
            "an unsendable endpoint is refused before an attempt"
            `Quick
            test_unsendable_endpoint_is_refused_before_an_attempt
        ; test_case
            "predispatch transport failure advances durably"
            `Quick
            test_predispatch_transport_failure_advances_after_durable_callback
        ; test_case
            "exception after durable advance stops successor"
            `Quick
            test_exception_after_durable_advance_stops_before_successor
        ; test_case
            "exception after durable rejection stops successor"
            `Quick
            test_exception_after_durable_rejection_stops_before_successor
        ; test_case
            "callback failures are terminal"
            `Quick
            test_callback_failures_are_terminal
        ; test_case
            "context-window 400 prose advances to successor"
            `Quick
            test_context_window_400_prose_advances_to_successor
        ; test_case
            "a status no arm names advances under its own name"
            `Quick
            test_unclassified_status_advances_under_its_own_name
        ; test_case
            "HTTP 413 serialized request advances with one dispatch per candidate"
            `Quick
            test_serialized_request_413_refusal_advances_once_to_successor
        ; test_case
            "every candidate rate limited is every binding resting"
            `Quick
            test_every_candidate_rate_limited_is_every_binding_resting
        ; test_case
            "network failure before dispatch is every binding resting"
            `Quick
            test_network_failure_before_dispatch_is_every_binding_resting
        ; test_case
            "a connection dropped after dispatch is not a binding at rest"
            `Quick
            test_dropped_connection_after_dispatch_is_not_a_binding_at_rest
        ; test_case
            "an input size refusal then a spent quota is not every binding resting"
            `Quick
            test_an_input_size_refusal_then_a_spent_quota_is_not_every_binding_resting
        ; test_case
            "HTTP 429 rate limit advances with one dispatch per candidate"
            `Quick
            test_rate_limited_429_refusal_advances_once_to_successor
        ; test_case
            "HTTP 200 and provider-declared 429 remain distinct"
            `Quick
            test_http_200_provider_reported_429_keeps_actual_status
        ; test_case
            "Responses lifecycle stays with the observed HTTP status"
            `Quick
            test_responses_lifecycle_is_captured_with_actual_status
        ; test_case
            "Responses lifecycle remains bound to its visit"
            `Quick
            test_responses_lifecycle_is_bound_to_each_visit
        ; test_case
            "Responses incomplete body has no lifecycle observation"
            `Quick
            test_responses_incomplete_body_has_no_lifecycle
        ; test_case
            "guarded flow stops unresolved Responses before validation"
            `Quick
            test_guarded_flow_stops_unresolved_responses
        ; test_case
            "guarded flow preserves prior semantic rejections"
            `Quick
            test_guarded_flow_preserves_prior_semantic_rejections
        ; test_case
            "guarded flow keeps other response paths"
            `Quick
            test_guarded_flow_keeps_other_response_paths
        ; test_case
            "guarded flow holds refusal on a successful wire status"
            `Quick
            test_guarded_flow_stops_on_refusal_for_success_status
        ; test_case
            "guarded flow stops after unobserved response"
            `Quick
            test_guarded_flow_stops_after_unobserved_response
        ; test_case
            "guarded flow holds a protocol switch"
            `Quick
            test_guarded_flow_holds_a_protocol_switch
        ; test_case
            "guarded flow reads past interim HTTP responses"
            `Quick
            test_guarded_flow_reads_past_interim_responses
        ; test_case
            "guarded flow holds 202 and 206 Responses"
            `Quick
            test_guarded_flow_holds_nonfinal_success_status
        ; test_case
            "unnamed success status keeps truthful body evidence"
            `Quick
            test_guarded_flow_unnamed_success_body_evidence
        ; test_case
            "guarded flow holds its final candidate"
            `Quick
            test_guarded_flow_holds_final_candidate
        ; test_case
            "HTTP 429 keeps the provider's Retry-After"
            `Quick
            test_rate_limited_429_keeps_retry_after
        ; test_case
            "HTTP 402 payment required advances with one dispatch per candidate"
            `Quick
            test_payment_required_402_refusal_advances_once_to_successor
        ; test_case
            "HTTP 402 preserves body and header reset priority"
            `Quick
            test_payment_required_402_keeps_retry_after_body_header_priority
        ; test_case "a window refusal advances once to the declared successor" `Quick
            test_context_overflow_refusal_advances_once_to_successor
        ; test_case "a GLM quota code is a hard quota that advances once" `Quick
            test_glm_quota_code_is_a_hard_quota_that_advances_once
        ; test_case "a GLM rate-limit code stays a rate limit" `Quick
            test_glm_rate_limit_code_stays_a_rate_limit
        ; test_case "an empty answer stopped at the window advances once" `Quick
            (test_window_stopped_answer_advances_once_to_successor ~content:"")
        ; test_case "a text answer stopped at the window advances once" `Quick
            (test_window_stopped_answer_advances_once_to_successor ~content:"{")
        ; test_case
            "an empty Anthropic answer stopped at the window has no output"
            `Quick
            (test_anthropic_window_stopped_answer_reads_its_content ~content:"[]")
        ; test_case
            "an Anthropic answer with text stopped at the window has partial output"
            `Quick
            (test_anthropic_window_stopped_answer_reads_its_content
               ~content:{|[{"type":"text","text":"{"}]|})
        ; test_case "an output-limited text answer advances once" `Quick
            (test_output_limit_advances_once_to_successor ~content:"{}")
        ; test_case "an output-limited empty answer advances once" `Quick
            (test_output_limit_advances_once_to_successor ~content:"")
        ; test_case "HTTP 500 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 500)
        ; test_case "HTTP 503 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 503)
        ; test_case "HTTP 520 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 520)
        ; test_case "HTTP 529 advances once to the declared successor" `Quick
            (fun () -> test_server_refusal_advances_once_to_successor 529)
        ; test_case
            "a sent request past its header deadline advances once to the declared successor"
            `Quick
            (test_sent_timeout_advances_once_to_successor Header_deadline)
        ; test_case
            "a sent request past its total deadline advances once to the declared successor"
            `Quick
            (test_sent_timeout_advances_once_to_successor Total_deadline)
        ; test_case "HTTP 200 body deadline advances with truthful evidence" `Quick
            (test_body_deadline_advances_after_settlement ~http_status:200 ~settle:true)
        ; test_case "HTTP 201 body deadline uses the same successor contract" `Quick
            (test_body_deadline_advances_after_settlement ~http_status:201 ~settle:true)
        ; test_case "body deadline cannot bypass a failed settlement callback" `Quick
            (test_body_deadline_advances_after_settlement ~http_status:200 ~settle:false)
        ; test_case
            "HTTP 503 with a stalled body advances to successor"
            `Quick
            test_stalled_server_refusal_body_advances_to_successor
        ; test_case
            "generic 400 advances to successor"
            `Quick
            test_generic_400_advances_to_successor
        ; test_case
            "postdispatch unknown and unreadable outcomes advance once"
            `Quick
            test_postdispatch_outcomes_advance_once_to_successor
        ; test_case
            "progress lists keep first seen order"
            `Quick
            test_progress_lists_keep_first_seen_order
        ; test_case
            "snapshot preserves caller declared order"
            `Quick
            test_snapshot_preserves_caller_declared_order
        ; test_case
            "semantic rejection advances to declared successor"
            `Quick
            test_semantic_rejection_advances_to_declared_successor
        ; test_case
            "all semantic rejections return typed nonempty exhaustion"
            `Quick
            test_all_semantic_rejections_return_nonempty_ordered_exhaustion
        ; test_case
            "missing deadline rejects every candidate before dispatch"
            `Quick
            (test_missing_deadline_rejects_every_candidate_before_dispatch
               ~connect_timeout_s:None)
        ; test_case
            "connect-only deadline rejects every candidate before dispatch"
            `Quick
            (test_missing_deadline_rejects_every_candidate_before_dispatch
               ~connect_timeout_s:(Some 30.0))
        ; test_case
            "admission and semantic rejections share one declared walk"
            `Quick
            test_admission_and_semantic_rejections_share_one_declared_walk
        ; test_case
            "prior semantic rejection survives later transport terminal"
            `Quick
            test_prior_semantic_rejection_survives_later_transport_terminal
        ; test_case
            "Gemini structural sibling rejects before outer dispatch"
            `Quick
            test_gemini_structural_sibling_rejects_before_outer_dispatch
        ; test_case
            "bound exact waits for shared provider permit"
            `Quick
            test_bound_exact_waits_for_shared_provider_permit
        ; test_case "the frozen exact target includes its admission account" `Quick
            test_admission_account_belongs_to_the_frozen_exact_target
        ; test_case "bound exact waits for the previous account key" `Quick
            test_bound_exact_waits_across_key_rotation
        ; test_case
            "a full primary is passed for a free successor"
            `Quick
            test_a_full_primary_is_passed_for_a_free_successor
        ; test_case
            "a full seat then a spent quota is every binding resting"
            `Quick
            test_a_full_seat_then_a_spent_quota_is_every_binding_resting
        ; test_case
            "a full walk runs on the first seat to free"
            `Quick
            test_a_full_walk_runs_on_the_first_seat_to_free
        ; test_case
            "a flow sends under the seat its caller took"
            `Quick
            test_a_flow_sends_under_the_seat_its_caller_took
        ; test_case
            "a seat of another endpoint is refused before any request"
            `Quick
            test_a_seat_of_another_endpoint_is_refused_before_any_request
        ; test_case
            "the body deadline counts from the dispatch, not the wait"
            `Quick
            test_the_body_deadline_counts_from_the_dispatch_not_the_wait
        ; test_case
            "bound exact with a priority run limit is sent"
            `Quick
            test_bound_exact_with_a_priority_run_limit_is_sent
        ; test_case
            "a priority exact flow takes the freed permit first"
            `Quick
            test_priority_exact_flow_takes_the_freed_permit_first
        ; test_case
            "a standard exact flow keeps arrival order"
            `Quick
            test_standard_exact_flow_keeps_arrival_order
        ; test_case
            "bound count-tokens waits for shared provider permit"
            `Quick
            test_bound_measurement_waits_for_shared_provider_permit
        ; test_case
            "concurrent duplicate makes one dispatch"
            `Quick
            test_concurrent_duplicate_flow_does_not_double_dispatch
        ; test_case
            "cancellation before dispatch terminalizes with zero POSTs"
            `Quick
            test_cancellation_before_dispatch_terminalizes_outer_attempt
        ; test_case
            "cancellation after dispatch terminalizes with one POST"
            `Quick
            test_cancellation_after_dispatch_terminalizes_outer_attempt
        ; test_case
            "guarded cancellation before dispatch propagates"
            `Quick
            test_guarded_cancellation_before_dispatch
        ; test_case
            "guarded cancellation after dispatch propagates"
            `Quick
            test_guarded_cancellation_after_dispatch
        ; test_case
            "upstream 503 across every candidate reports every binding resting"
            `Quick
            test_every_candidate_server_error_is_every_binding_resting
        ] )
    ]
;;
