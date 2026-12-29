(* The other outcomes carry an error's reason or the resource in conflict. *)
let outcomes_without_text =
  List.map Keeper_tool_outcome.to_json
    [ Keeper_tool_outcome.Progress
    ; Keeper_tool_outcome.No_progress { reason = Keeper_tool_outcome.No_work_available }
    ]

let outcome_fields disposition =
  [ "disposition", Tool_measurement.disposition_to_yojson disposition
  ; "success", Json_encode.bool_opt (Tool_measurement.terminal_success disposition)
  ]

let outcome_tag = function
  | Tool_measurement.Completed -> "success"
  | Tool_measurement.Deferred -> "deferred"
  | Tool_measurement.Failed -> "failure"

let is_call_metadata = function
  | "disposition", raw -> Result.is_ok (Tool_measurement.disposition_of_yojson raw)
  | "success", `Null -> true
  | ("tool_name" | "source" | "provider" | "keeper_name"), `String _ -> true
  | ("success" | "tool_io_redacted"), `Bool _ -> true
  | ("duration_ms" | "agent_core_turn" | "keeper_turn_id"), (`Int _ | `Null) -> true
  | "task_id", `String id -> Result.is_ok (Validation.Id_shape.parse id)
  | ("task_id" | "error" | "tool_args_preview" | "typed_outcome"), `Null -> true
  | "typed_outcome", outcome -> List.exists (Yojson.Safe.equal outcome) outcomes_without_text
  | _ -> false

let without_words (event : Activity_graph.event) =
  let fields =
    match event.payload with
    | `Assoc fields -> List.filter is_call_metadata fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
  in
  { event with payload = `Assoc fields }
