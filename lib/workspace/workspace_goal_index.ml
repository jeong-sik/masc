(* See workspace_goal_index.mli. *)

open Masc_domain
open Workspace_utils

type goal_task_links_write_error = string

type link_goalless_task_to_goal_error =
  | Already_linked_to_goals of string list
  | Link_write_failed of goal_task_links_write_error

let goal_task_links_path config =
  Filename.concat (tasks_dir config) "goal_task_links.json"
;;

let goal_task_links_recovery_path config =
  goal_task_links_path config ^ Common.recovery_mirror_suffix
;;

(* [Goal_id_map] is defined locally because [masc_workspace] is an upstream
   dependency of [masc_goal] ([Goal_store]); [Task_id_map] and [Task_id_set]
   are shared directly from [Workspace_backlog]. *)
module Goal_id_map = Map.Make (String)
module Task_id_map = Workspace_backlog.Task_id_map
module Task_id_set = Workspace_backlog.Task_id_set

(* This is the link registry's lossy historical key, not an identity check. *)
let normalize_link_id = String.trim

let normalize_link_set links =
  let by_goal =
    List.fold_left
      (fun acc (goal_id, task_ids) ->
         let goal_id = normalize_link_id goal_id in
         if String.equal goal_id ""
         then acc
         else (
           let seen, rev_ids =
             match Goal_id_map.find_opt goal_id acc with
             | Some existing -> existing
             | None -> Task_id_set.empty, []
           in
           let seen, rev_ids =
             List.fold_left
               (fun (seen_acc, rev_acc) task_id ->
                  let task_id = normalize_link_id task_id in
                  if String.equal task_id "" || Task_id_set.mem task_id seen_acc
                  then seen_acc, rev_acc
                  else Task_id_set.add task_id seen_acc, task_id :: rev_acc)
               (seen, rev_ids)
               task_ids
           in
           Goal_id_map.add goal_id (seen, rev_ids) acc))
      Goal_id_map.empty
      links
  in
  Goal_id_map.fold
    (fun goal_id (_seen, rev_ids) acc -> (goal_id, List.rev rev_ids) :: acc)
    by_goal
    []
  |> List.rev
;;

let link_to_yojson (goal_id, task_ids) =
  `Assoc
    [ "goal_id", `String goal_id
    ; "task_ids", `List (List.map (fun task_id -> `String task_id) task_ids)
    ]
;;

let links_to_yojson links =
  `Assoc
    [ "version", `Int 1
    ; "last_updated", `String (now_iso ())
    ; "links", `List (List.map link_to_yojson (normalize_link_set links))
    ]
;;

let link_of_yojson = function
  | `Assoc fields ->
    (match List.assoc_opt "goal_id" fields, List.assoc_opt "task_ids" fields with
     | Some (`String goal_id), Some (`List values) ->
       let goal_id = normalize_link_id goal_id in
       let rec collect acc = function
         | [] -> Some (goal_id, List.rev acc)
         | `String value :: rest ->
           let task_id = normalize_link_id value in
           if String.equal task_id "" then None
           else collect (task_id :: acc) rest
         | _ -> None
       in
       if String.equal goal_id "" then None else collect [] values
     | _ -> None)
  | _ -> None
;;

let links_of_yojson = function
  | `Assoc fields ->
    (match List.assoc_opt "links" fields with
     | Some (`List values) ->
       (* [filter_map] used to drop a row [link_of_yojson] refused, so a
          damaged row read as one fewer link instead of a damaged file — the
          same fold this guard exists to stop, one element in. *)
       let rec collect acc = function
         | [] -> Ok (normalize_link_set (List.rev acc))
         | value :: rest ->
           (match link_of_yojson value with
            | Some link -> collect (link :: acc) rest
            | None -> Error "goal_task_links: a link row does not decode")
       in
       collect [] values
     | Some _ -> Error "goal_task_links: \"links\" is present but not a list"
     | None -> Error "goal_task_links: missing links collection")
  | _ -> Error "goal_task_links: top level is not an object"
;;

(* Whether a key has spaces around it. Mutations need this from before
   [links_of_yojson] folds the keys. Duplicate structural members can hide
   links, so they make the observation unreadable without changing the regular
   link reader's existing behavior. *)
let padded_key_of_yojson json =
  let open Result.Syntax in
  let one_member name fields =
    match List.filter_map (fun (key, value) -> if String.equal key name then Some value else None) fields with
    | [value] -> Ok value
    | [] -> Error ("goal_task_links: missing " ^ name)
    | _ :: _ :: _ -> Error ("goal_task_links: duplicate " ^ name)
  in
  let is_padded id = not (String.equal id (normalize_link_id id)) in
  let rec rows padded = function
    | [] -> Ok padded
    | `Assoc fields :: rest ->
        let* goal = one_member "goal_id" fields in
        let* tasks = one_member "task_ids" fields in
        (match goal, tasks with
         | `String goal_id, `List values ->
             let rec add_tasks padded = function
               | [] -> rows padded rest
               | `String task_id :: remaining -> add_tasks (padded || is_padded task_id) remaining
               | _ -> Error "goal_task_links: invalid task ID in link observation"
             in
             add_tasks (padded || is_padded goal_id) values
         | _ -> Error "goal_task_links: invalid row in link observation")
    | _ :: _ -> Error "goal_task_links: invalid row in link observation"
  in
  match json with
  | `Assoc fields ->
      let* links = one_member "links" fields in
      (match links with
       | `List values -> rows false values
       | _ -> Error "goal_task_links: invalid links in link observation")
  | _ -> Error "goal_task_links: invalid link observation"
;;

module Numbers = Set.Make (Int)

(* Build the numeric reservations and the exact-id lookup from the
   same observation. Only the primary can authorize allocation. *)
let reserved_numbers goals_by_task_id =
  Task_id_map.fold (fun id _ acc ->
    match acc, Workspace_task_number.parse id with
    | Error _ as error, _ -> error
    | Ok numbers, Number n -> Ok (Numbers.add n numbers)
    | Ok _, Unnumbered -> acc
    | Ok _, Out_of_range -> Error "linked Task number exceeds the integer range")
    goals_by_task_id (Ok Numbers.empty)
;;

(* One read of the registry file. *)
type registry =
  { links : (string * string list) list
  ; goals_by_task_id : string list Task_id_map.t
  ; numbers : (Numbers.t, string) result
  ; padded_key : (bool, string) result
  }

let empty_registry =
  { links = []
  ; goals_by_task_id = Task_id_map.empty
  ; numbers = Ok Numbers.empty
  ; padded_key = Ok false
  }
;;

let goals_by_task_id links =
  List.fold_left
    (fun by_task (goal_id, task_ids) ->
       List.fold_left
         (fun by_task task_id -> Task_id_map.add_to_list task_id goal_id by_task)
         by_task
         task_ids)
    Task_id_map.empty
    links
  |> Task_id_map.map List.rev
;;

let registry_of_links links json =
  let goals_by_task_id = goals_by_task_id links in
  { links
  ; goals_by_task_id
  ; numbers = reserved_numbers goals_by_task_id
  ; padded_key = padded_key_of_yojson json
  }
;;

let kept_registries : registry File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:16 ()
;;

type link_registry_read_error =
  | Read_or_parse_error of string
  | Schema_decode_error of string

let link_registry_read_error_to_string = function
  | Read_or_parse_error msg | Schema_decode_error msg -> msg
;;

type no_registry =
  | Absent
  | Unread of link_registry_read_error

let read_registry config path =
  match key_of_path config path with
  | None ->
    Error
      (Read_or_parse_error
         (Printf.sprintf "goal_task_links: path is outside backend root: %s" path))
  | Some key ->
    let decode () =
      match backend_get config ~key with
      | Error error -> Error (Unread (Read_or_parse_error (Backend_types.show_error error)))
      | Ok None -> Error Absent
      | Ok (Some content) ->
        (match Safe_ops.parse_json_safe ~context:path content with
         | Error detail -> Error (Unread (Read_or_parse_error detail))
         | Ok json ->
           (match links_of_yojson json with
            | Error detail -> Error (Unread (Schema_decode_error detail))
            | Ok links -> Ok (registry_of_links links json)))
    in
    (match
       match config.backend with
       | FileSystem _ -> File_version_cache.Strict.load_regular kept_registries path ~decode
       | Memory _ -> decode ()
     with
     | Ok registry -> Ok (Some registry)
     | Error Absent -> Ok None
     | Error (Unread error) -> Error error)
;;

let read_authoritative_registry config =
  let read path = Result.map_error link_registry_read_error_to_string (read_registry config path) in
  let open Result.Syntax in
  let* primary = read (goal_task_links_path config) in
  match primary with
  | Some registry -> Ok registry
  | None ->
    let* recovery = read (goal_task_links_recovery_path config) in
    (match recovery with
     | Some _ ->
       Error "goal_task_links: primary registry is missing; recovery is non-authoritative"
     | None -> Ok empty_registry)
;;

let read_registry_or_recovery config =
  match read_registry config (goal_task_links_path config) with
  | Ok (Some registry) -> Ok registry
  | Ok None -> read_authoritative_registry config
  | Error (Schema_decode_error detail) -> Error detail
  | Error (Read_or_parse_error primary_msg) ->
    let recovery_path = goal_task_links_recovery_path config in
    (match read_registry config recovery_path with
     | Ok (Some registry) ->
       Log.Misc.warn
         "goal_task_links: primary unreadable, recovered from %s (%s)"
         recovery_path primary_msg;
       Ok registry
     | Ok None -> Error primary_msg
     | Error recovery_error ->
       Error (primary_msg ^ "; " ^ link_registry_read_error_to_string recovery_error))
;;

let read_goal_task_links_r config =
  Result.map (fun registry -> registry.links) (read_registry_or_recovery config)
;;

let read_task_goal_map_r config =
  Result.map (fun registry -> registry.goals_by_task_id) (read_registry_or_recovery config)
;;

let read_goal_task_links_authoritative_r config =
  Result.map (fun registry -> registry.links) (read_authoritative_registry config)
;;

let read_task_goal_map_authoritative_r config =
  Result.map (fun registry -> registry.goals_by_task_id) (read_authoritative_registry config)
;;

let goals_for_task by_task ~task_id =
  Option.value (Task_id_map.find_opt task_id by_task) ~default:[]
;;

let highest_linked_number_r config =
  let open Result.Syntax in
  let* registry = read_authoritative_registry config in
  let* (_ : bool) = registry.padded_key in
  let+ numbers = registry.numbers in
  Option.value ~default:0 (Numbers.max_elt_opt numbers)
;;

let padded_link_error =
  "goal_task_links has padded Goal or Task IDs. Check the exact IDs and repair the ambiguous \
   links before changing them."
;;

(* The primary registry when its keys are the exact Goal and Task ids. *)
let read_exact_registry config =
  let open Result.Syntax in
  let* registry = read_authoritative_registry config in
  let* padded = registry.padded_key in
  if padded
  then Error padded_link_error
  else Ok registry
;;

let task_goals registry ~task_id =
  List.sort_uniq String.compare (goals_for_task registry.goals_by_task_id ~task_id)
;;

let task_goals_authoritative_r config ~task_id =
  Result.map (task_goals ~task_id) (read_exact_registry config)
;;

let task_membership_for_goal_r config ~goal_id =
  Result.map
    (fun registry ->
       Option.value (List.assoc_opt goal_id registry.links) ~default:[]
       |> List.partition (fun task_id ->
         match goals_for_task registry.goals_by_task_id ~task_id with
         | [ only ] -> String.equal only goal_id
         | [] | _ :: _ :: _ -> false))
    (read_exact_registry config)
;;

let verify_goal_task_links_write config ~path ~json ~expected_links ~label =
  try
    Fun.protect
      ~finally:(fun () -> File_version_cache.Strict.forget kept_registries path)
      (fun () -> write_json config path json);
    match read_json_doc config path with
    | Ok (Some written) when links_of_yojson written = Ok expected_links -> Ok ()
    | Ok (Some _) ->
      Error
        (Printf.sprintf
           "write_goal_task_links: %s readback mismatch for %s"
           label
           path)
    | Ok None ->
      Error
        (Printf.sprintf
           "write_goal_task_links: %s readback found no document at %s"
           label
           path)
    | Error error ->
      Error
        (Printf.sprintf
           "write_goal_task_links: %s write/readback failed for %s: %s"
           label
           path
           (json_doc_error_to_string error))
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Error
      (Printf.sprintf
         "write_goal_task_links: %s write failed for %s: %s"
         label
         path
         (Printexc.to_string exn))
;;

let protect_goal_link_settlement f =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect f
  | Eio_guard.Non_eio -> f ()
;;

let goal_task_links_lock_path = Workspace_goal_membership.goal_task_links_lock_path

let prepare_link_write
      ?(rollback_on_recovery_failure = true)
      ?previous_links
      config
      links
  =
  let json = links_to_yojson links in
  let primary_path = goal_task_links_path config in
  let recovery_path = goal_task_links_recovery_path config in
  let expected_links = normalize_link_set links in
  let write_primary () =
    verify_goal_task_links_write
      config
      ~path:primary_path
      ~json
      ~expected_links
      ~label:"primary"
  in
  let write_recovery () =
    verify_goal_task_links_write
      config
      ~path:recovery_path
      ~json
      ~expected_links
      ~label:"recovery"
  in
  let rollback original =
    match previous_links with
    | None -> Error original
    | Some previous_links ->
      let json = links_to_yojson previous_links in
      let expected_links = normalize_link_set previous_links in
      let restore path label =
        match verify_goal_task_links_write config ~path ~json ~expected_links ~label with
        | Ok () -> None
        | Error msg -> Some msg
      in
      let primary = restore primary_path "primary-rollback" in
      let recovery = restore recovery_path "recovery-rollback" in
      match List.filter_map Fun.id [primary; recovery] with
      | [] -> Error original
      | errors ->
        let detail = String.concat "; " errors in
        Log.Misc.warn "goal link rollback failed: %s" detail;
        Error (Printf.sprintf "%s; goal link rollback failed: %s" original detail)
  in
  fun () ->
    match write_primary () with
    | Error msg -> rollback msg
    | Ok () ->
      match write_recovery () with
      | Ok () -> Ok ()
      | Error msg -> if rollback_on_recovery_failure then rollback msg else Error msg
;;

let write_goal_task_links_result ?rollback_on_recovery_failure ?previous_links config links =
  let publish = prepare_link_write ?rollback_on_recovery_failure ?previous_links config links in
  protect_goal_link_settlement (fun () ->
    match Workspace_goal_membership.commit config publish with
    | Error _ as error -> error
    | Ok result ->
      Workspace_backlog.announce_committed config;
      result)
;;

let add_link_to_links links ~goal_id ~task_id =
  let updated = ref false in
  let links =
    List.map
      (fun (candidate_goal_id, task_ids) ->
         if String.equal candidate_goal_id goal_id then (
           updated := true;
           if List.mem task_id task_ids then candidate_goal_id, task_ids
           else candidate_goal_id, task_ids @ [ task_id ])
         else candidate_goal_id, task_ids)
      links
  in
  if !updated then links else links @ [ goal_id, [ task_id ] ]
;;

let read_registry_for_mutation config =
  Result.map_error
    (fun msg -> "goal_task_links read failed before mutation: " ^ msg)
    (read_exact_registry config)
;;

(* Both leases are held. A waiting source belongs to the links that
   preceded the prune, including any other Goals shared by that Task.
   Commit all affected rows together before removing the registry entry. *)
let freeze_before_goal_prune config ~goal_id registry =
  let open Result.Syntax in
  if not (List.mem_assoc goal_id registry.links) then Ok ()
  else
    let* backlog = Workspace_backlog.read_backlog_r config in
    let lookup ~task_id =
      let ids = task_goals registry ~task_id in
      if List.mem goal_id ids then Some ids else None in
    match Patchbay_task_input.freeze_pending_links backlog.patchbay_task_inputs ~lookup with
    | None -> Ok ()
    | Some patchbay_task_inputs ->
        let+ _ = Workspace_backlog.write_backlog_result config {backlog with patchbay_task_inputs} in ()
;;

let prune_links_for_goal_result config ~goal_id =
  let goal_id = normalize_link_id goal_id in
  if String.equal goal_id "" then Ok ()
  else
    let open Result.Syntax in
    let locked path f =
      with_file_lock_r config path f |> Result.map_error masc_error_to_string |> Result.join in
    locked (Workspace_backlog.backlog_lock_path config) (fun () ->
      locked (goal_task_links_lock_path config) (fun () ->
        let* ({ links; _ } as registry) = read_registry_for_mutation config in
        let* () = freeze_before_goal_prune config ~goal_id registry in
        let new_links = List.filter (fun (gid, _) -> not (String.equal gid goal_id)) links in
        write_goal_task_links_result config ~rollback_on_recovery_failure:false
          ~previous_links:links new_links))
;;

let prune_links_for_task_result config ~task_id =
  match with_file_lock_r config (goal_task_links_lock_path config) (fun () ->
    match read_registry_for_mutation config with
    | Error _ as error -> error
    | Ok { links; _ } ->
      let remaining = List.filter_map (fun (goal_id, task_ids) ->
        let ids = List.filter (fun id -> not (String.equal id task_id)) task_ids in
        if ids = [] then None else Some (goal_id, ids)) links in
      write_goal_task_links_result config ~rollback_on_recovery_failure:false
        ~previous_links:links remaining) with
  | Ok result -> result
  | Error error -> Error (Masc_domain.masc_error_to_string error)
;;

let before_link_rollback_for_testing = Atomic.make ignore

module For_testing = struct
  let with_before_link_rollback before_rollback f =
    let previous = Atomic.exchange before_link_rollback_for_testing before_rollback in
    Fun.protect
      ~finally:(fun () -> Atomic.set before_link_rollback_for_testing previous)
      f
  ;;
end

let with_index_lock config ~on_error f =
  match with_file_lock_r config (goal_task_links_lock_path config) f with
  | Ok result -> result
  | Error error -> Error (on_error (masc_error_to_string error))
;;

let link_goalless_task_to_goal config ~goal_id ~task_id =
  let goal_id = normalize_link_id goal_id in
  let task_id = normalize_link_id task_id in
  if String.equal goal_id "" || String.equal task_id "" then Ok ()
  else
    with_index_lock config ~on_error:(fun msg -> Link_write_failed msg) (fun () ->
      match read_registry_for_mutation config with
      | Error msg -> Error (Link_write_failed msg)
      | Ok ({ links; _ } as registry) ->
        (match task_goals registry ~task_id with
         | [] ->
           (match
              write_goal_task_links_result
                config
                ~previous_links:links
                (add_link_to_links links ~goal_id ~task_id)
            with
            | Ok () -> Ok ()
            | Error msg -> Error (Link_write_failed msg))
         | [ existing_goal_id ] when String.equal existing_goal_id goal_id ->
           Workspace_goal_membership.commit config (fun () -> ())
           |> Result.map_error (fun msg -> Link_write_failed msg)
         | existing_goal_ids -> Error (Already_linked_to_goals existing_goal_ids)))
;;

let normalized_links links =
  List.filter_map
    (fun (task_id, goal_id_opt) ->
       let task_id = normalize_link_id task_id in
       match goal_id_opt with
       | None -> None
       | Some goal_id ->
         let goal_id = normalize_link_id goal_id in
         if String.equal goal_id "" || String.equal task_id ""
         then None
         else Some (task_id, goal_id))
    links
;;

let add_links existing_links links =
  List.fold_left
    (fun acc (task_id, goal_id) -> add_link_to_links acc ~goal_id ~task_id)
    existing_links links
;;

(* The caller holds the backlog lease and, for validated Goal creation,
   the Goal lease. Acquire the last lease before entering any publication
   fence. A provisional link and its rollback never acquire leases. *)
let commit_creation ?after_primary_commit config backlog created =
  let links = normalized_links created in
  let commit () =
    let open Result.Syntax in
    let unreadable read = Result.map_error (fun msg -> `Unreadable msg) read in
    let* { links = previous_links; goals_by_task_id = reserved; numbers; padded_key } =
      unreadable (read_authoritative_registry config) in
    let* padded = unreadable padded_key in
    let* numbers = unreadable numbers in
    (* Id allocation and publication are separated by staging. Even a
       goalless row would silently inherit a link installed in that gap. *)
    let claimed (id, _) =
      match Workspace_task_number.parse id with
      | Number n -> Numbers.mem n numbers
      | Unnumbered -> Task_id_map.mem (normalize_link_id id) reserved
      | Out_of_range -> true in
    if links <> [] && padded then
      Error (`Unreadable padded_link_error)
    else if not (Workspace_task_lifecycle_laws.creation_available claimed created) then
      Error (`Unreadable "allocated Task id is already in the Goal registry")
    else
      let link, rollback =
        match links with
        | [] -> (fun () -> Ok ()), Fun.id
        | _ :: _ ->
          let link = prepare_link_write config ~previous_links (add_links previous_links links) in
          let rollback msg =
            Atomic.get before_link_rollback_for_testing ();
            match prepare_link_write config previous_links () with
            | Ok () -> msg
            | Error detail -> Printf.sprintf "%s; goal link rollback failed: %s" msg detail
          in
          link, rollback
      in
      Workspace_backlog.write_linked_backlog_result
        ?after_primary_commit config backlog ~link ~rollback
      |> Result.map_error (fun error -> `Publication error)
  in
  match with_index_lock config ~on_error:(fun msg -> `Unreadable msg) commit with
  | Ok settle -> Ok (settle ())
  | Error (`Unreadable msg) -> Error (`Link msg)
  | Error (`Publication (`Refused msg)) -> Error (`Backlog msg)
  | Error (`Publication ((`Link _ | `Backlog _) as failure)) ->
    if links <> [] then Workspace_backlog.announce_committed config;
    Error failure
;;
