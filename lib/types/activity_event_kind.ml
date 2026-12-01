type tool_execution =
  | External_tool_called
  | Keeper_in_turn_tool_executed

type keeper_turn =
  | Completed
  | Input_required
  | Blocked
  | Cancelled
  | Skipped

type t =
  | Tool_execution of tool_execution
  | Keeper_turn of keeper_turn
  | Other of string

let to_string = function
  | Tool_execution External_tool_called -> "tool.called"
  | Tool_execution Keeper_in_turn_tool_executed -> "keeper.tool_exec"
  | Keeper_turn Completed -> "keeper.turn_completed"
  | Keeper_turn Input_required -> "keeper.turn_input_required"
  | Keeper_turn Blocked -> "keeper.turn_blocked"
  | Keeper_turn Cancelled -> "keeper.turn_cancelled"
  | Keeper_turn Skipped -> "keeper.turn_skipped"
  | Other name -> name
;;

let tool_executions =
  [ Tool_execution External_tool_called; Tool_execution Keeper_in_turn_tool_executed ]
;;

let known_kinds =
  tool_executions
  @ [ Keeper_turn Completed
    ; Keeper_turn Input_required
    ; Keeper_turn Blocked
    ; Keeper_turn Cancelled
    ; Keeper_turn Skipped
    ]
;;

let of_string name =
  match List.find_opt (fun kind -> String.equal (to_string kind) name) known_kinds with
  | Some kind -> kind
  | None -> Other name
;;

let tool_execution_tags = List.map to_string tool_executions
