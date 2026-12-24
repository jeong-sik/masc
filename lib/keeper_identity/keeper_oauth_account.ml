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

(* [Sys_error] does not say why, and only a directory that is not there
   means "nothing filed": one that cannot be reached, or is not a directory,
   must not read as that. The reason carries no path, because this text
   reaches a dashboard. *)
let entries dir =
  let list () = Array.to_list (Sys.readdir dir) in
  match list () with
  | entries -> Ok entries
  | exception Sys_error _ ->
    (match Unix.stat dir with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
     | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
     | { Unix.st_kind; _ } ->
       (match st_kind with
        | Unix.S_DIR ->
          (* The directory is there now. The first file written under it
             makes it, and that can land between the failed listing and the
             [stat]: list once more before calling it unreadable. *)
          (match list () with
           | entries -> Ok entries
           | exception Sys_error _ -> Error "the directory cannot be read")
        | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
          Error "not a directory"))
;;

let presence path =
  match Unix.lstat path with
  | _ -> Ok true
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok false
  | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
;;

(* [Sys.file_exists] answers false for a file behind a directory that
   denies the search, which would read as "not filed". Only a missing entry
   is not filed here; a file that cannot be checked is listed, so that its
   reader says why rather than the account going missing. *)
let listed path =
  match presence path with
  | Ok here -> here
  | Error _ -> true
;;

(* One directory read and one existence check per subdirectory. *)
let filed ~dir ~file =
  Result.map
    (fun entries ->
      let others =
        entries
        |> List.filter_map (fun entry ->
             match of_string entry with
             | Error _ -> None
             | Ok name when is_default name -> None
             | Ok name ->
               if listed (Filename.concat (Filename.concat dir name) file)
               then Some name
               else None)
        |> List.sort String.compare
      in
      if listed (Filename.concat dir file) then default :: others else others)
    (entries dir)
;;
