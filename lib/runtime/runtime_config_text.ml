(** Comment-preserving runtime config text edits and route references.
    File observations, locking, validation and publication belong to Runtime. *)

open Result.Syntax

let runtime_table = Runtime_toml_namespace.(key Runtime)
let egress_table = Runtime_toml_namespace.(key Egress)
let assignments_path = [ runtime_table; "assignments" ]
let assignments_table = String.concat "." assignments_path

(* Every writer below replaces a span it located by structural lines. A value
   left open runs that span to the end of the file, and a stray bracket in a
   file that does not parse can close a value past the lines that follow it;
   either way a replacement would drop those lines and the result would still
   load. Such a file is refused before anything is located. *)
let closed_lines = Toml_line_editor.readable_lines

let contains_newline s =
  String.exists (function
    | '\n' | '\r' -> true
    | _ -> false)
    s
;;


let find_structural_index pred lines =
  let rec loop index = function
    | [], _ | _, [] -> None
    | line :: rest_lines, structural :: rest_structural ->
      if structural && pred line
      then Some index
      else loop (index + 1) (rest_lines, rest_structural)
  in
  loop 0 (lines, Toml_line_editor.structural_lines lines)
;;

let parse_errors_text errors =
  String.concat "; "
    (List.map (fun (e : Runtime_toml.parse_error) -> e.path ^ ": " ^ e.message) errors)
;;

let edit_runtime_assignment_text content ~keeper_name ~runtime_id =
  let read_assignments source =
    let* document = Otoml.Parser.from_string_result source in
    Runtime_toml.parse_keeper_assignments document |> Result.map_error parse_errors_text
  in
  let edit =
    let* text = Toml_line_editor.edit_nested_scalar content
      ~path:assignments_path ~key:keeper_name
      ~value:(Option.map (fun id -> Toml_line_editor.String id) runtime_id)
      |> Result.map_error Toml_line_editor.nested_edit_error_message in
    let* before = read_assignments content in
    let* after = if String.equal content text then Ok before else read_assignments text in
    let others = List.remove_assoc keeper_name before in
    let expected = match runtime_id with
      | None -> others
      | Some id -> (keeper_name, id) :: others in
    if List.sort compare after = List.sort compare expected then Ok text
    else Error "the runtime loader reads different assignments after this edit"
  in
  Result.map_error (Printf.sprintf "keeper %S assignment: %s" keeper_name) edit
;;

(* The account and model of a step make a runtime id too, and it is not taken
   here: it changes with the step, and the Keeper would be left on a name the
   file no longer has. *)
let put_on_order_text content ~keeper_name ~order =
  let declared name =
    let* (config : Runtime_schema.config) =
      Runtime_toml.parse_string content |> Result.map_error parse_errors_text
    in
    let orders = Runtime_schema.order_names config.orders in
    if List.mem name orders then Ok () else Error (Runtime_config_error.no_order ~orders name)
  in
  let* () = Option.fold ~none:(Ok ()) ~some:declared order in
  edit_runtime_assignment_text content ~keeper_name ~runtime_id:order
;;

(* [\[egress.keepers.<name>\]] as text, so a keeper's allowlist can be written
   by the same call that puts the keeper in the policy lane. Two files edited
   by hand is how the two halves come apart, and an allowlist that does not
   match its keeper's mode fails silently in the direction that looks like
   permission.

   The table is replaced wholesale rather than merged: an allowlist is the
   complete statement of what a keeper may reach, so a write that kept
   unnamed entries would mean an operator could not remove one. *)
let egress_keepers_table = [ egress_table; "keepers" ]

(* Quoted, like an assignment row's key: a keeper name carries dots
   (edgar.a.poe is live), and [egress.keepers.edgar.a.poe] would be a path
   into nested tables rather than one keeper. Unquoted, the loader reads
   "a" as an unknown key under keeper "edgar" and refuses the file. *)
let egress_keepers_header keeper_name =
  Printf.sprintf
    "[%s.\"%s\"]"
    (String.concat "." egress_keepers_table)
    (Toml_line_editor.escape_string keeper_name)
;;

let egress_allow_line allow =
  Printf.sprintf
    "allow = [%s]"
    (allow
     |> List.map (fun entry -> Printf.sprintf "\"%s\"" (Toml_line_editor.escape_string entry))
     |> String.concat ", ")
;;

(* The file has two authors, so the header is recognised by what the TOML
   grammar reads out of it rather than by its spelling: this writer quotes
   the key; an operator's hand may not, may space the brackets, may
   single-quote, may leave a note on the line. The loader reads every one of
   those as the path egress, keepers, name, and so does this, which is what
   keeps one keeper at one table. [\[\[egress.keepers.<name>\]\]] is not the
   keeper's table: the loader refuses an array of tables as a keeper, so the
   writer leaves it as the table boundary it is. *)
let is_egress_keeper_header ~keeper_name line =
  match Toml_line_editor.header_of_line line with
  | Some (Toml_line_editor.Table path) ->
    List.equal String.equal path (egress_keepers_table @ [ keeper_name ])
  | Some (Toml_line_editor.Table_array _) | None -> false
;;

let update_egress_allow_text content ~keeper_name ~allow =
  let* lines, _trailing_newline = closed_lines content in
  let section = [ egress_keepers_header keeper_name; egress_allow_line allow ] in
  let updated_lines =
    match find_structural_index (is_egress_keeper_header ~keeper_name) lines with
    | None ->
      (match List.rev lines with
       | [] -> section
       | last :: _ when String.equal (String.trim last) "" -> lines @ section
       | _ -> lines @ ("" :: section))
    | Some header_index ->
      let before, from_header = Toml_line_editor.split_at header_index lines in
      (match from_header with
       | [] -> lines @ section
       | _ :: after_header ->
         let _replaced, after_section =
           match find_structural_index Toml_line_editor.is_table_header after_header with
           | None -> after_header, []
           | Some next -> Toml_line_editor.split_at next after_header
         in
         before @ section @ after_section)
  in
  Ok (Toml_line_editor.join_lines updated_lines ~trailing_newline:true)
;;

let remove_egress_allow_text content ~keeper_name =
  let* lines, _trailing_newline = closed_lines content in
  let updated_lines =
    match find_structural_index (is_egress_keeper_header ~keeper_name) lines with
    | None -> lines
    | Some header_index ->
      let before, from_header = Toml_line_editor.split_at header_index lines in
      (match from_header with
       | [] -> lines
       | _ :: after_header ->
         let _dropped, after_section =
           match find_structural_index Toml_line_editor.is_table_header after_header with
           | None -> after_header, []
           | Some next -> Toml_line_editor.split_at next after_header
         in
         before @ after_section)
  in
  Ok (Toml_line_editor.join_lines updated_lines ~trailing_newline:true)
;;

(* A Keeper asks its assigned order, or the default when unassigned.
   An operator Keeper can then ask the spare. *)
type route_reference =
  | Decision_order of Runtime_schema.system_one_job option
  | Keeper_assignment of string
  | Default_runtime
  | Spare_lane

let route_reference_to_string = function
  | Decision_order None -> "[system_one].order"
  | Decision_order (Some job) -> "[system_one.routes]." ^ Runtime_schema.system_one_job_key job
  | Keeper_assignment keeper_name -> Printf.sprintf "[%s].%s" assignments_table keeper_name
  | Default_runtime -> "[runtime].default, which every keeper without an assignment walks"
  | Spare_lane -> "[runtime].spare, which operator keeper turns walk after their own route"
;;

(* The id is quoted exactly when TOML requires it: a bare key is
   [A-Za-z0-9_-]. Either spelling names the same table to
   [Toml_line_editor.is_table], which compares the key path the grammar reads,
   so the choice is only what the operator sees in the file. *)
let table_path_under prefix id =
  let bare =
    String.for_all
      (function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true | _ -> false)
      id
  in
  if bare && not (String.equal id "")
  then Printf.sprintf "%s.%s" prefix id
  else
    (* [escape_string] escapes the contents; the quotes are the caller's. *)
    Printf.sprintf "%s.\"%s\"" prefix (Toml_line_editor.escape_string id)
;;

let exec_ssh_endpoints_table = Runtime_toml_namespace.(path Exec) "ssh.endpoints"

type workspace_pool =
  | No_pool
  | Managed_pool of { port : int; selected : bool; internet : bool }
  | Operator_pool of string

let workspace_pool_name = "masc-firecracker"
let pool_key = Managed_workspace_paths.identity_file
let pool_hosts = Managed_workspace_paths.known_hosts_file

let other_pool_endpoint (endpoint : Exec_ssh_endpoint.t) =
  not (String.equal endpoint.name workspace_pool_name)
;;

let managed_workspace_pool cfg =
  let endpoints = cfg.Runtime_schema.exec_ssh_endpoints in
  if List.exists (fun (ep : Exec_ssh_endpoint.t) -> other_pool_endpoint ep &&
    (String.equal ep.identity_file pool_key || String.equal ep.known_hosts_file pool_hosts)) endpoints
  then Error "another SSH endpoint uses the managed workspace key or host pin"
  else
    match Runtime_schema.exec_ssh_endpoint cfg workspace_pool_name with
    | None -> Ok No_pool
    | Some { channel = Firecracker_pool { default_for_new_keepers = selected; internet; _ }
           ; host = "127.0.0.1"; user = "masc-pool"; port; identity_file; known_hosts_file; _ }
      when String.equal identity_file pool_key && String.equal known_hosts_file pool_hosts ->
      Ok (Managed_pool { port; selected; internet })
    | Some { channel = Shell | Firecracker_pool _; _ } ->
      Error "the masc-firecracker endpoint is already in use"
;;

let managed_workspace_pool_port text =
  let* cfg = Runtime_toml.parse_string text |> Result.map_error parse_errors_text in
  let* pool = managed_workspace_pool cfg in
  match pool with
  | Managed_pool { port; _ } -> Ok (Some port)
  | No_pool | Operator_pool _ -> Ok None
;;

let workspace_pool_and_endpoints text =
  let* cfg = Runtime_toml.parse_string text |> Result.map_error parse_errors_text in
  let* preferred = Exec_ssh_endpoint.creation_default cfg.Runtime_schema.exec_ssh_endpoints in
  let* pool =
    match preferred with
    | Some endpoint when other_pool_endpoint endpoint -> Ok (Operator_pool endpoint.name)
    | None | Some _ -> managed_workspace_pool cfg
  in
  Ok (pool, cfg.Runtime_schema.exec_ssh_endpoints)
;;

let workspace_pool text = Result.map fst (workspace_pool_and_endpoints text)

let set_workspace_pool text ~expected ~port ~selected =
  let* current = workspace_pool text in
  let internet =
    match current with
    | Managed_pool { internet; _ } -> internet
    | No_pool | Operator_pool _ -> false
  in
  let wanted = Managed_pool { port; selected; internet } in
  if current <> expected then Error "workspace pool selection changed during installation"
  else if current = wanted then Ok text
  else
    let* edited =
      match current with
      | Operator_pool _ -> Error "preserved the operator's workspace pool"
      | No_pool when not selected -> Error "there is no managed pool to disable"
      | No_pool ->
        let endpoint : Exec_ssh_endpoint.t =
          { name = workspace_pool_name
          ; channel =
              Firecracker_pool
                { default_for_new_keepers = true
                ; internet
                ; guest_start_timeout_sec = Exec_ssh_endpoint.default_guest_start_timeout_sec
                }
          ; host = "127.0.0.1"; user = "masc-pool"; port
          ; identity_file = pool_key; known_hosts_file = pool_hosts
          ; remote_root = "/masc-work"; tenant = None
          ; connect_timeout_sec = Exec_ssh_endpoint.default_connect_timeout_sec
          ; max_concurrent_sessions = Exec_ssh_endpoint.default_max_concurrent_sessions
          ; env_allowlist = []; private_home = false; allowed_paths = []
          }
        in
        let body = Otoml.Printer.to_string (Exec_ssh_endpoint.toml_of_endpoint endpoint) in
        Ok (Printf.sprintf "%s\n[%s.%s]\n%s\n" text exec_ssh_endpoints_table workspace_pool_name body)
      | Managed_pool existing ->
        if existing.port <> port then Error "refusing to redirect an installed worker"
        else
          Toml_line_editor.edit_table_bool text
            ~path:(table_path_under exec_ssh_endpoints_table workspace_pool_name)
            ~key:"default_for_new_keepers" ~value:selected
          |> Result.map_error Toml_line_editor.refusal_message
    in
    let* actual = workspace_pool edited in
    if actual = wanted then Ok edited else Error "could not verify the workspace pool selection"
;;

let set_workspace_internet text ~expected ~internet =
  let* current = workspace_pool text in
  match current with
  | _ when current <> expected -> Error "workspace pool selection changed"
  | No_pool | Operator_pool _ -> Error "there is no managed pool to open to the internet"
  | Managed_pool pool when Bool.equal pool.internet internet -> Ok text
  | Managed_pool pool ->
    (* Off is the default and leaves no line, so a server from before the
       switch can still read the file. *)
    let* edited =
      Toml_line_editor.edit_table_value text
        ~path:(table_path_under exec_ssh_endpoints_table workspace_pool_name)
        ~key:"internet" ~value:(if internet then Some (Bool true) else None)
      |> Result.map_error Toml_line_editor.refusal_message
    in
    let* actual = workspace_pool edited in
    if actual = Managed_pool { pool with internet }
    then Ok edited
    else Error "could not verify the workspace pool's internet setting"
;;

type own_endpoint_kept =
  | Endpoint_account_shared
  | Endpoint_account_named_again of string
  | Endpoint_without_table_header

type own_endpoint_edit =
  | Own_endpoint_removed of
      { text : string
      ; endpoint : Exec_ssh_endpoint.t
      ; remaining : Exec_ssh_endpoint.t list
      }
  | Own_endpoint_undeclared
  | Own_endpoint_kept of own_endpoint_kept

let own_endpoint_kept_to_string = function
  | Endpoint_account_shared -> "it is not declared private_home = true"
  | Endpoint_account_named_again other ->
    Printf.sprintf "endpoint %s names the same account" other
  | Endpoint_without_table_header -> "it has no table header of its own"
;;

(* The account is one Keeper's alone only by the operator's declaration, so
   that declaration decides. A second registry name for the account keeps
   this one: with the private entry gone the account would read as shared,
   and the name left behind would open it to every Keeper's call. *)
let remove_own_exec_ssh_endpoint_text content (config : Runtime_schema.config) ~endpoint_name =
  match Runtime_schema.exec_ssh_endpoint config endpoint_name with
  | None -> Ok Own_endpoint_undeclared
  | Some endpoint when not endpoint.private_home ->
    Ok (Own_endpoint_kept Endpoint_account_shared)
  | Some endpoint ->
    let remaining =
      List.filter
        (fun (other : Exec_ssh_endpoint.t) -> not (String.equal other.name endpoint.name))
        config.exec_ssh_endpoints
    in
    let named_again = List.find_opt (Exec_ssh_endpoint.same_account endpoint) remaining in
    (match named_again with
     | Some other -> Ok (Own_endpoint_kept (Endpoint_account_named_again other.name))
     | None ->
       (match
          Toml_line_editor.remove_table
            content
            ~path:(table_path_under exec_ssh_endpoints_table endpoint.name)
        with
        | Toml_line_editor.Table_removed text ->
          Ok (Own_endpoint_removed { text; endpoint; remaining })
        | Toml_line_editor.Table_absent ->
          Ok (Own_endpoint_kept Endpoint_without_table_header)
        | Toml_line_editor.Table_removal_refused refusal -> Error refusal))
;;

let order_references (config : Runtime_schema.config) ~order =
  let names_order = String.equal order in
  let named_by reference = function
    | Some id when names_order id -> [ reference ]
    | Some _ | None -> []
  in
  let decision job = function
    | Runtime_schema.Model_order id -> named_by (Decision_order job) (Some id)
    | Runtime_schema.Decision_servers _ -> []
  in
  List.filter_map
    (fun (keeper, target) -> if names_order target then Some (Keeper_assignment keeper) else None)
    config.keeper_assignments
  @ named_by Default_runtime config.default_runtime_id
  @ named_by Spare_lane config.spare_lane_id
  @ Option.fold ~none:[] ~some:(decision None) config.system_one.default_route
  @ List.concat_map (fun (job, route) -> decision (Some job) route) config.system_one.routes
;;
