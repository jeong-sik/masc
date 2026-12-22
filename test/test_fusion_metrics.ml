(* Fusion deliberation OTel metrics wiring. *)

open Alcotest
open Masc

(* The keeper.world event-row prose this suite asserts (the fusion
   completion titles) moved out of the .ml sources into
   config/prompts/keeper.md as world.* keys, rendered through the prompt
   registry at observation time. This executable never pinned a markdown
   dir, so prompt resolution depended on whatever the host/dune context
   happened to expose — green on developer machines, bare-data fallbacks
   inside the CI dune sandbox. *)
let () =
  Masc.Prompt_defaults.init ()
;;

let sample_usage : Fusion_types.usage =
  { Fusion_types.input_tokens = 100; output_tokens = 50 }

let sample_synthesis : Fusion_types.judge_synthesis =
  { Fusion_types.consensus = []
  ; contradictions = []
  ; partial_coverage = []
  ; unique_insights = []
  ; blind_spots = []
  ; resolved_answer = "ok"
  ; decision = Fusion_types.Answer "ok"
  }

let test_labels () =
  check string "outcome synthesized" "synthesized"
    (Fusion_metrics.judge_outcome_label
       (Fusion_types.Synthesized
          { Fusion_types.role = Single; synthesis = sample_synthesis; usage = sample_usage }));
  check string "outcome failed" "failed"
    (Fusion_metrics.judge_outcome_label
       (Fusion_types.Judge_failed
          { Fusion_types.failed_role = First "p1"
          ; failure = Fusion_types.Provider_error "boom"
          ; usage = sample_usage
          }))

let test_record_judge_execution_emits () =
  let before =
    Otel_metric_store.metric_value_or_zero
      Fusion_metrics.metric_fusion_judge_executions_total
      ~labels:[ "role", "single"; "outcome", "synthesized" ]
      ()
  in
  Fusion_metrics.record_judge_execution
    (Fusion_types.Synthesized
       { Fusion_types.role = Single; synthesis = sample_synthesis; usage = sample_usage });
  let after =
    Otel_metric_store.metric_value_or_zero
      Fusion_metrics.metric_fusion_judge_executions_total
      ~labels:[ "role", "single"; "outcome", "synthesized" ]
      ()
  in
  check (float 0.0) "counter incremented by 1.0" (before +. 1.0) after

let () =
  run "fusion_metrics"
    [ ( "labels"
      , [ test_case "outcome labels" `Quick test_labels ] )
    ; ( "emission"
      , [ test_case "record_judge_execution increments counter" `Quick
            test_record_judge_execution_emits
        ] )
    ]
