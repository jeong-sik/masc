module Types = Sse_event_t
module Json = Sse_event_j

let dashboard_observation_changed_payload_to_json payload =
  Yojson.Safe.from_string
    (Json.string_of_dashboard_observation_changed_payload payload)
;;

let dashboard_observation_changed_payload_of_json json =
  match
    Json.dashboard_observation_changed_payload_of_string
      (Yojson.Safe.to_string json)
  with
  | payload ->
      let nonempty value = not (String.equal (String.trim value) "") in
      let valid_scope = match payload.scope with
        | `Workspace -> true
        | `Keeper keeper -> nonempty keeper
        | `Operation { keeper_name; operation_id } ->
            nonempty keeper_name && nonempty operation_id
        | `Artifact artifact_id -> nonempty artifact_id
      in
      if valid_scope
      then Ok payload
      else Error "observation scope identifiers must be non-empty"
  | exception (Atdgen_runtime.Oj_run.Error detail | Yojson.Json_error detail) ->
      Error detail
;;

let dashboard_observation_topic_of_wire name =
  match
    Json.dashboard_observation_topic_of_string
      (Yojson.Safe.to_string (`String name))
  with
  | topic -> Some topic
  | exception (Atdgen_runtime.Oj_run.Error _ | Yojson.Json_error _) -> None
;;

(** Encode the typed [agent_failed] payload independently from its delivery
    envelope. *)
let agent_failed_payload
      ~(agent_name : string)
      ~(task_id : string)
      ~(elapsed_s : float)
      ~(error : string)
      ~(error_domain : string)
      ~(error_code : string)
      ~(error_retryable : bool)
      ~(error_detail : Yojson.Safe.t)
  : Yojson.Safe.t
  =
  let p : Sse_event_t.agent_failed_payload =
    { agent_name
    ; task_id
    ; elapsed_s
    ; error
    ; error_domain
    ; error_code
    ; error_retryable
    ; error_detail
    }
  in
  Yojson.Safe.from_string (Sse_event_j.string_of_agent_failed_payload p)
;;

module Internal_agent_runs = struct
  let event_type = "internal_agent_runs_changed"

  type registry =
    | Verification
    | Goal_verification
    | Exact_lane

  let registry_to_wire = function
    | Verification -> "verification"
    | Goal_verification -> "goal_verification"
    | Exact_lane -> "exact_lane"
  ;;

  let registry_of_wire = function
    | "verification" -> Some Verification
    | "goal_verification" -> Some Goal_verification
    | "exact_lane" -> Some Exact_lane
    | _ -> None
  ;;

  let to_json registry =
    `Assoc [ "type", `String event_type; "registry", `String (registry_to_wire registry) ]
  ;;
end

module Board_event = struct
  type kind =
    | Board_changed
    | Post_created
    | Comment_added
    | Post_voted
    | Comment_voted
    | Reaction_changed
    | Post_changed

  let kind_to_string = function
    | Board_changed -> "board_changed"
    | Post_created -> "post_created"
    | Comment_added -> "comment_added"
    | Post_voted -> "post_voted"
    | Comment_voted -> "comment_voted"
    | Reaction_changed -> "reaction_changed"
    | Post_changed -> "post_changed"
  ;;

  let all_kinds =
    [ Board_changed
    ; Post_created
    ; Comment_added
    ; Post_voted
    ; Comment_voted
    ; Reaction_changed
    ; Post_changed
    ]
  ;;

  let kind_of_string name =
    List.find_map
      (fun kind ->
         if String.equal name (kind_to_string kind) then Some kind else None)
      all_kinds
  ;;

  let is_board_kind name = Option.is_some (kind_of_string name)
end

module Workspace_dataset = struct
  let event_type = "workspace_dataset_changed"

  type kind = Sse_event_t.workspace_dataset_kind

  (* atdgen writes a variant without an argument as a JSON string, so the
     name is the content of that string. No kind has an argument; one that
     gained an argument would have no single name to return. *)
  let kind_to_wire (kind : kind) =
    match
      Yojson.Safe.from_string (Sse_event_j.string_of_workspace_dataset_kind kind)
    with
    | `String name -> name
    | `Assoc _ | `List _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null ->
      invalid_arg "Sse_event.Workspace_dataset.kind_to_wire: kind is not a bare name"
  ;;

  let kind_of_wire name : kind option =
    match
      Sse_event_j.workspace_dataset_kind_of_string
        (Yojson.Safe.to_string (`String name))
    with
    | kind -> Some kind
    | exception (Atdgen_runtime.Oj_run.Error _ | Yojson.Json_error _) -> None
  ;;
end
