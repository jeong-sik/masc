open Agent_core_test_deps
open Agent_core_base
open Agent_core_protocol
open Agent_core__
open Agent_tool_execution_types

let rules =
  [ holds "durability failure dominates an earlier observer failure" (fun () ->
      let schedule : Tool_contract.schedule =
        { planned_index = 0
        ; batch_index = 0
        ; batch_size = 1
        ; execution_mode = Tool_contract.Serial
        }
      in
      let invocation =
        Tool_contract.Invocation.create
          ~tool_use_id:"priority"
          ~turn:0
          ~schedule
          ~completion:Tool_contract.Continue_after_success
      in
      let observer =
        Observer_failure
          { invocation
          ; exception_ = Failure "observer"
          ; backtrace = Printexc.get_callstack 1
          }
      in
      match
        prefer_failure (Some observer) (Durability_failure { invocation; detail = "lost" })
      with
      | Some (Durability_failure _) -> true
      | Some (Hook_failure _ | Observer_failure _) | None -> false)
  ]
;;

let suites = [ "agent_tool_execution_types", rules ]
