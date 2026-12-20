type t = { stat : Unix.stats; linked : bool }

(* Only a genuinely absent database represents an empty history. ENOENT
   beneath a broken directory link also needs checking. A valid link is
   readable, but the adjacent WAL paths may belong to its target. *)
let inspect path =
  let readable stat ~linked =
    (* A warm handle can outlive read permission on its database. *)
    Unix.access path [ Unix.R_OK ];
    Ok (Some { stat; linked })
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
        else Error "tool metrics database parent is not a directory"
  in
  try
    match Unix.lstat path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> check_parent path
    | { Unix.st_kind = Unix.S_REG; _ } as stat -> readable stat ~linked:false
    | { Unix.st_kind = Unix.S_LNK; _ } ->
      let stat = Unix.stat path in
      if stat.st_kind = Unix.S_REG then readable stat ~linked:true
      else Error "tool metrics link does not name a regular file"
    | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_FIFO | S_SOCK); _ } ->
      Error "tool metrics database is not a regular file"
  with Unix.Unix_error (error, operation, _) ->
    Error (Printf.sprintf "inspect tool metrics database (%s): %s" operation
             (Unix.error_message error))
;;

let same a b =
  a.stat.st_dev = b.stat.st_dev && a.stat.st_ino = b.stat.st_ino
;;

let current ~path file =
  match inspect path with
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
    Error ("resolve tool metrics database: " ^ Unix.error_message error)
;;

let verify ~path ~opened_as ~expected =
  match inspect opened_as with
  | Ok (Some file)
    when (match expected with None -> true | Some previous -> same previous file)
         && current ~path file ->
    Ok file
  | Ok _ -> Error "tool metrics database selection changed during open"
  | Error _ as error -> error
;;

let direct_stats file = if file.linked then None else Some file.stat
