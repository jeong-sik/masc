(** Exact identities shared by Keeper delivery producers and consumers. *)
module Request_id = struct
  type t = string

  let max_length = 128

  let of_string value =
    let length = String.length value in
    let rec valid_chars index =
      if index = length
      then true
      else
        match value.[index] with
        | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.' ->
          valid_chars (index + 1)
        | _ -> false
    in
    if length = 0
    then Error "Keeper request id must not be empty"
    else if length > max_length
    then Error "Keeper request id exceeds 128 bytes"
    else if String.equal value "." || String.equal value ".."
    then Error "Keeper request id must not be a path segment"
    else if valid_chars 0
    then Ok value
    else Error "Keeper request id contains an unsupported character"
  ;;

  let to_string value = value
  let equal = String.equal
end

type approval_input_binding =
  { approval_id : Request_id.t
  ; input_fingerprint : Agent_core_sha256.t
  }

type delivery_key =
  | Operation of Request_id.t
  | Operation_checkpoint of { operation_id : Request_id.t; checkpoint : Keeper_checkpoint_ref.t }
  | Operation_native of { operation_id : Request_id.t; continuation_id : Request_id.t }
  | Workspace_message of Request_id.t
  | Connector_message of Request_id.t
  | Approval_lifecycle of Request_id.t
  | Autonomous_turn of Ids.Turn_ref.t
  | Operator_reply of Request_id.t

type transcript_slot =
  | Accepted_user
  | Tool_call of
      { execution_id : Ids.Execution_id.t
      ; ordinal : int
      }
  | Tool_delivery of { ordinal : int }
  | Terminal_result
  | Settled_failure
  | Approval_request
  | Approval_resolution
  | Approval_replay
  | Approval_replay_correction
  | Approval_continuation
  | Autonomous_input_binding of approval_input_binding list

type delivery_provenance =
  { delivery_key : delivery_key
  ; transcript_slot : transcript_slot
  }

open Result.Syntax

let approval_input_binding ~approval_id ~input_fingerprint =
  let+ approval_id = Request_id.of_string approval_id in
  { approval_id; input_fingerprint }
;;

let validate_approval_input_bindings inputs =
  let module Approval_ids = Set.Make (String) in
  let rec inspect seen = function
    | [] -> Ok ()
    | input :: rest ->
      let id = Request_id.to_string input.approval_id in
      if Approval_ids.mem id seen then Error "duplicate approval in autonomous input binding"
      else inspect (Approval_ids.add id seen) rest in
  match inputs with
  | [] -> Error "autonomous input binding must not be empty"
  | _ :: _ -> inspect Approval_ids.empty inputs
;;

let approval_input_bindings_equal = List.equal (fun left right ->
  Request_id.equal left.approval_id right.approval_id
  && Agent_core_sha256.equal left.input_fingerprint right.input_fingerprint)
;;

let assoc_field name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "missing delivery identity field %S" name)
;;

let validate_fields ~context ~expected fields =
  let rec loop seen = function
    | [] ->
      (match List.find_opt (fun name -> not (List.mem name seen)) expected with
       | Some name -> Error (Printf.sprintf "%s is missing field %S" context name)
       | None -> Ok ())
    | (name, _) :: rest ->
      if List.mem name seen
      then Error (Printf.sprintf "%s has duplicate field %S" context name)
      else if not (List.mem name expected)
      then Error (Printf.sprintf "%s has unknown field %S" context name)
      else loop (name :: seen) rest
  in
  loop [] fields
;;

let string_field name fields =
  let* value = assoc_field name fields in
  match value with
  | `String value -> Ok value
  | _ -> Error (Printf.sprintf "delivery identity field %S must be a string" name)
;;

let delivery_key_to_yojson = function
  | Operation operation_id ->
    `Assoc
      [ "kind", `String "operation"
      ; "operation_id", `String (Request_id.to_string operation_id)
      ]
  | Operation_checkpoint {operation_id; checkpoint} ->
    `Assoc ["kind", `String "operation_checkpoint";
      "operation_id", `String (Request_id.to_string operation_id);
      "trace_id", `String (Keeper_id.Trace_id.to_string checkpoint.trace_id);
      "turn_count", `Int checkpoint.turn_count;
      "sha256", `String (Agent_core_sha256.to_hex checkpoint.sha256)]
  | Operation_native {operation_id; continuation_id} ->
    `Assoc ["kind", `String "operation_native";
      "operation_id", `String (Request_id.to_string operation_id);
      "continuation_id", `String (Request_id.to_string continuation_id)]
  | Workspace_message request_id ->
    `Assoc
      [ "kind", `String "workspace_message"
      ; "request_id", `String (Request_id.to_string request_id)
      ]
  | Connector_message event_id ->
    `Assoc [ "kind", `String "connector_message";
      "event_id", `String (Request_id.to_string event_id) ]
  | Approval_lifecycle approval_id ->
    `Assoc
      [ "kind", `String "approval_lifecycle"
      ; "approval_id", `String (Request_id.to_string approval_id)
      ]
  | Autonomous_turn turn_ref ->
    `Assoc [ "kind", `String "autonomous_turn"; "turn_ref", Ids.Turn_ref.to_yojson turn_ref ]
  | Operator_reply operation_id ->
    `Assoc [ "kind", `String "operator_reply";
      "operation_id", `String (Request_id.to_string operation_id) ]
;;

let is_operator_reply = function
  | Operator_reply (_ : Request_id.t) -> true
  | Operation _ | Operation_checkpoint _ | Operation_native _
  | Workspace_message _ | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _ -> false
;;

let delivery_key_of_yojson = function
  | `Assoc fields ->
    let* kind = string_field "kind" fields in
    (match kind with
     | "operation" ->
       let* () =
         validate_fields
           ~context:"operation delivery identity"
           ~expected:[ "kind"; "operation_id" ]
           fields
       in
       let* operation_id = string_field "operation_id" fields in
       let* operation_id = Request_id.of_string operation_id in
       Ok (Operation operation_id)
     | "operation_checkpoint" ->
       let* () = validate_fields ~context:"checkpointed operation delivery identity"
         ~expected:["kind"; "operation_id"; "trace_id"; "turn_count"; "sha256"] fields in
       let* operation_id = string_field "operation_id" fields in
       let* operation_id = Request_id.of_string operation_id in
       let* trace_id = string_field "trace_id" fields in
       let* trace_id = Keeper_id.Trace_id.of_string trace_id in
       let* turn_count = match List.assoc_opt "turn_count" fields with
         | Some (`Int value) -> Ok value | _ -> Error "checkpoint turn count must be an integer" in
       let* sha256 = string_field "sha256" fields in
       let invalid _ = "invalid checkpoint delivery identity" in
       let* sha256 = Agent_core_sha256.of_hex sha256 |> Result.map_error invalid in
       let* checkpoint = Keeper_checkpoint_ref.of_persisted ~trace_id ~turn_count ~sha256
         |> Result.map_error invalid in
       Ok (Operation_checkpoint {operation_id; checkpoint})
     | "operation_native" ->
       let* () = validate_fields ~context:"native operation delivery identity"
         ~expected:["kind"; "operation_id"; "continuation_id"] fields in
       let* operation_id = string_field "operation_id" fields in
       let* operation_id = Request_id.of_string operation_id in
       let* continuation_id = string_field "continuation_id" fields in
       let* continuation_id = Request_id.of_string continuation_id in
       Ok (Operation_native {operation_id; continuation_id})
     | "workspace_message" ->
       let* () =
         validate_fields
           ~context:"workspace message delivery identity"
           ~expected:[ "kind"; "request_id" ]
           fields
       in
       let* request_id = string_field "request_id" fields in
       let* request_id = Request_id.of_string request_id in
       Ok (Workspace_message request_id)
     | "connector_message" ->
       let* () = validate_fields ~context:"connector message delivery identity"
         ~expected:["kind"; "event_id"] fields in
       let* event_id = string_field "event_id" fields in
       let* event_id = Request_id.of_string event_id in
       Ok (Connector_message event_id)
     | "approval_lifecycle" ->
       let* () =
         validate_fields
           ~context:"approval lifecycle delivery identity"
           ~expected:[ "kind"; "approval_id" ]
           fields
       in
       let* approval_id = string_field "approval_id" fields in
       let* approval_id = Request_id.of_string approval_id in
       Ok (Approval_lifecycle approval_id)
     | "autonomous_turn" ->
       let* () = validate_fields ~context:"autonomous turn delivery identity"
         ~expected:[ "kind"; "turn_ref" ] fields in
       let* turn_ref = assoc_field "turn_ref" fields in
       let* turn_ref = Ids.Turn_ref.of_yojson turn_ref in
       Ok (Autonomous_turn turn_ref)
     | "operator_reply" ->
       let* () = validate_fields ~context:"operator reply delivery identity"
         ~expected:[ "kind"; "operation_id" ] fields in
       let* operation_id = string_field "operation_id" fields in
       let* operation_id = Request_id.of_string operation_id in
       Ok (Operator_reply operation_id)
     | _ -> Error (Printf.sprintf "unsupported delivery identity kind %S" kind))
  | _ -> Error "delivery identity must be an object"
;;

let delivery_key_equal left right =
  match left, right with
  | Operation left, Operation right -> Request_id.equal left right
  | Operation_checkpoint left, Operation_checkpoint right ->
    Request_id.equal left.operation_id right.operation_id
    && Keeper_checkpoint_ref.equal left.checkpoint right.checkpoint
  | Operation_native left, Operation_native right ->
    Request_id.equal left.operation_id right.operation_id
    && Request_id.equal left.continuation_id right.continuation_id
  | Workspace_message left, Workspace_message right -> Request_id.equal left right
  | Connector_message left, Connector_message right -> Request_id.equal left right
  | Approval_lifecycle left, Approval_lifecycle right -> Request_id.equal left right
  | Autonomous_turn left, Autonomous_turn right -> Ids.Turn_ref.equal left right
  | Operator_reply left, Operator_reply right -> Request_id.equal left right
  | (Operation _ | Operation_checkpoint _ | Operation_native _
    | Workspace_message _ | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _
    | Operator_reply _),
    (Operation _ | Operation_checkpoint _ | Operation_native _
    | Workspace_message _ | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _
    | Operator_reply _) ->
    false
;;

let delivery_key_compare left right =
  let request id = Request_id.to_string id in
  let checkpoint (value : Keeper_checkpoint_ref.t) =
    Keeper_id.Trace_id.to_string value.trace_id, value.turn_count
  in
  let rank = function
    | Operation _ -> 0 | Operation_checkpoint _ -> 1 | Operation_native _ -> 2
    | Workspace_message _ -> 4 | Connector_message _ -> 5
    | Approval_lifecycle _ -> 6 | Autonomous_turn _ -> 7 | Operator_reply _ -> 8
  in
  match left, right with
  | Operation left, Operation right
  | Workspace_message left, Workspace_message right
  | Connector_message left, Connector_message right
  | Approval_lifecycle left, Approval_lifecycle right
  | Operator_reply left, Operator_reply right ->
    String.compare (request left) (request right)
  | Operation_checkpoint left, Operation_checkpoint right ->
    let order =
      Stdlib.compare
        (request left.operation_id, checkpoint left.checkpoint)
        (request right.operation_id, checkpoint right.checkpoint)
    in
    if order <> 0
    then order
    else Agent_core_sha256.compare left.checkpoint.sha256 right.checkpoint.sha256
  | Operation_native left, Operation_native right ->
    Stdlib.compare
      (request left.operation_id, request left.continuation_id)
      (request right.operation_id, request right.continuation_id)
  | Autonomous_turn left, Autonomous_turn right ->
    Stdlib.compare
      (Ids.Turn_ref.trace_id left, Ids.Turn_ref.absolute_turn left)
      (Ids.Turn_ref.trace_id right, Ids.Turn_ref.absolute_turn right)
  | (Operation _ | Operation_checkpoint _ | Operation_native _
    | Workspace_message _ | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _
    | Operator_reply _),
    (Operation _ | Operation_checkpoint _ | Operation_native _
    | Workspace_message _ | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _
    | Operator_reply _) ->
    Int.compare (rank left) (rank right)
;;

let transcript_slot_to_yojson = function
  | Accepted_user -> `Assoc [ "kind", `String "accepted_user" ]
  | Terminal_result -> `Assoc [ "kind", `String "terminal_result" ]
  | Settled_failure -> `Assoc [ "kind", `String "settled_failure" ]
  | Approval_request -> `Assoc [ "kind", `String "approval_request" ]
  | Approval_resolution -> `Assoc [ "kind", `String "approval_resolution" ]
  | Approval_replay -> `Assoc [ "kind", `String "approval_replay" ]
  | Approval_replay_correction ->
    `Assoc [ "kind", `String "approval_replay_correction" ]
  | Approval_continuation -> `Assoc [ "kind", `String "approval_continuation" ]
  | Autonomous_input_binding inputs ->
    `Assoc [ "kind", `String "autonomous_input_binding"
           ; "inputs", `List (List.map (fun input ->
               `Assoc [ "approval_id", `String (Request_id.to_string input.approval_id)
                      ; "input_fingerprint",
                        `String (Agent_core_sha256.to_hex input.input_fingerprint) ]) inputs) ]
  | Tool_call { execution_id; ordinal } ->
    `Assoc
      [ "kind", `String "tool_call"
      ; "execution_id", `String (Ids.Execution_id.to_string execution_id)
      ; "ordinal", `Int ordinal
      ]
  | Tool_delivery { ordinal } ->
    `Assoc [ "kind", `String "tool_delivery"; "ordinal", `Int ordinal ]
;;

let transcript_ordinal fields =
  let* ordinal = assoc_field "ordinal" fields in
  match ordinal with
  | `Int value when value >= 0 -> Ok value
  | _ -> Error "tool transcript ordinal must be a non-negative integer"
;;

let transcript_slot_of_yojson = function
  | `Assoc fields ->
    let* kind = string_field "kind" fields in
    (match kind with
     | "accepted_user" ->
       let* () =
         validate_fields
           ~context:"accepted user transcript slot"
           ~expected:[ "kind" ]
           fields
       in
       Ok Accepted_user
     | "terminal_result" ->
       let* () =
         validate_fields
           ~context:"terminal assistant transcript slot"
           ~expected:[ "kind" ]
           fields
       in
       Ok Terminal_result
     | "settled_failure" ->
       let* () = validate_fields ~context:"settled failure transcript slot"
         ~expected:[ "kind" ] fields in
       Ok Settled_failure
     | "approval_request" ->
       let* () =
         validate_fields
           ~context:"approval request transcript slot"
           ~expected:[ "kind" ]
           fields
       in
       Ok Approval_request
     | "approval_resolution" ->
       let* () =
         validate_fields
           ~context:"approval resolution transcript slot"
           ~expected:[ "kind" ]
           fields
       in
       Ok Approval_resolution
     | "approval_replay" ->
       let* () =
         validate_fields
           ~context:"approval replay transcript slot"
           ~expected:[ "kind" ]
           fields
       in
       Ok Approval_replay
     | "approval_replay_correction" ->
       let* () =
         validate_fields
           ~context:"approval replay correction transcript slot"
           ~expected:[ "kind" ]
           fields
       in
       Ok Approval_replay_correction
     | "approval_continuation" ->
       let* () =
         validate_fields
           ~context:"approval continuation transcript slot"
           ~expected:[ "kind" ]
           fields
       in
       Ok Approval_continuation
     | "autonomous_input_binding" ->
       let* () = validate_fields ~context:"autonomous input binding slot"
         ~expected:[ "kind"; "inputs" ] fields in
       let* inputs = assoc_field "inputs" fields in
       let rec decode reversed = function
         | [] -> Ok (List.rev reversed)
         | `Assoc fields :: rest ->
           let* () = validate_fields ~context:"approval input binding"
             ~expected:[ "approval_id"; "input_fingerprint" ] fields in
           let* approval_id = string_field "approval_id" fields in
           let* input_fingerprint = string_field "input_fingerprint" fields in
           let* input_fingerprint = Agent_core_sha256.of_hex input_fingerprint
             |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
               "approval input fingerprint must be canonical SHA-256") in
           let* input = approval_input_binding ~approval_id ~input_fingerprint in
           decode (input :: reversed) rest
         | _ :: _ -> Error "approval input binding must be an object" in
       let* inputs = match inputs with
         | `List values -> decode [] values
         | _ -> Error "autonomous input bindings must be an array" in
       let* () = validate_approval_input_bindings inputs in
       Ok (Autonomous_input_binding inputs)
     | "tool_call" ->
       let* () =
         validate_fields
           ~context:"tool call transcript slot"
           ~expected:[ "kind"; "execution_id"; "ordinal" ]
           fields
       in
       let* execution_id = string_field "execution_id" fields in
       let* execution_id =
         if String.equal (String.trim execution_id) ""
         then Error "tool transcript execution_id must not be blank"
         else Ok (Ids.Execution_id.of_string execution_id)
       in
       let* ordinal = transcript_ordinal fields in
       Ok (Tool_call { execution_id; ordinal })
     | "tool_delivery" ->
       let* () =
         validate_fields
           ~context:"tool delivery transcript slot"
           ~expected:[ "kind"; "ordinal" ]
           fields
       in
       let* ordinal = transcript_ordinal fields in
       Ok (Tool_delivery { ordinal })
     | _ -> Error (Printf.sprintf "unsupported transcript slot kind %S" kind))
  | _ -> Error "transcript slot must be an object"
;;

let transcript_slot_equal left right =
  match left, right with
  | Accepted_user, Accepted_user
  | Terminal_result, Terminal_result
  | Settled_failure, Settled_failure
  | Approval_request, Approval_request
  | Approval_resolution, Approval_resolution
  | Approval_replay, Approval_replay
  | Approval_replay_correction, Approval_replay_correction
  | Approval_continuation, Approval_continuation -> true
  | Tool_call left, Tool_call right ->
    Ids.Execution_id.equal left.execution_id right.execution_id
    && Int.equal left.ordinal right.ordinal
  | Tool_delivery left, Tool_delivery right -> Int.equal left.ordinal right.ordinal
  | Autonomous_input_binding left, Autonomous_input_binding right ->
    approval_input_bindings_equal left right
  | (Accepted_user | Terminal_result | Settled_failure | Tool_call _ | Tool_delivery _
    | Approval_request | Approval_resolution | Approval_replay | Approval_replay_correction
    | Approval_continuation | Autonomous_input_binding _),
    (Accepted_user | Terminal_result | Settled_failure | Tool_call _ | Tool_delivery _
    | Approval_request | Approval_resolution | Approval_replay | Approval_replay_correction
    | Approval_continuation | Autonomous_input_binding _) -> false
;;

let transcript_slot_is_internal = function
  | Autonomous_input_binding _ -> true
  | Accepted_user | Terminal_result | Settled_failure | Tool_call _ | Tool_delivery _
  | Approval_request | Approval_resolution | Approval_replay | Approval_replay_correction
  | Approval_continuation -> false
;;

let delivery_provenance_fields { delivery_key; transcript_slot } =
  [ "delivery_key", delivery_key_to_yojson delivery_key
  ; "transcript_slot", transcript_slot_to_yojson transcript_slot
  ]
;;

let delivery_provenance_of_fields fields =
  match
    List.assoc_opt "delivery_key" fields, List.assoc_opt "transcript_slot" fields
  with
  | None, None -> Ok None
  | Some _, None | None, Some _ ->
    Error "delivery_key and transcript_slot must appear together"
  | Some delivery_key_json, Some transcript_slot_json ->
    let* delivery_key = delivery_key_of_yojson delivery_key_json in
    let* transcript_slot = transcript_slot_of_yojson transcript_slot_json in
    Ok (Some { delivery_key; transcript_slot })
;;

let request_before_approval provenance =
  if not (transcript_slot_equal provenance.transcript_slot Terminal_result)
  then None
  else
    match provenance.delivery_key with
    | Operation_native { operation_id; _ } -> Some operation_id
    | Operation _ | Operation_checkpoint _ | Workspace_message _ | Connector_message _
    | Approval_lifecycle _ | Autonomous_turn _ | Operator_reply _ -> None
;;

let delivery_provenance_equal left right =
  delivery_key_equal left.delivery_key right.delivery_key
  && transcript_slot_equal left.transcript_slot right.transcript_slot
;;
