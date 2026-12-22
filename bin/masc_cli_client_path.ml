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
