module Keeper_chat_request_history = Keeper_chat_request_history
module Keeper_chat_operation_store = Keeper_chat_operation_store
module Sender_id = Keeper_identity.Keeper_id
open Result.Syntax

type cursor = Keeper_chat_request_history.request_history_cursor =
  { created_at : float
  ; operation_id : Keeper_chat_operation.Operation_id.t
  }

type entry = Keeper_chat_request_history.request_history_entry =
  { cursor : cursor
  ; state : Keeper_chat_operation.State_name.t
  ; completed_at : float option
  }

type page = Keeper_chat_request_history.request_history_page =
  { entries : entry list
  ; next_cursor : cursor option
  }

let storage_path ~config ~receiver =
  let* receiver = Keeper_id.Keeper_name.of_string receiver
    |> Result.map_error (fun detail -> Keeper_chat_operation_store.Invalid_input detail)
  in
  Ok (Keeper_chat_operation_store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_name:(Keeper_id.Keeper_name.to_string receiver))
;;

let read_covered index ~sender ~before ~limit =
  let validate_source source =
    match Keeper_chat_operation_payload.source_of_json source with
    | Ok { sender_keeper = Some actual; _ } when Sender_id.equal actual sender -> Ok ()
    | Ok _ | Error _ ->
      Error (Keeper_chat_operation_store.Integrity_error "direct request source could not establish its sender")
  in
  Keeper_chat_request_history.read_covered_request_history index ~sender:(Sender_id.to_string sender)
    ~validate_source ~before ~limit
;;
