open Agent_core_test_deps
open Llm_provider
open Tool_call_id_wire

let rules =
  [ holds "wire_id_for_openai preserves short compliant ids and bounds long ones" (fun () ->
      let short = "call_abc-123" in
      let legacy = "call_agent_core_0123456789abcdef0123456789abcdef_12345_0" in
      let legacy2 = "call_agent_core_0123456789abcdef0123456789abcdef_12345_1" in
      let mapped1 = wire_id_for_openai legacy in
      let mapped2 = wire_id_for_openai legacy2 in
      String.equal (wire_id_for_openai short) short
      && String.length mapped1 <= openai_max_length
      && String.length mapped2 <= openai_max_length
      && String.equal mapped1 (wire_id_for_openai legacy)
      && not (String.equal mapped1 mapped2))
  ; holds "wire_id_for_anthropic maps refused characters and keeps ids apart" (fun () ->
      let accepted = function
        | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true
        | _ -> false
      in
      let valid = "toolu_01ABC-def" in
      let colon = wire_id_for_anthropic "functions.bash:0" in
      let dot = wire_id_for_anthropic "functions_bash.0" in
      String.equal (wire_id_for_anthropic valid) valid
      && String.length colon <= anthropic_max_length
      && String.for_all accepted colon
      && String.for_all accepted dot
      && not (String.equal colon dot))
  ]
;;

let suites = [ "tool_call_id_wire", rules ]
