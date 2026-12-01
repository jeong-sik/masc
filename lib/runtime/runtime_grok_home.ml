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

type host_tool =
  | Search_tool
  | Use_tool
  | Todo_write
  | Read_file
  | Grep

(* The names the host gives its tools on the wire ([_meta."x.ai/tool".name])
   and in its debug log. The docs table says [grep_search]; grok 1.0.92 calls
   the tool [grep] and does not map [grep_search] (2026-12-01). *)
let host_tool_name = function
  | Search_tool -> "search_tool"
  | Use_tool -> "use_tool"
  | Todo_write -> "todo_write"
  | Read_file -> "read_file"
  | Grep -> "grep"
;;

let host_tool_of_name = function
  | "search_tool" -> Some Search_tool
  | "use_tool" -> Some Use_tool
  | "todo_write" -> Some Todo_write
  | "read_file" -> Some Read_file
  | "grep" -> Some Grep
  | _ -> None
;;

(* MASC's MCP tools reach the model through [search_tool] and [use_tool], and
   [todo_write] is the session's own plan, so every restricted posture keeps
   them. [read] adds the two read tools whose permission requests MASC admits
   there: [read_file] (kind read) and [grep] (kind search). [list_dir] is left
   out because the host sends it with kind other, which only [full] admits. *)
let allowed_tools = function
  | Some Runtime_native_tools.Native_full -> None
  | Some Runtime_native_tools.Native_read ->
    Some [ Search_tool; Use_tool; Todo_write; Read_file; Grep ]
  | Some Runtime_native_tools.Native_none | None -> Some [ Search_tool; Use_tool; Todo_write ]
;;

(* [disable_web_search] drops the web_search tool for the process (Grok Build
   configuration reference). Grok keeps the key when it adds its own
   settings to the file at start (grok 1.0.92, 2026-11-30). Web search stays
   only where the Keeper may use native tools. *)
let config native_posture =
  let disabled =
    match native_posture with
    | Some Runtime_native_tools.Native_full -> false
    | Some (Runtime_native_tools.Native_none | Runtime_native_tools.Native_read) | None -> true
  in
  Printf.sprintf "disable_web_search = %b\n" disabled
;;

let agent_profile native_posture =
  let tools =
    match allowed_tools native_posture with
    | None -> []
    | Some tools -> "tools:" :: List.map (fun tool -> "  - " ^ host_tool_name tool) tools
  in
  String.concat
    "\n"
    ([ "---"
     ; "name: masc-keeper"
     ; "description: MASC Keeper host without skill discovery"
     ; "discoverSkills: false"
     ]
     @ tools
     @ [ "---"; "" ])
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

let prepare ~home ~native_posture =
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
    let* () = create_file (Filename.concat home config_relative_path) (config native_posture) in
    let* () = make_directory (Filename.concat home claude_directory) in
    let* () = create_file (Filename.concat home settings_relative_path) settings in
    let* () = create_file profile_path (agent_profile native_posture) in
    Ok profile_path
  in
  Result.map_error (fun detail -> "grok home: " ^ detail) result
;;
