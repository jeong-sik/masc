open Alcotest
open Llm_provider

module EO = Agent_core.Exact_output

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

let admitted_target snapshot selector =
  match EO.admit_target_ref snapshot selector with
  | Error _ -> failf "target ref %s was not admitted" selector
  | Ok admitted -> admitted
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

(* OpenAI names a spent account quota [insufficient_quota]; on a 429 the
   exact path reads it as [Hard_quota]. *)
let spent_quota_429_body =
  {|{"error":{"code":"insufficient_quota","type":"insufficient_quota","message":"You exceeded your current quota"}}|}
;;

let check_hard_quota_cause label (cause : EO.execution_error_cause) =
  match cause with
  | EO.Completion_failed
      { error = Http_error.ProviderFailure { kind = Http_error.Hard_quota _; _ }; _ } -> ()
  | other ->
    failf "%s was not a hard quota: %s" label (EO.execution_error_cause_to_string other)
;;
