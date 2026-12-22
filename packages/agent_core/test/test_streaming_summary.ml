(** Streaming summary replay and token classification. The HTTP stream
    tests in [test_complete_http.ml] exercise real dispatch and delivery. *)

module T = Llm_provider.Telemetry_event

let sample_breakdown : T.streaming_kind_breakdown =
  { thinking = 5
  ; answer = 300
  ; tool_call_start = 1
  ; tool_call_arg_delta = 4
  ; tool_call_complete = 1
  ; substrate = 0
  ; heartbeat = 8
  ; done_ = 1
  }
;;

let sample_summary : T.t =
  T.Streaming_summary
    { provider = "openai_compat"
    ; model = "glm-5.1"
    ; chunk_count = 314
    ; kind_breakdown = sample_breakdown
    ; ttft_ms = Some 250.0
    ; prefill_ms = None
    ; total_ms = Some 12_000.0
    ; inter_chunk_population = Some { measured = 313; retained = 200 }
    ; inter_chunk_ms_p50 = Some 40.0
    ; inter_chunk_ms_p95 = Some 80.0
    ; inter_chunk_ms_max = Some 150.0
    ; terminal = T.Terminal_done
    }
;;

let test_yojson_roundtrip_summary () =
  let json = T.to_yojson sample_summary in
  match T.of_yojson json with
  | Ok roundtripped ->
    Alcotest.(check bool) "structural equality" true (roundtripped = sample_summary)
  | Error msg -> Alcotest.fail (Printf.sprintf "of_yojson failed: %s" msg)
;;

let test_gap_population_replay () =
  let set fields =
    match T.to_yojson sample_summary with
    | `List [ tag; `Assoc existing ] ->
      let rest = List.filter (fun (k, _) ->
        not (String.equal k "inter_chunk_population" || List.mem_assoc k fields)) existing in
      `List [ tag; `Assoc (fields @ rest) ]
    | _ -> Alcotest.fail "expected summary payload"
  in
  (match T.of_yojson (set []) with
   | Ok (T.Streaming_summary { inter_chunk_population = None; _ }) -> ()
   | _ -> Alcotest.fail "legacy summary gained an invented count");
  let population measured retained =
    "inter_chunk_population", `Assoc [ "measured", `Int measured; "retained", `Int retained ]
  in
  let peak = "inter_chunk_ms_max", `Float 80. in
  let equal = "inter_chunk_ms_p50", `Float 80. in
  List.iter (fun fields ->
    Alcotest.(check bool) "coherent sample" true (Result.is_ok (T.of_yojson (set fields))))
    [ [population 1 1; equal; peak]; [population 2 1; equal]
    ; [population 3 3; peak]; [population 20 20; peak]; [population 21 21]
    ];
  List.iter (fun fields ->
    Alcotest.(check bool) "contradictory observation rejected" true
      (Result.is_error (T.of_yojson (set fields))))
    [ [population 1 1]; [population 2 1]; [population 2 2; peak]
    ; [population 3 3]; [population 20 20]
    ; [population 1 2]; [population 314 1]; [population 0 0]
    ; [population 2 0]; [population (-1) (-1)]
    ; [population 313 200; "inter_chunk_ms_p50", `Float 99.]
    ; [population 313 200; "inter_chunk_ms_max", `Null]
    ]
;;

let test_terminal_error_roundtrip () =
  let summary_with_error : T.t =
    T.Streaming_summary
      { provider = "openai_compat"
      ; model = "glm-5.1"
      ; chunk_count = 12
      ; kind_breakdown =
          { thinking = 0
          ; answer = 10
          ; tool_call_start = 0
          ; tool_call_arg_delta = 0
          ; tool_call_complete = 0
          ; substrate = 0
          ; heartbeat = 2
          ; done_ = 0
          }
      ; ttft_ms = Some 110.0
      ; prefill_ms = Some 35.0
      ; total_ms = Some 2_400.0
      ; inter_chunk_population = None
      ; inter_chunk_ms_p50 = Some 25.0
      ; inter_chunk_ms_p95 = Some 60.0
      ; inter_chunk_ms_max = Some 120.0
      ; terminal = T.Terminal_error "stream_idle_timeout_s_exceeded:streaming_answer"
      }
  in
  let json = T.to_yojson summary_with_error in
  match T.of_yojson json with
  | Ok roundtripped ->
    Alcotest.(check bool)
      "terminal-error round-trip"
      true
      (roundtripped = summary_with_error)
  | Error msg -> Alcotest.fail (Printf.sprintf "of_yojson failed: %s" msg)
;;

let test_kind_breakdown_roundtrip () =
  let json = T.streaming_kind_breakdown_to_yojson sample_breakdown in
  match T.streaming_kind_breakdown_of_yojson json with
  | Ok roundtripped ->
    Alcotest.(check bool)
      "kind_breakdown structural equality"
      true
      (roundtripped = sample_breakdown)
  | Error msg -> Alcotest.fail (Printf.sprintf "kind_breakdown of_yojson failed: %s" msg)
;;

let test_terminal_cancelled_roundtrip () =
  let json = T.streaming_terminal_to_yojson T.Terminal_cancelled in
  match T.streaming_terminal_of_yojson json with
  | Ok T.Terminal_cancelled -> ()
  | Ok _ -> Alcotest.fail "expected Terminal_cancelled after roundtrip"
  | Error msg -> Alcotest.fail (Printf.sprintf "terminal of_yojson failed: %s" msg)
;;

(* Agent Core contract TTFT helper tests *)

module Streaming = Llm_provider.Streaming
module Types = Llm_provider.Types

let test_sse_event_message_start_is_not_token () =
  let e = Types.MessageStart { id = "x"; model = "m"; usage = None } in
  Alcotest.(check bool)
    "MessageStart is prelude, not token"
    false
    (Streaming.sse_event_is_first_token_signal e)
;;

let test_sse_event_text_delta_is_token () =
  let e = Types.ContentBlockDelta { index = 0; delta = Types.TextDelta "hello" } in
  Alcotest.(check bool)
    "TextDelta with content is a token"
    true
    (Streaming.sse_event_is_first_token_signal e)
;;

let test_sse_event_empty_text_delta_is_not_token () =
  let e = Types.ContentBlockDelta { index = 0; delta = Types.TextDelta "" } in
  Alcotest.(check bool)
    "empty TextDelta is not a token"
    false
    (Streaming.sse_event_is_first_token_signal e)
;;

let test_sse_event_reasoning_details_is_token_not_deliverable () =
  let detail : Types.reasoning_detail =
    { raw = `Assoc [ "text", `String "thinking..." ]; text = Some "thinking..." }
  in
  let e =
    Types.ContentBlockDelta
      { index = 0
      ; delta =
          Types.ReasoningDetailsDelta { reasoning_content = None; details = [ detail ] }
      }
  in
  Alcotest.(check bool)
    "ReasoningDetailsDelta is a token"
    true
    (Streaming.sse_event_is_first_token_signal e);
  Alcotest.(check bool)
    "ReasoningDetailsDelta is not deliverable progress"
    false
    (Streaming.sse_event_is_deliverable_progress_signal e)
;;

let test_sse_event_ping_is_not_token () =
  Alcotest.(check bool)
    "Ping is not a token"
    false
    (Streaming.sse_event_is_first_token_signal Types.Ping)
;;

let () =
  Alcotest.run
    "Agent Core contract Streaming_summary"
    [ ( "yojson"
      , [ Alcotest.test_case
            "Streaming_summary round-trip (Terminal_done)"
            `Quick
            test_yojson_roundtrip_summary
        ; Alcotest.test_case "gap population replay" `Quick test_gap_population_replay
        ; Alcotest.test_case
            "Streaming_summary round-trip (Terminal_error)"
            `Quick
            test_terminal_error_roundtrip
        ; Alcotest.test_case
            "streaming_kind_breakdown round-trip"
            `Quick
            test_kind_breakdown_roundtrip
        ; Alcotest.test_case
            "streaming_terminal Cancelled round-trip"
            `Quick
            test_terminal_cancelled_roundtrip
        ] )
    ; ( "Agent Core contract token classification"
      , [ Alcotest.test_case
            "sse_event_is_first_token_signal: MessageStart rejected"
            `Quick
            test_sse_event_message_start_is_not_token
        ; Alcotest.test_case
            "sse_event_is_first_token_signal: TextDelta accepted"
            `Quick
            test_sse_event_text_delta_is_token
        ; Alcotest.test_case
            "sse_event_is_first_token_signal: empty TextDelta rejected"
            `Quick
            test_sse_event_empty_text_delta_is_not_token
        ; Alcotest.test_case
            "sse_event_is_first_token_signal: ReasoningDetailsDelta hidden"
            `Quick
            test_sse_event_reasoning_details_is_token_not_deliverable
        ; Alcotest.test_case
            "sse_event_is_first_token_signal: Ping rejected"
            `Quick
            test_sse_event_ping_is_not_token
        ] )
    ]
;;
