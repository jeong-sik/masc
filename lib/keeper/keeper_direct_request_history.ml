module Store = Keeper_chat_operation_store
module Sender_id = Keeper_identity.Keeper_id
open Result.Syntax

type cursor = Store.request_history_cursor =
  { created_at : float
  ; operation_id : Keeper_chat_operation.Operation_id.t
  }

type entry = Store.request_history_entry =
  { cursor : cursor
  ; state : Keeper_chat_operation.State_name.t
  ; completed_at : float option
  }

type page = Store.request_history_page =
  { entries : entry list
  ; next_cursor : cursor option
  }

let read ~config ~receiver ~sender ~before ~limit =
  let* receiver = Keeper_id.Keeper_name.of_string receiver
    |> Result.map_error (fun detail -> Store.Invalid_input detail)
  in
  let path = Store.path_for_keeper
    ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config)
    ~keeper_name:(Keeper_id.Keeper_name.to_string receiver)
  in
  let validate_source source =
    match Keeper_chat_operation_payload.source_of_json source with
    | Ok { sender_keeper = Some actual; _ } when Sender_id.equal actual sender -> Ok ()
    | Ok _ | Error _ ->
      Error (Store.Integrity_error "direct request source could not establish its sender")
  in
  Store.inspect_request_history ~path ~sender:(Sender_id.to_string sender)
    ~validate_source ~before ~limit
;;
