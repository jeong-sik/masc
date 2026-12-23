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
  | Mistral_vibe -> [ "config.toml"; ".env"; "prompts" ]
;;

let folder ~env client =
  let absolute name folder =
    if Filename.is_relative folder
    then Error (Printf.sprintf "%s is not an absolute path" name)
    else Ok folder
  in
  let given name = Runtime_child_environment.non_empty name env in
  let home = given "HOME" in
  match given (variable client), home with
  | Some folder, (Some _ | None) ->
    let folder =
      match client with
      | Kimi_code -> folder
      | Mistral_vibe -> Runtime_account_home.expand_tilde_under ~home folder
    in
    absolute (variable client) folder
  | None, Some home ->
    absolute "HOME" home
    |> Result.map (fun home -> Filename.concat home (folder_in_user_home client))
  | None, None -> Error (Printf.sprintf "neither %s nor HOME is set" (variable client))
;;

(* Vibe's settings group that says where a session is saved. A [save_dir] in
   the operator's settings wins over [VIBE_HOME], and [enabled = false] leaves
   the text of a killed run in the temporary folder. The variables win over
   both. One value of the group that Vibe cannot read drops the whole group,
   so none is inherited. Vibe reads the names in any case. *)
let vibe_session_group = "VIBE_SESSION_LOGGING"

let in_vibe_session_group entry =
  let name =
    match String.index_opt entry '=' with
    | Some stop -> String.uppercase_ascii (String.sub entry 0 stop)
    | None -> String.uppercase_ascii entry
  in
  String.equal name vibe_session_group
  || String.starts_with ~prefix:(vibe_session_group ^ "__") name
;;

let saving_sessions_in home client env =
  match client with
  | Kimi_code -> env
  | Mistral_vibe ->
    Array.to_list env
    |> List.filter (fun entry -> not (in_vibe_session_group entry))
    |> Array.of_list
    |> Runtime_child_environment.set
         [ vibe_session_group ^ "__SAVE_DIR", Filename.concat home "logs/session"
         ; vibe_session_group ^ "__ENABLED", "true"
         ]
;;

let prepare_private ~env ~home client =
  let* operator = folder ~env client in
  let link name =
    let target = Filename.concat operator name in
    if Sys.file_exists target then Unix.symlink target (Filename.concat home name)
  in
  match List.iter link (linked client) with
  | () ->
    Ok (saving_sessions_in home client (Runtime_child_environment.set [ variable client, home ] env))
  | exception Unix.Unix_error (error, call, argument) ->
    Error (Printf.sprintf "%s %s: %s" call argument (Unix.error_message error))
;;
