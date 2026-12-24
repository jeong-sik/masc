(* The wire vocabulary a persisted provider timeout is read back through.

   A record rehydrated from disk has no typed error left, only its code
   string, and [classify_provider_runtime_error_record] turns that string into
   the phase the runtime acts on.

   A crossed pair does not fail anything: it reports one timeout as another,
   which is a wrong reason on an operator's screen and a wrong bucket in the
   metric. So every label is written out here. *)

open Masc
module KPB = Keeper_provider_runtime_boundary
module Http_error = Llm_provider.Http_error

let timeout_prefix = "provider_error_timeout:"
let network_prefix = "provider_error_network:timeout:"

let phase_of code =
  match KPB.classify_provider_runtime_error_record ~code () with
  | KPB.Provider_timeout { phase; _ } -> phase
  | KPB.No_timeout_observed ->
      Alcotest.failf "%S was not read as a provider timeout at all" code

let idle_labels =
  [ "streaming_answer", Http_error.Streaming_answer
  ; "streaming_thinking", Http_error.Streaming_thinking
  ; "streaming_tool_call", Http_error.Streaming_tool_call
  ; "streaming_heartbeat", Http_error.Streaming_heartbeat
  ; "streaming_substrate", Http_error.Streaming_substrate
  ; "streaming_done", Http_error.Streaming_done
  ; "streaming_unknown", Http_error.Streaming_unknown
  ]

let canonical_phases =
  [ "first_token", Http_error.First_token
  ; "http_operation", Http_error.Http_operation
  ; "non_streaming_body", Http_error.Non_streaming_body
  ; "stream_body", Http_error.Stream_body
  ; "stream_idle:streaming_unknown", Http_error.Stream_idle Http_error.Streaming_unknown
  ; "provider_step", Http_error.Provider_step
  ; "wall_clock", Http_error.Wall_clock
  ; "capacity_backpressure", Http_error.Capacity_backpressure
  ; "queue", Http_error.Queue
  ; "unknown_timeout", Http_error.Unknown_timeout
  ]

let test_every_idle_label_keeps_its_own_state () =
  List.iter
    (fun (label, state) ->
      Alcotest.(check string)
        (label ^ " is the canonical written idle label")
        ("stream_idle:" ^ label)
        (Http_error.timeout_phase_to_label (Http_error.Stream_idle state));
      Alcotest.(check bool)
        (label ^ " reads back as its own idle state")
        true
        (phase_of (timeout_prefix ^ "stream_idle:" ^ label)
         = Some (Http_error.Stream_idle state)))
    idle_labels

let test_every_phase_label_keeps_its_own_phase () =
  List.iter
    (fun (label, phase) ->
      Alcotest.(check bool)
        (label ^ " reads back as its own phase")
        true
        (phase_of (timeout_prefix ^ label) = Some phase))
    canonical_phases

let test_every_phase_writes_its_canonical_label () =
  List.iter
    (fun (label, phase) ->
      Alcotest.(check string)
        (label ^ " is the canonical written label")
        label
        (Http_error.timeout_phase_to_label phase))
    canonical_phases

(* Two wire prefixes carry the same vocabulary. A label recognized under one
   and not the other is a timeout that reads as phaseless depending on which
   producer wrote it. *)
let test_both_wire_prefixes_read_the_same_label () =
  List.iter
    (fun (label, phase) ->
      Alcotest.(check bool)
        (label ^ " reads the same under the network prefix")
        true
        (phase_of (network_prefix ^ label) = Some phase))
    canonical_phases

(* A label this build does not know is a timeout with no phase, not a wrong
   phase. The distinction is the whole point of the option: a reader that gets
   [None] says it cannot tell, and one that gets a phase acts on it. *)
let test_an_unknown_label_has_no_phase_rather_than_a_wrong_one () =
  Alcotest.(check bool)
    "an unknown label is a timeout"
    true
    (match
       KPB.classify_provider_runtime_error_record
         ~code:(timeout_prefix ^ "a_phase_this_build_does_not_know")
         ()
     with
     | KPB.Provider_timeout { phase = None; _ } -> true
     | KPB.Provider_timeout _ | KPB.No_timeout_observed -> false)

let test_a_code_that_is_not_a_timeout_is_not_read_as_one () =
  List.iter
    (fun code ->
      Alcotest.(check bool)
        (code ^ " is not a provider timeout")
        true
        (match
           KPB.classify_provider_runtime_error_record ~code ()
         with
         | KPB.No_timeout_observed -> true
         | KPB.Provider_timeout _ -> false))
    [ "provider_error_refused"; "provider_error_network:reset"; "" ]

let () =
  Alcotest.run
    "keeper_provider_timeout_labels"
    [ ( "vocabulary"
      , [ Alcotest.test_case "every idle label keeps its own state" `Quick
            test_every_idle_label_keeps_its_own_state
        ; Alcotest.test_case "every phase label keeps its own phase" `Quick
            test_every_phase_label_keeps_its_own_phase
        ; Alcotest.test_case "every phase writes its canonical label" `Quick
            test_every_phase_writes_its_canonical_label
        ; Alcotest.test_case "both wire prefixes read the same label" `Quick
            test_both_wire_prefixes_read_the_same_label
        ; Alcotest.test_case "an unknown label has no phase" `Quick
            test_an_unknown_label_has_no_phase_rather_than_a_wrong_one
        ; Alcotest.test_case "a code that is not a timeout is not read as one"
            `Quick test_a_code_that_is_not_a_timeout_is_not_read_as_one
        ] )
    ]
