open Agent_core_test_deps
open Llm_provider
open Capability_profile

let rules =
  [ holds "thinking_control_format derives equal and show" (fun () ->
      equal_thinking_control_format No_thinking_control No_thinking_control
      && (not (equal_thinking_control_format No_thinking_control Reasoning_effort))
      && String.length (show_thinking_control_format Reasoning_effort) > 0)
  ; holds "the router's ladder carries every level it maps, and no off value" (fun () ->
      match
        (capabilities_of_preset Capability_preset.Openrouter).accepted_reasoning_efforts
      with
      | None -> false
      | Some accepted ->
        (* The omission is the decision, so it is the assertion: a request asking
           this router to stop thinking is refused here rather than mapped to a
           neighbouring level and returned as a thinking-free reply. *)
        (not (List.mem Reasoning_effort.None_ accepted))
        && List.for_all
             (fun effort -> List.mem effort accepted)
             [ Reasoning_effort.Minimal
             ; Reasoning_effort.Low
             ; Reasoning_effort.Medium
             ; Reasoning_effort.High
             ; Reasoning_effort.XHigh
             ; Reasoning_effort.Max
             ])
  ]
;;

let suites = [ "capability_profile", rules ]
