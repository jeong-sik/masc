(** Translate producer contracts at the edge. The extracted planner owns
    admission, dependency edges, wave sizes and execution partitions. *)

let admit ~completion scheduled =
  Tool_batch_laws.terminal_admission
    (fun call ->
       match completion call with
       | Tool_contract.Continue_after_success -> false
       | Tool_contract.Terminal_after_success _ -> true)
    scheduled
;;

let prepare f = function
  | Tool_batch_laws.Ordinary_calls calls -> Tool_batch_laws.Ordinary_calls (List.map f calls)
  | Tool_batch_laws.Isolated_terminal only -> Tool_batch_laws.Isolated_terminal (f only)
  | Tool_batch_laws.Refused_mix _ as refusal -> refusal
;;

let plan ~resource_scopes ~execution_mode decision =
  Tool_batch_laws.plan_admission
    Tool_contract.Resource_scope.conflicts
    resource_scopes
    (fun call ->
       match execution_mode call with
       | Tool_contract.Concurrent -> Tool_batch_laws.Concurrent
       | Tool_contract.Serial -> Tool_batch_laws.Serial)
    decision
;;
