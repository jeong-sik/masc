(** See keeper_oauth_account.mli. *)

type t = string

let default = "default"
let max_length = 24

let is_lower_or_digit = function
  | 'a' .. 'z' | '0' .. '9' -> true
  | _ -> false
;;

let of_string name =
  let length = String.length name in
  if length = 0 then Error "an account name is empty"
  else if length > max_length
  then Error (Printf.sprintf "an account name is at most %d characters" max_length)
  else if not (is_lower_or_digit name.[0])
  then Error "an account name starts with a lowercase letter or a digit"
  else if not (String.for_all (fun c -> is_lower_or_digit c || Char.equal c '-') name)
  then Error "an account name has only lowercase letters, digits and '-'"
  else Ok name
;;

let to_string name = name
let equal = String.equal
let is_default name = String.equal name default

let env_name name ~declared =
  if is_default name then declared
  else
    declared ^ "__"
    ^ String.map (fun c -> if Char.equal c '-' then '_' else Char.uppercase_ascii c) name
;;

let container_path name ~declared =
  if is_default name then declared else declared ^ "." ^ name
;;

let within name ~dir = if is_default name then dir else Filename.concat dir name

(* One directory read and one existence check per subdirectory. *)
let filed ~dir ~file =
  let others =
    match Sys.readdir dir with
    | exception Sys_error _ -> []
    | entries ->
      Array.to_list entries
      |> List.filter_map (fun entry ->
           match of_string entry with
           | Error _ -> None
           | Ok name when is_default name -> None
           | Ok name ->
             if Sys.file_exists (Filename.concat (Filename.concat dir name) file)
             then Some name
             else None)
      |> List.sort String.compare
  in
  if Sys.file_exists (Filename.concat dir file) then default :: others else others
;;
