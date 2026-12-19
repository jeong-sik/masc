type t =
  | Hook
  | Probe

let name = function
  | Hook -> "masc-codex-walk-hook"
  | Probe -> "masc-codex-walk-probe"
;;

let locate program =
  let name = name program in
  match
    Executable_path.first_executable_in
      ~directories:(Executable_path.running_executable_directories ())
      name
  with
  | Some path -> Ok path
  | None -> Error (name ^ " is not installed beside MASC")
  | exception ((Unix.Unix_error _ | Sys_error _) as failed) ->
    Error (Printf.sprintf "%s could not be looked for: %s" name (Printexc.to_string failed))
;;
