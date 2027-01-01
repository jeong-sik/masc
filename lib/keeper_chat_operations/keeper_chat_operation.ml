module Operation_id = Keeper_operation_id
module Laws = Keeper_chat_operation_reducer_laws

let sequence_of_string raw =
  match Int64.of_string_opt raw with
  | Some n when Int64.compare n 0L >= 0 && String.equal (Int64.to_string n) raw -> Some n
  | Some _ | None -> None
;;

type failure_kind =
  | Interrupted_by_restart
  | Turn_cancelled
  | Turn_exception
  | Store_unavailable
  | No_queued_operation
  | Invalid_input
  | Turn_invariant
  | Delivery_failed

let failure_kind_of_laws = function
  | Laws.Fk_interrupted_by_restart -> Interrupted_by_restart
  | Laws.Fk_turn_cancelled -> Turn_cancelled
  | Laws.Fk_turn_exception -> Turn_exception
  | Laws.Fk_store_unavailable -> Store_unavailable
  | Laws.Fk_no_queued_operation -> No_queued_operation
  | Laws.Fk_invalid_input -> Invalid_input
  | Laws.Fk_turn_invariant -> Turn_invariant
  | Laws.Fk_delivery_failed -> Delivery_failed
;;

let failure_kind_to_laws = function
  | Interrupted_by_restart -> Laws.Fk_interrupted_by_restart
  | Turn_cancelled -> Laws.Fk_turn_cancelled
  | Turn_exception -> Laws.Fk_turn_exception
  | Store_unavailable -> Laws.Fk_store_unavailable
  | No_queued_operation -> Laws.Fk_no_queued_operation
  | Invalid_input -> Laws.Fk_invalid_input
  | Turn_invariant -> Laws.Fk_turn_invariant
  | Delivery_failed -> Laws.Fk_delivery_failed
;;

let all_failure_kinds = List.map failure_kind_of_laws Laws.all_failure_kinds

let () =
  assert (List.length all_failure_kinds = 8);
  List.iter
    (fun kind -> assert (failure_kind_of_laws (failure_kind_to_laws kind) = kind))
    all_failure_kinds;
  List.iter
    (fun lk -> assert (failure_kind_to_laws (failure_kind_of_laws lk) = lk))
    Laws.all_failure_kinds
;;

let failure_kind_to_string = function
  | Interrupted_by_restart -> "Interrupted_by_restart"
  | Turn_cancelled -> "Turn_cancelled"
  | Turn_exception -> "Turn_exception"
  | Store_unavailable -> "Store_unavailable"
  | No_queued_operation -> "No_queued_operation"
  | Invalid_input -> "Invalid_input"
  | Turn_invariant -> "Turn_invariant"
  | Delivery_failed -> "Delivery_failed"
;;

let failure_kind_of_string = function
  | "Interrupted_by_restart" -> Ok Interrupted_by_restart
  | "Turn_cancelled" -> Ok Turn_cancelled
  | "Turn_exception" -> Ok Turn_exception
  | "Store_unavailable" -> Ok Store_unavailable
  | "No_queued_operation" -> Ok No_queued_operation
  | "Invalid_input" -> Ok Invalid_input
  | "Turn_invariant" -> Ok Turn_invariant
  | "Delivery_failed" -> Ok Delivery_failed
  | value -> Error (Printf.sprintf "unknown Keeper chat operation failure kind %S" value)
;;

type failure =
  { kind : failure_kind
  ; detail : string
  ; outcome_ref : string option
  ; issue : Connector_laws.issue option
  }

type state =
  | Queued
  | Running of { started_at : float }
  | Succeeded of
      { completed_at : float
      ; outcome_ref : string
      }
  | Failed of
      { completed_at : float
      ; failure : failure
      }
  | Cancelled of { completed_at : float }

module State_name = struct
  type t =
    | Queued
    | Running
    | Succeeded
    | Failed
    | Cancelled

  let to_wire = function
    | Queued -> "Queued"
    | Running -> "Running"
    | Succeeded -> "Succeeded"
    | Failed -> "Failed"
    | Cancelled -> "Cancelled"
  ;;

  let of_wire = function
    | "Queued" -> Ok Queued
    | "Running" -> Ok Running
    | "Succeeded" -> Ok Succeeded
    | "Failed" -> Ok Failed
    | "Cancelled" -> Ok Cancelled
    | value -> Error (Printf.sprintf "unknown Keeper chat operation state %S" value)
  ;;

  let to_label name = String.lowercase_ascii (to_wire name)

  let of_label label =
    match of_wire (String.capitalize_ascii label) with
    | Ok name when String.equal label (to_label name) -> Ok name
    | Ok _ | Error _ -> Error (Printf.sprintf "unknown Keeper chat operation label %S" label)
  ;;
end

let state_name = function
  | Queued -> State_name.Queued
  | Running _ -> State_name.Running
  | Succeeded _ -> State_name.Succeeded
  | Failed _ -> State_name.Failed
  | Cancelled _ -> State_name.Cancelled
;;

type batch_membership = { execution_id : Operation_id.t; input_digest : string }

type t =
  { operation_id : Operation_id.t
  ; batch_membership : batch_membership option
  ; admission_digest : string
  ; execution_digest : string
  ; sequence : int64
  ; source : Yojson.Safe.t
  ; input : Yojson.Safe.t option
  ; state : state
  ; created_at : float
  }

let state_to_string state = State_name.to_label (state_name state)

let state_to_laws = function
  | Queued -> Laws.St_queued
  | Running _ -> Laws.St_running
  | Succeeded _ -> Laws.St_succeeded
  | Failed _ -> Laws.St_failed
  | Cancelled _ -> Laws.St_cancelled
;;

let is_terminal state = Laws.is_terminal (state_to_laws state)

let state_fields ~failure_fields operation =
  ("state", `String (State_name.to_wire (state_name operation.state)))
  ::
  (match operation.state with
   | Queued -> []
   | Running { started_at } -> [ "started_at", `Float started_at ]
   | Succeeded { completed_at; outcome_ref } ->
     [ "completed_at", `Float completed_at; "outcome_ref", `String outcome_ref ]
   | Failed { completed_at; failure } ->
     let fields = failure_fields operation.operation_id failure in
     let fields = match failure.issue with
       | None -> fields
       | Some issue -> ("issue", `String (Connector_notice.to_wire issue)) :: fields
     in
     ("completed_at", `Float completed_at) :: fields
   | Cancelled { completed_at } -> [ "completed_at", `Float completed_at ])
;;

let to_json_with_failure ~failure_fields operation =
  `Assoc
    ([ "schema", `String "masc.keeper_chat_operation.v1"
     ; "operation_id", `String (Operation_id.to_string operation.operation_id)
     ; "sequence", `String (Int64.to_string operation.sequence)
     ; "created_at", `Float operation.created_at
     ; "admission_digest", `String operation.admission_digest
     ; "execution_digest", `String operation.execution_digest
     ; "source", operation.source
     ; ( "input"
       , match operation.input with
         | None -> `Null
         | Some input -> input )
     ]
     @ (match operation.batch_membership with
        | None -> []
        | Some member -> ["batch_execution_id", `String (Operation_id.to_string member.execution_id);
            "batch_input_digest", `String member.input_digest])
     @ state_fields ~failure_fields operation)
;;

let diagnostic_failure_fields _operation_id ({ kind; detail; outcome_ref; issue = _ } : failure) =
  [ "failure_kind", `String (failure_kind_to_string kind)
  ; "failure_detail", `String detail
  ; ( "outcome_ref"
    , match outcome_ref with None -> `Null | Some value -> `String value )
  ]
;;

let to_json operation =
  to_json_with_failure operation ~failure_fields:diagnostic_failure_fields
;;

let to_status_json operation =
  `Assoc
    ([ "operation_id", `String (Operation_id.to_string operation.operation_id)
     ; "created_at", `Float operation.created_at
     ]
     @ (match operation.batch_membership with
        | None -> []
        | Some member ->
          [ "batch_execution_id", `String (Operation_id.to_string member.execution_id) ])
     @ state_fields ~failure_fields:diagnostic_failure_fields operation)
;;

let public_failure_message = function
  | Interrupted_by_restart -> "The operation was interrupted by a runtime restart."
  | Turn_cancelled -> "The operation was cancelled."
  | Turn_exception -> "The operation could not complete."
  | Store_unavailable -> "The operation store is unavailable."
  | No_queued_operation -> "The operation is no longer queued."
  | Invalid_input -> "The operation input was rejected."
  | Turn_invariant -> "The operation requires operator attention."
  | Delivery_failed -> "The operation result could not be delivered."
;;

let public_failure_detail failure =
  match failure.issue with
  | Some issue -> Connector_notice.message issue
  | None -> public_failure_message failure.kind
;;

let to_public_json operation =
  to_json_with_failure operation
    ~failure_fields:(fun operation_id failure ->
      [ "failure_kind", `String (failure_kind_to_string failure.kind)
      ; "failure_detail", `String (public_failure_detail failure)
      ; "incident_id", `String (Operation_id.to_string operation_id)
      ])
;;

let validate_timestamp ~field value =
  if Float.is_finite value && value >= 0.0
  then Ok ()
  else Error (field ^ " must be a finite non-negative timestamp")
;;

let validate_nonblank ~field value =
  if String.equal (String.trim value) ""
  then Error (field ^ " must not be blank")
  else Ok value
;;

type canonical_json_error =
  | Duplicate_object_key of string
  | Non_finite_float

let canonical_json value =
  let rec normalize = function
    | `Assoc fields ->
      let rec loop seen normalized = function
        | [] ->
          normalized
          |> List.sort (fun (left, _) (right, _) -> String.compare left right)
          |> fun fields -> Ok (`Assoc fields)
        | (name, value) :: rest ->
          if List.mem name seen
          then Error (Duplicate_object_key name)
          else
            (match normalize value with
             | Error _ as error -> error
             | Ok value -> loop (name :: seen) ((name, value) :: normalized) rest)
      in
      loop [] [] fields
    | `List values ->
      let rec loop normalized = function
        | [] -> Ok (`List (List.rev normalized))
        | value :: rest ->
          (match normalize value with
           | Error _ as error -> error
           | Ok value -> loop (value :: normalized) rest)
      in
      loop [] values
    | `Float value when not (Float.is_finite value) ->
      Error Non_finite_float
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as value ->
      Ok value
  in
  normalize value
;;

let canonical_json_error_to_string = function
  | Duplicate_object_key name -> Printf.sprintf "JSON has duplicate field %S" name
  | Non_finite_float -> "JSON contains a non-finite float"
;;

let canonical_json_string value =
  canonical_json value
  |> Result.map Yojson.Safe.to_string
  |> Result.map_error canonical_json_error_to_string
;;

let execution_digest input =
  canonical_json_string input
  |> Result.map (fun text -> Agent_core_sha256.digest_string text)
;;

let admission_digest ~source ~input =
  canonical_json_string (`Assoc [ "source", source; "input", input ])
  |> Result.map Agent_core_sha256.hex
;;
