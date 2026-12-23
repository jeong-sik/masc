(* The Codex executable the suites here measure. *)

(* The codex-cli version the suites' records were read from. The test
   workflow's step "Install the Codex CLI for the real-Codex measurements"
   installs the version [codex-cli-version] names. *)
let version = Codex_cli_version.pinned

(* The [codex] MASC itself would start
   ([Runtime_official_cli_install.executable]: the first one on PATH, else the
   vendor installer's directory), by its path, when its [--version] prints
   {!version}. [Error] says why there is nothing to measure, and a suite skips
   its cases then. *)
let executable () =
  match Runtime_official_cli_install.executable Runtime_official_cli_install.Codex with
  | None -> Error "no codex on PATH or in the installer's directory"
  | Some path ->
    let expected = "codex-cli " ^ version in
    (match Unix.open_process_args_in path [| path; "--version" |] with
     | exception Unix.Unix_error (error, _, _) ->
       Error
         (Printf.sprintf "%s --version did not start (%s); expected %S" path
            (Unix.error_message error) expected)
     | channel ->
       let printed = String.trim (In_channel.input_all channel) in
       (match Unix.close_process_in channel with
        | Unix.WEXITED 0 when String.equal printed expected -> Ok path
        | Unix.WEXITED 0 -> Error (Printf.sprintf "%s prints %S; expected %S" path printed expected)
        | Unix.WEXITED code ->
          Error (Printf.sprintf "%s --version exited %d; expected %S" path code expected)
        | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
          Error
            (Printf.sprintf "%s --version stopped by signal %d; expected %S" path signal
               expected)))
;;
