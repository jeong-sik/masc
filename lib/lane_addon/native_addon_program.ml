type t =
  | Launcher
[@@deriving enumerate]

let name = function
  | Launcher -> "masc-native-addon-launcher"

(* The MASC executable's real directory, then the one it was started from. *)
let masc_directories () =
  if Filename.is_relative Sys.executable_name then [] else
    [Filename.dirname (Unix.realpath Sys.executable_name); Filename.dirname Sys.executable_name]

let first_in ~directories name =
  List.map (fun directory -> Filename.concat directory name) directories
  |> List.find_opt Executable_path.command_available
  |> Option.map Unix.realpath

let locate program =
  let name = name program in
  try
    let paths = match Sys.getenv_opt "PATH" with
      | None -> []
      | Some raw -> Executable_path.split_search_path raw
          |> List.filter (fun directory -> directory<>"") in
    match first_in ~directories:(masc_directories () @ paths) name with
    | Some path -> Ok path
    | None -> Error (name ^ " is not installed beside MASC or on PATH")
  with (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn)

let command_ready ~package_directory command =
  let candidate = if Filename.is_relative command && String.contains command '/'
    then Filename.concat package_directory command else command in
  Executable_path.command_available candidate

let find_beside ~directories command =
  if command = "" || String.contains command '/' || String.equal command Filename.current_dir_name
     || String.equal command Filename.parent_dir_name
  then Error (Printf.sprintf "%S is not a bare executable name" command)
  else
    try match first_in ~directories command with
      | Some path -> Ok path
      | None -> Error (command ^ " is not installed beside MASC")
    with (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn)

let executable ~package_directory lookup command =
  match lookup with
  | Lane_addon_types.As_written ->
    if command_ready ~package_directory command then Ok command
    else Error "native Add-on executable is unavailable"
  | Lane_addon_types.Beside_masc ->
    (try find_beside ~directories:(masc_directories ()) command
     with (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn))
