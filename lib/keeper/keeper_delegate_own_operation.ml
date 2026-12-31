type found =
  | Own of Keeper_chat_operation.t
  | Not_own of Keeper_chat_operation_store.id_prefix_match

type error =
  | Owner_command_failed of Keeper_owner_registry.command_error
  | Source_unreadable of string

let source_is_submitted_by ~caller source =
  Keeper_chat_operation_payload.source_of_json source
  |> Result.map (fun (decoded : Keeper_chat_operation_payload.decoded_source) ->
    String.equal caller decoded.submitted_by)
;;

let is_submitted_by ~caller (operation : Keeper_chat_operation.t) =
  source_is_submitted_by ~caller operation.source
;;

(* A row counts only when its source is read and names the caller. A source
   this code cannot read proves nothing about who submitted it, so the row is
   not named and the refusal still says only what was read. Failing the call
   here would turn a refusal about the given id into a store failure about a
   row the caller did not ask for. *)
let counts_as_callers ~caller ~source =
  match source_is_submitted_by ~caller source with
  | Ok submitted -> submitted
  | Error (_ : string) -> false
;;

let find ~base_path ~caller ~keeper_name given =
  (* One path for "no such id" and "another caller's": both answers come from
     the same read of the caller's own operations. *)
  let not_own () =
    Keeper_owner_registry.operations_beginning_with
      ~base_path
      ~keeper_name
      ~prefix:given
      ~counted:(counts_as_callers ~caller)
    |> Result.map (fun beginning -> Not_own beginning)
    |> Result.map_error (fun error -> Owner_command_failed error)
  in
  match Keeper_owner_registry.exact_operation ~base_path ~keeper_name given with
  | Error error -> Error (Owner_command_failed error)
  | Ok None -> not_own ()
  | Ok (Some operation) ->
    (match is_submitted_by ~caller operation with
     | Error detail -> Error (Source_unreadable detail)
     | Ok true -> Ok (Own operation)
     | Ok false -> not_own ())
;;

let error_kind = function
  | Keeper_chat_operation_store.No_counted_operation -> None
  | One_counted_operation _ -> Some "operation_id_begins_one_of_yours"
  | Several_counted_operations -> Some "operation_id_begins_several_of_yours"
;;

let reply_delivery_key (operation : Keeper_chat_operation.t) =
  let id =
    match operation.batch_membership with
    | Some membership -> membership.execution_id
    | None -> operation.operation_id
  in
  Keeper_chat_delivery_identity.Request_id.of_string
    (Keeper_chat_operation.Operation_id.to_string id)
  |> Result.to_option
  |> Option.map (fun id -> Keeper_chat_delivery_identity.Operation id)
;;

let terminal_replies ~delivery_key messages =
  List.filter_map
    (fun (message : Keeper_chat_store.chat_message) ->
      match message.role, message.delivery_provenance with
      | Keeper_chat_store.Role.Assistant,
        Some { Keeper_chat_delivery_identity.transcript_slot =
                 Keeper_chat_delivery_identity.Terminal_result; delivery_key = observed_key }
        when Keeper_chat_delivery_identity.delivery_key_equal delivery_key observed_key ->
        Some message
      | ( Keeper_chat_store.Role.User
        | Keeper_chat_store.Role.System
        | Keeper_chat_store.Role.Request_failure
        | Keeper_chat_store.Role.Tool ), _ -> None
      | Keeper_chat_store.Role.Assistant,
        ( None
        | Some
            { Keeper_chat_delivery_identity.transcript_slot =
                ( Keeper_chat_delivery_identity.Accepted_user
                | Keeper_chat_delivery_identity.Tool_call _
                | Keeper_chat_delivery_identity.Tool_delivery _
                | Keeper_chat_delivery_identity.Terminal_result
                | Keeper_chat_delivery_identity.Settled_failure
                | Keeper_chat_delivery_identity.Approval_request
                | Keeper_chat_delivery_identity.Approval_resolution
                | Keeper_chat_delivery_identity.Approval_replay
                | Keeper_chat_delivery_identity.Approval_replay_correction
                | Keeper_chat_delivery_identity.Approval_continuation
                | Keeper_chat_delivery_identity.Autonomous_input_binding _ )
            ; _
            } ) -> None)
    messages
;;

let request_failures ~delivery_key messages =
  List.filter
    (fun (message : Keeper_chat_store.chat_message) ->
      match message.role, message.delivery_provenance with
      | Keeper_chat_store.Role.Request_failure,
        Some { Keeper_chat_delivery_identity.delivery_key = observed_key; _ } ->
        Keeper_chat_delivery_identity.delivery_key_equal delivery_key observed_key
      | ( Keeper_chat_store.Role.User
        | Keeper_chat_store.Role.System
        | Keeper_chat_store.Role.Assistant
        | Keeper_chat_store.Role.Request_failure
        | Keeper_chat_store.Role.Tool ), _ -> false)
    messages
;;
