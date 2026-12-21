type action = Choose_workspace | Initialize_workspace | Configure_models
  | Configure_sandbox | Create_first_keeper | Inspect_configuration

type condition = Satisfied | Needs_setup | Needs_verification | Invalid

type check_id =
  | Workspace
  | Runtime_configuration
  | Model_connection
  | Sandbox
  | Keeper_persistence
  | Auth_config_refused
  | Person_account_homes

type role = Required_to_open | Advisory

type opening = Open_existing_history | Verify_then_patchbay | Needs_journey | Refused_by_boot

type check =
  { id : check_id
  ; condition : condition
  ; message : string
  ; actions : action list
  }

type t =
  { base_path : string option
  ; checks : check list
  ; selected_runtime : string option
  ; selected_model : string option
  }

let action_name = function
  | Choose_workspace -> "choose_workspace"
  | Initialize_workspace -> "initialize_workspace"
  | Configure_models -> "configure_models"
  | Configure_sandbox -> "configure_sandbox"
  | Create_first_keeper -> "create_first_keeper"
  | Inspect_configuration -> "inspect_configuration"

let condition_name = function
  | Satisfied -> "satisfied"
  | Needs_setup -> "needs_setup"
  | Needs_verification -> "needs_verification"
  | Invalid -> "invalid"

let check_id_name = function
  | Workspace -> "workspace"
  | Runtime_configuration -> "runtime_configuration"
  | Model_connection -> "model_connection"
  | Sandbox -> "sandbox"
  | Keeper_persistence -> "keeper_persistence"
  | Auth_config_refused -> "auth_config_refused"
  | Person_account_homes -> "person_account_homes"

let role = function
  | Workspace | Runtime_configuration | Keeper_persistence | Auth_config_refused ->
    Required_to_open
  | Model_connection | Sandbox | Person_account_homes -> Advisory

let role_name = function
  | Required_to_open -> "required_to_open"
  | Advisory -> "advisory"

let opening_name = function
  | Open_existing_history -> "open_existing_history"
  | Verify_then_patchbay -> "verify_then_patchbay"
  | Needs_journey -> "needs_journey"
  | Refused_by_boot -> "refused_by_boot"

let check id condition message actions = { id; condition; message; actions }

let directory_exists path =
  try Sys.is_directory path with Sys_error _ -> false

let model_checks config_path =
  if not (Sys.file_exists config_path) then
    None, None,
    [check Runtime_configuration Needs_setup "Choose a model connection."
       [Configure_models]]
  else match Runtime.load_list ~config_path with
  | Error failure ->
    (* The reason reaches the operator now; the condition does not move yet.
       Saving a selection does repair some of these — a stale default is
       rewritten by runtime-default-set over the staged copy, measured — but the
       branch alone does not say which: a reference failure covers both a
       reference the rewrite fixes and a lane reference it does not. Splitting
       Invalid from Needs_setup needs that measured per situation, not inferred
       from the constructor. *)
    None, None,
    [check Runtime_configuration Invalid
       (Runtime_config_error.to_operator_text ~config_path failure)
       [Inspect_configuration; Configure_models]]
  | Ok (runtimes, default, (_ : (string * string) list), _, lanes) ->
    let loaded = check Runtime_configuration Satisfied "runtime.toml loads." [Configure_models] in
    let selected = Runtime_verification.initial_runtime_id ~default_runtime_id:default.id ~lanes in
    let runtime = Option.bind selected (fun id ->
      List.find_opt (fun (runtime : Runtime_instance.t) -> String.equal runtime.id id) runtimes) in
    match runtime with
    | None ->
      (* A loaded list has validated every lane candidate and the default
         against its runtimes, so the default always resolves here. Reaching
         this means the list and its validation disagree, which is a
         runtime.toml fault the server shares. *)
      selected, None,
      [check Runtime_configuration Invalid
         "runtime.toml loaded, but its default runtime does not resolve against it."
         [Inspect_configuration; Configure_models]]
    | Some runtime when not (Runtime_tool_support.declares_tools runtime) ->
      selected, Some runtime.model.api_name,
      [loaded; check Model_connection Needs_setup "The selected model has tool calling disabled."
         [Configure_models]]
    | Some runtime -> selected, Some runtime.model.api_name,
      [loaded; check Model_connection Needs_verification
         "A model is configured. Check its current sign-in, response and tool access."
         [Configure_models]]

(* The workspace's Keeper history is readable exactly when the server's boot
   reconcile admits it: every metadata file passes the same
   [validate_current_meta_file_result] (Keeper_store_boot_reconcile), and one
   that does not refuses the whole boot. Only a content rejection can be
   accepted for quarantine; I/O failures still need repair. Judging it any
   other way opens a TUI on a server that will not
   start. *)
let persistence_check base_path =
  let root = Common.masc_dir_from_base_path ~base_path in
  let dir = Filename.concat root Common.keepers_runtime_dirname in
  let listed = if directory_exists dir then Safe_ops.list_dir_safe dir else Ok [] in
  match listed with
  | Error detail -> check Keeper_persistence Invalid
      (detail ^ ". Inspect configuration before proceeding.") [Inspect_configuration]
  | Ok entries ->
    let names =
      entries
      |> List.filter_map Keeper_runtime_root_entry.metadata_keeper_name
      |> List.filter Keeper_config.validate_name
      |> List.sort String.compare in
    let refused = List.filter (fun name ->
        Result.is_error (Keeper_meta_store.validate_current_meta_file_result
          (Filename.concat dir (Keeper_runtime_root_entry.keeper_basename ~keeper_name:name
             Keeper_runtime_root_entry.Metadata)))) names in
    match names, refused with
    | [], _ -> check Keeper_persistence Needs_setup
        "No Keeper has persisted history yet. Create the first one on the Patchbay: masc dashboard --page patchbay."
        [Create_first_keeper]
    | _ :: _, _ :: _ -> check Keeper_persistence Invalid
        ("Keeper metadata this build cannot read: " ^ String.concat ", " refused
         ^ ". The server refuses to boot until the files are repaired; "
         ^ Keeper_store_boot_reconcile.accept_quarantine_argument
         ^ " only permits readable metadata rejected by this build.")
        [Inspect_configuration]
    | _ :: _, [] -> check Keeper_persistence Satisfied
        ("Persisted Keeper history: " ^ String.concat ", " names
         ^ ". This does not verify that any of them is running or that its model and sandbox are ready.")
        []

(* What the doctor says of one probed backend, from the answer
   [Sandbox_readiness.probe] gave for it. The reason text is the probe's own,
   so a Mac whose Apple Container builder cannot start reads as that, and one
   whose builder starts but has no default kernel reads as that, instead of
   both reading as a service that merely answered.

   Service_ready is Needs_verification: the service answered, no guest was
   booted. Every other state is Needs_setup. Probe_failed among them: the probe
   did ask and got no usable answer (a stopped service, a refused command, a
   reply that is not the expected JSON), and reading it as Needs_verification
   would make a stopped daemon indistinguishable, by condition, from a healthy
   one. *)
let sandbox_check_of_entry (entry : Sandbox_readiness.entry) =
  let message =
    Sandbox_readiness.backend_id entry.Sandbox_readiness.backend ^ ": "
    ^ Sandbox_readiness.state_message entry.Sandbox_readiness.state in
  match entry.Sandbox_readiness.state with
  | Sandbox_readiness.Service_ready ->
    check Sandbox Needs_verification message [Configure_sandbox]
  | Sandbox_readiness.Needs_configuration _ | Sandbox_readiness.Missing_prerequisite _
  | Sandbox_readiness.Unsupported_host _ | Sandbox_readiness.Unsupported_capability _
  | Sandbox_readiness.Probe_failed _ ->
    check Sandbox Needs_setup message [Configure_sandbox]

(* This computer's sandbox, as advice for the first Keeper's: the backends the
   host prepares a Keeper's sandbox on ([Sandbox_readiness.host_candidates]),
   probed in order until one answers ready. No Keeper file is read; each
   Keeper names its own sandbox when it is created. Where none is ready, the
   reason is the preferred backend's. *)
let sandbox_check ~run =
  let host = Sandbox_readiness.detect_host ~run in
  let probe =
    Sandbox_readiness.probe ~host ~run
      ~require_rootless:(Env_config_sandbox.Hardening.require_rootless ())
      ~require_userns:(Env_config_sandbox.Hardening.require_userns ())
  in
  let ready (entry : Sandbox_readiness.entry) =
    match entry.Sandbox_readiness.state with
    | Sandbox_readiness.Service_ready -> true
    | Sandbox_readiness.Missing_prerequisite _ | Sandbox_readiness.Unsupported_host _
    | Sandbox_readiness.Unsupported_capability _ | Sandbox_readiness.Probe_failed _
    | Sandbox_readiness.Needs_configuration _ -> false
  in
  match Sandbox_readiness.host_candidates host with
  | [] -> check Sandbox Needs_setup Sandbox_readiness.unsupported_host_reason [Configure_sandbox]
  | preferred :: others ->
    let first = probe preferred in
    if ready first then sandbox_check_of_entry first
    else
      match List.find_map (fun backend ->
          let entry = probe backend in
          if ready entry then Some entry else None) others with
      | Some entry -> sandbox_check_of_entry entry
      | None -> sandbox_check_of_entry first

(* A workspace that had accounts and was turned off keeps the logins of its
   persons until the operator removes them, and the single-user server refuses
   the model turns with native tools while they are there. The check is there
   only then, with the sentence the refused turn would give. *)
let person_homes_checks base_path =
  let remain = Runtime_account_home_layout.persons_remain ~base_path in
  match Runtime_account_access.person_homes_notice remain, remain with
  | None, (Ok _ | Error _) -> []
  | Some notice, Ok _ -> [check Person_account_homes Needs_setup notice []]
  | Some notice, Error (_ : Unix.error) -> [check Person_account_homes Needs_verification notice []]

let inspect ~run ~base_path =
  match base_path with
  | None ->
    { base_path = None; selected_runtime = None; selected_model = None;
      checks = [check Workspace Needs_setup
        "Welcome. Choose a workspace." [Choose_workspace]] }
  | Some raw ->
    let base_path = Env_config.normalize_masc_base_path_input raw in
    let root = Filename.concat base_path Common.masc_dirname in
    if not (directory_exists root) then
      { base_path = Some base_path; selected_runtime = None; selected_model = None;
        checks = [check Workspace Needs_setup
          "This location does not contain an initialized MASC workspace."
          [Initialize_workspace; Choose_workspace]] }
    else
      let workspace_found = check Workspace Satisfied "Workspace found." [Choose_workspace] in
      match Authz_boot_mode_read.check_config ~base_path with
      | Error refusal ->
        (* No boot runs on this config, so nothing a server would run on is
           read or probed. The sentence is the one the boot stops with. *)
        { base_path = Some base_path; selected_runtime = None; selected_model = None;
          checks = [workspace_found;
                    check Auth_config_refused Invalid
                      (Authz_boot_mode_read.refused_line ~base_path refusal ^ ".")
                      [Inspect_configuration]] }
      | Ok () ->
      let config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
      let selected_runtime, selected_model, models = model_checks config_path in
      { base_path = Some base_path; selected_runtime; selected_model;
        checks = workspace_found
          :: (models @ [sandbox_check ~run; persistence_check base_path]
              @ person_homes_checks base_path) }

let optional_string = function None -> `Null | Some value -> `String value

(* Opening is decided here, once, from typed checks. The setup journey reads
   this answer instead of re-deriving it from the wire condition strings.
   A workspace that opens and has no Keeper history yet goes to the Patchbay
   once its saved model passes a check the journey runs: that check is a
   thing to do, not a fact this read-only document holds. *)
let opening t =
  let satisfied id =
    List.exists (fun c -> c.id = id && c.condition = Satisfied) t.checks
  in
  let holds_closed c =
    match role c.id, c.condition with
    | Required_to_open, Invalid -> true
    | Required_to_open, (Satisfied | Needs_setup | Needs_verification)
    | Advisory, (Satisfied | Needs_setup | Needs_verification | Invalid) -> false
  in
  match t.base_path with
  | None -> Needs_journey
  | Some _ when List.exists (fun c -> c.id = Auth_config_refused) t.checks -> Refused_by_boot
  | Some _ ->
    if not (satisfied Workspace && satisfied Runtime_configuration)
       || List.exists holds_closed t.checks
    then Needs_journey
    else if satisfied Keeper_persistence then Open_existing_history
    else Verify_then_patchbay

let to_json t =
  `Assoc ["schema", `String "masc.onboarding_status.v1";
    "scope", `String "configuration_observation";
    "base_path", optional_string t.base_path;
    "selected_runtime", optional_string t.selected_runtime;
    "selected_model", optional_string t.selected_model;
    "opening", `String (opening_name (opening t));
    "checks", `List (List.map (fun c -> `Assoc [
      "id", `String (check_id_name c.id); "role", `String (role_name (role c.id));
      "condition", `String (condition_name c.condition);
      "message", `String c.message;
      "actions", `List (List.map (fun a -> `String (action_name a)) c.actions)]) t.checks)]

let heading t =
  match opening t with
  | Refused_by_boot -> "MASC — a workspace whose config.json no boot accepts"
  | Open_existing_history | Verify_then_patchbay | Needs_journey -> "MASC"

let to_text t =
  String.concat "\n"
    (heading t :: List.map (fun c ->
       Printf.sprintf "[%s] %s: %s" (condition_name c.condition) (check_id_name c.id) c.message) t.checks)
