open Keeper_msg_async_types
open Keeper_msg_async_state
open Keeper_msg_async_store
open Keeper_msg_async_lifecycle

(** Exact owner check of a stored request. *)
let owner_rejection ~caller (entry : entry) =
  if not (String.equal entry.submitted_by caller)
  then Some Caller_mismatch
  else None
;;

let load_canonical_request ~base_path ~caller request_id =
  match resolve_access_identity ~base_path ~caller with
  | Error rejection -> Rejected rejection
  | Ok (base_path, caller) ->
    if not (is_safe_request_id request_id) then Rejected Invalid_request_id
    else with_canonical_request_read ~base_path ~caller ~request_id (fun () ->
      match load_record_canonical_located ~base_path ~request_id with
      | Located_absent -> Absent
      | Located_unreadable reason -> Unreadable reason
      | Located_rejected rejection -> Rejected rejection
      | Located (entry, _) ->
        match owner_rejection ~caller entry with
        | Some rejection -> Rejected rejection
        | None -> Found entry)
;;

type worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown

module String_set = Set.Make (String)

let worker_ownership_resolver ~base_path (entries : entry list) =
  let owned =
    match canonical_base_path base_path with
    | Error (_ : access_rejection) -> String_set.empty
    | Ok base_path ->
      Eio.Mutex.use_ro mu (fun () ->
        List.fold_left
          (fun owned (entry : entry) ->
             let key =
               request_key
                 ~base_path
                 ~submitted_by:entry.submitted_by
                 ~request_id:entry.request_id
             in
             match Request_table.find_opt pending key with
             | Some { status = Queued | Running; _ } ->
               String_set.add entry.request_id owned
             | Some { status = Lost _ | Cancelled _ | Persistence_failed _ | Done _; _ }
             | None -> owned)
          String_set.empty
          entries)
  in
  fun (entry : entry) ->
    if String_set.mem entry.request_id owned
    then Runtime_owned
    else Disk_only_ownership_unknown
;;
