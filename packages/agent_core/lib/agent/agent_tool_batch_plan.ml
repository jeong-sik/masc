(** Immutable admission and scheduling plan for one tool-use turn. *)

module Index_map = Map.Make (Int)

type 'a scoped_node =
  { local_index : int
  ; value : 'a
  ; predecessors : int list
  ; batch_offset : int
  }

type 'a scoped_group =
  { nodes : 'a scoped_node list
  ; batch_sizes : int Index_map.t
  }

type 'a execution_batch =
  | Concurrent_batch of 'a list
  | Serial_batch of 'a
  | Scoped_batch of 'a scoped_group

type 'a t =
  | Admitted of 'a execution_batch list
  | Rejected_terminal_mix of 'a list

let of_laws_node (node : ('a, 'r) Tool_batch_laws.scoped_node) =
  { local_index = node.Tool_batch_laws.local_index
  ; value = node.Tool_batch_laws.value
  ; predecessors = node.Tool_batch_laws.predecessors
  ; batch_offset = node.Tool_batch_laws.batch_offset
  }
;;

let of_laws_group (group : ('a, 'r) Tool_batch_laws.scoped_group) =
  let nodes = List.map of_laws_node group.Tool_batch_laws.nodes in
  let batch_sizes =
    List.fold_left
      (fun counts (offset, size) -> Index_map.add offset size counts)
      Index_map.empty
      group.Tool_batch_laws.batch_sizes
  in
  { nodes; batch_sizes }
;;

let of_laws_batch = function
  | Tool_batch_laws.Concurrent_batch values -> Concurrent_batch values
  | Tool_batch_laws.Serial_batch value -> Serial_batch value
  | Tool_batch_laws.Scoped_batch group -> Scoped_batch (of_laws_group group)
;;

let of_laws_plan = function
  | Tool_batch_laws.Plan_admitted batches -> Admitted (List.map of_laws_batch batches)
  | Tool_batch_laws.Rejected_terminal_mix values -> Rejected_terminal_mix values
;;

let scoped_group calls =
  Tool_batch_laws.build_scoped_group Tool_contract.Resource_scope.conflicts calls
  |> of_laws_group
;;

let execution_batches ~execution_mode ~resource_scopes tool_uses =
  let execution_mode value =
    match execution_mode value with
    | Tool_contract.Concurrent -> Tool_batch_laws.Concurrent
    | Tool_contract.Serial -> Tool_batch_laws.Serial
  in
  Tool_batch_laws.execution_batches
    Tool_contract.Resource_scope.conflicts
    resource_scopes
    execution_mode
    tool_uses
  |> List.map of_laws_batch
;;

let create ?(resource_scopes = fun _ -> None) ~execution_mode ~completion scheduled =
  let terminal tool_use =
    match completion tool_use with
    | Tool_contract.Continue_after_success -> false
    | Tool_contract.Terminal_after_success _ -> true
  in
  Tool_batch_laws.create
    Tool_contract.Resource_scope.conflicts
    terminal
    resource_scopes
    (fun tool_use ->
      match execution_mode tool_use with
      | Tool_contract.Concurrent -> Tool_batch_laws.Concurrent
      | Tool_contract.Serial -> Tool_batch_laws.Serial)
    scheduled
  |> of_laws_plan
;;

let effective_limit = Tool_batch_laws.effective_limit
