open Alcotest
module Effort = Llm_provider.Reasoning_effort

let command reasoning_effort =
  Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands
    (Runtime_claude_command.default_config ~cwd:"/tmp") ~dynamic_tools:[]
    ~reasoning_effort ~session_mode:Runtime_claude_turn.Start
    ~session_id:"11111111-1111-4111-8111-111111111111"
;;

let test_unadmitted_tiers_are_rejected () =
  List.iter (fun effort -> match command (Some effort) with
    | Error (Runtime_claude_error.Invalid_config _) -> ()
    | Error error -> fail (Runtime_claude_error.error_to_string error)
    | Ok _ -> fail ("unadmitted " ^ Effort.to_string effort ^ " reached native argv"))
    [Effort.Minimal; Ultra]
;;

let test_native_admission_preserves_explicit_intent () =
  List.iter (fun (requested, expected_effort, expected_thinking) ->
    let argv = match command requested with
      | Ok argv -> argv | Error error -> fail (Runtime_claude_error.error_to_string error) in
    let rec flag name = function
      | key :: value :: _ when String.equal name key -> Some value
      | _ :: rest -> flag name rest
      | [] -> None in
    check (option string) "admitted effort flag" expected_effort (flag "--effort" argv);
    check (option string) "omission differs from disabled thinking" expected_thinking (flag "--thinking" argv))
    [None, None, None;
     Some Effort.None_, None, Some "disabled";
     Some Low, Some "low", None;
     Some Medium, Some "medium", None;
     Some High, Some "high", None;
     Some XHigh, Some "xhigh", None;
     Some Max, Some "max", None]
;;

let test_legacy_keeper_efforts_use_native_tiers () =
  let admitted effort =
    Runtime_claude_command.cli_admitted_reasoning_effort effort |> Effort.to_string
  in
  check string "minimal maps to low" "low" (admitted Effort.Minimal);
  check string "ultra maps to max" "max" (admitted Effort.Ultra)
;;

let () = run "Claude native effort admission"
  ["native vocabulary",[
    test_case "legacy Keeper efforts use native tiers" `Quick test_legacy_keeper_efforts_use_native_tiers;
    test_case "unsupported raw tiers never reach argv" `Quick test_unadmitted_tiers_are_rejected;
    test_case "admitted argv preserves all explicit intent" `Quick test_native_admission_preserves_explicit_intent]]
;;
