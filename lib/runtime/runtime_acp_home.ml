(* See the .mli. *)

open Result.Syntax

type client =
  | Kimi_code
  | Mistral_vibe

let variable = function
  | Kimi_code -> "KIMI_CODE_HOME"
  | Mistral_vibe -> "VIBE_HOME"
;;

let folder_in_user_home = function
  | Kimi_code -> ".kimi-code"
  | Mistral_vibe -> ".vibe"
;;

let linked = function
  | Kimi_code -> [ "config.toml"; "credentials"; "oauth"; "device_id" ]
  | Mistral_vibe -> [ "config.toml"; ".env" ]
;;

let folder ~env client =
  let absolute name folder =
    if Filename.is_relative folder
    then Error (Printf.sprintf "%s is not an absolute path" name)
    else Ok folder
  in
  let given name = Runtime_child_environment.non_empty name env in
  match given (variable client), given "HOME" with
  | Some folder, (Some _ | None) -> absolute (variable client) folder
  | None, Some home ->
    absolute "HOME" home
    |> Result.map (fun home -> Filename.concat home (folder_in_user_home client))
  | None, None -> Error (Printf.sprintf "neither %s nor HOME is set" (variable client))
;;

let prepare_private ~env ~home client =
  let* operator = folder ~env client in
  let link name =
    let target = Filename.concat operator name in
    if Sys.file_exists target then Unix.symlink target (Filename.concat home name)
  in
  match List.iter link (linked client) with
  | () -> Ok (Runtime_child_environment.set [ variable client, home ] env)
  | exception Unix.Unix_error (error, call, argument) ->
    Error (Printf.sprintf "%s %s: %s" call argument (Unix.error_message error))
;;
