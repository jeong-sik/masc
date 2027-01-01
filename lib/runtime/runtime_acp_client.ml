open Runtime_acp_driver
open Runtime_acp_profile
open Runtime_acp_usage
open Runtime_acp_media
open Result.Syntax

(* 64 MiB: bounds single NDJSON stdout frames while accommodating >16 MiB Vibe ACP turn frames. *)
let max_ndjson_line_bytes = 64 * 1024 * 1024
let max_prompt_stream_bytes = 16 * 1024 * 1024

let observed_image_prompt_mu = Stdlib.Mutex.create ()
let observed_image_prompt_tbl : (Runtime_acp_driver.driver * string, bool) Hashtbl.t = Hashtbl.create 8

let record_observed_image_prompt ~driver ~cli_path supported =
  Stdlib.Mutex.protect observed_image_prompt_mu (fun () ->
    Hashtbl.replace observed_image_prompt_tbl (driver, String.trim cli_path) supported)
;;

let observed_image_prompt ~driver ~cli_path =
  Stdlib.Mutex.protect observed_image_prompt_mu (fun () ->
    Hashtbl.find_opt observed_image_prompt_tbl (driver, String.trim cli_path))
;;

type usage_source =
  | Usage_from_acp
  | Usage_from_muse_journal of Runtime_muse_session_log.turn
  | Usage_unreadable of Runtime_muse_session_log.error

type compaction_unknown =
  | Session_update_unconfirmed
  | Occupancy_decreased
  | Muse_journal_unreadable of Runtime_muse_session_log.error
  | Kimi_application_unconfirmed
  | Kimi_session_record_unreadable of Runtime_kimi_session_log.error

let compaction_unknown_to_string = function
  | Session_update_unconfirmed -> "ACP compaction has no confirmed outcome"
  | Occupancy_decreased -> "context occupancy fell without a compaction report"
  | Muse_journal_unreadable err ->
    "Muse journal: " ^ Runtime_muse_session_log.error_to_string err
  | Kimi_application_unconfirmed ->
    "Kimi Code logged compaction activity without a confirmed main-agent application"
  | Kimi_session_record_unreadable err ->
    "Kimi Code session record: " ^ Runtime_kimi_session_log.error_to_string err
;;

type 'cause observation = 'cause Runtime_context_laws.compaction =
  | No_compaction_observed
  | Compacted
  | Compaction_unknown of 'cause

type context_compaction = compaction_unknown observation

type prompt_result =
  { session_id : string
  ; stop_reason : Runtime_acp_protocol.stop_reason
  ; text : string
  ; final_message : string
  ; thought : string
  ; media_outputs : Runtime_acp_media.media_output list
  ; usage : Runtime_acp_usage.usage
  ; usage_source : usage_source
  ; context_compaction : context_compaction
  ; tool_calls_observed : int
  ; wall_duration_s : float
  }

let image_input_unsupported_detail driver =
  Printf.sprintf
    "ACP server (%s) does not advertise promptCapabilities.image support"
    (driver_to_string driver)
;;

let prompt_text_bytes blocks =
  List.fold_left
    (fun total -> function
       | Runtime_acp_protocol.Text_block text -> total + String.length (Runtime_acp_protocol.wire_text text)
       | Runtime_acp_protocol.Image_block _ -> total)
    0
    blocks
;;

let validate_prompt_images ~driver ~(capabilities : Runtime_acp_protocol.agent_capabilities) blocks =
  let images =
    List.filter_map
      (function
        | Runtime_acp_protocol.Text_block _ -> None
        | Runtime_acp_protocol.Image_block { mime_type; base64_data } ->
          Some { Runtime_official_client_tool.media_type = mime_type; base64_data })
      blocks
  in
  match images with
  | [] -> Ok ()
  | _ :: _ ->
    if not capabilities.Runtime_acp_protocol.image_prompt
    then Error (Runtime_acp_error.Invalid_config (image_input_unsupported_detail driver))
    else
      Runtime_official_client_tool.validate_image_inputs images
      |> Result.map_error (fun detail -> Runtime_acp_error.Invalid_config detail)
;;

(* The size comes first: a message the host would cut is not sent whatever
   its images are. Only text blocks count; whether agy counts an image toward
   its cut was not measured (RFC-antigravity-runs-only-on-the-acp-driver 4.3). *)
let validate_prompt_blocks ~driver ~capabilities blocks =
  match check_message_bytes driver ~message_bytes:(prompt_text_bytes blocks) with
  | Error over -> Error (Runtime_acp_error.Message_over_client_limit over)
  | Ok () -> validate_prompt_images ~driver ~capabilities blocks
;;

let prompt_block_to_json = function
  | Runtime_acp_protocol.Text_block text -> `Assoc [ "type", `String "text"; "text", `String text ]
  | Runtime_acp_protocol.Image_block { mime_type; base64_data } ->
    `Assoc
      [ "type", `String "image"
      ; "mimeType", `String mime_type
      ; "data", `String base64_data
      ]
;;

(* What a prompt's answer leaves to read in the host's own record. *)
type host_record_count =
  | No_host_record  (** The host keeps no record, or the prompt answered with an error. *)
  | Host_record_read of Runtime_kimi_session_log.compactions
  | Host_record_unreadable of Runtime_kimi_session_log.error

type host_record_reading =
  | Host_record_counted of host_record_count
  | Host_recorded_failure of Runtime_kimi_session_log.turn_failure

let foreground_process_mgr ~clock ?(grace_seconds = Runtime_acp_connection.default_reap_grace_seconds) () =
  Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds
;;

type ndjson_read =
  | Ndjson_line of string
  | Ndjson_eof
  | Ndjson_line_too_long of { max_bytes : int }

let ndjson_line_too_long_detail ~max_bytes =
  Printf.sprintf "stdout NDJSON frame exceeded %d-byte ceiling" max_bytes
;;

let read_ndjson_line ~max_bytes reader =
  match Wire_line.line reader with
  | line -> Ndjson_line line
  | exception End_of_file -> Ndjson_eof
  | exception Eio.Buf_read.Buffer_limit_exceeded ->
    Ndjson_line_too_long { max_bytes }
;;

let start ?(on_initialize_error = ignore) ~sw ~proc_mgr ~clock ?fs ~(config : Runtime_acp_protocol.config) ?mcp_server ?native_posture ?grok_host_use
    ?kept_home ?(keeps_session = false) ?(remove_with_host = []) ?(on_host_event = ignore) () =
  let profile = profile_of_driver config.Runtime_acp_protocol.driver in
  if String.trim config.Runtime_acp_protocol.cli_path = ""
  then Error (Runtime_acp_error.Invalid_config "cli_path must be non-empty")
  else if String.trim config.Runtime_acp_protocol.cwd = ""
  then Error (Runtime_acp_error.Invalid_config "cwd must be non-empty")
  else if Option.is_some config.Runtime_acp_protocol.agent_compaction && not (Runtime_acp_host_command.takes_compaction_point config.Runtime_acp_protocol.driver)
  then
    Error
      (Runtime_acp_error.Invalid_config
         (Printf.sprintf
            "ACP driver %s takes no compaction point; leave agent-compaction-threshold unset"
            (driver_to_string config.Runtime_acp_protocol.driver)))
  else (
    let* gemini_dir, managed_schema_root =
      match profile.mcp_wiring with
      | Gemini_dir_mcp_config ->
        Result.map
          (fun (folder, schema_root) -> Some folder, schema_root)
          (Runtime_acp_host_folders.prepare_antigravity_gemini_dir
             ~kept_dir:kept_home
             ~oauth_source:config.Runtime_acp_protocol.oauth_source
             ~mcp_server
             ~cwd:config.Runtime_acp_protocol.cwd
             ~native_posture)
      | Session_new_http_mcp -> Ok (None, None)
    in
    let mcp_server_name = Option.map (fun (srv : Runtime_acp_protocol.mcp_http_server) -> srv.Runtime_acp_protocol.name) mcp_server in
    let stderr_secrets = Runtime_acp_connection.stderr_secrets_of_mcp_server mcp_server in
    let gemini_dir_cleaned = Atomic.make false in
    (* For a start that ends before its host is spawned, and at [sw]'s end;
       once a host was spawned, its reaper removes what goes with it first. *)
    let cleanup_gemini_dir () =
      if Atomic.compare_and_set gemini_dir_cleaned false true
      then Runtime_acp_host_folders.with_gemini_dir_leftovers gemini_dir Runtime_acp_host_folders.remove_host_folders_at_release
    in
    Eio.Switch.on_release sw cleanup_gemini_dir;
    let server_env = Unix.environment () in
    let env =
      Runtime_acp_host_command.host_environment
        ~base_env:server_env
        ~driver:config.Runtime_acp_protocol.driver
        ~extra_strip_env:config.Runtime_acp_protocol.strip_env
        ~git_author_environment:config.Runtime_acp_protocol.git_author_environment
        ?mcp_server
        native_posture
    in
    let own_home ~env client =
      if keeps_session
      then Ok (env, None, None, None)
      else
        let* home = Runtime_acp_host_folders.create_temporary_home ~sw ~prefix:"client-home" in
        match
          Eio_guard.run_in_systhread ~label:"acp-client-home" @@ fun () ->
          Runtime_acp_home.prepare_private ~env ~home:(Runtime_acp_host_folders.home_path home) client
        with
        | Ok env -> Ok (env, None, None, Some home)
        | Error detail ->
          cleanup_gemini_dir ();
          Error (Runtime_acp_error.Invalid_config detail)
    in
    (* [made_home]: a home made for this host alone, removed with it. *)
    let* env, grok_agent_profile, host_saved_media_root, made_home =
      match config.Runtime_acp_protocol.driver with
      | Runtime_acp_driver.Grok_build ->
        let* home = Runtime_acp_host_folders.create_temporary_home ~sw ~prefix:"grok-home" in
        let isolated_home = Runtime_acp_host_folders.home_path home in
        (match
           ( Runtime_grok_home.prepare
               ~home:isolated_home
               ~use:
                 (match grok_host_use with
                  | Some use -> use
                  | None -> Runtime_grok_home.Keeper_turn native_posture)
           , Runtime_acp_host_command.grok_home_environment ~env:server_env ~isolated_home )
         with
         | Ok profile_path, Ok entries ->
           Ok
             ( Runtime_child_environment.set entries env
             , Some profile_path
             , Option.map
                 (fun grok_home -> Filename.concat grok_home Runtime_acp_host_command.grok_sessions_dir)
                 (List.assoc_opt Runtime_acp_host_command.grok_home_env entries)
             , Some home )
         | Error detail, (Ok _ | Error _) | Ok _, Error detail ->
           cleanup_gemini_dir ();
           Error (Runtime_acp_error.Invalid_config detail))
      | Runtime_acp_driver.Muse_code ->
        (* A Keeper's host gets its Keeper's HOME, kept across starts; any
           other host an empty one that goes with it. *)
        let* home, made_home =
          match kept_home with
          | Some home -> Ok (home, None)
          | None ->
            Result.map
              (fun home -> Runtime_acp_host_folders.home_path home, Some home)
              (Runtime_acp_host_folders.create_temporary_home ~sw ~prefix:"muse-home")
        in
        (* A made HOME would have muse unpack its own skills and plugins again.
           With the links it reads the skills an earlier host left in a shared
           folder, which a host with no tool that writes may read, and does
           without the plugins ({!Runtime_muse_home.share_unpacked}). Sharing
           only makes the start faster: without it the host unpacks its own
           copy. *)
        let share () =
          match made_home, native_posture with
          | None, (None | Some _) | Some _, Some Runtime_native_tools.Native_full -> Ok ()
          | Some _, (None | Some (Runtime_native_tools.Native_none | Native_read)) ->
            (match Env_config_core.masc_config_dir_opt () with
             | Some config_dir -> Runtime_muse_home.share_unpacked ~home ~config_dir
             | None -> Error "no user config directory is known (no absolute XDG_CONFIG_HOME and no HOME)")
        in
        let prepared =
          Eio_guard.run_in_systhread ~label:"muse-host-home" @@ fun () ->
          let* sign_in = Runtime_muse_home.operator_sign_in ~env:server_env in
          let* () = Runtime_muse_home.prepare ~home sign_in in
          Ok (share ())
        in
        (match prepared with
         | Ok shared ->
           Result.iter_error
             (Log.Runtime_agent.warn "this Muse host unpacks its own copy of what muse carries: %s")
             shared;
           Ok (Runtime_muse_home.host_environment ~home env, None, None, made_home)
         | Error detail ->
           cleanup_gemini_dir ();
           Error (Runtime_acp_error.Invalid_config detail))
      | Runtime_acp_driver.Kimi_code ->
        (* Kimi downloads a search program when the host has none, and unpacks
           it in the temporary folder before it installs and starts it. The
           commands of a Codex Keeper write in the one of the server. *)
        let* env =
          Runtime_process_folder.environment env
          |> Result.map_error (fun detail ->
            cleanup_gemini_dir ();
            Runtime_acp_error.Invalid_config detail)
        in
        own_home ~env Runtime_acp_home.Kimi_code
      | Runtime_acp_driver.Mistral_vibe -> own_home ~env Runtime_acp_home.Mistral_vibe
      | Runtime_acp_driver.Antigravity -> Ok (env, None, None, None)
    in
    let* host_args =
      match grok_agent_profile with
      | None -> Ok config.Runtime_acp_protocol.args
      | Some profile_path ->
        let base_args = if config.Runtime_acp_protocol.args <> [] then config.Runtime_acp_protocol.args else profile.default_args in
        Runtime_acp_host_command.grok_agent_args ~profile_path base_args
        |> Result.map_error (fun detail ->
          cleanup_gemini_dir ();
          Runtime_acp_error.Invalid_config detail)
    in
    let usage_journal =
      match profile.usage_channel with
      | Usage_over_acp | Usage_in_grok_prompt_meta -> Runtime_acp_connection.No_usage_journal
      | Usage_in_muse_session_journal ->
        Runtime_acp_connection.Muse_usage_journal (Runtime_muse_session_log.root_of_environment env)
    in
    let compaction_journal =
      match profile.compaction_record with
      | Compaction_in_usage -> Runtime_acp_connection.No_compaction_journal
      | Compaction_in_kimi_session_record ->
        Runtime_acp_connection.Kimi_compaction_journal
          { root = Runtime_kimi_session_log.root_of_environment env
          ; counted_to = Hashtbl.create 4
          }
    in
    let* resolved_cli_path =
      match Runtime_official_cli_install.spawn_path
              (install_client_of_driver config.Runtime_acp_protocol.driver) ~command:config.Runtime_acp_protocol.cli_path with
      | Ok path -> Ok path
      | Error error ->
        cleanup_gemini_dir ();
        Error (Runtime_acp_error.Invalid_config (Runtime_official_cli_install.path_error_message error))
    in
    let* cwd_path =
      let resolved =
        match fs with
        | Some fs_root -> Some Eio.Path.(fs_root / config.Runtime_acp_protocol.cwd)
        | None ->
          (match Eio_context.get_env_opt () with
           | Some eio_env -> Some Eio.Path.(Eio.Stdenv.fs eio_env / config.Runtime_acp_protocol.cwd)
           | None ->
             Option.map (fun fs_root -> Eio.Path.(fs_root / config.Runtime_acp_protocol.cwd)) (Fs_compat.get_fs_opt ()))
      in
      match resolved, native_posture with
      | None, Some Runtime_native_tools.Native_none ->
        cleanup_gemini_dir ();
        Error
          (Runtime_acp_error.Invalid_config
             "Native_none ACP isolation requires ~fs or an initialized Eio filesystem to bind child cwd")
      | None, (Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) | None)
      | Some _, (Some _ | None) -> Ok resolved
    in
    (* A Kimi [none] host loads the MASC tools alone. A profile that could
       not be written refuses the start, since starting anyway would load
       what it leaves out; the next spawn gets a new empty folder. *)
    let* () =
      match config.Runtime_acp_protocol.driver, native_posture with
      | Runtime_acp_driver.Kimi_code, Some Runtime_native_tools.Native_none ->
        Runtime_kimi_agent_profile.write_masc_only ~cwd:config.Runtime_acp_protocol.cwd ~mcp_server_name
        |> Result.map_error (fun detail ->
          cleanup_gemini_dir ();
          Runtime_acp_error.Invalid_config detail)
      | Runtime_acp_driver.Kimi_code, (Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) | None)
      | (Runtime_acp_driver.Antigravity | Runtime_acp_driver.Mistral_vibe | Runtime_acp_driver.Muse_code | Runtime_acp_driver.Grok_build), (Some _ | None) -> Ok ()
    in
    let argv =
      Runtime_acp_host_command.build_argv
        ?native_posture
        ?mcp_server
        { config with Runtime_acp_protocol.cli_path = resolved_cli_path; args = host_args }
        ~gemini_dir:(Option.map Runtime_acp_host_folders.gemini_dir_path gemini_dir)
    in
    let started_at = Time_compat.now () in
    let close_promise, resolve_close = Eio.Promise.create () in
    let close_signalled = Atomic.make false in
    let signal_close () =
      if Atomic.compare_and_set close_signalled false true
      then Eio.Promise.resolve resolve_close ()
    in
    (* What goes with this host is removed once its child is reaped, before
       the host is told ended, so a caller that waits for the reap also
       learns what stayed. *)
    let reaped_promise, resolve_reaped = Eio.Promise.create () in
    (* The reap is resolved even when [on_host_event] raises, so no close
       waits out [reap_wait_seconds] for a host that ended. A removal that
       raised is in [Host_ended] as a folder left; its exception is returned
       for the host's fiber to raise once this is done. *)
    let end_host () =
      let { Runtime_acp_host_folders.folders = removed; raised } =
        Eio.Cancel.protect (fun () ->
          Atomic.set gemini_dir_cleaned true;
          Runtime_acp_host_folders.with_gemini_dir_leftovers gemini_dir (fun leftovers ->
            Runtime_acp_host_folders.remove_host_folders ?home:made_home (leftovers @ remove_with_host)))
      in
      Fun.protect
        ~finally:(fun () -> ignore (Eio.Promise.try_resolve resolve_reaped removed : bool))
        (fun () -> on_host_event (Runtime_acp_host_folders.Host_ended removed));
      raised
    in
    let await_reaped () =
      match Eio.Promise.peek reaped_promise with
      | Some removed -> Runtime_acp_host_folders.close_outcome_of_host_folders removed
      | None ->
        Eio.Cancel.protect (fun () ->
          match
            Eio.Time.with_timeout clock Runtime_acp_connection.reap_wait_seconds (fun () ->
              Ok (Eio.Promise.await reaped_promise))
          with
          | Ok removed -> Runtime_acp_host_folders.close_outcome_of_host_folders removed
          | Error `Timeout -> Runtime_acp_host_folders.Child_not_reaped)
    in
    let spawned_promise, resolve_spawned = Eio.Promise.create () in
    (* [fork_daemon] starts nothing on a switch cancelled while the host was
       being prepared, and then nobody would answer the promise below. *)
    Eio.Switch.check sw;
    Eio.Fiber.fork_daemon ~sw (fun () ->
      on_host_event Runtime_acp_host_folders.Host_began;
      (* What the host itself raised goes on first; the removal's exception
         is then only in the log and in [Host_ended]. *)
      let removal_raised = ref None in
      Fun.protect ~finally:(fun () -> removal_raised := end_host ()) (fun () ->
        try
          Eio.Switch.run (fun child_sw ->
            if Atomic.get close_signalled
            then (
              match Eio.Promise.peek spawned_promise with
              | None -> Eio.Promise.resolve resolve_spawned (Error Runtime_acp_error.Client_closed)
              | Some _ -> ())
            else (
              match Process_eio.spawn_streaming_child ~sw:child_sw proc_mgr ?cwd:cwd_path ~env argv with
              | Error refusal ->
                Eio.Promise.resolve resolve_spawned (Error (Runtime_acp_error.Spawn_refused refusal))
              | Ok { Process_eio.process; to_stdin; from_stdout; from_stderr } ->
                let signal_child signal () =
                  try Eio.Process.signal process signal with
                  | Eio.Io _ | Unix.Unix_error _ -> ()
                in
                let mcp_server_isolation =
                  match (profile_of_driver config.Runtime_acp_protocol.driver).mcp_wiring, managed_schema_root with
                  | Gemini_dir_mcp_config, Some (pinned_srv, _) -> Runtime_acp_driver.Single_pinned_server pinned_srv
                  | Gemini_dir_mcp_config, None | Session_new_http_mcp, _ -> Runtime_acp_driver.Shared_or_multi_server
                in
                let t =
                  { Runtime_acp_connection.driver = config.Runtime_acp_protocol.driver
                  ; start_effort = config.Runtime_acp_protocol.start_effort
                  ; capabilities =
                      { Runtime_acp_protocol.load_session = false
                      ; resume_session = false
                      ; close_session = false
                      ; additional_directories = false
                      ; image_prompt = false
                      ; embedded_context = false
                      ; mcp_http = false
                      ; antigravity_system_prompt_append = false
                      ; antigravity_tier = None
                      }
                  ; init_latency_ms = 0
                  ; managed_schema_root
                  ; saved_results_root =
                      Option.map
                        (fun folder -> Runtime_antigravity_kept_dir.brain (Runtime_acp_host_folders.gemini_dir_path folder))
                        gemini_dir
                  ; mcp_server_name
                  ; mcp_server_isolation
                  ; host_saved_media_root
                  ; usage_journal
                  ; compaction_journal
                  ; stderr_secrets
                  ; clock = (clock :> float Eio.Time.clock_ty Eio.Resource.t)
                  ; signal_term = signal_child Sys.sigterm
                  ; signal_kill = signal_child Sys.sigkill
                  ; signal_close
                  ; await_reaped
                  ; to_stdin
                  ; write_mutex = Eio.Mutex.create ()
                  ; outbound_queue = Eio.Stream.create max_int
                  ; outbound_queued = Atomic.make 0
                  ; state_mutex = Stdlib.Mutex.create ()
                  ; next_id = 1
                  ; pending = Hashtbl.create 16
                  ; active_turn = None
                  ; session_observers = Hashtbl.create 4
                  ; session_context = Hashtbl.create 4
                  ; session_compactions = Hashtbl.create 4
                  ; cached_available_modes = []
                  ; cached_available_models = []
                  ; cached_config_options = []
                  ; activity = Atomic.make
                      { Runtime_acp_connection.seen = Runtime_acp_error.Client_started; seen_at_ns = Runtime_acp_connection.monotonic_now_ns () }
                  ; in_flight_external_work = Atomic.make 0
                  ; alive = Atomic.make true
                  ; closed = Atomic.make false
                  ; stderr_buf = Buffer.create 512
                  ; stderr_mutex = Stdlib.Mutex.create ()
                  }
                in
                Eio.Switch.on_release child_sw (fun () -> Runtime_acp_connection.close_internal t);
                (* Dedicated outbound writer daemon decouples stdout-reader replies
                   (permission responses, unknown-method errors, cancel) from stdin writes. *)
                Eio.Fiber.fork_daemon ~sw:child_sw (fun () ->
                  (try
                     let rec loop () =
                       let json = Eio.Stream.take t.Runtime_acp_connection.outbound_queue in
                       Atomic.decr t.Runtime_acp_connection.outbound_queued;
                       match Runtime_acp_connection.send_json t json with
                       | Ok () -> loop ()
                       | Error _ -> ()
                     in
                     loop ()
                   with
                   | Eio.Cancel.Cancelled _ as exn -> raise exn);
                  `Stop_daemon);
                (* Background stderr drain daemon *)
                Eio.Fiber.fork_daemon ~sw:child_sw (fun () ->
                  (try
                     let buf = Cstruct.create 4096 in
                     let rec loop () =
                       match Eio.Flow.single_read from_stderr buf with
                       | n when n > 0 ->
                         Runtime_acp_connection.append_stderr t (Cstruct.to_string ~len:n buf);
                         loop ()
                       | _ -> ()
                       | exception End_of_file -> ()
                     in
                     loop ()
                   with
                   | Eio.Cancel.Cancelled _ as exn -> raise exn
                   | Eio.Io _ | Unix.Unix_error _ -> ());
                  `Stop_daemon);
                (* Background NDJSON stdout reader daemon *)
                Eio.Fiber.fork_daemon ~sw:child_sw (fun () ->
                  (try
                     let reader = Eio.Buf_read.of_flow ~max_size:max_ndjson_line_bytes from_stdout in
                     let rec loop () =
                       match read_ndjson_line ~max_bytes:max_ndjson_line_bytes reader with
                       | Ndjson_line line ->
                         let trimmed = String.trim line in
                         if trimmed <> ""
                         then (
                           match
                             Runtime_official_client_json.decode_line ~name:__FUNCTION__
                               Yojson.Safe.from_string trimmed
                           with
                           | msg -> Runtime_acp_connection.dispatch_incoming_message t msg
                           | exception (Yojson.Json_error _ | Failure _) -> ());
                         loop ()
                       | Ndjson_eof ->
                         Atomic.set t.Runtime_acp_connection.alive false;
                         Runtime_acp_connection.fail_all_pending t "stdout EOF";
                         signal_close ()
                       | Ndjson_line_too_long { max_bytes } ->
                         Atomic.set t.Runtime_acp_connection.alive false;
                         Runtime_acp_connection.fail_all_pending t (ndjson_line_too_long_detail ~max_bytes);
                         signal_close ()
                     in
                     loop ()
                   with
                   | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
                     raise exn
                   | exn ->
                     Atomic.set t.Runtime_acp_connection.alive false;
                     Runtime_acp_connection.fail_all_pending t ("stdout reader failed: " ^ Printexc.to_string exn);
                     signal_close ());
                  `Stop_daemon);
                Eio.Promise.resolve resolve_spawned (Ok t);
                Eio.Promise.await close_promise))
        with
        | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
          (match Eio.Promise.peek spawned_promise with
           | None -> Eio.Promise.resolve resolve_spawned (Error Runtime_acp_error.Client_closed)
           | Some _ -> ());
          raise exn
        | exn ->
          (match Eio.Promise.peek spawned_promise with
           | None ->
             Eio.Promise.resolve
               resolve_spawned
               (Error (Runtime_acp_error.Protocol_error { stage = "spawn"; detail = Printexc.to_string exn }))
           | Some _ -> ()));
      Runtime_acp_host_folders.raise_removal_exception !removal_raised;
      `Stop_daemon);
    let* t =
      try Eio.Promise.await spawned_promise with
      | Eio.Cancel.Cancelled _ as exn ->
        Eio.Cancel.protect (fun () ->
          signal_close ();
          match Eio.Promise.peek spawned_promise with
          | Some (Ok t) -> Runtime_acp_connection.close t
          | Some (Error _) | None ->
            (match await_reaped () with
             | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Host_folders_left _ -> ()
             | Runtime_acp_host_folders.Child_not_reaped ->
               Log.Runtime_agent.warn
                 "ACP client %s start cancelled; its child was not reaped within %.1fs"
                 (driver_to_string config.Runtime_acp_protocol.driver)
                 Runtime_acp_connection.reap_wait_seconds));
        raise exn
    in
    let init_params =
      `Assoc
        [ "protocolVersion", `Int Runtime_acp_protocol.protocol_version
        ; "clientCapabilities", `Assoc [ "session", `Assoc [ "compaction", `Assoc [] ] ]
        ; ( "clientInfo"
          , `Assoc
              [ "name", `String (Env_config_runtime.Official_clients.client_name ())
              ; "version", `String Build_version.current
              ] )
        ]
    in
    let init_result =
      try
        Runtime_acp_connection.rpc_call_decoded
          t
          ~method_name:"initialize"
          ~params:init_params
          ~decoder:{ Runtime_acp_protocol.decode = Runtime_acp_session_update.parse_initialize_result }
      with
      | Eio.Cancel.Cancelled _ as exn ->
        Eio.Cancel.protect (fun () -> Runtime_acp_connection.close t);
        raise exn
    in
    match init_result with
    | Error cause as err ->
      Fun.protect ~finally:(fun () -> Runtime_acp_connection.close t) (fun () -> on_initialize_error cause);
      err
    | Ok caps ->
      let init_ms =
        Int.of_float (Float.max 0.0 ((Time_compat.now () -. started_at) *. 1000.0))
      in
      t.Runtime_acp_connection.capabilities <- caps;
      t.Runtime_acp_connection.init_latency_ms <- init_ms;
      record_observed_image_prompt ~driver:config.Runtime_acp_protocol.driver ~cli_path:config.Runtime_acp_protocol.cli_path caps.Runtime_acp_protocol.image_prompt;
      Ok t)
;;

(* ── Prompt execution with streaming & cancellation ───────────────────────── *)

(* A smaller occupancy makes the held context uncertain. The cause can
   only be established by a host record. *)
let occupancy_fell ~prior_context_used readings =
  let rec fell last = function
    | [] -> false
    | used :: rest ->
      (match last with
       | Some last when used < last -> true
       | Some _ | None -> fell (Some used) rest)
  in
  fell prior_context_used readings
;;

(* The tokens of a prompt whose host reports none over ACP: its model requests,
   its approval reviews and its observers' requests, read from the host's
   journals. [acp_usage] keeps the context window the host does report. What
   the session holds is the newest request's counted input plus output, the
   number the other drivers send as [usage_update.used]; the host's own
   [used] is its estimate of that request's prompt and is not kept, and the
   input of the whole prompt adds up the context of every request and is no
   occupancy. *)
let usage_of_muse_turn (acp_usage : Runtime_acp_usage.usage) (turn : Runtime_muse_session_log.turn) : Runtime_acp_usage.usage =
  let total = Runtime_muse_session_log.total turn in
  let input_tokens = total.Runtime_muse_session_log.input_tokens in
  let output_tokens = total.Runtime_muse_session_log.output_tokens in
  { input_tokens = Some input_tokens
  ; output_tokens = Some output_tokens
  ; cached_read_tokens = Some total.Runtime_muse_session_log.cache_read_tokens
  ; cached_write_tokens = Some (Runtime_muse_session_log.total_cache_write_tokens turn)
  ; thought_tokens = Some total.Runtime_muse_session_log.reasoning_tokens
  ; total_tokens = Some (input_tokens + output_tokens)
  ; context_used = Option.map Runtime_acp_session.muse_held_tokens turn.Runtime_muse_session_log.last_request
  ; context_size = acp_usage.context_size
  }
;;

(* Some hosts write down what a prompt cost, or how it ended, in a file of
   their own. The functions below find, read and decode it on the pool: one
   prompt can add tens of megabytes to it, and the domain that waits here runs
   every other session of this process. *)

(* [read] runs on the pool after the host has answered. A caller that stops
   the turn keeps the session only if the prompt returns, so a cancellation
   waits for the read. *)
let read_after_answer ~name read =
  Eio.Cancel.protect (fun () -> Domain_pool_ref.submit_cpu_or_inline ~name read)
;;

(* Kimi Code 2.7.3 answers a prompt before it writes the prompt's [turn.ended]
   record. In four prompts measured on 2026-11-27 the record was missing at the
   answer and 20 ms later in all four, and present after 100 ms in one, after
   300 ms in three and after 1 s in all four (#55292). The record is read again
   until it holds the prompt's ending. A record that has none when the wait
   ends gives the prompt no ending, as a prompt the host never closed: 11 of
   187 prompts in three days of records had no [turn.ended], all of them
   cancelled or with no record at all. *)
let kimi_turn_end_wait_s = 3.0
let kimi_turn_end_poll_s = 0.05

let read_kimi_prompt_until_it_ends ~clock { Runtime_acp_connection.since; carried_compactions } =
  let deadline = Eio.Time.now clock +. kimi_turn_end_wait_s in
  let rec read mark counted =
    (* The host can write the ending while a read waits for a worker or
       decodes, so the last read is one that began after the wait. *)
    let began = Eio.Time.now clock in
    let* record, next =
      read_after_answer ~name:__FUNCTION__ (fun () ->
        Runtime_kimi_session_log.read_prompt mark)
    in
    let compactions = Runtime_kimi_session_log.combine_compactions counted record.compactions in
    match record.turn_end with
    | None when Runtime_kimi_session_log.can_still_end next && began < deadline ->
      Eio.Time.sleep clock kimi_turn_end_poll_s;
      read next compactions
    | turn_end ->
      if Option.is_none turn_end then
        Log.Runtime_agent.warn "ACP Kimi: no attributable ending for this prompt";
      (* A known failure leaves its compactions for the next call. Advance
         the file mark so the next call never needs to parse its input again. *)
      let carried_compactions =
        match turn_end with
        | Some (Runtime_kimi_session_log.Turn_failed _) -> compactions
        | Some (Turn_completed | Turn_cancelled) | None -> Runtime_kimi_session_log.No_compactions
      in
      Ok (turn_end, compactions, { Runtime_acp_connection.since = next; carried_compactions })
  in
  read since carried_compactions
;;

(* The journal's length before the prompt is sent: what it gains after that
   is the prompt's. A journal that cannot be found never stops the prompt. *)
let mark_usage_journal t ~session_id =
  match t.Runtime_acp_connection.usage_journal with
  | Runtime_acp_connection.No_usage_journal -> None
  | Runtime_acp_connection.Muse_usage_journal root ->
    Some
      (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         let* root = root in
         Runtime_muse_session_log.mark root ~session_id))
;;

let expect_kimi_prompt ~blocks since =
  let text =
    match blocks with
    | [ Runtime_acp_protocol.Text_block text ] -> Some (Runtime_acp_protocol.wire_text text)
    | [] | [ Runtime_acp_protocol.Image_block _ ] | _ :: _ :: _ -> None
  in
  Runtime_kimi_session_log.expect_prompt since ~text
;;

(* The same for a host that records its compactions in its own file. A
   prompt counts from where the session's last count stopped, so a prompt
   that failed or was cancelled leaves its compactions to this one. *)
let mark_compaction_journal t ~session_id ~blocks =
  match t.Runtime_acp_connection.compaction_journal with
  | Runtime_acp_connection.No_compaction_journal -> None
  | Runtime_acp_connection.Kimi_compaction_journal { root; counted_to } ->
    let last = Hashtbl.find_opt counted_to session_id in
    let marked =
      let* since =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          let* since =
            match last with
            | Some cursor -> Runtime_kimi_session_log.mark_next_prompt cursor.Runtime_acp_connection.since
            | None ->
              let* root = root in
              Runtime_kimi_session_log.mark root ~session_id
          in
          Ok (expect_kimi_prompt ~blocks since))
      in
      let carried_compactions =
        match last with
        | Some cursor -> cursor.Runtime_acp_connection.carried_compactions
        | None -> Runtime_kimi_session_log.No_compactions
      in
      Ok { Runtime_acp_connection.since; carried_compactions }
    in
    Some (counted_to, marked)
;;

(* What an answered prompt cost, and where the count came from. Without its
   journal a Muse prompt has no count of the session: the [used] its frames
   carried is the host's estimate. *)
let usage_of_answered_prompt ~journal_mark (acp_usage : Runtime_acp_usage.usage) =
  let unreadable err = { acp_usage with context_used = None }, Usage_unreadable err in
  match journal_mark with
  | None -> acp_usage, Usage_from_acp
  | Some (Error err) -> unreadable err
  | Some (Ok mark) ->
    (match
       read_after_answer ~name:__FUNCTION__ (fun () ->
         Runtime_muse_session_log.read_turn mark)
     with
     | Ok turn -> usage_of_muse_turn acp_usage turn, Usage_from_muse_journal turn
     | Error err -> unreadable err)
;;

(* Muse Code reports its own compaction as a tool call that nothing but the
   title explains, and writes that call's id in its journal. So the calls the
   frames left unexplained are looked up there once the prompt is over, answered
   or refused, and each one that was a compaction is told to the listener again
   with what it was. A journal that cannot be read explains nothing, and the
   calls stay unexplained. *)
let report_muse_compactions ~journal_mark ~unexplained_calls ~on_event =
  let compactions_since mark =
    read_after_answer ~name:__FUNCTION__ (fun () ->
      Runtime_muse_session_log.compaction_calls mark)
  in
  match journal_mark with
  | Some marked when Hashtbl.length unexplained_calls > 0 ->
    (match Result.bind marked compactions_since with
     | Error err ->
       Log.Runtime_agent.warn
         "ACP Muse: the journal cannot say whether %d tool calls of this prompt were \
          compactions: %s"
         (Hashtbl.length unexplained_calls)
         (Runtime_muse_session_log.error_to_string err)
     | Ok calls ->
       (* An answered prompt still returns when its caller stops the turn. *)
       Eio.Cancel.protect (fun () ->
         List.iter
           (fun tool_call_id ->
              if Hashtbl.mem unexplained_calls tool_call_id
              then
                Runtime_acp_connection.tell_listener
                  on_event
                  (Runtime_acp_protocol.Tool_call_updated
                     { tool_call_id
                     ; title = None
                     ; kind = None
                     ; status = None
                     ; raw_input = None
                     ; raw_output = None
                     ; identity =
                         Some (Runtime_acp_protocol.Host_session_tool { tool = Runtime_acp_protocol.Context_compaction; name = None })
                     ; media_outputs = []
                     }))
           calls))
  | Some _ | None -> ()
;;

let limit_spent ~message ~resets_at =
  Llm_provider.Retry.Signal_hard_quota
    { message; refusal = Llm_provider.Retry.Limit_spent; retry_after = None; resets_at }
;;

(* The numbers of the plan decide, never the text of the failed prompt. A
   read that fails leaves the cause unnamed, as it was. *)
let vibe_plan_refusal t ~session_id ~message =
  let module Allowance = Runtime_vibe_allowance in
  let read () =
    Runtime_acp_connection.rpc_call_decoded
      t
      ~method_name:Allowance.account_read_method
      ~params:(`Assoc [ "sessionId", `String session_id ])
      ~decoder:{ Runtime_acp_protocol.decode = Allowance.of_account }
  in
  let answer =
    match
      Eio.Time.with_timeout
        t.Runtime_acp_connection.clock
        Allowance.read_timeout_s
        (fun () -> Ok (read ()))
    with
    | Ok answer -> answer
    | Error `Timeout ->
      Error
        (Runtime_acp_error.Timeout
           (Runtime_timeout_payload.of_acp
              ~stage:Allowance.account_read_method
              ~timeout_s:Allowance.read_timeout_s))
  in
  match answer with
  | Ok (Some allowance) when Allowance.spent allowance ->
    Some (limit_spent ~message ~resets_at:allowance.Allowance.resets_at)
  | Ok (Some (_ : Allowance.t)) -> None
  | Ok None ->
    Log.Runtime_agent.info
      "ACP %s: the account states no allowance after a failed prompt"
      (driver_to_string t.Runtime_acp_connection.driver);
    None
  | Error err ->
    Log.Runtime_agent.warn
      "ACP %s: the plan's allowance could not be read after a failed prompt: %s"
      (driver_to_string t.Runtime_acp_connection.driver)
      (Runtime_acp_error.error_to_string err);
    None
;;

(* One read of the plan follows an error that names no cause, and one that says
   the allowance is spent without its reset: Vibe looks the reset up for two
   seconds, and a busy Mac needed more than four (2026-12-25). *)
let vibe_refusal t ~session_id ~code ~message ~data =
  match Runtime_vibe_allowance.named_cause ~code ~data with
  | Runtime_vibe_allowance.Another_cause -> None
  | Runtime_vibe_allowance.Not_named -> vibe_plan_refusal t ~session_id ~message
  | Runtime_vibe_allowance.Allowance_spent { resets_at = Some _ as resets_at } ->
    Some (limit_spent ~message ~resets_at)
  | Runtime_vibe_allowance.Allowance_spent { resets_at = None } ->
    (match vibe_plan_refusal t ~session_id ~message with
     | Some _ as dated -> dated
     | None -> Some (limit_spent ~message ~resets_at:None))
;;

(* The other hosts' errors say it in a form that {!Runtime_acp_error.rpc_error}
   reads. *)
let with_cause_from_vibe t ~session_id err =
  match t.Runtime_acp_connection.driver with
  | Runtime_acp_driver.Antigravity
  | Runtime_acp_driver.Kimi_code
  | Runtime_acp_driver.Muse_code
  | Runtime_acp_driver.Grok_build -> err
  | Runtime_acp_driver.Mistral_vibe ->
    (match err with
     | Runtime_acp_error.Rpc_error ({ refusal = None; code; message; data; _ } as failed) ->
       Runtime_acp_error.Rpc_error
         { failed with refusal = vibe_refusal t ~session_id ~code ~message ~data }
     | Runtime_acp_error.Rpc_error { refusal = Some _; _ }
     | Runtime_acp_error.Invalid_config _
     | Runtime_acp_error.Login_missing
     | Runtime_acp_error.Spawn_refused _
     | Runtime_acp_error.Protocol_error _
     | Runtime_acp_error.Timeout _
     | Runtime_acp_error.Process_exited _
     | Runtime_acp_error.Host_turn_failed _
     | Runtime_acp_error.Client_closed
     | Runtime_acp_error.Message_over_client_limit _ -> err)
;;

let prompt
      t
      ~session_id
      ~blocks
      ?before_send
      ?on_prompt_write_start
      ?on_prompt_sent
      ?on_prompt_delivery_unknown
      ?(permission_policy = Runtime_acp_permission.Allow_all)
      ?(on_event = ignore)
      ?prior_context_used
      ?project_context
      ()
  =
  let* () = validate_prompt_blocks ~driver:t.Runtime_acp_connection.driver ~capabilities:t.Runtime_acp_connection.capabilities blocks in
  let previous = ref (Runtime_acp_connection.session_compactions t ~session_id) in
  let started_at = Time_compat.now () in
  let text_buf = Buffer.create 1024 in
  let final_message_buf = Buffer.create 1024 in
  let final_message_id = ref None in
  let thought_buf = Buffer.create 512 in
  let agent_media_rev = ref [] in
  let tool_media_by_id : (string, Runtime_acp_media.media_output list) Hashtbl.t = Hashtbl.create 4 in
  let tool_media_order_rev = ref [] in
  let host_saved_by_key = Hashtbl.create 4 in
  let host_saved_order_rev = ref [] in
  let tool_calls = ref 0 in
  let answer_or_tool_began = ref false in
  let unexplained_calls = Hashtbl.create 4 in
  let last_context_used = ref None in
  let last_context_size = ref None in
  let context_readings = ref [] in
  let streamed_usage = ref empty_usage in
  let profile = profile_of_driver t.Runtime_acp_connection.driver in
  let note_call tool_call_id = function
    | Some (Runtime_acp_protocol.Native_tool _) | None -> Hashtbl.replace unexplained_calls tool_call_id ()
    | Some (Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _ | Runtime_acp_protocol.Host_session_tool _) ->
      Hashtbl.remove unexplained_calls tool_call_id
  in
  let append_bounded buf s =
    let remaining = max_prompt_stream_bytes - Buffer.length buf in
    if remaining > 0
    then (
      let len = min (String.length s) remaining in
      if len > 0 then Buffer.add_substring buf s 0 len)
  in
  let handle_event event =
    (match event with
     | Runtime_acp_protocol.Text_delta { text = ""; _ } | Runtime_acp_protocol.Thought_delta _
     | Runtime_acp_protocol.Usage_updated _ | Runtime_acp_protocol.Mode_updated _
     | Runtime_acp_protocol.Config_options_updated _ -> ()
     | Runtime_acp_protocol.Text_delta _ | Runtime_acp_protocol.Media_output _
     | Runtime_acp_protocol.Tool_call_started _ | Runtime_acp_protocol.Tool_call_updated _ ->
       answer_or_tool_began := true);
    (match event with
     | Runtime_acp_protocol.Text_delta { text; message_id } ->
       append_bounded text_buf text;
       (match message_id with
        | Some id
          when text <> "" && not (Option.equal String.equal !final_message_id message_id) ->
          Buffer.clear final_message_buf;
          final_message_id := Some id
        | Some _ | None -> ());
       append_bounded final_message_buf text
     | Runtime_acp_protocol.Media_output media -> agent_media_rev := media :: !agent_media_rev
     | Runtime_acp_protocol.Thought_delta s -> append_bounded thought_buf s
     | Runtime_acp_protocol.Tool_call_started { tool_call_id; identity; _ } ->
       incr tool_calls;
       note_call tool_call_id (Some identity)
     | Runtime_acp_protocol.Tool_call_updated { tool_call_id; media_outputs; raw_output; identity; _ } ->
       note_call tool_call_id identity;
       if media_outputs <> [] then (
         if String.trim tool_call_id = "" then
           List.iter (fun media -> agent_media_rev := media :: !agent_media_rev) media_outputs
         else (
           if not (Hashtbl.mem tool_media_by_id tool_call_id) then
             tool_media_order_rev := tool_call_id :: !tool_media_order_rev;
           Hashtbl.replace tool_media_by_id tool_call_id media_outputs))
       else (
         (* A host that saves its picture to a file names the file instead;
            it is read when the prompt ends ({!Runtime_acp_media.read_host_saved_image}). *)
         match t.Runtime_acp_connection.host_saved_media_root, identity, raw_output with
         | Some _, Some id, Some raw when Runtime_acp_tool_call.acp_tool_identity_emits_generated_media id ->
           Option.iter
             (fun path ->
                let key =
                  if String.trim tool_call_id = "" then Runtime_acp_session_update.By_path path else Runtime_acp_session_update.By_tool_call tool_call_id
                in
                if not (Hashtbl.mem host_saved_by_key key)
                then host_saved_order_rev := key :: !host_saved_order_rev;
                Hashtbl.replace host_saved_by_key key (tool_call_id, path))
             (host_saved_image_path raw)
         | (Some _ | None), (Some _ | None), (Some _ | None) -> ())
     | Runtime_acp_protocol.Mode_updated _ | Runtime_acp_protocol.Config_options_updated _ -> ()
     | Runtime_acp_protocol.Usage_updated
         { used
         ; size
         ; prompt_tokens
         ; completion_tokens
         ; cached_tokens
         ; cached_write_tokens
         ; thought_tokens
         ; total_tokens
         } ->
       (match used with Some _ as u -> last_context_used := u | None -> ());
       (match used with
        | Some u when u > 0 -> context_readings := u :: !context_readings
        | Some _ | None -> ());
       (match size with Some _ as s -> last_context_size := s | None -> ());
       (* A partial session total is not a new baseline. Keep the last complete
          sample and track context occupancy independently. *)
       if valid_usage_counts profile.usage_count_span prompt_tokens completion_tokens
       then (
         (* Only this frame describes these counts. A cache read from the
            previous frame cannot explain a new input measurement. *)
         let update =
           { input_tokens = prompt_tokens
           ; output_tokens = completion_tokens
           ; cached_read_tokens = cached_tokens
           ; cached_write_tokens
           ; thought_tokens
           ; total_tokens
           ; context_used = !last_context_used
           ; context_size = !last_context_size
           }
         in
         if supersedes ~driver:t.driver ~previous:!streamed_usage update
         then streamed_usage := update));
    on_event event
  in
  let turn_mcp_server_name =
    match permission_policy with
    | Runtime_acp_permission.Allow_masc_mcp_only { mcp_server_name; _ }
    | Runtime_acp_permission.Allow_read_and_masc_mcp { mcp_server_name; _ } -> Some mcp_server_name
    | Runtime_acp_permission.Allow_all | Runtime_acp_permission.Allow_host_image_generation | Runtime_acp_permission.Deny_all -> t.Runtime_acp_connection.mcp_server_name
  in
  (* Both marks wait for the pool, so they come before the turn is registered:
     a prompt cancelled there leaves no turn behind. *)
  let journal_mark = mark_usage_journal t ~session_id in
  let compaction_mark = ref (mark_compaction_journal t ~session_id ~blocks) in
  let write_started = ref false in
  (* A refused projection has no corresponding journal submission. Only
     publish the chosen fingerprint as the line starts going out. *)
  let on_write_start () =
    write_started := true;
    (match !compaction_mark with
     | Some (counted_to, Ok cursor) -> Hashtbl.replace counted_to session_id cursor
     | Some (_, Error _) | None -> ());
    Option.iter (fun start -> start ()) on_prompt_write_start
  in
  Runtime_acp_connection.with_state_lock t (fun () ->
    t.Runtime_acp_connection.active_turn <-
      Some
        { session_id
        ; permission_policy
        ; Runtime_acp_connection.mcp_server_name = turn_mcp_server_name
        ; Runtime_acp_connection.tool_calls_by_id = Hashtbl.create 16
        ; Runtime_acp_connection.on_event = handle_event
        });
  let clear_active_turn () =
    Runtime_acp_connection.with_state_lock t (fun () -> t.Runtime_acp_connection.active_turn <- None)
  in
  let params blocks =
    `Assoc
      [ "sessionId", `String session_id
      ; "prompt", `List (List.map prompt_block_to_json blocks)
      ]
  in
  (* Admission can yield. Read the window only after it returns, before
     acknowledging the write. Never retry a prompt to repair its input. *)
  let refresh_params =
    Option.map (fun project () ->
      previous := Runtime_acp_connection.session_compactions t ~session_id;
      match project !previous with
      | None -> Ok None
      | Some replacement ->
        let+ () = validate_prompt_blocks ~driver:t.driver ~capabilities:t.capabilities replacement in
        (match !compaction_mark with
         | Some (counted_to, Ok cursor) ->
           let since = expect_kimi_prompt ~blocks:replacement cursor.since in
           compaction_mark := Some (counted_to, Ok { cursor with since })
         | Some (_, Error _) | None -> ());
        Some (params replacement)) project_context
  in
  let decoder =
    { Runtime_acp_protocol.decode =
        (fun json ->
           let* stop_reason =
             match json with
             | `Assoc fields ->
               (match List.filter (fun (name, _) -> String.equal name "stopReason") fields with
                | [ _, `String reason ] when String.trim reason <> "" ->
                  Ok (Runtime_acp_protocol.parse_stop_reason reason)
                | _ -> Error "session/prompt requires one nonblank stopReason")
             | _ -> Error "expected a session/prompt result object"
           in
           let raw_usage = Runtime_acp_session_update.parse_prompt_usage_of_profile profile json in
           let counts =
             if supersedes ~driver:t.driver ~previous:!streamed_usage raw_usage
             then raw_usage else !streamed_usage
           in
           let merged_usage =
             { counts with context_used = !last_context_used; context_size = !last_context_size }
           in
           Ok (stop_reason, merged_usage))
    }
  in
  (* No silence deadline: an agent that is thinking, running its own tool, or
     waiting on its provider sends nothing, and that is not a failure. The
     prompt ends when the agent answers, when the host refuses a line it could
     not read or its stdout closes (the reader then ends every pending
     request), or when the caller cancels this fiber. *)
  let wait_prompt promise = Ok (Eio.Promise.await promise) in
  let result =
    Fun.protect ~finally:clear_active_turn (fun () ->
      try Runtime_acp_connection.rpc_call_with_wait ?before_send ?refresh_params ?on_sent:on_prompt_sent
            ~on_write_start
            ?on_write_unknown:on_prompt_delivery_unknown t
            ~method_name:"session/prompt" ~params:(params blocks) ~decoder ~wait:wait_prompt with
      | Eio.Cancel.Cancelled _ as exn ->
        (* Admission can be cancelled before any write. Once writing began,
           losing the completion callback cannot prove the host saw nothing. *)
        if not !write_started then raise exn;
        Log.Runtime_agent.info
          "ACP session/prompt %s cancelled by its caller; %s"
          session_id
          (Runtime_acp_error.activity_trace_to_string (Runtime_acp_connection.activity_trace t));
        Eio.Cancel.protect (fun () -> Runtime_acp_connection.cancel t ~session_id);
        raise exn)
  in
  report_muse_compactions ~journal_mark ~unexplained_calls ~on_event:handle_event;
  (* A host that keeps its own record of the session writes down how the
     prompt ended, after its answer. *)
  let host_record =
    match result, !compaction_mark with
    | Error _, (None | Some _) | Ok _, None -> Host_record_counted No_host_record
    | Ok _, Some (counted_to, marked) ->
      (match Result.bind marked (read_kimi_prompt_until_it_ends ~clock:t.Runtime_acp_connection.clock) with
       | Ok (turn_end, compactions, cursor) ->
         Hashtbl.replace counted_to session_id cursor;
         (match turn_end with
          | Some (Runtime_kimi_session_log.Turn_failed failure) -> Host_recorded_failure failure
          | Some (Turn_completed | Turn_cancelled) | None ->
            Host_record_counted (Host_record_read compactions))
       | Error err ->
         (* A record that could not be read is marked afresh at the next prompt. *)
         Hashtbl.remove counted_to session_id;
         Host_record_counted (Host_record_unreadable err))
  in
  match result, host_record with
  | Error err, _ ->
    (match with_cause_from_vibe t ~session_id err with
     | Runtime_acp_error.Rpc_error refused ->
       Error
         (Runtime_acp_error.Rpc_error
            { refused with answer_or_tool_began = !answer_or_tool_began })
     | ( Runtime_acp_error.Invalid_config _ | Runtime_acp_error.Login_missing
       | Runtime_acp_error.Spawn_refused _ | Runtime_acp_error.Protocol_error _
       | Runtime_acp_error.Timeout _ | Runtime_acp_error.Process_exited _
       | Runtime_acp_error.Host_turn_failed _ | Runtime_acp_error.Client_closed
       | Runtime_acp_error.Message_over_client_limit _ ) as err -> Error err)
  | Ok _, Host_recorded_failure { code; message; status; quota_evidence } ->
    (* The answer said [end_turn]; the record says the prompt failed. *)
    let refusal =
      match quota_evidence with
      | Runtime_kimi_session_log.Non_retryable_quota ->
        (* No reset was stated. Leave the duration to the quota policy. *)
        Some
          (Llm_provider.Retry.Signal_hard_quota
             { message
             ; refusal = Llm_provider.Retry.Limit_spent
             ; retry_after = None
             ; resets_at = None
             })
      | Runtime_kimi_session_log.No_quota_evidence ->
        Llm_provider.Retry.classify_structured_json
          ?http_status:status
          ~fallback_message:message
          (`Assoc [ "code", `String code; "message", `String message ])
    in
    let err =
      Runtime_acp_error.Host_turn_failed
        { code; message; refusal; answer_or_tool_began = !answer_or_tool_began }
    in
    Runtime_acp_connection.log_host_error t err;
    Error err
  | Ok (stop_reason, acp_usage), Host_record_counted host_count ->
    let usage, usage_source = usage_of_answered_prompt ~journal_mark acp_usage in
    (* Muse records completed compactions and model usage separately.
       Its [context_compaction_installed] records decide compaction. *)
    let compacted_if compacted = if compacted then Compacted else No_compaction_observed in
    let usage_compaction =
      match usage_source with
      | Usage_from_acp ->
        if occupancy_fell ~prior_context_used (List.rev !context_readings)
        then Compaction_unknown Occupancy_decreased
        else No_compaction_observed
      | Usage_from_muse_journal turn ->
        compacted_if (turn.Runtime_muse_session_log.compactions > 0)
      | Usage_unreadable err -> Compaction_unknown (Muse_journal_unreadable err)
    in
    (* Kimi Code counts the session once, after the response, so a compaction
       the prompt then grew past shows only in the host's session record. *)
    let host_compaction =
      match host_count with
      | No_host_record -> usage_compaction
      | Host_record_read No_compactions -> usage_compaction
      | Host_record_read Unconfirmed ->
        Runtime_context_laws.combine_compaction (Compaction_unknown Kimi_application_unconfirmed) usage_compaction
      | Host_record_read (Applied _) -> Compacted
      | Host_record_unreadable err ->
        Runtime_context_laws.combine_compaction
          (Compaction_unknown (Kimi_session_record_unreadable err))
          usage_compaction
    in
    let wire_compaction =
      Runtime_acp_compaction.since ~unconfirmed:Session_update_unconfirmed ~previous:!previous
        (Runtime_acp_connection.session_compactions t ~session_id)
    in
    let context_compaction = Runtime_context_laws.combine_compaction wire_compaction host_compaction in
    Ok
      { session_id
      ; stop_reason
      ; text = Buffer.contents text_buf
      ; final_message = Buffer.contents final_message_buf
      ; thought = Buffer.contents thought_buf
      ; media_outputs =
          (let tool_media =
             List.rev !tool_media_order_rev
             |> List.concat_map (fun id ->
               Option.value (Hashtbl.find_opt tool_media_by_id id) ~default:[])
           in
           let host_saved =
             match t.Runtime_acp_connection.host_saved_media_root with
             | None -> []
             | Some sessions_root ->
               List.rev !host_saved_order_rev
               |> List.filter_map (Hashtbl.find_opt host_saved_by_key)
               |> List.filter_map (fun (tool_call_id, path) ->
                 match read_host_saved_image ~sessions_root ~session_id ~tool_call_id path with
                 | Ok media -> Some media
                 | Error reason ->
                   Log.Runtime_agent.warn
                     "acp: %s image file not taken: tool_call_id=%s %s"
                     (driver_to_string t.Runtime_acp_connection.driver)
                     tool_call_id
                     reason;
                   None)
           in
           dedupe_media_outputs (List.rev !agent_media_rev @ tool_media @ host_saved))
      ; usage
      ; usage_source
      ; context_compaction
      ; tool_calls_observed = !tool_calls
      ; wall_duration_s = Float.max 0.0 (Time_compat.now () -. started_at)
      }
;;

module For_testing = struct
  let occupancy_fell = occupancy_fell
  let max_ndjson_line_bytes = max_ndjson_line_bytes

  type nonrec ndjson_read = ndjson_read =
    | Ndjson_line of string
    | Ndjson_eof
    | Ndjson_line_too_long of { max_bytes : int }

  let read_ndjson_line = read_ndjson_line
  let ndjson_line_too_long_detail = ndjson_line_too_long_detail
end
