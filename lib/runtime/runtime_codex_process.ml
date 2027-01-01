open Runtime_codex_error.Shared_json
open Result.Syntax
module Stderr = Runtime_official_client_json.Stderr

let stderr_chunk_bytes = 4096
let stderr_tail_bytes = 4096
let max_wire_line_bytes = 8 * 1024 * 1024
let shutting_down = Atomic.make false
let mark_shutting_down () = Atomic.set shutting_down true
let is_shutting_down () = Atomic.get shutting_down

(* The environment of the app-server comes from the authorized account alone.
   A private verification home keeps that account's environment with the
   private home as its CODEX_HOME. *)
let client_environment ?isolated_home account =
  let selected = Runtime_account_access.account account in
  match isolated_home with
  | None -> Ok (Runtime_official_account.environment selected)
  | Some home ->
    Runtime_official_account.private_codex_environment ~home selected
    |> Result.map_error (fun detail -> Runtime_codex_error.Invalid_config detail)
;;

let login_environment ~account_home =
  Runtime_official_account.capture ~client:Codex ~declaration:(Some account_home)
  |> Result.map Runtime_official_account.environment
  |> Result.map_error (fun detail -> Runtime_codex_error.Invalid_config detail)
;;

let drain_stderr flow tail =
  let chunk = Cstruct.create stderr_chunk_bytes in
  try
    while true do
      let count = Eio.Flow.single_read flow chunk in
      let text = Cstruct.to_string (Cstruct.sub chunk 0 count) in
      Stderr.append tail text
    done
  with
  | End_of_file -> ()
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Runtime_agent.debug
      "Codex app-server stderr drain failed: %s"
      (Printexc.to_string exn)
;;

(* The host is asked to stop and given the shared grace to exit before it is
   killed. A cancelled owner only asks: the switch's release hook kills and
   reaps the host, and [Eio.Process.await] cannot finish once the switch that
   owns the host is cancelled. *)
let terminate_spawned_process ~sw ~clock proc stdin_w =
  let owning_switch_cancelled = Eio.Fiber.is_cancelled () in
  Eio.Cancel.protect (fun () ->
    (try Process_eio.close_stdin stdin_w with
     | exn -> (* cancel-guard-ok: the whole process-termination body runs under Eio.Cancel.protect, so the ambient cancellation cannot fire inside it even where Eio.Process.await suspends. *)
       Log.Runtime_agent.debug
         "Codex app-server stdin close failed: %s"
         (Printexc.to_string exn));
    if owning_switch_cancelled
    then (
      try Eio.Process.signal proc Sys.sigterm with
      | exn -> (* cancel-guard-ok: the whole process-termination body runs under Eio.Cancel.protect, so the ambient cancellation cannot fire inside it even where Eio.Process.await suspends. *)
        Log.Runtime_agent.debug
          "Codex app-server termination signal failed: %s"
          (Printexc.to_string exn))
    else
      Eio_process_capture.reap_proc_with_clock
        ~sw
        (clock :> float Eio.Time.clock_ty Eio.Resource.t)
        proc)
;;

(* A Codex sub-agent is a separate thread. Its item frames reach this
   connection under another threadId, and [Runtime_codex_turn_stream] ends the
   turn on the first one. In the 12 rollouts of 2026-09-30 that hold a sub-agent spawn
   matched to a failed turn, the turn ended that way within 20 seconds. MASC
   records none of the child's frames, tool calls or token use, so no client
   this module spawns may create one, whatever the posture.
   Codex picks the version in this order: [features.multi_agent_v2] (V2), then
   [agents] enabled=false (disabled), then the model catalog's own
   multi_agent_version, then [features.multi_agent]. gpt-6.1-sol declares v2 in
   the catalog, so [features.multi_agent=false] alone leaves its sub-agent tools
   on: `codex debug prompt-input` (0.159.1) renders the same prompt with and
   without it, and no sub-agent text once [agents.enabled=false] is set.
   Upstream: codex-rs/core/src/config/mod.rs (multi_agent_version_for_model),
   codex-rs/core/src/tools/spec_plan.rs (collab_tools_enabled). *)
let sub_agent_overrides =
  [ "-c"; "agents.enabled=false"; "-c"; "features.multi_agent_v2=false" ]
;;

(* Codex finds a project root by walking up from the cwd to the first
   [project_root_markers] entry (default [.git]) and reads every AGENTS.md and
   repo [.agents/skills] between that root and the cwd. An empty list keeps
   the walk at the cwd. A Keeper's cwd lies in the user's config directory
   ([Keeper_native_cwd]), and an operator can keep that directory or their home
   in a repository whose root holds their own AGENTS.md and skills. Codex reads
   this setting from non-project layers only, so the session flag holds.
   Upstream: codex-rs/core/src/agents_md.rs (agents_md_paths),
   codex-rs/config/src/project_root_markers.rs,
   codex-rs/ext/skills/src/host_roots.rs (repo_agents_skill_roots). *)
let project_root_overrides = [ "-c"; "project_root_markers=[]" ]
;;

(* With the [apps] feature on, Codex adds a hosted MCP server named
   [codex_apps]. On a ChatGPT login it carries every app connected to that
   account (GitHub, Slack, ...), and their calls run on the account's own
   connections. They reach neither MASC's tool gates nor the Keeper's GitHub
   login ([keeper_github_identity]). [apps] is a stable feature that defaults
   to on: codex-cli 0.172.0 `features list` prints `apps stable true` on an
   empty CODEX_HOME, and `false` once this override is given. Keeper account
   homes do not set it, so on 2026-11-25 a Keeper read GitHub through
   [codex_apps] 135 times (#55228). Every client this module spawns
   gets the override, so the readiness home leaves [apps] out of its own
   feature list and the flag appears once.
   Upstream (rust-v0.172.0): codex-rs/ext/mcp/src/lib.rs
   (HostedPluginRuntimeExtension removes [codex_apps] when Feature::Apps is
   off), codex-rs/features/src/lib.rs (Feature::Apps default_enabled true;
   apps_enabled_for_auth), codex-rs/codex-mcp/src/mcp/mod.rs
   (CODEX_APPS_MCP_SERVER_NAME). *)
let account_apps_overrides = [ "-c"; "features.apps=false" ]
;;

(* The vendor's install layouts that {!executable_folder} reads. *)
let standalone_release_manifest = "codex-package.json"
let npm_scope = "@openai"
let npm_package = "codex"
let npm_bin_folder = "bin"
let npm_script = "codex.js"

let executable_folder real_path =
  let up = Filename.dirname in
  let named name path = String.equal (Filename.basename path) name in
  let bin = up real_path in
  let package = up bin in
  let scope = up package in
  if Sys.file_exists (Filename.concat package standalone_release_manifest)
  then package
  else if named npm_script real_path && named npm_bin_folder bin && named npm_package package
          && named npm_scope scope
  then scope
  else bin
;;

(* A read posture keeps Codex's permissions read-only, but shell execution
   would still run in the host cwd rather than the Keeper's Docker sandbox.
   Supported app-server CLI overrides outrank inherited config. ShellTool=false
   suppresses both shell and unified exec registration; disable both explicitly.
   Native_full retains its explicitly selected vendor execution surface.
   Native_none starts an isolated thread, which holds no tool of Codex's own,
   so it adds nothing here.
   Upstream: codex-rs/core/src/tools/spec_plan.rs (register_shell_tools). *)
(* The overrides that come from the client's home. A private home repeats what
   it turns off. A client on the account home turns off each MCP server the
   account's config.toml declares: those servers run outside the OS sandbox,
   so through them a turn could read what its permissions profile refuses
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.2). On codex-cli
   0.179.0 both a top-level and a code-mode model are offered such a server's
   tools, and the override takes them away. *)
let home_overrides ~account (config : Runtime_codex_config.config) =
  match config.Runtime_codex_config.isolated_home with
  | Some home -> Ok (Runtime_verification_codex_home.cli_overrides ~home)
  | None ->
    Runtime_verification_codex_home.configured_server_names
      ~home:(Runtime_official_account.home (Runtime_account_access.account account))
    |> Result.map (function
      | [] -> []
      | names -> [ Runtime_verification_codex_home.mcp_servers_off names ])
    |> Result.map_error (fun detail ->
      Runtime_codex_error.Invalid_config ("the account's Codex configuration cannot be read: " ^ detail))
;;

let client_argv ~cli_path ~home_overrides ~full_boundary (config : Runtime_codex_config.config) =
  [ cli_path; "app-server"; "--stdio" ]
  @ (match config.Runtime_codex_config.context_window with
     | None -> []
     | Some tokens -> [ "-c"; Printf.sprintf "model_context_window=%d" tokens ])
  @ List.concat_map (fun override -> [ "-c"; override ]) home_overrides
  @ (match config.Runtime_codex_config.native with
     | Runtime_native_tools.Native_read ->
       [ "-c"; "features.shell_tool=false"; "-c"; "features.unified_exec=false" ]
     | Runtime_native_tools.Native_full | Runtime_native_tools.Native_none -> [])
  @ Runtime_codex_sandbox.permission_profile_overrides full_boundary
  @ project_root_overrides
  @ sub_agent_overrides
  (* This closes a path to the GitHub and other app
     connections of the ChatGPT account the client signed in with. It applies
     to every posture and every home, isolated or not
     (#55228). *)
  @ account_apps_overrides
;;

(* Under a MASC permissions profile Codex's file-system sandbox helper runs
   the client again by the path it was started with. Started through a link
   (an installer's [~/.local/bin/codex]), the session does not start: "fs
   sandbox helper failed". Started by its real path, or by a script that
   runs the real path, it does (codex-cli 0.179.0,
   RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.2). A command
   that resolves to no file is refused as a missing executable, as the
   spawn would. The search stats the name in each folder of PATH, on a
   worker. *)
let real_program ~cli_path =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Runtime_official_cli_install.spawn_path Runtime_official_cli_install.Codex ~command:cli_path with
    | Error (Runtime_official_cli_install.Working_directory_unavailable error) ->
      Error (Runtime_codex_error.Spawn_refused (Process_eio.Spawn_failed { executable = cli_path; error }))
    | Ok path when Filename.is_relative path ->
      (* [spawn_path] anchors every path it finds and returns a bare name it
         did not find unchanged. *)
      Error (Runtime_codex_error.Spawn_refused (Process_eio.Executable_not_found cli_path))
    | Ok path ->
      (match Unix.realpath path with
       | real_path -> Ok real_path
       | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
         Error (Runtime_codex_error.Spawn_refused (Process_eio.Executable_not_found cli_path))
       | exception Unix.Unix_error (error, _, _) ->
         Error (Runtime_codex_error.Spawn_refused (Process_eio.Spawn_failed { executable = cli_path; error }))))
;;

let with_spawned_client ?(on_context_submission = fun _ -> ()) ?authorize_input ~mgr ~clock ~cwd ~account config run =
  (* A job waits for a free worker, so the wait has the admission bound that a
     frame [send] writes has. *)
  let within_admission wait =
    with_idle_timeout clock config.Runtime_codex_config.admission_timeout_s wait
  in
  let* cli_path =
    within_admission (fun () -> real_program ~cli_path:config.Runtime_codex_config.cli_path)
  in
  let* full_boundary =
    match config.Runtime_codex_config.full_shell_boundary with
    | None -> Ok None
    | Some boundary ->
      let codex_homes =
        Runtime_official_account.home (Runtime_account_access.account account)
        :: Option.to_list config.Runtime_codex_config.isolated_home
        |> List.map Fs_compat.realpath_lenient
      in
      let* resolved =
        Eio_guard.run_in_systhread ~label:"codex-full-boundary" (fun () ->
          let exec_folder = executable_folder cli_path in
          Runtime_codex_sandbox.resolve_full_boundary ~cli_path ~exec_folder ~codex_homes boundary)
      in
      Ok (Some resolved)
  in
  (* Both read and parse the config.toml of the home. *)
  let* home_overrides, environment =
    within_admission @@ fun () ->
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let* home_overrides = home_overrides ~account config in
      let* environment = client_environment ?isolated_home:config.Runtime_codex_config.isolated_home account in
      Ok
        ( home_overrides
        , Runtime_child_environment.set
            (config.Runtime_codex_config.git_author_environment
             @ Option.fold ~none:[] ~some:(fun home -> [ "HOME", home ]) config.Runtime_codex_config.user_home)
            environment ))
  in
  Eio.Switch.run (fun sw ->
    let stderr_tail = Stderr.create ~limit:stderr_tail_bytes in
    match
      Process_eio.spawn_streaming_child ~sw mgr ~cwd ~env:environment
        (client_argv ~cli_path ~home_overrides ~full_boundary config)
    with
    | Error refusal -> Error (Runtime_codex_error.Spawn_refused refusal)
    | Ok { Process_eio.process = proc; to_stdin = stdin_w; from_stdout = stdout_r; from_stderr = stderr_r } ->
    (* Diagnostics only, so a daemon: the switch cancels it once the body
       returns. A grandchild the CLI leaves behind (an MCP server orphaned
       when the CLI is reaped) inherits this pipe's write end, so EOF may
       never come, and a joined fiber would hold the switch open after the
       turn was served. *)
    Eio.Fiber.fork_daemon ~sw (fun () ->
      drain_stderr stderr_r stderr_tail;
      `Stop_daemon);
    let module Reader = Runtime_codex_wire.Reader in
    let incoming =
      ref (Runtime_codex_config.Awaiting_admission, Reader.of_flow ~max_size:max_wire_line_bytes stdout_r)
    in
    let turn_dispatched ~thread_id ~image_urls =
      let _, reader = !incoming in
      incoming :=
        (Runtime_codex_config.Turn_dispatched, Reader.after_turn_start reader ~thread_id ~image_urls)
    in
    (* Encoding and its worker queue wait share the write's admission
       bound. Await the immutable payload before the
       owner writes, preserving protocol order and callback ownership. *)
    let encode json =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        let payload = Yojson.Safe.to_string json in
        (* The child decodes stdin as UTF-8 and exits on an invalid sequence,
           which loses every in-flight turn and leaves the producer unnamed.
           Refuse the write instead: the child survives and the field is named. *)
        if not (String_util.is_valid_utf8 payload)
        then
          failwith
            (Printf.sprintf
               "codex app-server stdin: refusing invalid UTF-8 payload (field %s)"
               (match Runtime_codex_error.invalid_utf8_field json with
                | Some field -> field
                | None -> "<unknown>"));
        payload)
    in
    let send ?on_response_sent frame json =
      within_admission (fun () -> Process_eio.write_line stdin_w (encode json));
      Runtime_official_client_tool.notify_response_sent on_response_sent;
      (* Outside the write deadline: a completed frame must not become an
         input-write failure because the callback is slow. *)
      match frame with
      | Runtime_codex_wire.Control -> ()
      | Runtime_codex_wire.Tool_response ->
        on_context_submission Runtime_codex_wire.Dynamic_tool_response
    in
    let send_context ?on_write_start request json =
      let* () =
        within_admission (fun () ->
          let payload = encode json in
          let* () = admit_input authorize_input in
          Option.iter (fun report -> report ()) on_write_start;
          Process_eio.write_line stdin_w payload;
          Ok ())
      in
      on_context_submission (Runtime_codex_wire.context_request_method request);
      Ok ()
    in
    let receive () =
      let phase, reader = !incoming in
      try
        with_optional_idle_timeout clock
          (Runtime_codex_config.window_for_phase config phase)
          (fun () -> Reader.next reader)
        |> Reader.decode
      with
      | End_of_file ->
        if is_shutting_down ()
        then Error Runtime_codex_error.Runtime_shutting_down
        else
          let detail = String.trim (Stderr.contents stderr_tail) in
          (* Same rule as the timeout above: the transport cannot know
             whether turn/start was accepted, so it reports the conservative
             answer and the entry point rewraps it with what it observed. *)
          Error
            (Runtime_codex_error.Process_exited
               { detail = (if detail = "" then "stdout closed" else detail)
               ; turn_accepted = false
               })
      | Eio.Buf_read.Buffer_limit_exceeded ->
        Runtime_codex_error.protocol_error "stdout read"
          (Printf.sprintf "line exceeds %d bytes plus the submitted image allowance" max_wire_line_bytes)
      | Idle_timeout seconds ->
        (* Only a read before the complete [turn/start] write waits under a
           window ([window_for_phase]). *)
        Error (Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:false))
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | Eio.Time.Timeout as exn -> raise exn
      | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
      | exn -> Runtime_codex_error.protocol_error "stdout read" (Printexc.to_string exn)
    in
    (* Terminate inside the body: the child can be waiting for more stdin on
       typed early returns, and only here does it get SIGTERM and a bounded
       reap before the switch's release hook kills whatever is left.
       [Eio.Cancel.protect] inside the finalizer preserves cleanup across
       fiber cancellation. *)
    Fun.protect
      ~finally:(fun () -> terminate_spawned_process ~sw ~clock proc stdin_w)
      (fun () ->
         run
           { Runtime_codex_wire.send
           ; send_context
           ; receive
           ; turn_dispatched
           }))
;;

let native_cwd cwd =
  try
    let cwd = Eio.Path.native_exn cwd in
    if String.trim cwd = "" || Filename.is_relative cwd
    then Error (Runtime_codex_error.Invalid_config "cwd must be an absolute native path")
    else Ok cwd
  with
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Runtime_codex_error.Invalid_config
         ("cwd must be a native filesystem path: " ^ Printexc.to_string exn))
;;

let validate_process_config config =
  if String.trim config.Runtime_codex_config.cli_path = ""
  then Error (Runtime_codex_error.Invalid_config "cli_path must not be empty")
  else if Option.fold ~none:false ~some:(fun tokens -> tokens <= 0) config.Runtime_codex_config.context_window
  then Error (Runtime_codex_error.Invalid_config "context_window must be positive")
  else
  let* () = match config.Runtime_codex_config.isolated_home with
    | None -> Ok ()
    | Some home -> Runtime_account_home.of_string home
      |> Result.map (fun _ -> ()) |> Result.map_error (fun detail -> Runtime_codex_error.Invalid_config detail) in
  let* () =
    match config.Runtime_codex_config.native, config.Runtime_codex_config.full_shell_boundary with
    | Runtime_native_tools.Native_full, None -> Error (Runtime_codex_error.Invalid_config Runtime_codex_sandbox.full_shell_boundary_missing)
    | Runtime_native_tools.Native_full, Some (_ : Runtime_codex_config.full_shell_boundary)
    | (Runtime_native_tools.Native_read | Runtime_native_tools.Native_none), (Some _ | None) ->
      Ok ()
  in
  if
    not (Float.is_finite config.Runtime_codex_config.admission_timeout_s)
    || config.Runtime_codex_config.admission_timeout_s <= 0.0
  then Error (Runtime_codex_error.Invalid_config "admission_timeout_s must be positive and finite")
  else Ok ()
;;
