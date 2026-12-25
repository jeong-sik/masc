open Runtime_config_projection
open Runtime_schema
open Runtime_config_error
open Runtime_config_text
open Result.Syntax

(* An order goes by the name that the file gives it, a space at an end
   included. *)
let requested_assignment = function
  | None -> Ok Assignment_missing
  | Some order ->
    if String.equal (String.trim order) ""
    then Error "runtime_id must not be empty"
    else if contains_newline order
    then Error "runtime_id must not contain newlines"
    else Ok (Assignment_present order)
;;

let commit_keeper_assignment_using ?egress_allow ~commit_text transaction ~runtime_id =
  let* requested = requested_assignment runtime_id in
  match transaction with
  | Runtime_config_file.Missing_runtime_config _ ->
    (match requested, egress_allow with
     | Assignment_missing, None -> Ok (Assignment_unchanged Runtime_config_missing)
     | Assignment_present _, _ | Assignment_missing, Some _ -> Error Runtime_config_file.runtime_config_path_missing_message)
  | Runtime_config_file.Present_runtime_config transaction ->
  let current_assignment =
    match transaction.revision with
    | Runtime_config_present { assignment; _ } -> assignment
    | Runtime_config_missing -> Assignment_missing
  in
  let* assigned_source =
    if requested = current_assignment then Ok transaction.source_text
    else
      let order = match requested with
        | Assignment_missing -> None
        | Assignment_present order -> Some order
      in
      put_on_order_text transaction.source_text
        ~keeper_name:transaction.keeper_name ~order
  in
  let* next = match egress_allow with
    | None -> Ok assigned_source
    | Some allow ->
      update_egress_allow_text assigned_source ~keeper_name:transaction.keeper_name ~allow
      |> Runtime_config_file.closed_edit
  in
  if String.equal next transaction.source_text
  then Ok (Assignment_unchanged transaction.revision)
  else
    let* receipt = commit_text ~path:transaction.path next in
    Ok
      (Assignment_committed
         { receipt
         ; revision =
             Runtime_config_present
               { source_revision = receipt.observation.source_revision
               ; assignment = requested
               }
         })
;;

let commit_keeper_assignment ?egress_allow transaction ~runtime_id =
  commit_keeper_assignment_using ?egress_allow
    ~commit_text:(fun ~path content -> Runtime_config_commit.commit_runtime_config_text ~path content)
    transaction ~runtime_id
;;

let keeper_endpoint_removal_to_string = function
  | Keeper_endpoint_not_named -> "no endpoint named"
  | Keeper_endpoint_undeclared endpoint ->
    Printf.sprintf "endpoint %s is not declared in [exec.ssh.endpoints]" endpoint
  | Keeper_endpoint_removed endpoint -> Printf.sprintf "removed endpoint %s" endpoint
  | Keeper_endpoint_kept { endpoint; reason } ->
    Printf.sprintf "kept endpoint %s: %s" endpoint (own_endpoint_kept_to_string reason)
  | Keeper_endpoint_not_released { endpoint; detail } ->
    Printf.sprintf "kept endpoint %s: what only it used was not released: %s" endpoint detail
;;

(* The registry is read from the text the assignment and egress edits left,
   so the endpoint's table is located in the same bytes it is removed from. *)
let remove_own_endpoint ~path ~release_endpoint content = function
  | None -> Ok (content, Keeper_endpoint_not_named)
  | Some endpoint ->
    let* config =
      Runtime_toml.parse_string content
      |> Result.map_error (fun errors ->
        Printf.sprintf
          "runtime config parse failed (%s): %s"
          path
          (Runtime_config_file.runtime_parse_errors_to_string errors))
    in
    let* edit =
      remove_own_exec_ssh_endpoint_text content config ~endpoint_name:endpoint |> Runtime_config_file.closed_edit
    in
    (match edit with
     | Own_endpoint_undeclared -> Ok (content, Keeper_endpoint_undeclared endpoint)
     | Own_endpoint_kept reason -> Ok (content, Keeper_endpoint_kept { endpoint; reason })
     | Own_endpoint_removed { text; endpoint = leaving; remaining } ->
       (* Validated before anything is let go: the commit validates the
          same text, and a refusal there would come after the release. *)
       let* _ = Runtime_config_check.validate_save_text ~config_path:path text in
       (match release_endpoint leaving ~remaining with
        | Ok () -> Ok (text, Keeper_endpoint_removed endpoint)
        | Error detail -> Ok (content, Keeper_endpoint_not_released { endpoint; detail })))
;;

let commit_keeper_removal ~own_endpoint ~release_endpoint transaction =
  match transaction with
  | Runtime_config_file.Missing_runtime_config _ ->
    let endpoint_removal =
      match own_endpoint with
      | None -> Keeper_endpoint_not_named
      | Some endpoint -> Keeper_endpoint_undeclared endpoint
    in
    Ok { assignment_write = Assignment_unchanged Runtime_config_missing; endpoint_removal }
  | Runtime_config_file.Present_runtime_config transaction ->
    let* unassigned =
      edit_runtime_assignment_text transaction.source_text
        ~keeper_name:transaction.keeper_name ~runtime_id:None
    in
    let* without_egress =
      remove_egress_allow_text unassigned ~keeper_name:transaction.keeper_name |> Runtime_config_file.closed_edit
    in
    let* next, endpoint_removal =
      remove_own_endpoint ~path:transaction.path ~release_endpoint without_egress own_endpoint
    in
    if String.equal next transaction.source_text
    then
      Ok { assignment_write = Assignment_unchanged transaction.revision; endpoint_removal }
    else
      let* receipt = Runtime_config_commit.commit_runtime_config_text ~path:transaction.path next in
      Ok
        { assignment_write =
            Assignment_committed { receipt;
              revision = Runtime_config_present {
                source_revision = receipt.observation.source_revision;
                assignment = Assignment_missing } }
        ; endpoint_removal
        }
;;

let restore_keeper_assignment_transaction_using ~commit_text transaction =
  match transaction with
  | Runtime_config_file.Missing_runtime_config _ -> Ok (Assignment_unchanged Runtime_config_missing)
  | Runtime_config_file.Present_runtime_config transaction ->
  let* current = Runtime_config_file.load_file_result transaction.path in
  if String.equal current transaction.source_text
  then Ok (Assignment_unchanged transaction.revision)
  else
    let* receipt =
      commit_text ~path:transaction.path transaction.source_text
    in
    Ok
      (Assignment_committed
         { receipt
         ; revision = transaction.revision
         })
;;

let restore_keeper_assignment_transaction transaction =
  restore_keeper_assignment_transaction_using
    ~commit_text:(fun ~path content -> Runtime_config_commit.commit_runtime_config_text ~path content)
    transaction
;;

let observe_keeper_assignment ?runtime_config_path ~keeper_name () =
  (* Observation remains available for reconciliation diagnostics. Only the
     mutation boundary rejects a journal; this callback cannot write. *)
  Runtime_config_file.with_keeper_assignment_transaction_using
    ~with_lock:(Runtime_config_file.with_runtime_config_lock_using File_lock_eio.with_durable_lock_observed)
    ?runtime_config_path ~keeper_name
    Runtime_config_file.keeper_assignment_revision
;;

module Assignment_for_testing = struct
  let commit_with_replace_file ~replace_file transaction ~runtime_id =
    commit_keeper_assignment_using
      ~commit_text:(fun ~path text -> Runtime_config_commit.commit_runtime_config_text ~replace_file ~path text)
      transaction ~runtime_id
  ;;

  let restore_with_replace_file ~replace_file transaction =
    restore_keeper_assignment_transaction_using
      ~commit_text:(fun ~path text -> Runtime_config_commit.commit_runtime_config_text ~replace_file ~path text)
      transaction
  ;;
end
