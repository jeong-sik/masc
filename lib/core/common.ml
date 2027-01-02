let strict_finalizers () =
  Option.bind (Sys.getenv_opt "MASC_STRICT_FINALIZERS") String_util.bool_of_word
  = Some true

let handle_finalizer_error ~module_name ~label ~during_exception ~backtrace ex =
  let suffix = if during_exception then " (during exception)" else "" in
  Log.Misc.error "%s %s failed in finalizer%s: %s"
    module_name label suffix (Printexc.to_string ex);
  if (not during_exception) && strict_finalizers () then
    Printexc.raise_with_backtrace ex backtrace

let protect ~module_name ~finally_label ~finally f =
  match f () with
  | v ->
      (try finally () with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | ex ->
           let bt = Printexc.get_raw_backtrace () in
           handle_finalizer_error ~module_name ~label:finally_label
             ~during_exception:false ~backtrace:bt ex);
      v
  | exception ex ->
      let bt = Printexc.get_raw_backtrace () in
      (try finally () with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | ex2 ->
           let bt2 = Printexc.get_raw_backtrace () in
           handle_finalizer_error ~module_name ~label:finally_label
             ~during_exception:true ~backtrace:bt2 ex2);
      Printexc.raise_with_backtrace ex bt

let masc_dirname = ".masc"
let current_tasks_dirname = Masc_entry.(name Current_tasks)
let logs_dirname = Masc_entry.(name Logs)
let cache_dirname = Masc_entry.(name Cache)
let patchbay_dirname = Masc_entry.(name Patchbay)
let owner_lease_dirname = ".masc-owner"
let searxng_dirname = Masc_entry.(name Searxng)
let dos_dirname = Masc_entry.(name Dos)
let msx_dirname = Masc_entry.(name Msx)

(* OUTPUT root segment for server-written keeper runtime state (meta json +
   metrics/memory/decisions/receipts sidecars). The SINGLE literal behind both
   keeper-dir SSOT functions; the input/output relocation (RFC) flips this one
   string (e.g. to "runtime/keepers"). *)
let keepers_runtime_dirname = Masc_entry.(name Keepers)

let config_keepers_dirname = "keepers"

(* A workspace's desired HTTP port, and the shipped copy masc reads when a
   workspace has none. The shipped copy is read in place, never seeded: a
   workspace's own file records a port that was chosen for it. *)
let workspace_connection_file = "connection.toml"

(* Patch templates the server offers. Read from the binary in place like the
   shipped connection.toml: a seeded copy would sit in the config root where
   nothing reads it. *)
let patch_templates_dirname = "patch-templates"

(* Slack Block Kit templates a Keeper fills (RFC
   a-keeper-answers-slack-with-rich-blocks-and-files 3.3). Read from the binary
   in place for the same reason as patch templates. *)
let slack_templates_dirname = "slack-templates"

(* The services an account can be connected to. Read from the binary in place
   for the same reason as patch templates. *)
let model_services_file = "model-services.toml"

(* Keeper OAuth provider declarations and shared setup guides are converged on
   server boot by Managed_asset_sync (with SHA-256 manifests and override
   promotion), so fresh-root seeding does not drop unmanaged copies without a
   manifest. *)
let identity_dirname = "identity"
let identity_client_setup_dirname = "identity-client-setup"
let identity_overrides_dirname = "identity-overrides"

let first_path_segment rel =
  match String.index_opt rel '/' with
  | Some i -> String.sub rel 0 i
  | None -> rel

(* What a fresh runtime config root may take from the distribution, keyed by an
   asset path relative to the embedded [config/] tree (or a bare top-level entry
   name). Keeper manifests are excluded: a workspace's roster is the operator's
   to declare, and its first Keeper is made on the Patchbay. The server's
   config-root seed has always dropped them; [masc init] did not, and on
   2026-09-05 that produced four keepers that could not boot on a host without
   Docker and a hand-built sandbox image. [dune] is a build input ocaml-crunch
   swept up with the tree, not runtime config. [keeper.env] is the retired
   deploy-time credential file: a gitignored copy left in an upgraded checkout
   would otherwise be crunched into the binary and seeded into fresh roots with
   its API keys. *)
let seeds_into_fresh_config_root rel =
  let first_segment = first_path_segment rel in
  (not (String.equal (Filename.basename rel) "dune"))
  && (not (String.equal (Filename.basename rel) "keeper.env"))
  && (not (String.equal rel workspace_connection_file))
  && (not (String.equal rel model_services_file))
  && (not (String.equal first_segment patch_templates_dirname))
  && (not (String.equal first_segment slack_templates_dirname))
  && (not (String.equal first_segment identity_dirname))
  && (not (String.equal first_segment identity_client_setup_dirname))
  && not (String.equal first_segment config_keepers_dirname)

let masc_dir_from_base_path ~base_path =
  Filename.concat base_path masc_dirname

let rec base_path_of_masc_subdir dir =
  let parent = Filename.dirname dir in
  if String.equal (Filename.basename dir) masc_dirname then Some parent
  else if String.equal parent dir then None
  else base_path_of_masc_subdir parent

(* Keeper OUTPUT dir for callers holding only [base_path]. Low-level on
   purpose: [Workspace.keepers_runtime_dir] cannot be called from
   workspace-internal or accountability modules without a dependency cycle,
   so those route through here. *)
let keepers_runtime_dir_of_base ~base_path =
  Filename.concat (masc_dir_from_base_path ~base_path) keepers_runtime_dirname

(* Connector state lives under the runtime root like every other store the
   server writes. The workspace file routes already hide [.masc], and a
   container that keeps [.masc] on a volume keeps the bindings with it. *)
let connectors_dirname = Masc_entry.(name Connectors)

type connector_state =
  | Connector_discord
  | Connector_imessage
  | Connector_slack
  | Connector_telegram

let connector_state_dirname = function
  | Connector_discord -> "discord"
  | Connector_imessage -> "imessage"
  | Connector_slack -> "slack"
  | Connector_telegram -> "telegram"

let connector_state_dir_of_base ~base_path connector =
  Filename.concat
    (Filename.concat (masc_dir_from_base_path ~base_path) connectors_dirname)
    (connector_state_dirname connector)

let connector_bindings_filename = "bindings.json"
let connector_binding_audit_filename = "binding_audit.jsonl"

type keeper_runtime_store =
  | Keeper_tool_usage
  | Keeper_runtime_manifests
  | Keeper_metrics
  | Keeper_execution_receipts
  | Keeper_turn_records
  | Keeper_provider_inputs
  | Keeper_provider_input_message_rows
  | Keeper_prompt_captures
  | Keeper_memory_recall_artifacts
  | Keeper_reaction_ledger
  | Keeper_trajectories
  | Keeper_shutdown_operations
  | Keeper_configuration_removals

let keeper_runtime_store_dirname = function
  | Keeper_tool_usage -> "tool_usage"
  | Keeper_runtime_manifests -> "runtime-manifests"
  | Keeper_metrics -> "metrics"
  | Keeper_execution_receipts -> "execution-receipts"
  | Keeper_turn_records -> "turn-records"
  | Keeper_provider_inputs -> "provider-inputs"
  | Keeper_provider_input_message_rows -> "provider-input-message-rows"
  | Keeper_prompt_captures -> "prompt-captures"
  | Keeper_memory_recall_artifacts -> "memory-recall-artifacts"
  | Keeper_reaction_ledger -> "reaction-ledger"
  | Keeper_trajectories -> Masc_entry.(name Trajectories)
  | Keeper_shutdown_operations -> ".shutdown-operations"
  | Keeper_configuration_removals -> ".configuration-removals"

let keeper_runtime_stores =
  [ Keeper_tool_usage
  ; Keeper_runtime_manifests
  ; Keeper_metrics
  ; Keeper_execution_receipts
  ; Keeper_turn_records
  ; Keeper_provider_inputs
  ; Keeper_provider_input_message_rows
  ; Keeper_prompt_captures
  ; Keeper_memory_recall_artifacts
  ; Keeper_reaction_ledger
  ; Keeper_trajectories
  ; Keeper_shutdown_operations
  ; Keeper_configuration_removals
  ]

type keeper_runtime_store_placement =
  | Keeper_scoped_dated
  | Keeper_scoped_versioned
  | Keeper_scoped_rotated
  | Keepers_root_scoped
  | Workspace_scoped

let keeper_runtime_store_placement = function
  | Keeper_metrics
  | Keeper_execution_receipts
  | Keeper_turn_records
  | Keeper_provider_inputs
  | Keeper_provider_input_message_rows
  | Keeper_prompt_captures
  | Keeper_memory_recall_artifacts -> Keeper_scoped_dated
  | Keeper_reaction_ledger -> Keeper_scoped_versioned
  | Keeper_runtime_manifests -> Keeper_scoped_rotated
  (* The two lifecycle record directories sit under keepers/ too. Read as
     keeper directories, they made the retained checkpoint sweep skip every
     startup (2026-10-22, #45089) and could be listed as retained keepers. *)
  | Keeper_tool_usage
  | Keeper_shutdown_operations
  | Keeper_configuration_removals -> Keepers_root_scoped
  | Keeper_trajectories -> Workspace_scoped

let keepers_root_store_dirnames =
  List.filter_map
    (fun store ->
       match keeper_runtime_store_placement store with
       | Keepers_root_scoped -> Some (keeper_runtime_store_dirname store)
       | Keeper_scoped_dated
       | Keeper_scoped_versioned
       | Keeper_scoped_rotated
       | Workspace_scoped -> None)
    keeper_runtime_stores

let is_keepers_root_store_dirname name =
  List.mem (String.lowercase_ascii name) keepers_root_store_dirnames

let secrets_dirname = Masc_entry.(name Secrets)

(* What [.masc/secrets] holds beside the folder of each Keeper. *)
let shared_secrets_dirname = "base"
let webhook_grants_dirname = "webhook-keepers"
let webhook_installation_keys_dirname = "lane-webhooks"

let auth_dirname = Masc_entry.(name Auth)

let auth_dir_from_base_path ~base_path =
  Filename.concat (masc_dir_from_base_path ~base_path) auth_dirname

(** How large one tool result may be on the wire before the harness carrying
    it writes it to a file of its own.

    An official-client CLI spills a tool result it considers too large to a
    path under its own session directory and hands the model that path. A
    Keeper cannot read it: its tools resolve inside the sandbox, and on a
    microvm profile the host path is not even mounted. The model is told
    about a file nothing it holds can open.

    Measured 2026-09-03 on the claude_code lane: a 20,000-byte result passed
    through whole, and the smallest spilled file on disk was 31,558 bytes, so
    the harness cuts somewhere between. This sits below the low end with
    room, which is what keeps a MASC result on the model's side of that line.

    This is the only ceiling on a tool result. A separate 64KB constant used
    to decide both when a result is stored as a blob and how much of a blob
    one read returns, so a read of an externalized result came back at
    exactly the size that gets spilled — the mechanism defeated itself, and
    six of the eighteen measured rejections were reads of MASC's own
    artifacts. Storing and reading are bounded by this one value, and a
    result larger than it arrives as pages the model can ask for. *)
let max_tool_result_wire_bytes = 16_384

(** How much of one tool result MASC carries inline when it owns the wire.

    On an agent-core lane MASC builds the request itself, so no CLI is sitting
    between the model and the result and nothing spills it to a file. The
    reason {!max_tool_result_wire_bytes} is low does not exist here, and
    applying it anyway turns a result the model could have read into a blob it
    has to fetch back — an extra round trip in the same turn that produced it.

    Measured over tool_calls 2026-09-01..03: 702 of 20,117 agent-core results
    landed between the two ceilings. 211 of those were {!Keeper_artifact_read}
    pages, which the wire ceiling now caps below 16KB anyway, leaving about
    491 results over three days — near 12% of agent-core turns — that become
    blobs for no reason a harness imposes.

    This bounds context growth rather than avoiding a spill, which is why it
    is a separate number and not the same one scaled. *)
let max_agent_core_inline_result_bytes = 65_536

(** Acceptance ceiling for one captured subprocess stream, split head/tail.

    Head is an [Exec_buffer] head buffer, which grows only as far as the
    output actually reaches, so a large head budget costs nothing on the
    common short-output call. Tail is a ring buffer allocated eagerly at
    [tail_cap], so it is sized to the 256KB already used per keeper by the
    dashboard retained-stream buffer rather than to the head budget.

    claude-code's comparable ceiling is 64 MiB, but it streams bash output to
    a file on disk; MASC retains the capture in memory for the turn, so the
    ceiling here is set lower. 8 MiB still leaves the blob store 128x the
    64KB inline budget for range reads. *)
let max_process_capture_head_bytes = 8 * 1024 * 1024

let max_process_capture_tail_bytes = 256 * 1024

(* One spelling of "this string is going into a path component". It lived in
   [Workspace_utils_ops], which sits above [masc_auth], so the auth layer built
   its credential paths by concatenating [agent_name] raw while the workspace
   layer sanitised the same value. Two answers for one question, and the
   unsanitised one was the layer holding tokens. *)
let safe_filename name =
  let buf = Buffer.create (String.length name * 3) in
  String.iter
    (fun c ->
      let c_lower = Char.lowercase_ascii c in
      let valid =
        (c_lower >= 'a' && c_lower <= 'z')
        || (c_lower >= '0' && c_lower <= '9')
        || c_lower = '.'
        || c_lower = '_'
        || c_lower = '-'
      in
      if valid then Buffer.add_char buf c_lower
      else Printf.bprintf buf "_%02x" (Char.code c))
    name;
  Buffer.contents buf

let sqlite_wal_suffix = "-wal"
let sqlite_shm_suffix = "-shm"
let sqlite_journal_suffix = "-journal"

let tool_call_read_index_basename = "read-index-v11.sqlite3"
let legacy_tool_call_read_index_basename = "read-index.sqlite3"

let tool_call_read_index_filenames =
  let with_sidecars base =
    [ base
    ; base ^ sqlite_wal_suffix
    ; base ^ sqlite_shm_suffix
    ; base ^ sqlite_journal_suffix
    ]
  in
  with_sidecars tool_call_read_index_basename
  @ with_sidecars legacy_tool_call_read_index_basename

let is_tool_call_read_index_file path =
  List.mem (Filename.basename path) tool_call_read_index_filenames

let tool_call_continuity_dirname = ".continuity"

let activity_sequence_filename = "_seq"
let activity_lock_name = "_stream"

let is_activity_side_file name =
  String.equal name activity_sequence_filename
  || String.equal name (Storage_lock_path.sidecar activity_lock_name)

let chat_operation_store_basename = "chat-operations.sqlite3"

let chat_operation_store_sidecar_filenames =
  [ chat_operation_store_basename ^ sqlite_wal_suffix
  ; chat_operation_store_basename ^ sqlite_shm_suffix
  ; chat_operation_store_basename ^ sqlite_journal_suffix
  ]

let recovery_mirror_suffix = ".last-good"
let tui_dirname = Masc_entry.(name Tui)
let tui_music_dirname = Masc_entry.(name Music)
let tui_exports_dirname = Masc_entry.(name Exports)
let tui_account_login_filename = Masc_entry.(name Tui_account_login)
let tui_play_pending_filename = Masc_entry.(name Tui_play_pending)
let tui_artifact_share_pending_filename = Masc_entry.(name Tui_artifact_share_pending)

let is_chat_operation_store_sidecar_file path =
  List.mem (Filename.basename path) chat_operation_store_sidecar_filenames
