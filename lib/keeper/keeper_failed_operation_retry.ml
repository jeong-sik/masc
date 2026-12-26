type keeper =
  { keeper_name : string
  ; keeper_id : Keeper_id.Uid.t option
  }

type t =
  { base_path : string
  ; keepers : keeper list
  }

let of_installed_owners ~base_path =
  let keepers =
    match Keeper_owner_registry.all_projections ~base_path with
    | Error error ->
      Log.Keeper.warn
        "failed operations are not retried after this start: %s"
        (Keeper_owner_registry.lookup_error_to_string error);
      []
    | Ok projections ->
      List.filter_map
        (fun (projection : Keeper_owner_reducer.projection) ->
           Option.map
             (fun (meta : Keeper_meta_contract.keeper_meta) ->
                { keeper_name = meta.name; keeper_id = meta.keeper_id })
             projection.meta)
        projections
  in
  { base_path; keepers }
;;

let retry_keeper ~base_path { keeper_name; keeper_id } =
  let not_retried detail =
    Log.Keeper.warn ~keeper_name "failed operations are not retried in this start: %s" detail
  in
  match Keeper_owner_registry.get ~base_path ~keeper_name with
  (* The server is stopping. Its next start asks again. *)
  | Error Keeper_owner_registry.Inventory_stopping -> ()
  | Error
      (( Keeper_owner_registry.Inventory_not_installed _ | Owner_not_found _ | Owner_unavailable _
       | Owner_initialization_failed _ ) as error) ->
    not_retried (Keeper_owner_registry.lookup_error_to_string error)
  | Ok owner ->
    let still_installed () =
      match (Keeper_owner.projection owner).Keeper_owner_reducer.meta with
      | None -> false
      (* A new Keeper always gets an id, so one without an id is the one that
         was installed. *)
      | Some meta -> Option.equal Keeper_id.Uid.equal keeper_id meta.keeper_id
    in
    (match
       Keeper_chat_failure_projection.retry_all ~base_path ~keeper_name ~still_installed
         (Keeper_owner.failed_operations_at_start owner)
     with
     | Keeper_chat_failure_projection.Retried missing ->
       List.iter
         (fun ((operation : Keeper_chat_operation.t), error) ->
            Log.Keeper.warn ~keeper_name
              "failed operation projection pending operation=%s: %s"
              (Keeper_chat_operation.Operation_id.to_string operation.operation_id)
              (Keeper_chat_failure_projection.error_to_string error))
         missing
     | Keeper_gone -> not_retried "the Keeper that had them is gone"
     | Shutdown_reserved operation_id ->
       not_retried (Keeper_registry_event_queue.shutdown_reserved_detail operation_id))
;;

let run { base_path; keepers } =
  List.iter
    (fun keeper ->
       try retry_keeper ~base_path keeper with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Keeper.warn ~keeper_name:keeper.keeper_name
           "failed operations are not retried in this start: %s"
           (Printexc.to_string exn))
    keepers
;;
