type unread =
  | Not_on_path
  | Unresolved of string
  | Not_revisioned of string

let bundle () = match Executable_path.absolute_on_path "masc-alphatex" with
  | None -> Error Not_on_path
  | Some viewer ->
    (match Unix.realpath viewer with
     | exception Unix.Unix_error (error, _, _) -> Error (Unresolved (Unix.error_message error))
     | path ->
       let folder = Filename.dirname path in
       if String_util.is_lowercase_sha256_hex (Filename.basename folder) then Ok folder
       else Error (Not_revisioned folder))

let node () = Executable_path.absolute_on_path "node"

type place = { node : string; bundle : string }

let holds folder name =
  try Sys.is_regular_file (Filename.concat folder name) with Sys_error _ -> false

let holding name = match bundle (), node () with
  | Error Not_on_path, _ -> Error "masc-alphatex is not on PATH"
  | Error (Unresolved why), _ -> Error ("masc-alphatex on PATH cannot be followed: " ^ why)
  | Error (Not_revisioned folder), _ -> Error (folder ^ " is not a folder that scripts/install-alphatex.sh made")
  | Ok _, None -> Error "node is not on PATH"
  | Ok bundle, Some node -> if holds bundle name then Ok { node; bundle } else Error (bundle ^ " has no " ^ name)
