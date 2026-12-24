open Keeper_msg_async_types
open Keeper_msg_async_state
open Keeper_msg_async_store

let load_canonical_request ~base_path ~caller request_id =
  match resolve_access_identity ~base_path ~caller with
  | Error rejection -> Rejected rejection
  | Ok _ when not (is_safe_request_id request_id) -> Rejected Invalid_request_id
  | Ok (base_path, caller) ->
    let found (record : _ record) request =
      if String.equal record.submitted_by caller
      then Found request
      else Rejected Caller_mismatch
    in
    (* What this process holds is what it last saved. The files of such a run
       can change while they are read. *)
    (match opened_here { base_path; request_id } with
     | Some opened -> found opened (Open opened)
     | None ->
       (match load_request ~base_path ~request_id with
        | Ok (Some (Open opened as request)) -> found opened request
        | Ok (Some (Closed ended as request)) -> found ended request
        | Ok None -> Absent
        | Error reason -> Unreadable reason))
;;

type worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown

module String_set = Set.Make (String)

let worker_ownership_resolver ~base_path (entries : opened record list) =
  let owned =
    match canonical_base_path base_path with
    | Error (_ : access_rejection) -> String_set.empty
    | Ok base_path ->
      List.map
        (fun (entry : opened record) : Request_key.t ->
           { base_path; request_id = entry.request_id })
        entries
      |> held_here
      |> List.map (fun (key : Request_key.t) -> key.request_id)
      |> String_set.of_list
  in
  fun (entry : opened record) ->
    if String_set.mem entry.request_id owned
    then Runtime_owned
    else Disk_only_ownership_unknown
;;
