let ( let* ) = Result.bind
let grok_home_directory = ".grok"
let claude_directory = ".claude"
let settings_relative_path = Filename.concat claude_directory "settings.json"

(* A bare [*] rule matches every tool (Grok Build permissions reference,
   "Tool Names"). *)
let settings =
  Yojson.Safe.to_string (`Assoc [ "permissions", `Assoc [ "ask", `List [ `String "*" ] ] ])
  ^ "\n"
;;

let agent_profile_file = "masc-agent.md"
let config_relative_path = Filename.concat grok_home_directory "config.toml"

type web_search =
  | Web_search_kept
  | Web_search_removed

(* [disable_web_search] drops the web_search tool for the process (Grok Build
   configuration reference). Grok keeps the key when it adds its own
   settings to the file at start (grok 1.0.92, 2026-11-30). *)
let config ~web_search =
  let disabled =
    match web_search with
    | Web_search_kept -> false
    | Web_search_removed -> true
  in
  Printf.sprintf "disable_web_search = %b\n" disabled
;;

let agent_profile =
  String.concat
    "\n"
    [ "---"
    ; "name: masc-keeper"
    ; "description: MASC Keeper host without skill discovery"
    ; "discoverSkills: false"
    ; "---"
    ; ""
    ]
;;

let make_directory path =
  match Sys.mkdir path 0o700 with
  | () -> Ok ()
  | exception Sys_error detail -> Error detail
;;

(* [with_open_gen] closes without reporting errors, so the flush inside
   reports a full disk instead of leaving an empty file behind an [Ok]. *)
let create_file path content =
  match
    Out_channel.with_open_gen
      [ Open_wronly; Open_creat; Open_excl; Open_text ]
      0o600
      path
      (fun oc ->
         Out_channel.output_string oc content;
         Out_channel.flush oc)
  with
  | () -> Ok ()
  | exception Sys_error detail -> Error detail
;;

let prepare ~home ~web_search =
  let empty =
    match Sys.readdir home with
    | [||] -> Ok ()
    | _ -> Error (home ^ ": the folder is not empty")
    | exception Sys_error detail -> Error detail
  in
  let profile_path = Filename.concat home agent_profile_file in
  let result =
    let* () = empty in
    let* () = make_directory (Filename.concat home grok_home_directory) in
    let* () = create_file (Filename.concat home config_relative_path) (config ~web_search) in
    let* () = make_directory (Filename.concat home claude_directory) in
    let* () = create_file (Filename.concat home settings_relative_path) settings in
    let* () = create_file profile_path agent_profile in
    Ok profile_path
  in
  Result.map_error (fun detail -> "grok home: " ^ detail) result
;;
