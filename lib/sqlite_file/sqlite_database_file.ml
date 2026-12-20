type t = { device : int; inode : int; size : int; follow : bool }

let size file = file.size

(* ENOENT beneath a dangling directory link is a path error. *)
let inspect ~follow path =
  let readable (stat : Unix.stats) =
    (* A warm handle can outlive read permission on its database. *)
    Unix.access path [ Unix.R_OK ];
    Ok (Some { device = stat.st_dev; inode = stat.st_ino; size = stat.st_size; follow })
  in
  let rec check_parent child =
    let parent = Filename.dirname child in
    if String.equal parent child then Error "missing filesystem root"
    else
      match Unix.lstat parent with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check_parent parent
      | stat ->
        let target = if stat.st_kind = Unix.S_LNK then Unix.stat parent else stat in
        if target.st_kind = Unix.S_DIR then Ok None
        else Error "SQLite database parent is not a directory"
  in
  try
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check_parent path
    | { Unix.st_kind = Unix.S_REG; _ } as stat -> readable stat
    | { Unix.st_kind = Unix.S_LNK; _ } when follow ->
      let stat = Unix.stat path in
      if stat.st_kind = Unix.S_REG then readable stat
      else Error "SQLite link does not name a regular file"
    | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
      Error "SQLite database is not a regular file"
  with Unix.Unix_error (error, operation, _) ->
    Error (Printf.sprintf "inspect SQLite database (%s): %s" operation
             (Unix.error_message error))
;;

let same a b =
  a.device = b.device && a.inode = b.inode
;;

let current ~path file =
  match inspect ~follow:file.follow path with
  | Ok (Some selected) -> same selected file
  | Ok None | Error _ -> false
;;

let path_for_open ~path selected =
  try
    Ok
      (match selected with
       | Some _ -> Unix.realpath path
       | None -> Filename.concat (Unix.realpath (Filename.dirname path)) (Filename.basename path))
  with Unix.Unix_error (error, _, _) ->
    Error ("resolve SQLite database: " ^ Unix.error_message error)
;;

let verify ~path ~opened_as ~expected =
  let follow = match expected with Some file -> file.follow | None -> false in
  match inspect ~follow opened_as with
  | Ok (Some file)
    when (match expected with None -> true | Some previous -> same previous file)
         && current ~path file ->
    Ok file
  | Ok _ -> Error "SQLite database selection changed during open"
  | Error _ as error -> error
;;
