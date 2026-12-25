module Install = Runtime_official_cli_install

let client_name = function
  | Install.Claude -> "claude-code"
  | Install.Codex -> "codex"
  | Install.Antigravity -> "antigravity"
  | Install.Mistral_vibe -> "mistral-vibe"
  | Install.Kimi_code -> "kimi-code"
  | Install.Muse_code -> "muse-code"
  | Install.Grok_build -> "grok-build"
;;

let clients =
  Install.[ Claude; Codex; Antigravity; Mistral_vibe; Kimi_code; Muse_code; Grok_build ]
  |> List.map (fun client -> client_name client, client)
;;

let client_of_name name = List.assoc_opt name clients
let client_arg = Cmdliner.Arg.enum clients
;;

(** In [masc.runtime_client_path.v1] the resolved [path] is [null] when the
    client is absent. [login_args] excludes the executable. An empty list
    means sign-in runs the executable on its own. *)
let to_json ~client ~command ~path =
  `Assoc
    [ "schema", `String "masc.runtime_client_path.v1"
    ; "client", `String (client_name client)
    ; "command", `String command
    ; "login_args", `List (List.map (fun arg -> `String arg)
        (Runtime_setup_login_client.login_arguments client))
    ; ("path", match path with Some path -> `String path | None -> `Null)
    ]
;;

let run ~client ~command =
  let command = match command with Some command -> command | None -> Install.name client in
  let path = Install.locate client ~command in
  print_endline (Yojson.Safe.to_string (to_json ~client ~command ~path));
  0
;;

open Cmdliner

let cmd =
  let client = Arg.(required & opt (some client_arg) None & info ["client"]
    ~docv:"CLIENT" ~doc:"Official client dependency name.") in
  let command = Arg.(value & opt (some string) None & info ["command"]
    ~docv:"COMMAND" ~doc:"The configured command; defaults to the client's own name.") in
  Cmd.v (Cmd.info "runtime-client-path"
    ~doc:"Print the runtime executable lookup and foreground sign-in arguments for an official client.")
    Term.(const (fun client command -> run ~client ~command) $ client $ command)
