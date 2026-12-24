type t =
  | Configured
  | Not_required
  | Client_managed
  | Person_scoped
  | Missing
  | Unconfigured
[@@deriving enumerate]

let to_wire = function
  | Configured -> "configured"
  | Not_required -> "not_required"
  | Client_managed -> "client_managed"
  | Person_scoped -> "person_scoped"
  | Missing -> "missing"
  | Unconfigured -> "unconfigured"
;;

let rank = function
  | Configured -> 0
  | Person_scoped -> 1
  | Client_managed -> 2
  | Not_required -> 3
  | Missing -> 4
  | Unconfigured -> 5
;;

let of_runtime (rt : Runtime_instance.t) : t =
  match rt.execution with
  | Runtime_execution.Agent_core sealed ->
    if Runtime_account_access.is_person_api sealed
    then Person_scoped
    else (
      match Runtime_account_access.api_credential_kind sealed with
      | Runtime_account_access.Person_scoped -> Person_scoped
      | Runtime_account_access.External_refreshable -> Client_managed
      | Runtime_account_access.Static_present -> Configured
      | Runtime_account_access.Static_absent ->
        (match rt.credential_admission with
         | None -> Missing
         | Some admission ->
           (match Runtime_credential_selection.requirement admission with
            (* No catalog row asks for a key of a server the operator named by
               its address, so it is called without one. *)
            | Runtime_credential_selection.Not_required
            | Runtime_credential_selection.Unknown_provider -> Not_required
            | Runtime_credential_selection.Required_undeclared
            | Runtime_credential_selection.Required_env _
            | Runtime_credential_selection.Required_inline
            | Runtime_credential_selection.Required_file -> Missing)))
  | Runtime_execution.Claude_code _ ->
    if Runtime_execution.is_person_execution rt.execution
    then Person_scoped
    else (
      (* [Runtime_adapter.claude_code_execution] read the [File] key at load
         time and kept what it found, so the live file is not read again here. *)
      match rt.provider.credentials with
      | Some (Runtime_schema.File _) ->
        if Option.is_none (Runtime_instance.unread rt) then Configured else Missing
      | Some (Runtime_schema.Env env_key) ->
        if Option.fold ~none:false ~some:(fun v -> String.trim v <> "") (Sys.getenv_opt env_key)
        then Configured
        else Missing
      | Some (Runtime_schema.Inline raw) ->
        if String.trim raw <> "" then Configured else Missing
      | None -> Client_managed)
  | Runtime_execution.Acp _ ->
    if Runtime_execution.is_person_execution rt.execution
    then Person_scoped
    else Client_managed
  | Runtime_execution.Codex_app_server _ ->
    if Runtime_execution.is_person_execution rt.execution
    then Person_scoped
    else (
      match rt.provider.credentials with
      | Some (Runtime_schema.File path) ->
        if Result.is_ok (Runtime_api_key_file.read_file path)
        then Configured
        else Missing
      | Some (Runtime_schema.Env env_key) ->
        if Option.fold ~none:false ~some:(fun v -> String.trim v <> "") (Sys.getenv_opt env_key)
        then Configured
        else Missing
      | Some (Runtime_schema.Inline raw) ->
        if String.trim raw <> "" then Configured else Missing
      | None -> Client_managed)
;;

let best (states : t list) : t =
  List.fold_left
    (fun best cur ->
      if rank cur < rank best then cur else best)
    Unconfigured
    states
;;

(* RFC quotas D4, order 1: no key, or no credential declared at all. *)
let key_missing = function
  | Missing | Unconfigured -> true
  | Configured
  | Not_required
  | Client_managed
  | Person_scoped -> false
;;

let is_operator_ready = function
  | Configured | Not_required | Client_managed -> true
  | Person_scoped | Missing | Unconfigured -> false
;;

let home_unread (runtime : Runtime_instance.t) =
  match Runtime_instance.unread runtime with
  | Some (Runtime_account_fault.Home_config (_ : string)) -> true
  | Some (Key_file (_ : Runtime_api_key_file.read_error)) | None -> false
;;

let program_of (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core (_ : Runtime_account_access.api_sealed) -> None
  | Runtime_execution.Claude_code { cli_path; _ } -> Some (Runtime_official_cli_install.Claude, cli_path)
  | Runtime_execution.Codex_app_server { cli_path; _ } -> Some (Runtime_official_cli_install.Codex, cli_path)
  | Runtime_execution.Acp { driver; cli_path; _ } ->
    Some (Runtime_acp_client.install_client_of_driver driver, cli_path)
;;

let look_for_programs () =
  let looked_for = Hashtbl.create 4 in
  fun runtime ->
    match program_of runtime with
    | None -> true
    | Some ((client, command) as program) ->
      (match Hashtbl.find_opt looked_for program with
       | Some is_here -> is_here
       | None ->
         let is_here =
           Option.is_some (Runtime_official_cli_install.locate client ~command)
         in
         Hashtbl.add looked_for program is_here;
         is_here)
;;

(* An account blocks each of its runtimes, so one whose program is here keeps the
   account from it. *)
let for_standing ~finds_program state runtimes : Runtime_standing.declared_credential =
  if (not (List.is_empty runtimes)) && not (List.exists finds_program runtimes)
  then No_program
  else if key_missing state
  then No_key
  else if List.exists home_unread runtimes
  then No_login
  else Usable
;;

let why_not_callable (runtime : Runtime_instance.t) =
  match Runtime_instance.unread runtime with
  | Some unread -> Some (Runtime_account_fault.unread_to_string unread)
  | None -> if key_missing (of_runtime runtime) then Some "its account has no key" else None
;;
