open Alcotest
open Llm_provider
open Test_exact_output_flow_fixture

module EO = Agent_core.Exact_output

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
    let body_sha256=Agent_core_sha256.hex response in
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

(* An interim response comes before the final one (RFC 9110 §15.2): the
   attempt is decided on the final response, on the same dispatch. *)
let test_flow_reads_past_interim_responses () =
  let completed={|{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"name\":\"accepted\"}"}]}]}|} in
  List.iter (fun status_line ->
    let result, posts =
      with_interim_server ~status_line ~final_body:completed @@ fun ~net ~clock ~base_url ->
      with_catalog (List.map (fun id ->
        catalog_entry ~id ~base_url ~request_path:"/v1/responses" ~native:true ~json:true ())
        ["first";"second"])
      @@ fun snapshot ->
      let flow = start_flow (frozen_flow snapshot ["first";"second"]) in
      EO.execute_flow_once ~net ~clock
        ~before_measurement_dispatch:(fun _ -> Ok ())
        ~on_measurement_terminal:(fun _ -> Ok ())
        ~before_dispatch:(fun _ -> Ok ())
        ~before_advance:(fun ~failed:_ ~next:_ -> fail "final response after an interim one advanced")
        ~validate:(fun _ -> EO.Accept ()) flow in
    check int "one dispatch" 1 posts;
    match result with
    | Ok _ -> ()
    | Error _ ->
      fail (status_line ^ ": the final response was not read"))
    ["100 Continue"; "103 Early Hints"]
;;

let suites =
  [ ( "observed responses"
    , [ test_case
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
            "flow reads past interim HTTP responses"
            `Quick
            test_flow_reads_past_interim_responses
      ] )
  ]
