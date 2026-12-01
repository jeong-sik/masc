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
