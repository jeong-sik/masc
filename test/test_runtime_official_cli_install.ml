(* Where an official client runs from: the one lookup the runtime spawns with,
   the vendor installer checks with and the setup wizard shows (masc #37747).
   Each case builds a HOME with the shape the vendor installer leaves --
   ~/.local/bin/claude as a link into a versioned directory -- and sets PATH
   for the process, so what is checked is the file system, not a mock. *)
open Alcotest
module Install = Runtime_official_cli_install

let spawn_path client ~command =
  match Install.spawn_path client ~command with
  | Ok path -> path
  | Error error -> fail (Install.path_error_message error)
;;

let executable path =
  Out_channel.with_open_text path (fun oc -> output_string oc "#!/bin/sh\necho fixture\n");
  Unix.chmod path 0o700
;;

let with_home f =
  let home = Filename.temp_dir "official-client-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree home) (fun () ->
    Masc_test_deps.with_process_env "HOME" (Some home) (fun () ->
      Masc_test_deps.with_process_env "CODEX_INSTALL_DIR" None (fun () ->
        Masc_test_deps.with_process_env "MUSE_INSTALL_DIR" None (fun () ->
          (* Each case builds the installer's layout under this throwaway HOME,
             so the fs_compat test-home guard must let these writes through. *)
          Masc_test_deps.with_process_env "MASC_TEST_ALLOW_HOME_BASE_PATH" (Some "1") (fun () ->
            f home)))))
;;

let with_path directories f =
  Masc_test_deps.with_process_env "PATH" (Some (String.concat ":" directories)) f
;;

(* The installer's layout: the link in ~/.local/bin, the file under versions. *)
let installed_claude home =
  let versions = Filename.concat home ".local/share/claude/versions/2.0.0" in
  Fs_compat.mkdir_p versions;
  Fs_compat.mkdir_p (Filename.concat home ".local/bin");
  let target = Filename.concat versions "claude" in
  executable target;
  let link = Filename.concat home ".local/bin/claude" in
  Unix.symlink target link;
  link, target
;;

let test_the_vendor_directory_when_path_has_no_client () =
  with_home @@ fun home ->
  let link, target = installed_claude home in
  let empty = Filename.concat home "empty" in
  Fs_compat.mkdir_p empty;
  with_path [ empty ] @@ fun () ->
  check (option string) "found where the installer wrote it" (Some link)
    (Install.locate Install.Claude ~command:"claude");
  check bool "as the link, not its target" true
    (Install.locate Install.Claude ~command:"claude" <> Some target);
  check string "and that is what the runtime spawns" link
    (spawn_path Install.Claude ~command:"claude")
;;

let test_path_first_as_the_shell_finds_it () =
  with_home @@ fun home ->
  let _link, _target = installed_claude home in
  let elsewhere = Filename.concat home "elsewhere" in
  Fs_compat.mkdir_p elsewhere;
  let on_path = Filename.concat elsewhere "claude" in
  executable on_path;
  with_path [ elsewhere ] @@ fun () ->
  check (option string) "PATH wins over the vendor directory" (Some on_path)
    (Install.locate Install.Claude ~command:"claude")
;;

let test_a_custom_name_is_not_looked_for_in_the_vendor_directory () =
  with_home @@ fun home ->
  Fs_compat.mkdir_p (Filename.concat home ".local/bin");
  executable (Filename.concat home ".local/bin/my-claude");
  with_path [] @@ fun () ->
  check (option string) "a custom command is the operator's, found on PATH or not at all" None
    (Install.locate Install.Claude ~command:"my-claude");
  check string "the spawn is asked for what was configured" "my-claude"
    (spawn_path Install.Claude ~command:"my-claude")
;;

let test_a_path_is_answered_as_given () =
  with_home @@ fun home ->
  let link, _target = installed_claude home in
  let not_executable = Filename.concat home "claude.txt" in
  Out_channel.with_open_text not_executable (fun oc -> output_string oc "text");
  with_path [] @@ fun () ->
  check (option string) "an executable path, as given" (Some link)
    (Install.locate Install.Claude ~command:link);
  check (option string) "a file nobody can run is not a client" None
    (Install.locate Install.Claude ~command:not_executable);
  check (option string) "a directory is not a client" None
    (Install.locate Install.Claude ~command:(Filename.concat home ".local/bin"));
  check (option string) "a path that is not there" None
    (Install.locate Install.Claude ~command:(Filename.concat home "missing/claude"))
;;

(* A shell reads "." against the directory it is in; masc spawns from a
   keeper's own directory, where the same entry names somewhere else. *)
let test_a_relative_path_entry_is_not_searched () =
  with_home @@ fun home ->
  let here = Filename.concat home "here" in
  Fs_compat.mkdir_p here;
  executable (Filename.concat here "claude");
  let cwd = Sys.getcwd () in
  Sys.chdir here;
  Fun.protect ~finally:(fun () -> Sys.chdir cwd) @@ fun () ->
  with_path [ "."; "bin" ] @@ fun () ->
  check (option string) "a relative entry is no place to spawn from" None
    (Install.locate Install.Claude ~command:"claude");
  with_path [ here ] @@ fun () ->
  check (option string) "the same directory, named absolutely"
    (Some (Filename.concat here "claude"))
    (Install.locate Install.Claude ~command:"claude")
;;

let test_a_file_nobody_can_run_is_not_found () =
  with_home @@ fun home ->
  Fs_compat.mkdir_p (Filename.concat home ".local/bin");
  let claude = Filename.concat home ".local/bin/claude" in
  Out_channel.with_open_text claude (fun oc -> output_string oc "#!/bin/sh\n");
  Unix.chmod claude 0o600;
  with_path [] @@ fun () ->
  check (option string) "present but not executable" None
    (Install.locate Install.Claude ~command:"claude")
;;

let test_codex_install_dir_replaces_the_vendor_directory () =
  with_home @@ fun home ->
  Fs_compat.mkdir_p (Filename.concat home ".local/bin");
  executable (Filename.concat home ".local/bin/codex");
  let custom = Filename.concat home "codex-home" in
  Fs_compat.mkdir_p custom;
  with_path [] @@ fun () ->
  check (option string) "without CODEX_INSTALL_DIR, ~/.local/bin"
    (Some (Filename.concat home ".local/bin/codex"))
    (Install.locate Install.Codex ~command:"codex");
  Masc_test_deps.with_process_env "CODEX_INSTALL_DIR" (Some custom) @@ fun () ->
  check (option string) "with it, only that directory" None
    (Install.locate Install.Codex ~command:"codex");
  executable (Filename.concat custom "codex");
  check (option string) "where the Codex installer was told to write"
    (Some (Filename.concat custom "codex"))
    (Install.locate Install.Codex ~command:"codex");
  check (option string) "and Claude Code does not read it"
    None
    (Install.locate Install.Claude ~command:"claude")
;;

(* Muse Code's install.sh writes [${MUSE_INSTALL_DIR:-$HOME/.local/bin}/muse]
   (https://dev.meta.ai/install.sh), so the lookup reads the same variable, and
   each client reads only its own. *)
let test_muse_code_is_found_where_its_installer_writes () =
  with_home @@ fun home ->
  Fs_compat.mkdir_p (Filename.concat home ".local/bin");
  let default_path = Filename.concat home ".local/bin/muse" in
  executable default_path;
  let custom = Filename.concat home "muse-home" in
  Fs_compat.mkdir_p custom;
  with_path [] @@ fun () ->
  check string "the client's own name" "muse" (Install.name Install.Muse_code);
  check (option string) "without MUSE_INSTALL_DIR, ~/.local/bin" (Some default_path)
    (Install.locate Install.Muse_code ~command:"muse");
  check string "and that is what the runtime spawns" default_path
    (spawn_path Install.Muse_code ~command:"muse");
  Masc_test_deps.with_process_env "CODEX_INSTALL_DIR" (Some custom) (fun () ->
    check (option string) "Codex's variable does not move Muse Code" (Some default_path)
      (Install.locate Install.Muse_code ~command:"muse"));
  Masc_test_deps.with_process_env "MUSE_INSTALL_DIR" (Some custom) @@ fun () ->
  check (option string) "with it, only that directory" None
    (Install.locate Install.Muse_code ~command:"muse");
  let custom_path = Filename.concat custom "muse" in
  executable custom_path;
  check (option string) "where the Muse Code installer was told to write" (Some custom_path)
    (Install.locate Install.Muse_code ~command:"muse");
  executable (Filename.concat custom "codex");
  check (option string) "and Codex does not read Muse Code's variable" None
    (Install.locate Install.Codex ~command:"codex")
;;

(* The installer reads a relative MUSE_INSTALL_DIR against the directory setup
   runs in; the answer persisted at setup must still start from a workspace. *)
let test_relative_muse_install_dir_spawns_from_another_workspace () =
  with_home @@ fun home ->
  let setup = Filename.concat home "setup" in
  let workspace = Filename.concat home "workspace" in
  let target = Filename.concat setup "vendor-bin" in
  List.iter Fs_compat.mkdir_p [target; workspace];
  executable (Filename.concat target "muse");
  let original = Sys.getcwd () in
  Fun.protect ~finally:(fun () -> Unix.chdir original) (fun () ->
    Unix.chdir setup;
    with_path [] @@ fun () ->
    Masc_test_deps.with_process_env "MUSE_INSTALL_DIR" (Some "vendor-bin") @@ fun () ->
    let resolved = spawn_path Install.Muse_code ~command:"muse" in
    check bool "setup resolves an absolute spawn path" false (Filename.is_relative resolved);
    Unix.chdir workspace;
    let input = Unix.openfile "/dev/null" [Unix.O_RDONLY] 0 in
    let read_end, write_end = Unix.pipe () in
    let pid = Unix.create_process resolved [|resolved|] input write_end Unix.stderr in
    Unix.close input; Unix.close write_end;
    let channel = Unix.in_channel_of_descr read_end in
    let text = Fun.protect ~finally:(fun () -> close_in_noerr channel)
      (fun () -> In_channel.input_all channel) in
    let _, status = Unix.waitpid [] pid in
    check bool "resolved binary starts from the later workspace" true (status = Unix.WEXITED 0);
    check string "the actual installer destination ran" "fixture\n" text)
;;

let test_explicit_relative_commands_survive_workspace_change () =
  with_home @@ fun home ->
  let setup = Filename.concat home "setup" in
  let tools = Filename.concat setup "tools" in
  let workspace = Filename.concat home "workspace" in
  List.iter Fs_compat.mkdir_p [tools; workspace];
  let target = Filename.concat tools "versioned-client" in
  executable target;
  let original = Sys.getcwd () in
  Fun.protect ~finally:(fun () -> Unix.chdir original) (fun () ->
    List.iter (fun client ->
      let name = Install.name client in
      Unix.symlink target (Filename.concat tools name);
      Unix.chdir setup;
      let materialization_cwd = Sys.getcwd () in
      let command = "./tools/" ^ name in
      let expected = Filename.concat materialization_cwd command in
      check (option string) "explicit path keeps absolute link spelling" (Some expected)
        (Install.locate client ~command);
      let resolved = spawn_path client ~command in
      let missing = spawn_path client ~command:"./tools/missing" in
      check string "absent explicit path cannot drift into native cwd"
        (Filename.concat materialization_cwd "./tools/missing") missing;
      Unix.chdir workspace;
      let input = Unix.openfile "/dev/null" [Unix.O_RDONLY] 0 in
      let read_end, write_end = Unix.pipe () in
      let pid = Unix.create_process resolved [|resolved|] input write_end Unix.stderr in
      Unix.close input; Unix.close write_end;
      let channel = Unix.in_channel_of_descr read_end in
      let text = Fun.protect ~finally:(fun () -> close_in_noerr channel)
        (fun () -> In_channel.input_all channel) in
      let _, status = Unix.waitpid [] pid in
      check bool "selected executable launches in another cwd" true (status = Unix.WEXITED 0);
      check string "selected executable output" "fixture\n" text)
      [Install.Codex; Install.Claude; Install.Antigravity])
;;

let test_removed_working_directory () =
  with_home @@ fun home ->
  let gone = Filename.concat home "gone" in
  let absolute = Filename.concat home "client" in
  Unix.mkdir gone 0o700;
  executable absolute;
  let original = Unix.getcwd () in
  Fun.protect ~finally:(fun () -> Unix.chdir original) (fun () ->
    Unix.chdir gone;
    Unix.rmdir gone;
    let check_unavailable label = function
      | Error (Install.Working_directory_unavailable _) -> ()
      | Ok path -> failf "%s unexpectedly resolved to %s" label path
    in
    check_unavailable "relative command" (Install.spawn_path Install.Claude ~command:"./client");
    check (option string) "availability query has no executable" None
      (Install.locate Install.Claude ~command:"./client");
    check string "absolute command still resolves" absolute
      (spawn_path Install.Claude ~command:absolute);
    with_path [] @@ fun () ->
    Masc_test_deps.with_process_env "CODEX_INSTALL_DIR" (Some "./vendor") @@ fun () ->
    check_unavailable "relative vendor directory" (Install.spawn_path Install.Codex ~command:"codex"))
;;

let test_vibe_and_kimi_vendor_and_uv_tool_bin_dir () =
  with_home @@ fun home ->
  Masc_test_deps.with_process_env "UV_TOOL_BIN_DIR" None @@ fun () ->
  Fs_compat.mkdir_p (Filename.concat home ".local/bin");
  let local_vibe = Filename.concat home ".local/bin/vibe-acp" in
  let local_kimi = Filename.concat home ".local/bin/kimi" in
  executable local_vibe;
  executable local_kimi;
  with_path [] @@ fun () ->
  check (option string) "vibe-acp found in ~/.local/bin when PATH is empty"
    (Some local_vibe)
    (Install.locate Install.Mistral_vibe ~command:"vibe-acp");
  check string "spawn_path resolves vibe-acp to ~/.local/bin/vibe-acp"
    local_vibe
    (spawn_path Install.Mistral_vibe ~command:"vibe-acp");
  check (option string) "kimi found in ~/.local/bin when PATH is empty"
    (Some local_kimi)
    (Install.locate Install.Kimi_code ~command:"kimi");
  let uv_bin = Filename.concat home "uv-bin" in
  Fs_compat.mkdir_p uv_bin;
  let uv_vibe = Filename.concat uv_bin "vibe-acp" in
  executable uv_vibe;
  Masc_test_deps.with_process_env "UV_TOOL_BIN_DIR" (Some uv_bin) @@ fun () ->
  check (option string) "UV_TOOL_BIN_DIR wins over ~/.local/bin for vibe-acp"
    (Some uv_vibe)
    (Install.locate Install.Mistral_vibe ~command:"vibe-acp")
;;

(* What a vendor's script unpacks and starts lies beside the script, in the
   folder that masc made for this one installation. *)
let test_the_vendor_script_gets_a_folder_of_its_own () =
  with_home @@ fun home ->
  let seen = Filename.concat home "seen" in
  let script = ref "" in
  let rec output_path = function
    | "--output" :: path :: _ -> path
    | _ :: rest -> output_path rest
    | [] -> fail "the download names no file"
  in
  let run_step = function
    | "curl" :: options ->
      script := output_path options;
      Out_channel.with_open_text !script (fun oc ->
        Printf.fprintf oc "printf %%s \"$TMPDIR\" > %s\n" (Filename.quote seen));
      Ok ()
    | [] -> Error "no program"
    | program :: _ as argv ->
      let pid =
        Unix.create_process program (Array.of_list argv) Unix.stdin Unix.stdout Unix.stderr
      in
      (match snd (Unix.waitpid [] pid) with
       | Unix.WEXITED 0 -> Ok ()
       | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Error "the script failed")
  in
  with_path [ "/usr/bin"; "/bin" ] @@ fun () ->
  check bool "this script installs no client" true
    (Result.is_error (Install.install ~run:run_step Install.Codex));
  check string "its temporary folder" (Filename.dirname !script)
    (In_channel.with_open_text seen In_channel.input_all)
;;

let () =
  run
    "runtime_official_cli_install"
    [ ( "locate"
      , [ test_case "the vendor directory when PATH has no client" `Quick
            test_the_vendor_directory_when_path_has_no_client
        ; test_case "PATH first, as the shell finds it" `Quick
            test_path_first_as_the_shell_finds_it
        ; test_case "a custom name is not looked for in the vendor directory" `Quick
            test_a_custom_name_is_not_looked_for_in_the_vendor_directory
        ; test_case "a path is answered as given" `Quick test_a_path_is_answered_as_given
        ; test_case "a relative PATH entry is not searched" `Quick
            test_a_relative_path_entry_is_not_searched
        ; test_case "a file nobody can run is not found" `Quick
            test_a_file_nobody_can_run_is_not_found
        ; test_case "CODEX_INSTALL_DIR replaces the vendor directory" `Quick
            test_codex_install_dir_replaces_the_vendor_directory
        ; test_case "MUSE_INSTALL_DIR replaces the vendor directory" `Quick
            test_muse_code_is_found_where_its_installer_writes
        ; test_case "a relative MUSE_INSTALL_DIR spawns from another workspace" `Quick
            test_relative_muse_install_dir_spawns_from_another_workspace
        ; test_case "explicit relative commands survive workspace changes" `Quick
            test_explicit_relative_commands_survive_workspace_change
        ; test_case "a removed cwd gives a typed error for relative paths" `Quick
            test_removed_working_directory
        ; test_case "vibe-acp and kimi resolve via UV_TOOL_BIN_DIR and ~/.local/bin" `Quick
            test_vibe_and_kimi_vendor_and_uv_tool_bin_dir
        ] )
    ; ( "install"
      , [ test_case "the vendor script gets a folder of its own" `Quick
            test_the_vendor_script_gets_a_folder_of_its_own
        ] )
    ]
;;
