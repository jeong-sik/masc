open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_app
open Test_app_fixture

let test_remote_editor_escape_hatch_blocked () =
  (* 1. Remote --url refuses a local Keeper file edit before terminal handoff. *)
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree tmp)
    (fun () ->
      let remote_cli =
        match
          Cli_args.parse ~env:empty_env ~cwd:tmp
            [
              "--url";
              "https://remote.example:8935";
              "--base-path";
              tmp;
              "--lang";
              "en";
              "--no-auto-start";
            ]
        with
        | Cli_args.Run cfg -> cfg
        | Cli_args.Info _ | Cli_args.Parse_error _ ->
            Alcotest.fail "expected valid remote Cli_args.Run config"
      in
      let pause_calls = ref 0 in
      let resume_calls = ref 0 in
      let handoff : Executor_state.editor_handoff =
        {
          pause_terminal = (fun () -> incr pause_calls);
          resume_terminal = (fun () -> incr resume_calls);
        }
      in
      let fake_voice : Voice_runner.backend =
        {
          probe =
            (fun () ->
              Ok
                {
                  recorder_available = false;
                  recorder_cmd = None;
                  stt_available = false;
                });
          record_until_stopped =
            (fun ~device:_ ~stop_signal ~on_level:_ ->
              Eio.Promise.await stop_signal;
              Error "stopped");
          transcribe = (fun ~audio_path:_ -> Error "unused");
          cleanup_audio = (fun ~audio_path:_ -> ());
        }
      in
      let drained =
        Eio_main.run @@ fun env ->
        Eio.Switch.run @@ fun sw ->
        let clock = Eio.Stdenv.clock env in
        let io = Io_domain.start ~sw ~env in
        let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
        let bus = Executor_bus.create_bus () in
        let exec =
          Executor_state.create ~sw ~io ~worker ~clock ~cli:remote_cli ~bus
            ~bearer_token:None ~voice_backend:fake_voice ~editor_handoff:handoff
            ~on_quit:(fun _ -> ()) ~on_restart:(fun () -> ()) ()
        in
        Cmd_executor.execute exec
          (Cmd.Open_editor_escape_hatch (Cmd.Edit_keeper_toml "alpha"));
        let items = Ui_bus.drain bus in
        Cmd_executor.shutdown exec;
        items
      in
      Alcotest.(check int) "editor pause_terminal never called" 0 !pause_calls;
      Alcotest.(check int) "editor resume_terminal never called" 0 !resume_calls;
      let keeper_path =
        Option.get
          (Terminal_handoff.editor_file_path ~base_path:tmp
             (Cmd.Edit_keeper_toml "alpha"))
      in
      Alcotest.(check bool) "local keeper toml not created" false
        (Sys.file_exists keeper_path);
      let io_refusals =
        List.filter_map
          (function
            | Ui_bus.Stream_event msg -> (
                match msg with
                | Msg.Http_reply { reply; _ } -> (
                    match[@warning "-4"] reply with
                    | Msg.Reply_action_ack
                        {
                          label;
                          ack_scope = _;
                          for_modal = None;
                          result = Error (Msg.Transport (Health.Other_io detail));
                        } ->
                        Some (label, detail, msg)
                    | _ -> None)
                | Msg.Boot
                | Msg.Key_event _
                | Msg.Paste_text _
                | Msg.Mouse_event _
                | Msg.Terminal_focus _
                | Msg.Resize _
                | Msg.Tick _
                | Msg.Server_health_result _
                | Msg.Server_start_result _
                | Msg.Sse_event _
                | Msg.Sse_freshness _
                | Msg.Chat_stream_chunk _
                | Msg.Chat_stream_done _
                | Msg.Chat_stream_decode_warning _
                | Msg.Memory_diagram_progressed _
                | Msg.Memory_diagram_rendered _
                | Msg.Github_login_chunk _
                | Msg.Github_login_done _
                | Msg.Setup_login_output _
                | Msg.Setup_login_input_ready _
                | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _
                | Msg.Voice_event _
                | Msg.Stream_gap _ ->
                    None)
            | Ui_bus.Snapshot _ | Ui_bus.Stream_gap _ -> None)
      in
      let blocked_msgs = io_refusals drained in
      Alcotest.(check int) "Keeper TOML target emitted blocked ack" 1
        (List.length blocked_msgs);
      List.iter
        (fun (_label, _detail, msg) ->
          let m0 = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
          let m1, _ = Update.step ~now:Clock.Mono.zero m0 msg in
          match m1.toast with
          | Some _ -> ()
          | None -> Alcotest.fail "expected error toast on blocked remote $EDITOR")
        blocked_msgs;
      (* A link to itself fails to open for every user, root included. *)
      Fs_compat.mkdir_p (Filename.dirname keeper_path);
      Unix.symlink keeper_path keeper_path;
      let open_local_keeper_toml () =
        Eio_main.run @@ fun env ->
        Eio.Switch.run @@ fun sw ->
        let clock = Eio.Stdenv.clock env in
        let io = Io_domain.start ~sw ~env in
        let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
        let bus = Executor_bus.create_bus () in
        let exec =
          Executor_state.create ~sw ~io ~worker ~clock
            ~cli:{ remote_cli with Cli_args.scheme = "http"; host = "127.0.0.1" } ~bus
            ~bearer_token:None ~voice_backend:fake_voice ~editor_handoff:handoff
            ~on_quit:(fun _ -> ()) ~on_restart:(fun () -> ()) ()
        in
        Cmd_executor.execute exec
          (Cmd.Open_editor_escape_hatch (Cmd.Edit_keeper_toml "alpha"));
        let items = Ui_bus.drain bus in
        Cmd_executor.shutdown exec;
        io_refusals items
      in
      let unreadable = open_local_keeper_toml () in
      Alcotest.(check int) "an unreadable Keeper TOML is reported" 1
        (List.length unreadable);
      Alcotest.(check int) "and no empty editor opens over it" 0 !pause_calls;
      Alcotest.(check bool) "and the path is left as it was" true
        ((Unix.lstat keeper_path).Unix.st_kind = Unix.S_LNK);
      (* A link whose target is gone opens as "no file", yet something is there. *)
      let gone = keeper_path ^ ".gone" in
      Unix.unlink keeper_path;
      Unix.symlink gone keeper_path;
      let dangling = open_local_keeper_toml () in
      Alcotest.(check int) "a link to a missing file is reported" 1
        (List.length dangling);
      Alcotest.(check int) "and no empty editor opens over the link" 0 !pause_calls;
      Alcotest.(check string) "and the link still points where it did" gone
        (Unix.readlink keeper_path);
      (* No file at all is not a failed read: the editor starts empty and
         saving creates the file. The command line ends with the form's path. *)
      Unix.unlink keeper_path;
      let editor = Option.value (Sys.getenv_opt "EDITOR") ~default:"" in
      Unix.putenv "EDITOR" "printf 'written in the editor' >";
      Fun.protect
        ~finally:(fun () -> Unix.putenv "EDITOR" editor)
        (fun () -> ignore (open_local_keeper_toml ()));
      Alcotest.(check int) "a missing Keeper TOML opens the editor" 1 !pause_calls;
      Alcotest.(check string) "and saving creates the file" "written in the editor"
        (In_channel.with_open_bin keeper_path In_channel.input_all));

  (* 2. Settings Target_keeper_create + Open_external refuses cleanly with a
     toast instead of falling back to Edit_runtime_toml. *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_en () in
  let m_settings =
    {
      m0 with
      nav = { m0.nav with overlay = Some (Nav.Settings Nav.Settings_keepers_companies) };
      config =
        Config_store.set_target Masc_tui_protocol.Wire_config.Target_keeper_create
          m0.config;
    }
  in
  let m_after, cmds =
    Update.execute_action ~now:Clock.Mono.zero m_settings
      Masc_tui_keymap.Keymap.Open_external
  in
  Alcotest.(check int) "no editor command emitted for Target_keeper_create" 0
    (List.length cmds);
  match m_after.toast with
  | Some _ -> ()
  | None ->
      Alcotest.fail
        "expected warning toast when Open_external pressed on Target_keeper_create"

let test_feature_wave1_osc52_and_artifact_export_safety () =
  (* 1. OSC 52 wrapping (never raw text) *)
  let seq_plain = Masc_tui_term.Clipboard.osc52_sequence ~in_tmux:false "<h1>Hi</h1>" in
  Alcotest.(check bool) "plain OSC 52 starts with ESC ]52;c;" true
    (String.starts_with ~prefix:"\x1b]52;c;" seq_plain);
  Alcotest.(check bool) "plain OSC 52 does not leak raw HTML" false
    (contains_substring ~needle:"<h1>Hi</h1>" seq_plain);
  let seq_tmux = Masc_tui_term.Clipboard.osc52_sequence ~in_tmux:true "<h1>Hi</h1>" in
  Alcotest.(check bool) "tmux OSC 52 wrapped in DCS passthrough" true
    (String.starts_with ~prefix:"\x1bPtmux;\x1b\x1b]52;c;" seq_tmux);
  (* 2. Dynamic export directory resolution (ZERO hardcoded /Users) *)
  let tmp = make_temp_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree tmp)
    (fun () ->
      let fake_home = Filename.concat tmp "home" in
      let fake_base = Filename.concat tmp "ws" in
      Fs_compat.mkdir_p fake_home;
      Fs_compat.mkdir_p fake_base;
      let env_with_home = function "HOME" -> Some fake_home | _ -> None in
      let in_workspace =
        Filename.concat (Common.masc_dir_from_base_path ~base_path:fake_base) "exports"
      in
      Alcotest.(check (list string)) "only the workspace's exports without Downloads"
        [ in_workspace ]
        (Desktop_handoff.artifact_export_dirs ~getenv:env_with_home
           ~base_path:(Some fake_base) ());
      Fs_compat.mkdir_p (Filename.concat fake_home "Downloads");
      Alcotest.(check (list string)) "Downloads comes before the workspace's exports"
        [ Filename.concat fake_home "Downloads/masc-artifacts"; in_workspace ]
        (Desktop_handoff.artifact_export_dirs ~getenv:env_with_home
           ~base_path:(Some fake_base) ());
      (* 3. Filename sanitization + distinct artifact-<32hex> suffixes + local export safety *)
      let fname =
        Desktop_handoff.build_artifact_export_filename ~filename_stem:"../evil report/v2"
          ~id:"artifact-a1b2c3d4e5f60718293a4b5c6d7e8f90" ~ext:".html"
      in
      let fname2 =
        Desktop_handoff.build_artifact_export_filename ~filename_stem:"../evil report/v2"
          ~id:"artifact-99998888777766665555444433332222" ~ext:".html"
      in
      Alcotest.(check bool) "filename ends with .html" true
        (Filename.check_suffix fname ".html");
      Alcotest.(check bool) "filename strips path separators" false
        (String.contains fname '/');
      Alcotest.(check bool) "distinct artifact-<32hex> IDs yield unique filenames"
        false (String.equal fname fname2);
      Alcotest.(check bool) "suffix uses unique hex tail, not constant '-artifact'"
        true (contains_substring ~needle:"6d7e8f90.html" fname);
      List.iter
        (fun (ext, kept, opens) ->
          let name =
            Desktop_handoff.build_artifact_export_filename ~filename_stem:"photo" ~id:"img-1" ~ext
          in
          Alcotest.(check string) ("saved as " ^ kept) kept (Filename.extension name);
          let path = Filename.concat fake_base name in
          (match Fs_compat.save_file_atomic path "bytes" with
           | Ok () -> ()
           | Error e -> Alcotest.fail e);
          Alcotest.(check bool) ("opens " ^ kept) opens
            (Desktop_handoff.is_safe_local_export_file path))
        [ (".png", ".png", true); (".jpg", ".jpg", true); (".webp", ".webp", true);
          (".gif", ".gif", true); (".command", ".bin", false) ];
      let good_file = Filename.concat fake_base "ok.html" in
      let bad_file = Filename.concat fake_base "bad.sh" in
      (match Fs_compat.save_file_atomic good_file "<!doctype html><h1>Safe</h1>" with
      | Ok () -> ()
      | Error e -> Alcotest.fail e);
      (match Fs_compat.save_file_atomic bad_file "#!/bin/sh\necho hi\n" with
      | Ok () -> ()
      | Error e -> Alcotest.fail e);
      Alcotest.(check bool) "regular .html allowed for open_local_export_file"
        true (Desktop_handoff.is_safe_local_export_file good_file);
      Alcotest.(check bool) ".sh rejected for open_local_export_file" false
        (Desktop_handoff.is_safe_local_export_file bad_file);
      Alcotest.(check bool) "file:// is STILL no external URL" true
        (Option.is_none (External_url.of_string ("file://" ^ good_file)));
      (* 4. Live Cmd.Export_artifact writes atomic file and publishes Reply_action_ack *)
      let cli : Cli_args.config =
        {
          scheme = "http";
          host = "127.0.0.1";
          port = 8935;
          base_path = Ok fake_base;
          workspace = "test";
          theme = Theme.Midnight;
          themes_dir = None;
          lang = Say.Lang_en;
          theme_explicit = false;
          lang_explicit = false;
          url_explicit = false;
          base_path_explicit = false;
          auto_start = false;
          token = None;
        }
      in
      let fake_voice : Voice_runner.backend =
        {
          probe =
            (fun () ->
              Ok
                {
                  recorder_available = false;
                  recorder_cmd = None;
                  stt_available = false;
                });
          record_until_stopped =
            (fun ~device:_ ~stop_signal ~on_level:_ ->
              Eio.Promise.await stop_signal;
              Error "stopped");
          transcribe = (fun ~audio_path:_ -> Error "unused");
          cleanup_audio = (fun ~audio_path:_ -> ());
        }
      in
      (* Point HOME at a subdir without Downloads so Export_artifact writes cleanly
         into <fake_base>/.masc/exports (outside HOME, respecting Fs_compat test guard). *)
      let empty_home = Filename.concat tmp "home_no_downloads" in
      Fs_compat.mkdir_p empty_home;
      let orig_home = Sys.getenv_opt "HOME" in
      Unix.putenv "HOME" empty_home;
      let items =
        Fun.protect
          ~finally:(fun () ->
            Unix.putenv "HOME" (Option.value ~default:"" orig_home))
          (fun () ->
            Eio_main.run @@ fun env ->
            Eio.Switch.run @@ fun sw ->
            let clock = Eio.Stdenv.clock env in
            let io = Io_domain.start ~sw ~env in
            let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
            let bus = Executor_bus.create_bus () in
            let exec =
              Executor_state.create ~sw ~io ~worker ~clock ~cli ~bus
                ~bearer_token:None ~voice_backend:fake_voice
                ~on_quit:(fun _ -> ()) ~on_restart:(fun () -> ()) ()
            in
            Cmd_executor.execute exec
              (Cmd.Export_artifact
                 {
                   epoch = Epoch.initial;
                   id = "art-export-1";
                   revision = Some 1;
                   filename_stem = "wave1-report";
                   ext = ".html";
                   content_opt = Some (Ok "<!doctype html><h1>Exported Wave 1</h1>");
                   open_after = false;
                 });
            let rec wait_drain tries acc =
              let got = Ui_bus.drain bus in
              let acc = acc @ got in
              if acc <> [] || tries <= 0 then acc
              else begin
                Eio.Time.sleep clock 0.02;
                wait_drain (tries - 1) acc
              end
            in
            let drained = wait_drain 40 [] in
            Cmd_executor.shutdown exec;
            drained)
      in
      let saved_label =
        List.find_map
          (function
            | Ui_bus.Stream_event
                (Msg.Http_reply
                   {
                     reply =
                       Msg.Reply_action_ack
                         { label; ack_scope = _; for_modal = None; result = Ok () };
                     _;
                   }) ->
                Some (Say.resolve Say.Lang_en label)
            | Ui_bus.Stream_event _ | Ui_bus.Snapshot _ | Ui_bus.Stream_gap _ -> None)
          items
      in
      match saved_label with
      | Some lbl ->
          Alcotest.(check bool) "ack toast includes .html saved path" true
            (contains_substring ~needle:".html" lbl);
          let prefix = "Exported: " in
          if String.starts_with ~prefix lbl then begin
            let path =
              String.sub lbl (String.length prefix)
                (String.length lbl - String.length prefix)
            in
            Alcotest.(check bool) "exported file exists on disk" true
              (Sys.file_exists path);
            let ic = In_channel.open_text path in
            let body =
              Fun.protect ~finally:(fun () -> In_channel.close_noerr ic)
                (fun () -> In_channel.input_all ic)
            in
            Alcotest.(check string) "exported HTML content matches"
              "<!doctype html><h1>Exported Wave 1</h1>" body;
            (try Sys.remove path with Sys_error _ -> ())
          end
      | None -> Alcotest.fail "expected Reply_action_ack for Export_artifact")

let test_bounded_clipboard_url_opener_and_async_wiki_editor () =
  (* 1. P1-4: Clipboard.copy_text bounds wedged pbcopy via WNOHANG + SIGKILL *)
  let bin_dir = Filename.temp_dir "tui-clip-hang-" "" in
  let fake_pbcopy = Filename.concat bin_dir "pbcopy" in
  let orig_path = Sys.getenv_opt "PATH" in
  Fun.protect
    ~finally:(fun () ->
      (match orig_path with
       | Some p -> Unix.putenv "PATH" p
       | None -> Unix.unsetenv "PATH");
      (try Sys.remove fake_pbcopy with Sys_error _ -> ());
      try Unix.rmdir bin_dir with Unix.Unix_error _ -> ())
    (fun () ->
      Out_channel.with_open_bin fake_pbcopy (fun oc ->
          Out_channel.output_string oc "#!/bin/sh\nexec /bin/sleep 30\n");
      Unix.chmod fake_pbcopy 0o700;
      Unix.putenv "PATH" bin_dir;
      let osc52_called = ref false in
      let t0 = Clock.Mono.now () in
      let outcome =
        Masc_tui_term.Clipboard.copy_text ~timeout_s:0.08
          Masc_tui_term.Clipboard.Local
          ~write_osc52:(fun _ -> osc52_called := true)
          "clip-payload"
      in
      let elapsed = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t0 in
      Alcotest.(check bool) "wedged pbcopy bounded under 1.0s" true
        (elapsed < 1.0);
      Alcotest.(check bool) "fell back to OSC 52 after timeout" true
        !osc52_called;
      Alcotest.(check bool) "outcome reports Tools_failed fallback" true
        (match outcome with
         | Masc_tui_term.Clipboard.Sent_to_terminal
             (Masc_tui_term.Clipboard.Tools_failed _) ->
             true
         | _ -> false);
      (* Cancelled copy_text MUST NOT call write_osc52 *)
      let osc52_cancelled = ref false in
      ignore
        (Masc_tui_term.Clipboard.copy_text ~timeout_s:1.0
           ~cancelled:(fun () -> true)
           Masc_tui_term.Clipboard.Local
           ~write_osc52:(fun _ -> osc52_cancelled := true)
           "cancelled-payload"
          : Masc_tui_term.Clipboard.copy_outcome);
      Alcotest.(check bool) "cancelled copy_text skips write_osc52" false
        !osc52_cancelled;
      (* Cancelled read_image aborts immediately with cancelled Unreadable *)
      Alcotest.(check bool) "cancelled read_image aborts immediately" true
        (match
           Masc_tui_term.Clipboard.read_image ~timeout_s:1.0
             ~cancelled:(fun () -> true)
             ()
         with
         | Error (Masc_tui_term.Clipboard.Unreadable { detail = "cancelled"; _ })
           ->
             true
         | _ -> false);
      (* Directory named pbcopy on PATH is ignored (S_REG check) *)
      let dir_path = Filename.temp_dir "tui-clip-dir-" "" in
      let dir_pbcopy = Filename.concat dir_path "pbcopy" in
      Fun.protect
        ~finally:(fun () ->
          (try Unix.rmdir dir_pbcopy with Unix.Unix_error _ -> ());
          try Unix.rmdir dir_path with Unix.Unix_error _ -> ())
        (fun () ->
          Unix.mkdir dir_pbcopy 0o755;
          Unix.putenv "PATH" dir_path;
          let osc52_dir = ref false in
          let out_dir =
            Masc_tui_term.Clipboard.copy_text ~timeout_s:0.2
              Masc_tui_term.Clipboard.Local
              ~write_osc52:(fun _ -> osc52_dir := true)
              "dir-test"
          in
          Alcotest.(check bool) "directory pbcopy skipped -> Terminal_only" true
            (!osc52_dir
             &&
             match out_dir with
             | Masc_tui_term.Clipboard.Sent_to_terminal
                 Masc_tui_term.Clipboard.Not_tried ->
                 true
             | _ -> false)));

  (* 2. P1-4: Desktop_handoff.wait_reap_pid bounds & cancels wedged opener PID *)
  let safe_close fd =
    match Unix.close fd with () -> () | exception Unix.Unix_error _ -> ()
  in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 in
  Fun.protect
    ~finally:(fun () -> safe_close devnull)
    (fun () ->
      let pid1 =
        Unix.create_process "/bin/sh"
          [| "/bin/sh"; "-c"; "exec /bin/sleep 30" |]
          devnull devnull devnull
      in
      let t0 = Clock.Mono.now () in
      let res1 = Desktop_handoff.wait_reap_pid ~timeout_s:0.08 pid1 in
      let elapsed1 = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t0 in
      Alcotest.(check bool) "wait_reap_pid timed out under 1.0s" true
        (elapsed1 < 1.0);
      (match res1 with
       | Error msg ->
           Alcotest.(check bool) "timeout error message" true
             (contains_substring ~needle:"timed out" msg)
       | Ok () -> Alcotest.fail "expected timeout error");
      let pid2 =
        Unix.create_process "/bin/sh"
          [| "/bin/sh"; "-c"; "exec /bin/sleep 30" |]
          devnull devnull devnull
      in
      let res2 =
        Desktop_handoff.wait_reap_pid ~timeout_s:5.0 ~cancelled:(fun () -> true)
          pid2
      in
      Alcotest.(check bool) "cancelled wait_reap_pid returns Error promptly" true
        (Result.is_error res2));

  (* 3. P1-6: App.can_launch_pending_wiki_editor predicate *)
  let m_wiki =
    let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge };
      knowledge = { m0.knowledge with active_tab = Nav.Knowledge_wiki };
    }
  in
  Alcotest.(check bool) "can_launch on Knowledge_wiki" true
    (App.can_launch_pending_wiki_editor m_wiki);
  let m_wiki_zoomed =
    { m_wiki with nav = { m_wiki.nav with zoomed = true } }
  in
  Alcotest.(check bool) "can_launch on zoomed Knowledge_wiki" true
    (App.can_launch_pending_wiki_editor m_wiki_zoomed);
  Alcotest.(check bool) "blocked after switching to Pulse" false
    (App.can_launch_pending_wiki_editor
       { m_wiki with nav = { m_wiki.nav with workspace = Nav.Pulse } });
  Alcotest.(check bool) "blocked on Knowledge_board" false
    (App.can_launch_pending_wiki_editor
       {
         m_wiki with
         knowledge = { m_wiki.knowledge with active_tab = Nav.Knowledge_board };
       });
  Alcotest.(check bool) "blocked when overlay open" false
    (App.can_launch_pending_wiki_editor
       { m_wiki with nav = { m_wiki.nav with overlay = Some Nav.Palette } });
  Alcotest.(check bool) "blocked when filter focused" false
    (App.can_launch_pending_wiki_editor
       { m_wiki with nav = { m_wiki.nav with filter_focused = true } });
  Alcotest.(check bool) "blocked in Micro breakpoint" false
    (App.can_launch_pending_wiki_editor
       {
         (Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:20 ()) with
         nav = { (Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:20 ()).nav with workspace = Nav.Knowledge };
         knowledge = { Knowledge_state.empty with active_tab = Nav.Knowledge_wiki };
       });

  (* 4. P1-6: Cmd.Edit_wiki_page async fetch + stale-epoch, can_launch, and
     out-of-order/double-Ctrl+E guards *)
  let orig_editor = Sys.getenv_opt "EDITOR" in
  let orig_visual = Sys.getenv_opt "VISUAL" in
  let editor_dir = Filename.temp_dir "tui-wiki-editor-" "" in
  let fake_editor = Filename.concat editor_dir "noop-editor.sh" in
  Fun.protect
    ~finally:(fun () ->
      (match orig_editor with
       | Some v -> Unix.putenv "EDITOR" v
       | None -> Unix.unsetenv "EDITOR");
      (match orig_visual with
       | Some v -> Unix.putenv "VISUAL" v
       | None -> Unix.unsetenv "VISUAL");
      (try Sys.remove fake_editor with Sys_error _ -> ());
      try Unix.rmdir editor_dir with Unix.Unix_error _ -> ())
    (fun () ->
      Out_channel.with_open_bin fake_editor (fun oc ->
          Out_channel.output_string oc "#!/bin/sh\nexit 0\n");
      Unix.chmod fake_editor 0o700;
      Unix.putenv "EDITOR" fake_editor;
      Unix.unsetenv "VISUAL";
      let wiki_json slug =
        Printf.sprintf
          {|{"data":{"wikiPage":{"slug":"%s","file":"%s.md","title":"T","summary":"","source":"DIRECT_EXPERIENCE","author":"op","created":"2026-01-01","updated":"2026-01-01","revision":1,"tags":[],"sha256":"abc123","detail":{"bodyMarkdown":"hello","outgoingLinks":[],"embeds":[],"backlinks":[],"lintFindings":[]}}}}|}
          slug slug
      in
      let http_200 body =
        Printf.sprintf
          "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
          (String.length body) body
      in
      Eio_main.run @@ fun env ->
      Eio.Time.with_timeout_exn env#clock 5.0 @@ fun () ->
      (try
         Eio.Switch.run @@ fun sw ->
         let clock = Eio.Stdenv.clock env in
         let listener =
           Eio.Net.listen ~sw ~backlog:8 env#net
             (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
         in
         let port =
           match Eio.Net.listening_addr listener with
           | `Tcp (_, p) -> p
           | `Unix _ -> Alcotest.fail "expected TCP listener"
         in
         Eio.Fiber.fork_daemon ~sw (fun () ->
             let rec loop () =
               let flow, _addr = Eio.Net.accept ~sw listener in
               Eio.Fiber.fork ~sw (fun () ->
                   try
                     let br = Eio.Buf_read.of_flow flow ~max_size:4096 in
                     let req = Eio.Buf_read.line br in
                     if contains_substring ~needle:"stall-page" req then
                       Eio.Time.sleep clock 4.0
                     else if contains_substring ~needle:"slow-a" req then begin
                       Eio.Time.sleep clock 0.14;
                       Eio.Flow.copy_string (http_200 (wiki_json "slow-a")) flow
                     end
                     else
                       Eio.Flow.copy_string (http_200 (wiki_json "fast-b")) flow;
                     Eio.Flow.close flow
                   with
                   | Eio.Cancel.Cancelled _ as ex -> raise ex
                   | _ -> ());
               loop ()
             in
             loop ());
         let io = Io_domain.start ~sw ~env in
         let worker = Worker_pool.create ~sw (Eio.Stdenv.domain_mgr env) in
         let bus = Executor_bus.create_bus () in
         let cli : Cli_args.config =
           {
             scheme = "http";
             host = "127.0.0.1";
             port;
             base_path = Ok "/tmp/masc-tui-async-wiki-test";
             workspace = "test";
             theme = Theme.Midnight;
             themes_dir = None;
             lang = Say.Lang_en;
             theme_explicit = false;
             lang_explicit = false;
             url_explicit = false;
             base_path_explicit = false;
             auto_start = false;
             token = None;
           }
         in
         let pause_count = ref 0 in
         let resume_count = ref 0 in
         let editor_handoff : Executor_state.editor_handoff =
           {
             pause_terminal = (fun () -> incr pause_count);
             resume_terminal = (fun () -> incr resume_count);
           }
         in
         let executor =
           Executor_state.create ~sw ~io ~worker ~clock ~cli ~bus
             ~bearer_token:None ~editor_handoff
             ~on_quit:(fun _ -> ())
             ~on_restart:(fun () -> ())
             ()
         in
         let wait_pending ?(max_tries = 40) () =
           let rec go n =
             if Terminal_handoff.has_pending_editor executor then true
             else if n <= 0 then false
             else begin
               Eio.Time.sleep clock 0.01;
               go (n - 1)
             end
           in
           go max_tries
         in
         (* 4a. Stalled server does not block UI fiber *)
         let t0 = Clock.Mono.now () in
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "stall-page"));
         let elapsed = Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:t0 in
         Alcotest.(check bool)
           (Printf.sprintf
              "Edit_wiki_page returns immediately without blocking UI (%.3fs < 0.2s)"
              elapsed)
           true (elapsed < 0.2);

         (* 4b. Stale-epoch race: Sync_streams with new epoch clears pending_editor *)
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "fast-b"));
         Alcotest.(check bool) "fast-b queued pending_editor" true
           (wait_pending ());
         let epoch2 = Epoch.next Epoch.initial in
         Cmd_executor.execute executor
           (Cmd.Sync_streams { epoch = epoch2; streams = [] });
         Alcotest.(check bool) "Sync_streams epoch bump clears pending_editor"
           false (Terminal_handoff.has_pending_editor executor);
         Terminal_handoff.run_pending_editor executor;
         Alcotest.(check int) "stale-epoch pending_editor never launched" 0
           !pause_count;

         (* 4c. can_launch=false discards stale pending_editor cleanly *)
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "fast-b"));
         Alcotest.(check bool) "fast-b queued in epoch2" true (wait_pending ());
         Terminal_handoff.run_pending_editor ~can_launch:(fun () -> false) executor;
         Alcotest.(check bool) "can_launch=false discarded pending_editor" false
           (Terminal_handoff.has_pending_editor executor);
         Alcotest.(check int) "can_launch=false did not pause terminal" 0
           !pause_count;

         (* 4d. Out-of-order double Ctrl+E: slow-a then fast-b launches ONLY fast-b,
            and late slow-a is dropped by wiki_editor_gen without re-opening $EDITOR *)
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "slow-a"));
         Cmd_executor.execute executor
           (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "fast-b"));
         Alcotest.(check bool) "fast-b ready first" true (wait_pending ());
         Terminal_handoff.run_pending_editor ~can_launch:(fun () -> true) executor;
         Alcotest.(check int) "fast-b launched editor once" 1 !pause_count;
         Alcotest.(check int) "fast-b resumed terminal once" 1 !resume_count;
         (* Wait past slow-a's 140ms server delay; stale slow-a must NOT re-queue *)
         Eio.Time.sleep clock 0.22;
         Alcotest.(check bool) "stale slow-a ignored after newer generation"
           false (Terminal_handoff.has_pending_editor executor);

         Cmd_executor.shutdown executor;
         Eio.Switch.fail sw Exit
       with Exit -> ()))

let refused_wiki_save () = {|{"__typename":"SaveWikiPageUnavailable","message":"disk full"}|}

let with_wiki_editor ~answers run =
  let dir = make_temp_dir () in
  let file name = Filename.concat dir name in
  let write name text =
    Out_channel.with_open_bin (file name) (fun oc -> output_string oc text)
  in
  let read name = In_channel.with_open_bin (file name) In_channel.input_all in
  (* The editor copies what it was given, then types what [next] holds. *)
  write "editor.sh"
    (Printf.sprintf
       "#!/bin/sh\n\
        dir=%s\n\
        cp \"$1\" \"$dir/opened\"\n\
        if [ -n \"$2\" ]; then cp \"$2\" \"$dir/beside\"; else : > \"$dir/beside\"; fi\n\
        if [ -e \"$dir/next\" ]; then cat \"$dir/next\" > \"$1\"; rm \"$dir/next\"; fi\n"
       (Filename.quote dir));
  Unix.chmod (file "editor.sh") 0o700;
  let page revision body =
    Printf.sprintf
      {|{"slug":"guide","file":"guide.md","title":"T","summary":"S","source":"RESEARCH","author":"op","created":"2026-01-01","updated":"2026-01-01","revision":%d,"tags":[],"sha256":"sha-%d","detail":{"bodyMarkdown":%S,"outgoingLinks":[],"embeds":[],"backlinks":[],"lintFindings":[]}}|}
      revision revision body
  in
  let there = ref (page 1 "first") in
  let answers = ref (answers page there) in
  let respond ~meth ~path:_ =
    let field, value =
      match meth, !answers with
      | "GET", _ -> ("wikiPage", !there)
      | _, answer :: later ->
          answers := later;
          ("saveWikiPage", answer ())
      | _, [] -> Alcotest.fail "one save too many"
    in
    (200, Yojson.Safe.from_string (Printf.sprintf {|{"data":{"%s":%s}}|} field value))
  in
  let editor = Option.value (Sys.getenv_opt "EDITOR") ~default:"" in
  Unix.putenv "EDITOR" (Filename.quote (file "editor.sh"));
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "EDITOR" editor;
      Fs_compat.remove_tree dir)
  @@ fun () ->
  Test_app_reads.with_loopback_executor ~respond @@ fun clock bus exec ->
  let rec wait_for ready =
    match ready () with
    | Some found -> found
    | None ->
        Eio.Time.sleep clock 0.001;
        wait_for ready
  in
  let start ?(sw = exec.Executor_state.sw) ?types ?(before = ignore) ?(resume = ignore) () =
    let exec = { exec with sw; editor_handoff = { pause_terminal = ignore; resume_terminal = resume } } in
    Option.iter (write "next") types;
    Cmd_executor.execute exec
      (Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "guide"));
    wait_for (fun () ->
        if Terminal_handoff.has_pending_editor exec then Some () else None);
    before ();
    Terminal_handoff.run_pending_editor exec
  in
  let reply () =
    wait_for (fun () ->
        match Ui_bus.drain bus with
        | [] -> None
        | [ Ui_bus.Stream_event (Msg.Http_reply { reply; _ }) ] -> Some reply
        | _ -> Alcotest.fail "expected one answer to the edit")
  in
  let edit ?types () =
    start ?types ();
    let sent =
      match reply () with
      | Msg.Reply_wiki_save { save; _ } ->
          Some (save.body, Option.map
                    (fun (page : Masc_tui_protocol.Wire_wiki.wiki_version) -> page.revision)
                    save.replaces)
      | Msg.Reply_action_ack { result = Ok (); _ } -> None
      | _ -> Alcotest.fail "expected a save or an unchanged page"
    in
    (read "opened", read "beside", sent)
  in
  let login c = Cmd_executor.execute exec (Cmd.Set_bearer_token (Some (String.make 16 c))) in
  let opened () = Sys.file_exists (file "opened") in
  run ~login ~start ~edit ~reply ~opened ~bus

let wiki_success page =
  Printf.sprintf
    {|{"__typename":"SaveWikiPageSuccess","action":"UPDATED","revision":3,"warnings":[],"page":%s}|}
    page

let test_wiki_text_is_kept_until_it_is_saved () =
  let answers page there =
    [ refused_wiki_save;
      (fun () ->
        there := page 2 "theirs";
        Printf.sprintf {|{"__typename":"SaveWikiPageConflict","page":%s}|} !there);
      (fun () ->
        there := page 3 "both";
        wiki_success !there) ]
  in
  with_wiki_editor ~answers @@ fun ~login:_ ~start:_ ~edit ~reply:_ ~opened:_ ~bus:_ ->
  let check label expected got =
    Alcotest.(check (triple string string (option (pair string (option int)))))
      label expected got
  in
  check "the page opens, and what was typed is sent" ("first", "", Some ("mine", Some 1))
    (edit ~types:"mine" ());
  check "a refused text opens again" ("mine", "", Some ("mine", Some 1)) (edit ());
  check "once the page changed, the text opens beside it"
    ("theirs", "mine", Some ("both", Some 2))
    (edit ~types:"both" ());
  check "a saved text does not come back" ("both", "", None) (edit ())

let test_wiki_pending_editor_belongs_to_reader () =
  with_wiki_editor ~answers:(fun _ _ -> []) @@ fun ~login ~start ~edit:_ ~reply:_ ~opened ~bus:_ ->
  login 'a';
  start ~before:(fun () -> login 'b') ();
  Alcotest.(check bool) "a page fetched before sign-out never reaches the next editor"
    false (opened ())

let test_wiki_editor_does_not_switch_sender () =
  let posted = ref 0 in
  let answers _ _ = [ (fun () -> incr posted; refused_wiki_save ()) ] in
  with_wiki_editor ~answers @@ fun ~login ~start ~edit ~reply ~opened:_ ~bus:_ ->
  login 'a';
  start ~types:"private draft" ~resume:(fun () -> login 'b') ();
  let answer = reply () in
  Alcotest.(check int) "no write with the replacement login" 0 !posted;
  (match answer with
   | Msg.Reply_action_ack { result = Error _; _ } -> ()
   | _ -> Alcotest.fail "tell the editor the text was not sent");
  let body, beside, _ = edit () in
  Alcotest.(check (pair string string)) "the new login sees the server text" ("first", "") (body, beside);
  login 'a';
  let mine, _, _ = edit ~types:"first" () in
  Alcotest.(check string) "the original reader can recover the unsent text" "private draft" mine

let test_wiki_drafts_belong_to_each_reader () =
  with_wiki_editor ~answers:(fun _ _ -> [refused_wiki_save; refused_wiki_save])
  @@ fun ~login ~start:_ ~edit ~reply:_ ~opened:_ ~bus:_ ->
  login 'a';
  ignore (edit ~types:"a draft" ());
  login 'b';
  let initial, _, _ = edit ~types:"b draft" () in
  Alcotest.(check string) "same page, another reader" "first" initial;
  let recover user expected =
    login user;
    let body, _, _ = edit ~types:"first" () in
    Alcotest.(check string) "only discard the current reader's text" expected body
  in
  recover 'a' "a draft";
  recover 'b' "b draft"

let test_wiki_acknowledges_only_the_submitted_draft () =
  let received, arrive = Eio.Promise.create () in
  let respond, finish = Eio.Promise.create () in
  let answers page _ =
    [ (fun () ->
          Eio.Promise.resolve arrive ();
          Eio.Promise.await respond;
          wiki_success (page 3 "same text"));
      refused_wiki_save ]
  in
  with_wiki_editor ~answers @@ fun ~login ~start ~edit ~reply:_ ~opened:_ ~bus ->
  Eio.Switch.run (fun sw ->
      login 'a';
      start ~sw ~types:"same text" ();
      Eio.Promise.await received;
      login 'b';
      ignore (edit ~types:"same text" ());
      Eio.Promise.resolve finish ());
  Alcotest.(check int) "no page or toast from the previous login" 0 (List.length (Ui_bus.drain bus));
  let body, _, _ = edit ~types:"first" () in
  Alcotest.(check string) "late success cannot discard the second reader's refused draft" "same text" body

let test_wiki_late_success_belongs_to_its_base () =
  let received, arrive = Eio.Promise.create () in
  let respond, finish = Eio.Promise.create () in
  let answers page there =
    [ (fun () ->
          (* A different writer has already changed the saved page before
             the first writer receives the answer to the old request. *)
          there := page 4 "newer page";
          Eio.Promise.resolve arrive ();
          Eio.Promise.await respond;
          wiki_success (page 3 "same edit"));
      refused_wiki_save ]
  in
  with_wiki_editor ~answers @@ fun ~login:_ ~start ~edit ~reply ~opened:_ ~bus:_ ->
  Eio.Switch.run (fun sw ->
      start ~sw ~types:"same edit" ();
      Eio.Promise.await received;
      let _, _, sent = edit ~types:"same edit" () in
      Alcotest.(check (option (pair string (option int)))) "the retry edited the new page"
        (Some ("same edit", Some 4)) sent;
      Eio.Promise.resolve finish ());
  (match reply () with
   | Msg.Reply_wiki_save { result = Ok (Masc_tui_protocol.Wire_wiki.Wiki_saved _); _ } -> ()
   | _ -> Alcotest.fail "expected the late success");
  let body, _, _ = edit ~types:"newer page" () in
  Alcotest.(check string) "old success cannot forget a refusal over a different version"
    "same edit" body

let test_child_process_safe_close_and_kill_reap () =
  (* safe_close_fd closes an open fd and ignores repeated closes (EBADF). *)
  let r_fd, w_fd = Unix.pipe ~cloexec:true () in
  Masc_tui_term.Child_process.safe_close_fd r_fd;
  Masc_tui_term.Child_process.safe_close_fd r_fd;
  Masc_tui_term.Child_process.safe_close_fd w_fd;
  Masc_tui_term.Child_process.safe_close_fd w_fd;
  (* kill_and_reap terminates a live child and reaps it (no zombie left). *)
  let null_fd = Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 in
  let pid =
    Fun.protect
      ~finally:(fun () -> Masc_tui_term.Child_process.safe_close_fd null_fd)
      (fun () ->
        Unix.create_process "/bin/sh" [| "/bin/sh"; "-c"; "sleep 30" |]
          null_fd null_fd null_fd)
  in
  Masc_tui_term.Child_process.kill_and_reap pid;
  let reaped =
    match Unix.waitpid [ Unix.WNOHANG ] pid with
    | _, _ -> false
    | exception Unix.Unix_error (Unix.ECHILD, _, _) -> true
  in
  Alcotest.(check bool) "kill_and_reap killed and reaped child (ECHILD)" true
    reaped

let suites =
  [ ( "local_programs"
    , [ Alcotest.test_case
            "remote --url blocks local TOML $EDITOR & Target_keeper_create refuses fallback"
            `Quick test_remote_editor_escape_hatch_blocked
      ; Alcotest.test_case "Feature Wave 1: OSC 52 wrapping & safe atomic artifact export"
            `Quick test_feature_wave1_osc52_and_artifact_export_safety
      ; Alcotest.test_case "P1-4/P1-6: bounded clipboard & URL opener + async Edit_wiki_page"
            `Quick test_bounded_clipboard_url_opener_and_async_wiki_editor
      ; Alcotest.test_case "wiki text typed in $EDITOR is kept until it is saved"
            `Quick test_wiki_text_is_kept_until_it_is_saved
      ; Alcotest.test_case "wiki pending editor stays with the reader"
            `Quick test_wiki_pending_editor_belongs_to_reader
      ; Alcotest.test_case "wiki editor cannot switch sender during handoff"
            `Quick test_wiki_editor_does_not_switch_sender
      ; Alcotest.test_case "wiki readers recover separate rejected drafts"
            `Quick test_wiki_drafts_belong_to_each_reader
      ; Alcotest.test_case "wiki late success belongs to the submitted draft"
            `Quick test_wiki_acknowledges_only_the_submitted_draft
      ; Alcotest.test_case "wiki late success belongs to the edited version"
            `Quick test_wiki_late_success_belongs_to_its_base
      ; Alcotest.test_case "Child_process.safe_close_fd & kill_and_reap SSOT"
            `Quick test_child_process_safe_close_and_kill_reap
      ] )
  ]
